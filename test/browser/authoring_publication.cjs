// Run against scripts/rehearse_process_board.exs with FLOW_BOARD_SCENARIO=authoring.
const assert = require('node:assert/strict')
const {chromium} = require(process.env.PLAYWRIGHT_MODULE || 'playwright')
const {loadFixture, session, assertFocused, interruptReply} = require('./board_rehearsal.cjs')

const f = loadFixture('authoring')
const base = 'http://127.0.0.1:' + f.port
const org = '/o/' + f.organization
const connected = 'html[data-connection=online] [data-phx-main].phx-connected'

async function run() {
  const browser = await chromium.launch({executablePath: process.env.CHROMIUM_EXECUTABLE})
  const errors = []
  try {
    const author = await session(browser, base, f.author, errors)
    await author.setViewportSize({width: 390, height: 844})
    const observer = await session(browser, base, f.author, errors)
    const reviewer = await session(browser, base, f.reviewer, errors)
    const loss = await interruptReply(author, 'publish')
    await author.goto(base + org + '/modelos')
    await author.locator(connected).waitFor()
    await author.locator('#new-model-panel > summary').click()
    await author.locator('#workflow_name').fill('Revisão de viagem')
    await author.locator('#new-workflow').click()
    await author.locator('#workflow-editor').waitFor()

    const missing = author.locator("#publication-errors a[href='#mapping-role-requester']")
    await author.locator('#metadata_description').fill('Descrição pendente no teste')
    await author.locator('#pending-form-metadata').waitFor()
    await author.locator('#editor-open-review').click()
    assert.equal(await author.locator('[data-editor-panel]:visible').count(), 1)
    assert.ok(await author.locator('#publish-template').isDisabled())
    await missing.focus()
    await author.keyboard.press('Enter')
    await assertFocused(author, '#mapping-role-requester')
    assert.equal(await author.locator('[data-editor-panel]:visible').getAttribute('data-editor-panel'), 'authoring-people')
    await author.locator('#mapping-role-requester').selectOption('admin')
    await author.locator('#mapping-role-reviewer').selectOption('staff')
    await author.locator('#mapping-department-responsible').selectOption(String(f.department))
    await author.locator('#save-mappings').click()
    await missing.waitFor({state: 'detached'})
    await author.locator('#pending-form-metadata a').click()
    assert.equal(await author.locator('#metadata_description').inputValue(), 'Descrição pendente no teste')
    await author.locator('#save-metadata').click()
    await author.locator('#pending-form-metadata').waitFor({state: 'detached'})
    await author.locator('#editor-open-review').click()
    await author.locator('#publish-template').click()
    loss.armed = true
    await author.locator('#confirm-publish-template').click()
    await Promise.race([
      loss.acknowledgement,
      new Promise((_, reject) => { setTimeout(() => reject(new Error('No publication reply')), 15000).unref() })
    ])
    assert.ok(loss.interrupted && loss.dropped > 0)
    await observer.goto(author.url())
    const published = observer.locator('#published-version')
    await published.waitFor()
    const version = await published.getAttribute('data-version-id')
    assert.match(await published.innerText(), /Versão 1 publicada/)

    await author.evaluate(() => window.liveSocket.disconnect())
    await author.locator('html[data-connection=offline]').waitFor()
    loss.interrupted = false
    await author.evaluate(() => window.liveSocket.connect())
    await author.locator(connected).waitFor()
    await author.locator('#published-version[data-version-id="' + version + '"]').waitFor()
    assert.equal(loss.sent, 1)
    assert.match(await author.locator('#authoring-save-state').innerText(), /Versão publicada/)
    assert.equal(await author.locator('#pending-authoring-forms').count(), 0)
    assert.ok(await author.locator('#publish-template').isDisabled())
    assert.match(await author.locator('#published-reviewers').innerText(), /Responsável \(Colaborador\)/)

    await author.locator('#start-published-record').click()
    await author.locator('#section-request-summary').fill('Viagem pedagógica fictícia')
    await author.locator('#save-request').click()
    await author.locator('#flash-info').filter({hasText: /salv/i}).waitFor()
    assert.equal(await author.locator('#review-complete').count(), 0)
    await reviewer.goto(author.url())
    await reviewer.locator(connected).waitFor()
    await reviewer.locator('#review-complete').click()
    await reviewer.locator('#transition-complete').click()
    await reviewer.locator('#transition-complete').waitFor({state: 'detached'})
    await reviewer.reload()
    await reviewer.locator(connected).waitFor()
    assert.equal(await reviewer.locator('#review-complete').count(), 0)
    assert.deepEqual(errors, [])
    console.log('Author corrected a mapping by keyboard, recovered publication version 1 after a lost reply with one submission, started a case, and handed it to an independent reviewer.')
  } finally {
    await browser.close()
  }
}
run().catch(error => { console.error(error); process.exitCode = 1 })
