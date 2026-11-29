// FLOW_BOARD_SCENARIO=unsaved with scripts/rehearse_process_board.exs.
const assert = require('node:assert/strict')
const {chromium} = require(process.env.PLAYWRIGHT_MODULE || 'playwright')
const {loadFixture, session, assertFocused} = require('./board_rehearsal.cjs')

const fixture = loadFixture('unsaved')
const base = 'http://127.0.0.1:' + fixture.port
const org = base + '/o/' + fixture.organization
const scenarios = [
  {name: 'model', email: fixture.author, index: '/modelos', entry: '#open-draft-' + fixture.draft,
    field: '#metadata_description', localBack: '#editor-back'},
  {name: 'purchase', email: fixture.reviewer, index: '/solicitacoes', entry: '#open-request-' + fixture.ticket,
    field: '#action_reason', localBack: '#record-back-process'}
]
const online = 'html[data-connection="online"] [data-phx-main].phx-connected'

async function review(page, scenario) {
  if (scenario.name === 'purchase') {
    await page.locator('#other-case-actions summary').click()
    await page.locator('#review-revise_finance').click()
  }
  await page.locator(scenario.field).waitFor()
}

async function menu(page) {
  const toggle = page.locator('#workspace-menu-toggle')
  if (await toggle.isVisible() && await toggle.getAttribute('aria-expanded') === 'false') await toggle.click()
}

async function check(browser, viewport, scenario) {
  const errors = [], dialogs = [], commands = []
  const mobile = viewport.width === 390
  const page = await session(browser, base, scenario.email, errors, {viewport, isMobile: mobile, hasTouch: mobile})
  page.setDefaultTimeout(7000)
  let discard = false
  page.on('dialog', async dialog => {
    dialogs.push(dialog.type())
    if (discard) await dialog.accept()
    else await dialog.dismiss()
  })
  page.on('websocket', socket => socket.on('framesent', ({payload}) => {
    const [, , , kind, event] = JSON.parse(payload)
    if (kind === 'event' && ['metadata', 'transition', 'publish'].includes(event.event)) commands.push(event.event)
  }))
  try {
    for (const exit of ['workspace', 'back', 'page link', 'organization', 'document back']) {
      await page.goto(org + scenario.index)
      await page.locator(online).waitFor()
      const entry = page.locator(scenario.entry)
      const href = await entry.getAttribute('href')
      if (exit === 'document back') await page.goto(base + href)
      else await entry.click()
      await page.locator(online).waitFor()
      await review(page, scenario)
      const field = page.locator(scenario.field)
      const original = await field.inputValue()
      const originalURL = page.url()
      const value = 'Rever os materiais antes de sexta-feira'
      const workspace = scenario.name === 'model' ? '#requests-link' : '#processes-link'
      if (exit === 'workspace') {
        // Attempt to leave in the same input turn, before the server can acknowledge typing.
        await menu(page)
        await field.evaluate((input, {value, workspace}) => {
          input.focus()
          input.value = value
          input.dispatchEvent(new InputEvent('input', {bubbles: true}))
          document.querySelector(workspace).click()
        }, {value, workspace})
        assert.deepEqual(dialogs.splice(0), ['confirm'])
        await assertFocused(page, scenario.field)
      } else {
        await field.fill(value)
      }
      if (scenario.name === 'model' && exit === 'back') {
        await page.locator('#editor-open-review').click()
        await page.locator('#template-review:visible').waitFor()
        await page.evaluate(() => history.back())
        await field.waitFor()
        assert.equal(await field.inputValue(), value)
        assert.deepEqual(dialogs, [])
      }

      const link = {workspace, 'page link': scenario.localBack, organization: '#switch-organization'}[exit]
      const destination = link ? await page.locator(link).getAttribute('href') : org + scenario.index
      const leave = async () => {
        if (exit === 'workspace' || exit === 'organization') await menu(page)
        if (!link) await page.evaluate(() => history.back())
        else if (mobile) await page.locator(link).tap()
        else await page.locator(link).click()
      }
      const dialogType = ['document back', 'organization'].includes(exit) ? 'beforeunload' : 'confirm'
      const promptedExit = async shouldDiscard => {
        discard = shouldDiscard
        await Promise.all([page.waitForEvent('dialog', {timeout: 7000}), leave()])
      }

      await promptedExit(false)
      await page.waitForURL(originalURL)
      await assertFocused(page, scenario.field)
      assert.equal(await field.inputValue(), value)
      await field.press('End')
      await field.press('!')
      assert.equal(await field.inputValue(), value + '!')
      await promptedExit(true)
      await page.waitForURL(new URL(destination, org).href)
      assert.deepEqual(dialogs.splice(0), [dialogType, dialogType], exit)
      discard = false

      // Revisit the actual history entry, including documents the browser may have cached.
      if (link) await page.goBack()
      else await page.goForward()
      await page.waitForURL(originalURL)
      await page.locator(online).waitFor()
      await review(page, scenario)
      assert.equal(await field.inputValue(), original)
      assert.equal(await page.locator('#pending-form-metadata').count(), 0)
      await page.locator(scenario.localBack).click()
      await page.waitForURL(url => url.href !== originalURL)
      assert.deepEqual(dialogs, [], 'clean exit')
      console.log(viewport.width, scenario.name, exit, 'stay and discard passed')
    }
    assert.deepEqual(commands, [])
    await page.goto(org + scenario.index)
    await page.locator(scenario.entry).click()
    await review(page, scenario)
    const field = page.locator(scenario.field)
    await field.fill((await field.inputValue()) + ' Conferir com a coordenação.')
    if (scenario.name === 'model') {
      await page.locator('#pending-form-metadata').waitFor()
      await page.locator('#save-metadata').click()
      await page.locator('#pending-form-metadata').waitFor({state: 'detached'})
    } else {
      await field.fill('')
    }
    await page.locator(scenario.localBack).click()
    await page.locator('#workspace-with-drafts').waitFor({state: 'detached'})
    assert.deepEqual(dialogs, [], 'leaving after saving the edit or clearing the reason')
    assert.deepEqual(errors, [])
  } finally {
    await page.context().close()
  }
}

;(async () => {
  const browser = await chromium.launch({
    executablePath: process.env.CHROMIUM_EXECUTABLE,
    ignoreDefaultArgs: ['--disable-back-forward-cache']
  })
  try {
    for (const viewport of [{width: 1440, height: 900}, {width: 390, height: 844}]) {
      for (const scenario of scenarios) await check(browser, viewport, scenario)
    }
  } finally {
    await browser.close()
  }
})().catch(error => { console.error(error); process.exitCode = 1 })
