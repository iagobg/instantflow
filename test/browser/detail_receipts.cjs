// Run against scripts/rehearse_participant_browser.exs with a fresh disposable database.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const {chromium} = require(process.env.PLAYWRIGHT_MODULE || 'playwright')
const {session, interruptReply} = require('./board_rehearsal.cjs')

const fixturePath = process.env.PARTICIPANT_BROWSER_FIXTURE || path.join(__dirname, '../../.local/participant-browser-fixture.json')
const fixture = JSON.parse(fs.readFileSync(fixturePath, 'utf8'))
const base = 'http://127.0.0.1:' + fixture.port
const online = 'html[data-connection=online] [data-phx-main].phx-connected'
const familyField = kind => `[id="participant-${kind}-application.student_name"]`
const staffField = '#section-application-student_name'

async function withLostReply(browser, errors, {actor, command, prepare, submit, verify, confirmed = true}) {
  const family = actor === 'family'
  const page = await session(browser, base, family ? fixture.email : fixture.staff_email, errors)
  page.setDefaultTimeout(12000)
  try {
    const loss = await interruptReply(page, command)
    await page.goto(base + (family ? fixture.path : fixture.staff_path))
    await page.locator(online).waitFor()
    await prepare(page)
    loss.armed = true
    await page.locator(submit).click()
    await Promise.race([
      loss.acknowledgement,
      page.waitForTimeout(12000).then(() => { throw new Error('Server never acknowledged ' + command) })
    ])
    assert.ok(loss.interrupted && loss.dropped > 0)
    await page.evaluate(() => window.liveSocket.disconnect())
    await page.locator('html[data-connection=offline]').waitFor()
    loss.interrupted = false
    await page.evaluate(() => window.liveSocket.connect())
    const notice = confirmed ? 'Alterações confirmadas' : 'Não foi possível confirmar'
    await page.locator('#detail-receipt-status').filter({hasText: notice}).waitFor()
    await page.locator(online).waitFor()
    await verify(page)
    assert.equal(loss.sent, 1, 'Reconnection must never replay the command')
    console.log(actor, command, confirmed ? 'confirmed after losing its reply' : 'unconfirmed after a rejected command')
  } finally {
    await page.context().close()
  }
}

async function run() {
  const browser = await chromium.launch({headless: true, executablePath: process.env.CHROMIUM_EXECUTABLE})
  const errors = []
  try {
    await withLostReply(browser, errors, {
      actor: 'family', command: 'save', submit: familyField('save'),
      prepare: async page => {
        await page.locator(familyField('input')).fill('Valor salvo pela família')
        await page.locator('#participant-actions-pending').waitFor()
      },
      verify: async page => {
        assert.equal(await page.locator(familyField('input')).inputValue(), 'Valor salvo pela família')
        assert.equal(await page.locator('#participant-actions-pending').count(), 0)
      }
    })
    await withLostReply(browser, errors, {
      actor: 'staff', command: 'save', submit: '#save-application',
      prepare: async page => {
        assert.equal(await page.locator(staffField).inputValue(), 'Valor salvo pela família')
        await page.locator(staffField).fill('Valor salvo pela secretaria')
        await page.locator('#case-pending-forms').waitFor()
      },
      verify: async page => {
        assert.equal(await page.locator(staffField).inputValue(), 'Valor salvo pela secretaria')
        assert.equal(await page.locator('#case-pending-forms').count(), 0)
      }
    })
    await withLostReply(browser, errors, {
      actor: 'family', command: 'transition', submit: '#participant-action-submit',
      prepare: async page => {
        assert.equal(await page.locator(familyField('input')).inputValue(), 'Valor salvo pela secretaria')
      },
      verify: async page => {
        await page.locator('#participant-status').filter({hasText: 'Verificação de documentos'}).waitFor()
        assert.equal(await page.locator('#participant-action-submit').count(), 0)
      }
    })
    await withLostReply(browser, errors, {
      actor: 'staff', command: 'transition', submit: '#transition-correct', confirmed: false,
      prepare: async page => {
        await page.locator("#other-case-actions summary").click()
        await page.locator("#review-correct").click()
        assert.equal(await page.locator('[name="action[reason]"]').inputValue(), '')
        // Whitespace satisfies native presence validation and is rejected by the command.
        await page.locator('[name="action[reason]"]').fill(' ')
        await page.locator('#transition-family-instruction').fill(' ')
      },
      verify: async page => {
        await page.locator('#review-correct, #transition-correct').first().waitFor({state: 'attached'})
      }
    })
    await withLostReply(browser, errors, {
      actor: 'staff', command: 'transition', submit: '#transition-correct',
      prepare: async page => {
        await page.locator("#other-case-actions summary").click()
        await page.locator("#review-correct").click()
        await page.locator('[name="action[reason]"]').fill('Conferir os dados da matrícula.')
        await page.locator('#transition-family-instruction').fill('Confira o ano escolar e reenvie a matrícula.')
      },
      verify: async page => {
        assert.equal(await page.locator('#review-correct').count(), 0)
        const family = await session(browser, base, fixture.email, errors)
        await family.goto(base + fixture.path)
        await family.locator(online).waitFor()
        await family.locator('#family-correction-instruction').filter({hasText: 'Confira o ano escolar'}).waitFor()
        assert.ok(!(await family.locator('main').innerText()).includes('Conferir os dados da matrícula.'))
        await family.locator('[id="participant-input-application.school_year"]').fill('7º ano')
        await family.locator('#participant-actions-pending').waitFor()
        assert.ok(await family.locator('#participant-action-resubmit').isDisabled())
        await family.locator('[id="participant-save-application.school_year"]').click()
        await family.locator('#participant-correction-saved').waitFor()
        assert.equal((await family.locator('#participant-status').innerText()).trim(), 'Correção')
        await family.locator('#participant-action-resubmit').click()
        await family.locator('#participant-correction-sent').waitFor()
        await family.locator('#participant-status').filter({hasText: 'Verificação de documentos'}).waitFor()
        assert.equal(await family.locator('#participant-correction').count(), 0)
        await page.locator('#review-correct').waitFor({state: 'attached'})
        await family.context().close()
      }
    })
    assert.deepEqual(errors, [])
  } finally {
    await browser.close()
  }
}

run().catch(error => { console.error(error); process.exitCode = 1 })
