// Run with Node 20+ against scripts/rehearse_participant_browser.exs.
// PLAYWRIGHT_MODULE can point to an existing Playwright installation.
const {chromium} = require(process.env.PLAYWRIGHT_MODULE || 'playwright')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')

const fixtureFile = process.env.PARTICIPANT_BROWSER_FIXTURE || path.join(__dirname, '../../.local/participant-browser-fixture.json')
const fixture = JSON.parse(fs.readFileSync(fixtureFile, 'utf8'))
const base = 'http://127.0.0.1:' + fixture.port
const field = kind => `[id="participant-${kind}-application.student_name"]`

async function openSession(browser, errors, email) {
  const context = await browser.newContext()
  const page = await context.newPage()
  page.on('pageerror', error => errors.push(error.message))
  await page.goto(base + '/entrar')
  await page.getByLabel('E-mail', {exact: true}).fill(email)
  await page.getByLabel('Senha', {exact: true}).fill('fictional-password-123')
  await page.locator('#login-submit').click()
  await page.waitForURL('**/o/**')
  await page.goto(base + fixture.path)
  await page.locator('html[data-connection=online] [data-phx-main].phx-connected #participant-record').waitFor()
  return page
}

async function openBoard(context, errors) {
  const board = await context.newPage()
  board.on('pageerror', error => errors.push(error.message))
  await board.setViewportSize({width: 390, height: 844})
  const boardPath = fixture.path.replace(/\/registros\/\d+$/, '')
  const id = fixture.path.split('/').at(-1)
  const link = board.locator('#participant-open-' + id)
  await board.goto(base + boardPath)
  await board.locator('html[data-connection=online] #participant-board').waitFor()
  await board.locator('#participant-list-tab').focus()
  await board.keyboard.press('Enter')
  await board.locator('#participant-records').waitFor()
  await board.locator('#participant-board-tab').focus()
  await board.keyboard.press('Enter')
  await link.waitFor()

  const picker = board.locator('#participant-stage-picker select')
  const stage = await picker.locator('option').nth(1).getAttribute('value')
  await picker.selectOption(stage)
  await board.locator('#participant-stage-picker button').focus()
  await board.keyboard.press('Enter')
  await board.waitForFunction(stage => document.activeElement.id === 'participant-column-heading-' + stage, stage)

  await board.locator('#participant-ticket-search input[type=search]').fill(id)
  await board.keyboard.press('Enter')
  const match = board.locator('#participant-match-' + id)
  await match.focus()
  await board.keyboard.press('Enter')
  await board.waitForFunction(id => document.activeElement.id === 'participant-open-' + id, id)
  await board.keyboard.press('Enter')
  await board.locator('#participant-return').focus()
  await board.keyboard.press('Enter')
  await board.waitForFunction(id => document.activeElement.id === 'participant-open-' + id, id)
  return {board, stage, id}
}

async function run() {
  const browser = await chromium.launch({headless: true, executablePath: process.env.CHROMIUM_EXECUTABLE})
  const errors = []
  try {
    const first = await openSession(browser, errors, fixture.email)
    const peer = await openSession(browser, errors, fixture.peer_email)
    const {board, stage, id} = await openBoard(first.context(), errors)
    const input = first.locator(field('input'))
    const stamp = Date.now()
    const draft = 'Correção final fora de linha ' + stamp
    const peerValue = 'Resposta já salva ' + stamp

    await input.fill('Rascunho privado da primeira sessão')
    await peer.locator(field('peer')).waitFor()
    assert.equal(await peer.locator('#participant-editing-summary a').count(), 1)
    assert.ok(!(await peer.locator('#participant-record').innerText()).includes('Rascunho privado da primeira sessão'))
    await first.locator(field('discard')).click()
    await peer.locator(field('peer')).waitFor({state: 'detached'})

    await input.fill('Correção antes da queda')
    await first.locator('#participant-action-controls[disabled]').waitFor()
    await first.evaluate(() => window.liveSocket.disconnect())
    await first.locator('html[data-connection=offline]').waitFor()
    assert.ok(await first.locator(field('save')).isDisabled())
    await input.fill(draft)

    await peer.locator(field('input')).fill(peerValue)
    await peer.locator(field('save')).click()
    await peer.locator('#flash-info').filter({hasText: 'Alteração salva'}).waitFor()

    await first.evaluate(() => window.liveSocket.connect())
    await first.locator('html[data-connection=online]').waitFor()
    await first.locator(field('conflict')).filter({hasText: peerValue}).waitFor()
    assert.equal(await input.inputValue(), draft)
    assert.ok(await first.locator(field('save')).isDisabled())
    assert.ok(await first.locator('#participant-action-submit').isDisabled())

    await first.locator(field('reapply')).click()
    await first.locator(field('conflict')).waitFor({state: 'detached'})
    assert.ok(await first.locator('#participant-action-submit').isDisabled())
    await first.locator(field('save')).click()
    await first.locator('#flash-info').filter({hasText: 'Alteração salva'}).waitFor()
    await peer.waitForFunction(
      ({selector, value}) => document.querySelector(selector)?.value === value,
      {selector: field('input'), value: draft}
    )

    await first.locator('#participant-action-submit').click()
    for (const page of [first, peer]) {
      await page.locator('#participant-action-submit').waitFor({state: 'detached'})
      await page.locator('#participant-record').filter({hasText: draft}).waitFor()
    }
    await board.locator('#participant-open-' + id).waitFor({state: 'detached'})
    await board.locator('#participant-board-empty').waitFor()
    await board.waitForFunction(() => document.activeElement.id === 'participant-count')
    await board.locator('#participant-match-' + id).focus()
    await board.keyboard.press('Enter')
    await board.waitForFunction(id => document.activeElement.id === 'participant-open-' + id, id)
    assert.notEqual(await board.locator('#participant-stage-picker select').inputValue(), stage)
    assert.deepEqual(errors, [])
    console.log('Participant keyboard board navigation, anonymous field cue, two-guardian conflict, offline recovery, guarded submission and board movement passed.')
  } finally {
    await browser.close()
  }
}

run().catch(error => { console.error(error); process.exitCode = 1 })
