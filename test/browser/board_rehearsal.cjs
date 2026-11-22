const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')

function loadFixture(scenario) {
  const [fixtureDir] = process.argv.slice(2)
  if (!fixtureDir) throw new Error('Pass the fixture directory as the first argument.')
  const fixture = JSON.parse(fs.readFileSync(path.join(fixtureDir, 'fixture.json'), 'utf8'))
  assert.equal(fixture.scenario, scenario, 'Start the server with FLOW_BOARD_SCENARIO=' + scenario)
  return fixture
}

async function session(browser, base, email, errors, options = {}) {
  const context = await browser.newContext({viewport: {width: 390, height: 844}, ...options})
  const page = await context.newPage()
  page.on('pageerror', error => errors.push(error.message))
  await page.goto(base + '/entrar')
  await page.getByLabel('E-mail', {exact: true}).fill(email)
  await page.getByLabel('Senha', {exact: true}).fill('fictional-password-123')
  await Promise.all([page.waitForURL('**/o/**'), page.locator('#login-submit').click()])
  return page
}

async function tabTo(page, selector) {
  const target = page.locator(selector)
  await target.waitFor({state: 'visible'})
  for (let step = 0; step < 160; step++) {
    if (await target.evaluate(element => document.activeElement === element)) return
    await page.keyboard.press('Tab')
  }
  throw new Error('Keyboard could not reach ' + selector)
}

async function activate(page, selector) {
  await tabTo(page, selector)
  await page.keyboard.press('Enter')
}

async function assertFocused(page, selector) {
  await page.waitForFunction(s => document.activeElement?.matches(s), selector)
}

module.exports = {loadFixture, session, tabTo, activate, assertFocused}
