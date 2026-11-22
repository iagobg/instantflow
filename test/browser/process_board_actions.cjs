// Node 20+, Playwright Chromium, and scripts/rehearse_process_board.exs with FLOW_BOARD_SCENARIO=actions.
const {chromium} = require(process.env.PLAYWRIGHT_MODULE || 'playwright')
const assert = require('node:assert/strict')
const {loadFixture, session, activate, tabTo} = require('./board_rehearsal.cjs')

const fixture = loadFixture('actions')
const base = 'http://127.0.0.1:' + fixture.port
const org = '/o/' + fixture.organization
const staffBoard = base + org + '/processos/' + fixture.workflow
const connected = 'html[data-connection=online] [data-phx-main].phx-connected'
const card = '#open-process-record-' + fixture.ticket
const menu = '#board-action-' + fixture.ticket
const panel = '#board-review-panel'
const confirm = '#board-review-confirm'
const reason = '#board-review-reason'
const cancel = '#board-review-cancel'

// Forward real Phoenix traffic until the armed confirmation is sent. The
// reviewer loses the response while the other browser observes the committed move.
async function interruptReply(page) {
  const loss = {armed: false, interrupted: false, dropped: 0}
  await page.routeWebSocket(url => url.pathname.endsWith('/live/websocket'), socket => {
    const server = socket.connectToServer()
    socket.onMessage(frame => {
      if (loss.armed && typeof frame === 'string') {
        const [, , , event, payload] = JSON.parse(frame)
        if (event === 'event' && payload.event === 'board-confirm') {
          loss.armed = false
          loss.interrupted = true
        }
      }
      server.send(frame)
    })
    server.onMessage(frame => {
      if (loss.interrupted) loss.dropped++
      else socket.send(frame)
    })
  })
  return loss
}

async function dragToApproval(page) {
  const source = page.locator('[data-board-ticket="' + fixture.ticket + '"][draggable=true]')
  const destination = page.locator('[data-board-stage=approved]')
  await source.scrollIntoViewIfNeeded()
  const box = await source.boundingBox()
  await page.mouse.move(box.x + 7, box.y + 7)
  await page.mouse.down()
  try {
    await page.mouse.move(box.x + 25, box.y + 9, {steps: 5})
    await page.locator('[data-board-stage=approved][data-board-drop-target]').waitFor()
    assert.equal(await page.locator('[data-board-stage=draft][data-board-drop-target]').count(), 0)
    await destination.scrollIntoViewIfNeeded()
    const target = await destination.boundingBox()
    await page.mouse.move(target.x + 12, target.y + 12, {steps: 12})
    await page.mouse.move(target.x + 14, target.y + 14)
  } finally {
    await page.mouse.up()
  }
}

async function assertOnBoard(page, stage) {
  await page.locator('#board-column-' + stage + ' ' + card).waitFor()
  for (const key of ['draft', 'review', 'correction', 'approved']) {
    const count = key === stage ? 1 : 0
    await page.locator('#board-count-' + key).filter({hasText: count + ' exibidos de ' + count + ' correspondentes'}).waitFor()
  }
}

async function choose(page, edge, byTouch = false) {
  const selector = '#board-review-edge'
  const picker = page.locator(selector)
  await picker.locator('option[value="' + edge + '"]').waitFor({state: 'attached'})
  if (await picker.inputValue() === edge) return
  if (byTouch) {
    await picker.selectOption(edge)
  } else {
    await tabTo(page, selector)
    await page.keyboard.press('Home')
    if (await picker.inputValue() === edge) return
    const options = await picker.locator('option').count()
    for (let n = 0; n < options; n++) {
      await page.keyboard.press('ArrowDown')
      if (await picker.inputValue() === edge) return
    }
    throw new Error('Keyboard could not select ' + edge)
  }
}

async function menuReview(page, opener, edge, byTouch = false) {
  if (byTouch) await page.locator(opener).tap()
  else await activate(page, opener)
  await page.locator(panel).waitFor()
  await choose(page, edge, byTouch)
}

async function staffJourney(browser, errors) {
  const touch = {hasTouch: true}
  const desktop = {viewport: {width: 1440, height: 900}}
  const requester = await session(browser, base, fixture.requester, errors, touch)
  const reviewer = await session(browser, base, fixture.reviewer, errors, desktop)
  const other = await session(browser, base, fixture.other_reviewer, errors, desktop)
  const loss = await interruptReply(reviewer)
  const boards = [requester, reviewer, other]
  await Promise.all(boards.map(async page => {
    await page.goto(staffBoard)
    await page.locator(connected).waitFor()
    await assertOnBoard(page, 'draft')
  }))

  await menuReview(requester, menu, 'submit', true)
  await assertOnBoard(requester, 'draft')
  await requester.locator(confirm).tap()
  await Promise.all(boards.map(page => assertOnBoard(page, 'review')))

  await requester.locator(menu).tap()
  await requester.locator('#board-review-edge').waitFor()
  assert.equal(await requester.locator('#board-review-edge option[value=approve]').count(), 0)
  await requester.locator(cancel).tap()

  await menuReview(other, menu, 'approve')
  await menuReview(reviewer, menu, 'request_correction')
  assert.ok(await reviewer.locator(reason).evaluate(field => field.validity.valueMissing))
  if (await reviewer.locator(confirm).isEnabled()) await activate(reviewer, confirm)
  await assertOnBoard(reviewer, 'review')
  await tabTo(reviewer, reason)
  const explanation = 'Ajustar o centro de custo da atividade.'
  await reviewer.keyboard.type(explanation)
  await assertOnBoard(reviewer, 'review')
  await activate(reviewer, confirm)
  await Promise.all(boards.map(page => assertOnBoard(page, 'correction')))

  // The second reviewer had already reviewed an approval for the previous stage.
  // The panel can proactively flag the stale decision, or report it on confirm.
  if (await other.locator(confirm).isVisible() && await other.locator(confirm).isEnabled()) {
    await other.locator(confirm).click()
  }
  await assertOnBoard(other, 'correction')
  if (await other.locator(panel).isVisible()) {
    await other.locator('#board-review-refresh').waitFor()
    await activate(other, cancel)
  }

  await menuReview(requester, menu, 'resubmit', true)
  await requester.locator(confirm).tap()
  await Promise.all(boards.map(page => assertOnBoard(page, 'review')))

  await menuReview(other, menu, 'approve')
  await other.evaluate(() => window.liveSocket.disconnect())
  await other.locator('html[data-connection=offline]').waitFor()
  assert.ok(await other.locator(confirm).isDisabled())
  await assertOnBoard(reviewer, 'review')

  await dragToApproval(reviewer)
  await reviewer.locator(panel).waitFor()
  await assertOnBoard(reviewer, 'review')
  await activate(reviewer, cancel)
  await assertOnBoard(reviewer, 'review')
  await reviewer.waitForFunction(id =>
    document.activeElement.closest('[data-board-ticket]')?.dataset.boardTicket === String(id),
    fixture.ticket)
  await dragToApproval(reviewer)
  await reviewer.locator(panel).waitFor()
  await choose(reviewer, 'approve')
  loss.armed = true
  await activate(reviewer, confirm)
  await assertOnBoard(requester, 'approved')
  assert.ok(loss.interrupted && loss.dropped > 0)
  await reviewer.evaluate(() => window.liveSocket.disconnect())
  await reviewer.locator('html[data-connection=offline]').waitFor()
  loss.interrupted = false
  await reviewer.evaluate(() => window.liveSocket.connect())
  await reviewer.locator('#board-receipt-status').filter({hasText: 'A ação foi confirmada'}).waitFor()
  await assertOnBoard(reviewer, 'approved')

  await other.evaluate(() => window.liveSocket.connect())
  await other.locator(connected).waitFor()
  await assertOnBoard(other, 'approved')

  const detail = await reviewer.context().newPage()
  await detail.goto(base + org + '/processos/' + fixture.workflow + '/registros/' + fixture.ticket)
  await detail.locator(connected).waitFor()
  const history = detail.locator('#history')
  await history.getByText(explanation, {exact: true}).waitFor()
  for (const label of ['Enviar para análise', 'Solicitar correção', 'Reenviar para análise', 'Aprovar']) {
    assert.equal(await history.getByText(label, {exact: true}).count(), 1, label)
  }
}

async function participantJourney(browser, errors) {
  const family = fixture.family
  const page = await session(browser, base, family.email, errors, {hasTouch: true})
  await page.goto(base + org + '/processos/' + family.workflow + '/participacao/' + family.page)
  await page.locator(connected + ' #participant-board').waitFor()
  const opener = '#board-action-' + family.ticket
  await menuReview(page, opener, 'submit', true)
  await page.locator(confirm).tap()
  await page.locator(panel).waitFor({state: 'detached'})
  const detail = page.locator('#participant-open-' + family.ticket)
  await detail.tap()
  await page.locator('#participant-record').waitFor()
  assert.equal(await page.locator('#participant-action-submit').count(), 0)
}

async function run() {
  assert.deepEqual(fixture.board_queries.ten_cards, fixture.board_queries.one_card,
    'Rendering ten actionable cards must not introduce per-card queries')
  const browser = await chromium.launch({executablePath: process.env.CHROMIUM_EXECUTABLE})
  const errors = []
  try {
    await staffJourney(browser, errors)
    await participantJourney(browser, errors)
    assert.deepEqual(errors, [])
    console.log('Board actions passed: reasoned return, stale reviewer, touch resubmission, drag and approval, lost-acknowledgement recovery, audit and family submission.')
    console.log('Scoped read queries for one and ten actionable cards:', fixture.board_queries)
  } finally {
    await browser.close()
  }
}

run().catch(error => {console.error(error); process.exitCode = 1})
