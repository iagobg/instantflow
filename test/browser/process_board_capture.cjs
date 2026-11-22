// Start scripts/rehearse_process_board.exs on an empty disposable partition first.
const {chromium} = require(process.env.PLAYWRIGHT_MODULE || 'playwright')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const {performance} = require('node:perf_hooks')

const [fixtureDir, outputDir, label] = process.argv.slice(2)
if (!fixtureDir || !outputDir || !['before', 'after'].includes(label)) {
  throw new Error('Usage: node process_board_capture.cjs FIXTURE_DIR OUTPUT_DIR before|after')
}
const fixture = JSON.parse(fs.readFileSync(path.join(fixtureDir, 'fixture.json')))
const base = 'http://127.0.0.1:' + (fixture.port || 4011)
const catalog = base + '/o/horizonte/processos'
const board = catalog + '/' + fixture.workflow
const card = '#open-process-record-' + fixture.ticket
const connected = '[data-phx-main].phx-connected'

async function probe(browser) {
  const context = await browser.newContext()
  const page = await context.newPage()
  await page.goto(base + '/entrar')
  await page.locator('#login-form input[type=email]').fill(fixture.email)
  await page.locator('#login-form input[type=password]').fill('fictional-password-123')
  await Promise.all([page.waitForURL('**/o/**'), page.locator('#login-submit').click()])

  const positions = {}
  for (const [device, width, height] of [['phone', 390, 844], ['desktop', 1280, 720]]) {
    await page.setViewportSize({width, height})
    for (const theme of ['light', 'dark']) {
      await page.emulateMedia({colorScheme: theme})
      for (const [surface, url] of [['catalog', catalog], ['board', board]]) {
        await page.goto(url)
        await page.locator(connected).waitFor()
        if (surface === 'board') await page.locator(card).waitFor({state: 'attached'})
        const key = [device, theme, surface].join('-')
        if (label === 'after' && surface === 'board') {
          const pageWidth = await page.evaluate(() => document.documentElement.scrollWidth)
          assert.ok(pageWidth <= width, key + ' scrolls the whole page to ' + pageWidth + 'px')
        }
        positions[key] = await page.evaluate(() => {
          const top = selector => {
            const element = document.querySelector(selector)
            return element?.getClientRects().length ? Math.round(element.getBoundingClientRect().top) : null
          }
          return {
            heading: top('main h1'),
            search: top('#process-discovery-filters input'),
            stageSelector: top('[name="record_filter[stage]"]'),
            firstCard: top('#stage-board-columns article'),
            focus: document.activeElement.id || document.activeElement.tagName,
            scroll: scrollY,
          }
        })
        await page.screenshot({path: path.join(outputDir, label + '-' + key + '.png')})
      }
    }
  }

  const connectedBoardMs = []
  for (let i = 0; i < 10; i++) {
    const started = performance.now()
    await page.reload()
    await page.locator(connected).waitFor()
    await page.locator(card).waitFor({state: 'visible'})
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))))
    connectedBoardMs.push(Math.round(performance.now() - started))
  }

  const peer = await context.newPage()
  await peer.goto(board)
  await peer.locator(connected).waitFor()
  const editor = await context.newPage()
  await editor.goto(base + '/o/horizonte/solicitacoes/' + fixture.ticket)
  await editor.locator(connected).waitFor()
  const value = 'Compra revisada ' + Date.now()
  await editor.locator('#section-request-summary').fill(value)
  await editor.locator('#section-request-summary[phx-debounce]').waitFor()
  const started = performance.now()
  await editor.locator('#save-request').click()
  await Promise.all([page, peer].map(tab =>
    tab.locator('#stage-board-columns article').filter({hasText: value}).first().waitFor()
  ))
  const twoObserverRefreshMs = Math.round(performance.now() - started)
  assert.equal(fixture.samples.length, 10)

  return {fixture: '30 accessible processes, 32 cards in one stage, 2 board tabs',
    desktopWidth: 1280, mobileWidth: 390, positions, boardRead: fixture.samples,
    connectedBoardMs, twoObserverRefreshMs, ...(fixture.action_audit ? {actionAudit: fixture.action_audit} : {})}
}

async function main() {
  fs.mkdirSync(outputDir, {recursive: true})
  const browser = await chromium.launch({executablePath: process.env.CHROMIUM_EXECUTABLE})
  try {
    const results = await probe(browser)
    fs.writeFileSync(path.join(outputDir, label + '.json'), JSON.stringify(results, null, 2) + '\n')
  } finally {
    await browser.close()
  }
}
main().catch(error => {console.error(error.message); process.exitCode = 1})
