// FLOW_BOARD_SCENARIO=purchase_amounts with scripts/rehearse_process_board.exs.
const assert = require('node:assert/strict')
const {chromium} = require(process.env.PLAYWRIGHT_MODULE || 'playwright')
const {loadFixture, session} = require('./board_rehearsal.cjs')

const fixture = loadFixture('purchase_amounts')
const base = 'http://127.0.0.1:' + fixture.port
const workspace = base + '/o/' + fixture.organization
const processPath = workspace + '/processos/' + fixture.workflow
const connected = 'html[data-connection=online] [data-phx-main].phx-connected'
const cases = [
  {id: fixture.amount, expected: 'R$ 47,50'},
  {id: fixture.large, expected: 'R$ 1.234,56'},
  {id: fixture.zero, expected: 'R$ 0,00', input: '0'},
  {id: fixture.missing, expected: 'Não informado', input: ''}
]

async function open(page, url) {
  await page.goto(url)
  await page.locator(connected).waitFor()
}

async function fits(page) {
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth))
}

function field(container, label) {
  return container.getByText(label, {exact: true}).locator('xpath=ancestor-or-self::dt[1]/following-sibling::dd[1]')
}

async function compareLists(page) {
  await open(page, processPath + '?view=table')
  await page.locator('#process-records tr').first().waitFor()
  for (const {id, expected} of cases) {
    const record = page.locator('#process-records tr').filter({has: page.locator('#open-process-record-' + id)})
    const money = record.locator('td[data-currency=BRL] > span:last-child')
    assert.equal((await money.innerText()).trim(), expected)
    assert.equal(await money.evaluate(el => getComputedStyle(el).textAlign), 'end')
  }
  await fits(page)

  await open(page, workspace + '/solicitacoes')
  await page.locator('#queue-view-toggle').click()
  await page.locator('#queue-view-' + fixture.workflow + '-table').click()
  const table = page.locator('#configured-table')
  const header = table.getByRole('columnheader', {name: 'Custo (BRL)', exact: true})
  await header.scrollIntoViewIfNeeded()
  const index = await header.evaluate(el => el.cellIndex)
  for (const {id, expected} of cases) {
    const row = table.getByRole('row').filter({has: page.locator('#open-request-' + id)})
    const money = row.getByRole('cell').nth(index)
    assert.equal((await money.innerText()).trim(), expected)
    assert.equal(await money.evaluate(el => getComputedStyle(el).textAlign), 'end')
    assert.equal(await money.evaluate(el => {
      const text = document.createRange()
      text.selectNodeContents(el)
      return text.getClientRects().length
    }), 1, 'The amount or its missing-value label fits on one line')
  }
  await fits(page)
}

async function compareReviews(requester, reviewer) {
  for (const {id, expected, input} of cases) {
    const draft = input !== undefined
    const page = draft ? requester : reviewer
    await open(page, processPath + '/registros/' + id)
    await page.locator(draft ? '#review-submit' : '#review-reserve').click()
    await page.locator('#transition-review-title').waitFor()
    const evidence = page.locator('#case-decision-evidence')
    const money = field(evidence, draft ? 'Custo (BRL)' : 'Valor da operação')
    assert.equal((await money.innerText()).trim(), expected)
    if (draft) {
      assert.equal(await page.getByLabel('Custo em centavos (BRL)', {exact: true}).inputValue(), input)
      if (input === '0') assert.equal((await field(evidence, 'Quantidade / participantes').innerText()).trim(), '4')
    } else {
      const section = page.locator('#sections > section').filter({has: page.locator('#section-heading-request')})
      assert.equal((await field(section, 'Custo (BRL)').innerText()).trim(), expected)
    }
    await fits(page)
  }
}

;(async () => {
  const browser = await chromium.launch({executablePath: process.env.CHROMIUM_EXECUTABLE})
  const errors = []
  try {
    for (const viewport of [{width: 1440, height: 900}, {width: 390, height: 844}]) {
      const mobile = viewport.width === 390
      const options = {viewport, isMobile: mobile, hasTouch: mobile}
      const requester = await session(browser, base, fixture.email, errors, options)
      const reviewer = await session(browser, base, fixture.reviewer, errors, options)
      await compareLists(requester)
      await compareReviews(requester, reviewer)
      await requester.context().close()
      await reviewer.context().close()
      console.log('Four purchase amounts matched across all three screens at', viewport.width)
    }
    assert.deepEqual(errors, [])
  } finally {
    await browser.close()
  }
})().catch(error => { console.error(error); process.exitCode = 1 })
