// Run with scripts/rehearse_process_board.exs and FLOW_BOARD_SCENARIO=creation_retry.
const assert = require('node:assert/strict')
const {chromium} = require(process.env.PLAYWRIGHT_MODULE || 'playwright')
const {loadFixture, session, interruptReply} = require('./board_rehearsal.cjs')
const f = loadFixture('creation_retry')
const base = 'http://127.0.0.1:' + f.port
const org = '/o/' + f.organization
const queue = org + '/solicitacoes'
const processPath = org + '/processos/' + f.workflow

// Drop the command before it reaches Phoenix. Reopening the process should offer
// an explicit retry of the queue command, with the same key and workflow.
async function retryUnsent(page) {
  let queueKey
  let processKey
  await page.routeWebSocket(url => url.pathname.endsWith('/live/websocket'), socket => {
    const server = socket.connectToServer()
    socket.onMessage(frame => {
      if (typeof frame === 'string') {
        const [, , , event, payload] = JSON.parse(frame)
        if (event === 'event' && payload.event === 'create' && !queueKey) {
          queueKey = new URLSearchParams(payload.value).get('creation_key')
          return
        }
        if (event === 'event' && payload.event === 'record-create') processKey = payload.value.creation_key
      }
      server.send(frame)
    })
  })
  await page.goto(base + queue)
  await page.locator('html[data-connection=online] #queue-create-toggle').click()
  await page.locator('#new-request-form select').selectOption(String(f.workflow))
  await page.locator('#new-request').click()
  await page.waitForFunction(() => Object.keys(sessionStorage).some(key => key.startsWith('instantflow:creation:')))
  await page.goto(base + processPath)
  await page.locator('[data-retry]').click()
  await page.locator('#section-form-request').waitFor()
  assert.ok(queueKey)
  assert.equal(processKey, queueKey)
  await page.context().close()
}

async function run() {
  const browser = await chromium.launch({executablePath: process.env.CHROMIUM_EXECUTABLE})
  const errors = []
  const ids = new Set()
  try {
    for (const [path, event, button] of [
      [queue, 'create', '#new-request'],
      [processPath, 'record-create', '#create-process-record'],
      [org + '/modelos/' + f.draft, 'start-published-record', '#start-published-record'],
    ]) {
      const page = await session(browser, base, f.email, errors, {viewport: {width: 1280, height: 850}})
      const loss = await interruptReply(page, event)
      const openForm = async () => {
        await page.goto(base + path)
        await page.locator('html[data-connection=online] [data-phx-main].phx-connected').waitFor()
        if (path === queue) {
          await page.locator('#queue-create-toggle').click()
          await page.locator('#new-request-form select').selectOption(String(f.workflow))
        }
      }
      await openForm()
      loss.armed = true
      await page.locator(button).click()
      const reply = await Promise.race([
        loss.acknowledgement,
        new Promise((_, reject) => setTimeout(() => reject(new Error('Missing creation reply')), 15000).unref())
      ])
      assert.deepEqual(errors, [])
      const keys = await page.evaluate(() => Object.keys(sessionStorage).filter(key => key.startsWith('instantflow:creation:')))
      assert.equal(keys.length, 1, 'The tab should still hold the unacknowledged command')
      const committed = new URL(reply.live_redirect.to, base)
      assert.ok(loss.dropped > 0)
      loss.interrupted = false
      await page.reload()
      await page.waitForURL(committed.href)
      await page.locator('#section-form-request').waitFor()
      assert.equal(loss.sent, 1, 'Recovery must only read the original receipt')
      ids.add(committed.pathname.split('/').pop())
      await openForm()
      await page.locator(button).click()
      await page.locator('#section-form-request').waitFor()
      const fresh = new URL(page.url()).pathname.split('/').pop()
      assert.notEqual(fresh, committed.pathname.split('/').pop())
      ids.add(fresh)
      await page.context().close()
    }
    assert.equal(ids.size, 6)
    await retryUnsent(await session(browser, base, f.email, errors))
    assert.deepEqual(errors, [])
    console.log('All three lost replies recovered their original case; each intentional new submission opened another. An unsent queue command reused its key from the process workspace.')
  } finally {
    await browser.close()
  }
}
run().catch(error => { console.error(error); process.exitCode = 1 })
