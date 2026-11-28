// Use a fresh FLOW_BOARD_SCENARIO=queue_return fixture with scripts/rehearse_process_board.exs.
const assert = require('node:assert/strict')
const {chromium} = require(process.env.PLAYWRIGHT_MODULE || 'playwright')
const {loadFixture, session, assertFocused} = require('./board_rehearsal.cjs')
const f = loadFixture('queue_return')
const base = 'http://127.0.0.1:' + f.port
const workspace = base + '/o/' + f.organization
const queue = workspace + '/solicitacoes'
const online = 'html[data-connection=online] [data-phx-main].phx-connected'

async function open(page, url) {
  await page.goto(url)
  await page.locator(online).waitFor()
}

async function visibleFocus(page, selector) {
  await assertFocused(page, selector)
  const box = await page.locator(selector).boundingBox()
  assert.ok(box.y >= -1 && box.y < page.viewportSize().height, selector + ' is visible')
}

async function filtered(page, configured) {
  await open(page, queue)
  if (configured) {
    await page.locator('#queue-view-toggle').click()
    await page.locator('#queue-view-' + f.workflow + '-table').click()
    await page.locator('#configured-table').waitFor()
  }
  await page.locator('#filter_query').fill('Requisição')
  await page.locator('#filter_stage').selectOption('draft')
  await page.locator('#apply-filters').press('Enter')
  await page.waitForURL(url => url.searchParams.get('stage') === 'draft')
  await page.locator('#next-page').press('Enter')
  await visibleFocus(page, '#requests-count')
  await page.locator('#next-page:disabled').waitFor()
  return page.locator(configured ? '#configured-rows a' : '#tickets a')
}

async function returnCases(page, configured) {
  const links = await filtered(page, configured)
  const ids = await links.evaluateAll(rows => rows.map(a => a.id))
  assert.ok(ids.length > 0 && ids.length < 25)
  for (const back of [true, false]) {
    const id = ids[ids.length - 1]
    await page.locator('#' + id).press('Enter')
    const link = page.getByRole('link', {name: 'Voltar às solicitações'})
    await link.waitFor()
    if (back) await page.goBack()
    else await link.press('Enter')
    await visibleFocus(page, '#' + id)
    assert.deepEqual(await links.evaluateAll(rows => rows.map(a => a.id)), ids)
    assert.equal(await page.locator('#filter_query').inputValue(), 'Requisição')
    assert.equal(await page.locator('#filter_stage').inputValue(), 'draft')
    assert.match(await page.locator('.queue-pagination').innerText(), /Página 2 de 2/)
  }
  await page.locator('#previous-page').press('Enter')
  await visibleFocus(page, '#requests-count')
  assert.equal(await links.count(), 25)
  await page.keyboard.press('Tab')
  await assertFocused(page, '#clear-request-filters')
}

async function moveDraft(page) {
  await page.locator('#review-submit').click()
  await page.locator('#transition-submit').click()
  await page.locator('#case-action-heading').filter({hasText: 'Aprovação da área'}).waitFor()
}

async function fallback(page, back) {
  const links = await filtered(page, true)
  const href = await links.first().getAttribute('href')
  await links.first().click()
  await moveDraft(page)
  if (back) await page.goBack()
  else await page.locator('#record-back-process').click()
  await visibleFocus(page, '#requests-count')
  assert.ok(!(await links.evaluateAll(rows => rows.map(a => a.getAttribute('href')))).includes(href))
}

async function processList(page) {
  await open(page, workspace + '/processos/' + f.workflow + '?view=table')
  const rows = page.locator('#process-records tr')
  await rows.first().waitFor()
  const first = await rows.first().boundingBox()
  assert.ok(first.y + first.height <= page.viewportSize().height)
  const descriptions = await rows.locator('[data-description]').allTextContents()
  assert.notEqual(descriptions[0], descriptions[1])
  assert.match(await rows.first().innerText(), /R\$/)
  await page.locator('#record-list-criteria summary').focus()
  await page.keyboard.press('Tab')
  await assertFocused(page, '#process-results')
  await page.keyboard.press('Tab')
  await assertFocused(page, '#process-records tr:first-child a')
  await page.locator('#record-list-criteria summary').press('Enter')
  await page.locator('#record_filter_stage').selectOption('draft')
  await page.locator('#record-list-criteria button').press('Enter')
  await page.waitForFunction(() => document.querySelector('#record-list-criteria summary')?.innerText.includes('Solicitada'))
  await page.locator('#record-list-criteria summary').press('Enter')
  await page.locator('#process-record-next').press('Enter')
  await visibleFocus(page, '#process-results')
  await page.keyboard.press('Tab')
  await assertFocused(page, '#process-records tr:first-child a')
  await page.locator('#process-record-previous').press('Enter')
  await visibleFocus(page, '#process-results')
}

async function library(page) {
  await open(page, workspace + '/modelos')
  const first = page.locator('#existing-drafts a').first()
  const box = await first.boundingBox()
  assert.ok(box.y + box.height <= page.viewportSize().height)
  await first.press('Enter')
  await page.locator('#workflow-editor').waitFor()
  await page.goBack()
  const actions = page.locator('#template-versions article').first()
  await actions.getByRole('button', {name: /Revisar exportação de/}).press('Enter')
  await page.locator('#download-template').waitFor()
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), page.viewportSize().width)
  await actions.getByRole('button', {name: /Clonar para editar/}).press('Enter')
  await page.locator('#workflow-editor').waitFor()
}

;(async () => {
  const browser = await chromium.launch({executablePath: process.env.CHROMIUM_EXECUTABLE})
  const errors = []
  try {
    for (const viewport of [{width: 1440, height: 900}, {width: 390, height: 844}]) {
      const mobile = viewport.width === 390
      const options = {viewport, isMobile: mobile, hasTouch: mobile}
      const page = await session(browser, base, f.email, errors, options)
      page.setDefaultTimeout(6500)
      await returnCases(page, false)
      await returnCases(page, true)
      await processList(page)
      await fallback(page, mobile)
      await page.context().close()
      const admin = await session(browser, base, f.admin, errors, options)
      if (mobile) await admin.setViewportSize({width: 320, height: 740})
      await library(admin)
      await admin.context().close()
      console.log('Queue returns, record comparison, paging and author actions passed at', viewport.width)
    }
    // The remaining last-page row moves while the requester has keyboard focus on it.
    const page = await session(browser, base, f.email, errors)
    const links = await filtered(page, true)
    assert.equal(await links.count(), 1)
    await links.first().focus()
    const desktop = await session(browser, base, f.email, errors, {viewport: {width: 1440, height: 900}})
    const desktopLinks = await filtered(desktop, false)
    await desktopLinks.first().focus()
    const reader = await session(browser, base, f.email, errors)
    await filtered(reader, true)
    await reader.locator('#filter_query').focus()
    const peer = await session(browser, base, f.email, errors)
    await open(peer, base + await links.first().getAttribute('href'))
    await moveDraft(peer)
    await page.locator('.queue-pagination').waitFor({state: 'detached'})
    await visibleFocus(page, '#requests-count')
    assert.equal(await links.count(), 25)
    await desktop.locator('.queue-pagination').waitFor({state: 'detached'})
    await visibleFocus(desktop, '#requests-count')
    assert.equal(await desktopLinks.count(), 25)
    await reader.locator('.queue-pagination').waitFor({state: 'detached'})
    await assertFocused(reader, '#filter_query')
    assert.deepEqual(errors, [])
    console.log('Live removal returned to the remaining 25 rows and recovered keyboard focus')
  } finally {
    await browser.close()
  }
})().catch(error => {console.error(error); process.exitCode = 1})
