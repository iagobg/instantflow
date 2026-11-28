// FLOW_BOARD_SCENARIO=order, using the disposable process-board fixture.
const assert = require('node:assert/strict')
const {chromium} = require(process.env.PLAYWRIGHT_MODULE || 'playwright')
const {loadFixture, session, interruptReply} = require('./board_rehearsal.cjs')

async function run() {
  const fixture = loadFixture('order')
  const base = 'http://127.0.0.1:' + fixture.port
  const path = base + '/o/' + fixture.organization + '/processos/' + fixture.workflow + '/p/overview/atendimentos/' + fixture.visit
  const browser = await chromium.launch({executablePath: process.env.CHROMIUM_EXECUTABLE})
  const errors = []
  try {
    const page = await session(browser, base, fixture.email, errors)
    const observer = await session(browser, base, fixture.email, errors)
    const loss = await interruptReply(page, 'submit-batch')
    await Promise.all([page.goto(path), observer.goto(path)])
    await Promise.all([page, observer].map(tab => tab.locator('html[data-connection=online] #add-item-form').waitFor()))
    const search = page.locator('#product-query')
    assert.equal(await page.locator('#product-picker-source [data-name="Água mineral"]').count(), 0)
    await search.fill('agua min')
    await page.getByRole('option', {name: /Água mineral/}).waitFor()
    await search.press('Enter')
    await page.locator('#item_quantity').fill('3')
    await page.locator('#add-item').click()
    await page.locator('#cart-total').filter({hasText: 'R$ 12,00'}).waitFor()
    await search.fill('prato')
    await page.locator('#catalog-items-count').filter({hasText: '26 produtos'}).waitFor()
    await page.locator('#catalog-items-next').click()
    await page.locator('#catalog-items-page').filter({hasText: 'Página 2 de 2'}).waitFor()
    await search.fill('')
    await page.locator('#catalog-items-count').filter({hasText: '29 produtos'}).waitFor()
    assert.match(await page.locator('#cart-items').innerText(), /Água mineral/)
    await page.locator('#cart-items button').click()
    await page.locator('#quick-menu-shortcuts summary').click()
    await page.locator('#quick-menu button').filter({hasText: 'Sopa'}).click()
    await page.locator('#cart-items strong').filter({hasText: 'Sopa'}).waitFor()
    await page.waitForFunction(() => Object.keys(sessionStorage).some(key => key.startsWith('instantflow:unsent-order:')))
    await page.reload()
    await page.locator('#order-draft-review').filter({hasText: 'Mesa 08'}).waitFor()
    assert.equal(await observer.locator('#fulfillment-batches article').count(), 0)
    await page.locator('#restore-order-draft').click()
    await page.locator('#cart-items strong').filter({hasText: 'Sopa'}).waitFor()
    loss.armed = true
    await page.locator('#submit-batch').click()
    await observer.locator('#fulfillment-batches article').filter({hasText: 'Sopa'}).waitFor()
    await loss.acknowledgement
    assert.ok(loss.interrupted && loss.dropped)
    await page.evaluate(() => window.liveSocket.disconnect())
    await page.locator('html[data-connection=offline]').waitFor()
    loss.interrupted = false
    await page.evaluate(() => window.liveSocket.connect())
    await page.getByText('Este lote já foi registrado. Confira os tickets do atendimento.').waitFor()
    await page.locator('html[data-connection=online]').waitFor()
    assert.equal(await page.locator('#fulfillment-batches article').count(), 1)
    assert.equal(await page.locator('#cart-items strong').count(), 0)
    assert.equal(loss.sent, 1)
    assert.deepEqual(errors, [])
    console.log('Order draft recovered after reload; one explicit registration survived a lost reply.')
  } finally {
    await browser.close()
  }
}
run().catch(error => { console.error(error); process.exitCode = 1 })
