// FLOW_BOARD_SCENARIO=queue_sheets with scripts/rehearse_process_board.exs.
const assert = require('node:assert/strict')
const {chromium} = require(process.env.PLAYWRIGHT_MODULE || 'playwright')
const {loadFixture, session, assertFocused} = require('./board_rehearsal.cjs')

const fixture = loadFixture('queue_sheets')
const base = 'http://127.0.0.1:' + fixture.port
const queue = base + '/o/' + fixture.organization + '/solicitacoes'
const connected = 'html[data-connection=online] [data-phx-main].phx-connected'
const controls = 'button:enabled, select:enabled, a[href]'
const create = {trigger: '#queue-create-toggle', panel: '#queue-create-panel', close: '#queue-create-close'}
const views = {trigger: '#queue-view-toggle', panel: '#configured-views', close: '#queue-view-close'}

async function open(page, {trigger, panel}, mobile) {
  await page.locator(trigger).press('Enter')
  await page.locator(panel + (mobile ? ':modal' : ':popover-open')).waitFor()
  return page.locator(panel)
}

async function dismissed(page, {panel, trigger}) {
  await page.locator(panel).waitFor({state: 'hidden'})
  await assertFocused(page, trigger)
}

async function tabCycle(page, dialog) {
  const ids = await dialog.locator(controls).evaluateAll(elements => elements.map(el => '#' + el.id))
  await page.locator(ids[0]).focus()
  for (const [key, order] of [['Tab', ids.slice(1)], ['Shift+Tab', ids.slice(1).reverse()]]) {
    for (const id of [...order, ids[0]]) {
      await page.keyboard.press(key)
      await assertFocused(page, id)
    }
  }
}

async function checkPanels(page, viewport, mobile) {
  for (const panel of [create, views]) {
    const dialog = await open(page, panel, mobile)
    await assertFocused(page, panel === create ? '#request_workflow_id' : '#queue-view-all')
    const bounds = await dialog.boundingBox()
    if (mobile) {
      assert.equal(bounds.width, viewport.width)
      assert.ok(Math.abs(bounds.y + bounds.height - viewport.height) <= 1)
      await tabCycle(page, dialog)
      await page.locator('#filter_query').evaluate(el => el.focus())
      assert.ok(await dialog.evaluate(el => el.contains(document.activeElement)), 'background is inert')
    } else {
      const trigger = await page.locator(panel.trigger).boundingBox()
      assert.equal(bounds.width, 400)
      assert.ok(Math.abs(bounds.y - trigger.y - trigger.height) < 6, 'anchored below its trigger')
      await dialog.locator(controls).last().focus()
      await page.keyboard.press('Tab')
      assert.equal(await dialog.evaluate(el => el.contains(document.activeElement)), false)
      await dialog.locator(controls).first().focus()
    }
    await page.keyboard.press('Escape')
    await dismissed(page, panel)
    await open(page, panel, mobile)
    await page.locator(panel.close).press('Enter')
    await dismissed(page, panel)
    if (mobile) {
      await page.locator(panel.trigger).tap()
      await page.locator(panel.panel + ':modal').waitFor()
      await page.touchscreen.tap(5, 5)
      await dismissed(page, panel)
    }
  }
}

async function selectViews(page, mobile) {
  const dialog = await open(page, views, mobile)
  await page.locator('#global-view-browser-next').press('Enter')
  await page.locator('#global-view-browser-next:disabled').waitFor()
  const choice = dialog.locator('#queue-view-choices button').first()
  const id = '#' + await choice.getAttribute('id')
  if (mobile) {
    await page.locator(views.panel + ':modal').waitFor()
    await assertFocused(page, id)
    await tabCycle(page, dialog)
  }
  const label = (await choice.innerText()).trim()
  await choice.press('Enter')
  await page.locator('#configured-table').waitFor()
  await dismissed(page, views)
  assert.equal((await page.locator('#queue-view-toggle span').innerText()).trim(), label)
  await open(page, views, mobile)
  await assertFocused(page, id)
  assert.equal(await page.locator(id).getAttribute('aria-pressed'), 'true')
  await page.locator('#queue-view-all').press('Enter')
  await page.locator('#queue-table').waitFor()
  await dismissed(page, views)
}

async function changeWidth(page) {
  const dialog = await open(page, create, true)
  const select = dialog.locator('select')
  const [value] = await select.selectOption({index: 1})
  await page.setViewportSize({width: 721, height: 900})
  await page.locator(create.panel + ':popover-open').waitFor()
  await page.setViewportSize({width: 720, height: 900})
  await page.locator(create.panel + ':modal').waitFor()
  assert.equal(await select.inputValue(), value)
  await assertFocused(page, '#request_workflow_id')
  await page.keyboard.press('Escape')
  await dismissed(page, create)
}

async function destinations(page) {
  await open(page, views, true)
  const board = page.locator('#queue-view-choices a').first()
  if (!await board.count()) await page.locator('#global-view-browser-previous').press('Enter')
  const href = await board.getAttribute('href')
  await board.press('Enter')
  await page.waitForURL(base + href)
  await page.goto(queue)
  await page.locator(connected).waitFor()
  await open(page, create, true)
  await page.locator('#request_workflow_id').selectOption({index: 1})
  await page.locator('#new-request').press('Enter')
  await page.locator('#case-action-summary').waitFor()
}

;(async () => {
  const browser = await chromium.launch({executablePath: process.env.CHROMIUM_EXECUTABLE})
  const errors = []
  try {
    for (const viewport of [{width: 390, height: 844}, {width: 320, height: 740}, {width: 1440, height: 900}]) {
      const mobile = viewport.width <= 720
      const page = await session(browser, base, fixture.email, errors, {viewport, isMobile: mobile, hasTouch: mobile})
      await page.goto(queue)
      await page.locator(connected).waitFor()
      await checkPanels(page, viewport, mobile)
      await selectViews(page, mobile)
      if (viewport.width === 390) {
        await changeWidth(page)
        await destinations(page)
      }
      await page.context().close()
      console.log('Queue keyboard and selection checks passed at', viewport.width)
    }
    assert.deepEqual(errors, [])
  } finally {
    await browser.close()
  }
})().catch(error => { console.error(error); process.exitCode = 1 })
