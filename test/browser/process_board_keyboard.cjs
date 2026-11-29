// With Node 20+, run against scripts/rehearse_process_board.exs using FLOW_BOARD_SCENARIO=keyboard.
// PLAYWRIGHT_MODULE and CHROMIUM_EXECUTABLE select an existing browser installation.
const {chromium} = require(process.env.PLAYWRIGHT_MODULE || 'playwright')
const assert = require('node:assert/strict')
const {loadFixture, session, tabTo, activate, assertFocused} = require('./board_rehearsal.cjs')
const fixture = loadFixture('keyboard')
const base = 'http://127.0.0.1:' + fixture.port
const org = '/o/' + fixture.organization
const connected = 'html[data-connection=online] [data-phx-main].phx-connected'
const card = '#open-process-record-' + fixture.ticket

async function inspectPublishedFlow(page) {
  await activate(page, '#board-flow-draft')
  await page.locator('#graph-inspection-status strong').waitFor()
  assert.equal(await page.locator('#graph-focus-form select').inputValue(), 'draft')
  assert.ok(await page.locator('#graph-steps button').first().isVisible())
  await page.locator('#graph-inspection-connections button').first().click()
  await page.waitForFunction(() => document.querySelector('#graph-focus-form select').value !== 'draft')

  await page.locator('#graph-view-map').click()
  await page.locator('#graph-overview').click()
  await page.waitForFunction(() => document.querySelector('#graph-zoom-out').disabled)
  const frame = page.locator('#workflow-graph-viewport')
  const fits = el => el.scrollWidth <= el.clientWidth + 1 && el.scrollHeight <= el.clientHeight + 1
  assert.ok(await frame.evaluate(fits), 'The full map fits the phone viewport')
  await page.locator('#graph-zoom-in').click()
  assert.ok(await page.locator('#graph-zoom-out').isEnabled())
  await page.locator('#graph-fit').click()
  assert.ok(await frame.evaluate(fits))
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth))

  await page.setViewportSize({width: 1280, height: 720})
  await tabTo(page, '#graph-nodes [tabindex="0"]')
  await page.keyboard.press('ArrowDown')
  const key = await page.evaluate(() => document.activeElement.dataset.stage)
  assert.ok(key)
  await page.keyboard.press('Enter')
  await page.waitForFunction(key =>
    document.activeElement?.dataset.stage === key &&
    document.activeElement.getAttribute('aria-pressed') === 'true', key)
  await page.setViewportSize({width: 390, height: 844})
  await activate(page, '#flow-back-process')
  await page.locator('#board-version[data-version-id="' + fixture.current_version + '"]').waitFor()
}

async function run() {
  const browser = await chromium.launch({executablePath: process.env.CHROMIUM_EXECUTABLE})
  const errors = []
  try {
    const page = await session(browser, base, fixture.email, errors)
    const peer = await session(browser, base, fixture.peer_email, errors)
    await peer.goto(base + org + '/solicitacoes/' + fixture.ticket)
    await peer.locator(connected).waitFor()
    await page.goto(base + org + '/processos/' + fixture.workflow)
    await page.locator(connected).waitFor()
    await page.locator('#board-version[data-version-id="' + fixture.current_version + '"]').waitFor()
    const picker = page.locator('#record_filter_version_id')
    assert.ok(await picker.isVisible())
    assert.equal(await picker.locator('option').count(), 2)
    await inspectPublishedFlow(page)

    await activate(page, '#board-ticket-search summary')
    await tabTo(page, '#ticket_search_query')
    await page.keyboard.type('Arquivo')
    await page.keyboard.press('Enter')
    await activate(page, '#ticket-search-page-next')
    const match = '#locate-ticket-' + fixture.ticket
    await activate(page, match)
    await page.locator('#board-version[data-version-id="' + fixture.old_version + '"]').waitFor()
    await page.locator('#board-column-draft ' + card).waitFor()
    await assertFocused(page, card)
    assert.match(await page.locator('#board-pagination-draft').innerText(), /3\s*\/\s*3/)

    await page.keyboard.press('Enter')
    await activate(page, '#record-back-process')
    await assertFocused(page, card)
    assert.equal(await page.locator('#ticket_search_query').inputValue(), 'Arquivo')
    assert.ok(await page.locator('#ticket-search-page-next').isDisabled())
    assert.ok(await page.locator('#ticket-search-page-previous').isEnabled())
    assert.match(await page.locator('#board-pagination-draft').innerText(), /3\s*\/\s*3/)

    await peer.locator('#review-submit').click()
    await peer.locator('#transition-submit').click()
    await page.locator(card).waitFor({state: 'detached'})
    await assertFocused(page, '#board-heading-draft, #record_filter_stage')
    assert.deepEqual(errors, [])
    console.log('Keyboard regression passed for the responsive flow, historical search, card pagination, detail return and focus after a peer move.')
  } finally {
    await browser.close()
  }
}

run().catch(error => {console.error(error); process.exitCode = 1})
