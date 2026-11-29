// Run against the disposable FLOW_BOARD_SCENARIO=release fixture.
const {chromium} = require(process.env.PLAYWRIGHT_MODULE || 'playwright')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const {loadFixture, session, activate, assertFocused, interruptReply} = require('./board_rehearsal.cjs')

const fixture = loadFixture('release')
const fixtureDir = process.argv[2]
const outputDir = process.argv[3] || fixtureDir
const base = 'http://127.0.0.1:' + fixture.port
const org = base + '/o/' + fixture.organization
const connected = 'html[data-connection=online] [data-phx-main].phx-connected'
const card = '#open-process-record-' + fixture.ticket
const action = '#board-action-' + fixture.ticket
const current = fixture.shapes.restricted

function boardUrl(shape, filters = shape.filters) {
  const params = new URLSearchParams({'context[view]': shape.view})
  for (const [key, value] of Object.entries(filters)) params.set('context[filters][' + key + ']', value)
  return org + '/processos/' + shape.workflow + '?' + params
}

async function axNode(page, selector) {
  const cdp = await page.context().newCDPSession(page)
  try {
    await cdp.send('Accessibility.enable')
    const {root} = await cdp.send('DOM.getDocument')
    const {nodeId} = await cdp.send('DOM.querySelector', {nodeId: root.nodeId, selector})
    assert.ok(nodeId, selector)
    const {node} = await cdp.send('DOM.describeNode', {nodeId})
    const {nodes} = await cdp.send('Accessibility.getPartialAXTree', {backendNodeId: node.backendNodeId})
    const target = nodes.find(n => n.backendDOMNodeId === node.backendNodeId)
    assert.ok(target && !target.ignored, selector + ' must reach the accessibility tree')
    return {role: target.role.value, name: target.name?.value || '',
      live: target.properties.find(p => p.name === 'live')?.value.value}
  } finally {
    await cdp.detach()
  }
}

async function measure(page, name, shape) {
  const selector = shape.tickets.length ? '#open-process-record-' + shape.tickets[0] : '#board-empty-stage1'
  await page.goto(boardUrl(shape))
  const visible = async () => {
    await page.locator(connected).waitFor()
    await page.locator('#board-version[data-version-id="' + shape.version + '"]').waitFor()
    await page.locator(selector).waitFor()
    await page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))))
  }
  await visible()
  const loads = []
  for (let i = 0; i < 10; i++) {
    const start = performance.now()
    await page.reload()
    await visible()
    loads.push(Math.round(performance.now() - start))
  }
  const ids = await page.locator('#stage-board-columns article h5 a').evaluateAll(nodes =>
    nodes.map(n => Number(n.id.replace('open-process-record-', ''))))
  assert.deepEqual(ids, shape.tickets)
  if (name === 'historical')
    assert.match(await page.locator('#record_filter_stage option[value=stage12]').innerText(), /Etapa 12/)
  if (name === 'restricted') {
    await page.goto(boardUrl(shape, {version_id: shape.version}))
    await page.locator(connected).waitFor()
    await page.locator('#board-count-stage1').filter({hasText: '0 exibidos de 0'}).waitFor()
    assert.equal(await page.locator('#stage-board-columns').getByText(/Privado \d/).count(), 0)
    for (const id of fixture.hidden)
      assert.equal(await page.locator('#open-process-record-' + id).count(), 0)
  }
  return {samples: shape.samples, visible_ms: loads, visible_case_count: ids.length}
}

async function findLateCase(page) {
  await page.goto(org + '/processos/' + current.workflow)
  await page.locator(connected).waitFor()
  await activate(page, '#board-ticket-search summary')
  await page.locator('#ticket_search_query').fill('#' + fixture.ticket)
  await page.locator('#ticket_search_query').press('Enter')
  await activate(page, '#locate-ticket-' + fixture.ticket)
  await page.locator('#board-column-stage12 ' + card).waitFor()
  await assertFocused(page, card)
}

async function journey(browser, requester, errors) {
  const reviewer = await session(browser, base, fixture.reviewer, errors)
  const observer = await session(browser, base, fixture.observer, errors)
  const admin = await session(browser, base, fixture.admin, errors)
  const loss = await interruptReply(reviewer, 'board-confirm')
  await findLateCase(observer)
  assert.equal(await observer.locator(action).count(), 0)
  await observer.keyboard.press('Enter')
  await observer.locator('#section-heading-request').waitFor()
  assert.equal(await observer.locator('#save-request').count(), 0)

  await findLateCase(reviewer)
  const title = await axNode(reviewer, card)
  assert.equal(title.role, 'link')
  assert.match(title.name, /Pedido de conferência/)
  await reviewer.keyboard.press('Enter')
  await reviewer.locator('#section-request-summary').waitFor()
  const detail = org + '/solicitacoes/' + fixture.ticket
  await requester.goto(detail)
  await requester.locator(connected).waitFor()
  await requester.locator('#section-request-summary').fill('Pedido conferido pela origem')
  await reviewer.locator('#peer-editing-request').waitFor()
  await observer.locator('#peer-editing-request').waitFor()
  const presence = await axNode(reviewer, '#case-editing-presence')
  assert.equal(presence.live, 'polite')

  await reviewer.evaluate(() => window.liveSocket.disconnect())
  await reviewer.locator('html[data-connection=offline]').waitFor()
  const offlineStatus = await axNode(reviewer, '#workspace-connection')
  assert.equal(offlineStatus.role, 'status')
  await reviewer.locator('#workspace-connection').getByText('Sem conexão', {exact: false}).first().waitFor()
  const watches = await Promise.all([requester, observer].map(async account => {
    const tab = await account.context().newPage()
    await tab.goto(boardUrl(current))
    await tab.locator(connected).waitFor()
    await tab.locator(card).waitFor()
    return tab
  }))
  fs.writeFileSync(path.join(fixtureDir, 'refresh-begin'), '')
  const readMarker = async name => {
    const file = path.join(fixtureDir, name)
    const deadline = performance.now() + 30000
    while (!fs.existsSync(file)) {
      if (performance.now() > deadline) throw Error('Missing refresh probe acknowledgement: ' + name)
      await new Promise(resolve => setTimeout(resolve, 25))
    }
    return fs.readFileSync(file, 'utf8')
  }
  await readMarker('refresh-ready')
  const started = performance.now()
  await requester.locator('#save-request').click()
  await Promise.all(watches.map(tab => tab.locator(card).filter({hasText: 'Pedido conferido pela origem'}).waitFor()))
  await observer.locator('#sections dd').getByText('Pedido conferido pela origem', {exact: true}).waitFor()
  const visibilityMs = Math.round(performance.now() - started)
  fs.writeFileSync(path.join(fixtureDir, 'refresh-finished'), '')
  const refresh = JSON.parse(await readMarker('refresh.json'))
  assert.equal(refresh.errors, 0)
  await Promise.all(watches.map(tab => tab.close()))
  await reviewer.evaluate(() => window.liveSocket.connect())
  await reviewer.locator(connected).waitFor()
  await reviewer.waitForFunction(() => document.querySelector('#section-request-summary')?.value === 'Pedido conferido pela origem')
  await reviewer.locator('#peer-editing-request').waitFor({state: 'detached'})

  await activate(reviewer, '#record-back-process')
  await assertFocused(reviewer, card)
  await activate(reviewer, action)
  await reviewer.locator('#board-review-panel').waitFor()
  await reviewer.locator('#board-review-edge').selectOption('next12')
  const confirm = await axNode(reviewer, '#board-review-confirm')
  assert.equal(confirm.role, 'button')
  assert.ok(confirm.name)
  loss.armed = true
  await activate(reviewer, '#board-review-confirm')
  await loss.acknowledgement
  assert.ok(loss.dropped > 0)
  await reviewer.evaluate(() => window.liveSocket.disconnect())
  await reviewer.locator('html[data-connection=offline]').waitFor()
  loss.interrupted = false
  await reviewer.evaluate(() => window.liveSocket.connect())
  await reviewer.locator('#board-receipt-status').filter({hasText: 'A ação foi confirmada'}).waitFor()
  assert.equal(loss.sent, 1)
  const receipt = await axNode(reviewer, '#board-receipt-status')
  assert.equal(receipt.role, 'status')
  const moved = boardUrl(current, {version_id: current.version, stage: 'stage13'})
  await reviewer.goto(moved)
  await reviewer.locator('#board-column-stage13 ' + card).waitFor()
  await reviewer.locator(card).click()
  await reviewer.locator('#history').getByText('Concluir etapa 12', {exact: true}).waitFor()
  assert.equal(await reviewer.locator('#history').getByText('Concluir etapa 12', {exact: true}).count(), 1)

  await observer.goto(moved)
  await observer.locator('#board-column-stage13 ' + card).waitFor()
  assert.equal(await observer.locator(action).count(), 0)
  await admin.goto(org + '/equipe')
  await admin.locator(connected).waitFor()
  const grant = admin.locator('#grant-' + fixture.observer_grant)
  const permissions = admin.locator('#staff details').filter({has: grant})
  assert.equal(await permissions.locator('summary small').innerText(), fixture.observer)
  await permissions.locator('summary').click()
  const [confirmation] = await Promise.all([
    admin.waitForEvent('dialog').then(async dialog => {
      const type = dialog.type()
      await dialog.accept()
      return type
    }),
    grant.getByRole('button', {name: /Remover/}).click(),
  ])
  assert.equal(confirmation, 'confirm')
  await grant.waitFor({state: 'detached'})
  await observer.locator(card).waitFor({state: 'detached'})
  await observer.goto(detail)
  await observer.waitForURL(url => !url.pathname.endsWith('/' + fixture.ticket))
  assert.equal(await observer.getByText('Pedido conferido pela origem', {exact: true}).count(), 0)
  return {stages: 15, shared_save: {...refresh, visible_ms: visibilityMs}, decision_sends: loss.sent, matching_history_entries: 1,
    read_only_menu_count: 0, revoked_detail_denied: true,
    accessibility: {card: title.role, presence: presence.live, offline: offlineStatus.role,
      confirm: confirm.role, receipt: receipt.role}}
}

async function run() {
  const browser = await chromium.launch({executablePath: process.env.CHROMIUM_EXECUTABLE})
  try {
    const errors = []
    const requester = await session(browser, base, fixture.requester, errors,
      {viewport: {width: 1280, height: 720}})
    const metrics = {}
    for (const [name, shape] of Object.entries(fixture.shapes)) metrics[name] = await measure(requester, name, shape)
    const result = await journey(browser, requester, errors)
    assert.deepEqual(errors, [])
    fs.mkdirSync(outputDir, {recursive: true})
    fs.writeFileSync(path.join(outputDir, 'release-shapes.json'),
      JSON.stringify({chromium: browser.version(), metrics, journey: result}, null, 2) + '\n')
    console.log('Three board shapes and the late-stage editing, disconnect, receipt, read-only and revocation journey passed.')
  } finally {
    await browser.close()
  }
}

run().catch(e => {console.error(e); process.exitCode = 1})
