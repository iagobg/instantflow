// Run with a real Orca process using --debug-file and a fresh performance fixture.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const {chromium} = require(process.env.PLAYWRIGHT_MODULE || 'playwright')
const {session} = require('./board_rehearsal.cjs')

const [fixtureDir, transcriptPath] = process.argv.slice(2)
const log = process.env.ORCA_DEBUG_LOG
if (!fixtureDir || !transcriptPath || !log) {
  throw new Error('Provide the fixture directory, a transcript output path, and ORCA_DEBUG_LOG.')
}
const fixture = JSON.parse(fs.readFileSync(path.join(fixtureDir, 'fixture.json')))
const base = 'http://127.0.0.1:' + fixture.port
const board = base + '/o/horizonte/processos/' + fixture.workflow
const wait = ms => new Promise(resolve => setTimeout(resolve, ms))
const transcript = {}

// Read the screen reader's own utterances. The settling interval allows its
// polite-live-region queue to drain, including in the expected-silence phases.
async function observe(name, action, milliseconds = 4800) {
  const start = fs.statSync(log).size
  await action()
  await wait(milliseconds)
  const file = fs.openSync(log, 'r')
  try {
    const bytes = Buffer.alloc(fs.statSync(log).size - start)
    fs.readSync(file, bytes, 0, bytes.length, start)
    transcript[name] = bytes.toString('utf8').split('\n')
      .filter(line => line.includes('SPEECH OUTPUT:'))
      .map(line => line.replace(/^.*?SPEECH OUTPUT: '/, '').replace(/' \{.*$/, ''))
  } finally {
    fs.closeSync(file)
  }
  fs.writeFileSync(transcriptPath, JSON.stringify(transcript, null, 2) + '\n')
}

function reconcile(page) {
  return page.evaluate(() => new Promise(resolve =>
    window.liveSocket.main.getHook(document.getElementById('workspace-connection'))
      .pushEvent('reconcile', {}, resolve)))
}

async function recoverableDecision(page) {
  // Lose the acknowledgement of a real decision; then hold the actual receipt
  // reply so the intermediate "checking" state lasts long enough to be spoken.
  const gate = {armed: false, lost: false, release: null}
  let committed
  gate.committed = new Promise(resolve => { committed = resolve })
  await page.routeWebSocket(url => url.pathname.endsWith('/live/websocket'), socket => {
    const server = socket.connectToServer()
    let commandRef, receiptRef
    socket.onMessage(frame => {
      if (typeof frame === 'string') {
        const [, ref, , type, msg] = JSON.parse(frame)
        if (type === 'event' && msg.event === 'board-confirm' && gate.armed) {
          gate.armed = false
          gate.lost = true
          commandRef = ref
        }
        if (type === 'event' && msg.event === 'board-receipt') receiptRef = ref
      }
      server.send(frame)
    })
    server.onMessage(frame => {
      const [, ref, , type] = typeof frame === 'string' ? JSON.parse(frame) : []
      if (gate.lost) {
        if (type === 'phx_reply' && ref === commandRef) committed()
      } else if (type === 'phx_reply' && ref === receiptRef) {
        gate.release = () => socket.send(frame)
      } else {
        socket.send(frame)
      }
    })
  })
  return gate
}

async function submitCase(page, id) {
  await page.locator('#board-action-' + id).click()
  await page.locator('#board-review-edge').selectOption('submit')
  await page.locator('#board-review-confirm').click()
}

async function run() {
  const opts = {executablePath: process.env.CHROMIUM_EXECUTABLE}
  const browser = await chromium.launch({...opts, headless: false, args: ['--force-renderer-accessibility=complete']})
  // A headless peer can move the case without stealing desktop reader focus.
  const peerBrowser = await chromium.launch({
    ...opts,
    args: ['--disable-renderer-accessibility'],
    env: {...process.env, DISPLAY: '', NO_AT_BRIDGE: '1', DBUS_SESSION_BUS_ADDRESS: 'disabled:'}
  })
  const errors = []
  try {
    const peer = await session(peerBrowser, base, fixture.email, errors)
    await peer.goto(board)
    await peer.locator('#process-stage-board').waitFor()
    const page = await session(browser, base, fixture.email, errors, {viewport: {width: 1440, height: 900}, locale: 'pt-BR'})
    const gate = await recoverableDecision(page)
    await observe('join', async () => {
      await page.goto(board)
      await page.locator('html[data-connection=online] #process-stage-board').waitFor()
      await page.bringToFront()
    }, 4800)
    await observe('stagePicker', () => page.locator('#record_filter_stage').focus())
    await observe('stageHeading', () => page.locator('#board-heading-draft').focus())
    await observe('threeUnchangedReads', async () => {
      for (let i = 0; i < 3; i++) await reconcile(page)
    })
    const first = await page.locator('#board-column-draft [data-board-ticket]').first().getAttribute('data-board-ticket')
    await page.locator('#open-process-record-' + first).focus()
    await wait(1200)
    await observe('peerMove', async () => {
      await submitCase(peer, first)
      await page.locator('#board-column-review #open-process-record-' + first).waitFor()
      await page.waitForFunction(id => document.activeElement.id === 'open-process-record-' + id, first)
    })
    const second = await page.locator('#board-column-draft [data-board-ticket]').first().getAttribute('data-board-ticket')
    gate.armed = true
    await submitCase(page, second)
    await Promise.race([gate.committed, new Promise((_, reject) => {
      setTimeout(() => reject(new Error('Confirmation acknowledgement did not arrive')), 15000).unref()
    })])
    await observe('offline', async () => {
      await page.evaluate(() => window.liveSocket.disconnect())
      await page.locator('html[data-connection=offline]').waitFor()
    })
    gate.lost = false
    await observe('checking', async () => {
      await page.evaluate(() => window.liveSocket.connect())
      await page.locator('html[data-connection=checking]').waitFor()
    })
    assert.equal(typeof gate.release, 'function')
    await observe('confirmedReconnect', async () => {
      gate.release()
      await page.locator('html[data-connection=online]').waitFor()
      await page.locator('#board-receipt-status').filter({hasText: 'A ação foi confirmada'}).waitFor()
    })
    await observe('threeUnchangedReadsAfterRecovery', async () => {
      for (let i = 0; i < 3; i++) await reconcile(page)
    })
    assert.deepEqual(errors, [])
    assert.ok(transcript.stagePicker.some(line => line.includes('Ir para etapa')))
    assert.ok(transcript.stageHeading.some(line => line.includes('Rascunho')))
    assert.ok(transcript.stageHeading.some(line => /\d+ exibidos de \d+ correspondentes/.test(line)))
    assert.ok(transcript.join.every(line => !line.includes('correspondentes')))
    assert.deepEqual(transcript.threeUnchangedReads, [])
    assert.deepEqual(transcript.threeUnchangedReadsAfterRecovery, [])
    assert.equal(transcript.peerMove.filter(line => line.includes('Rascunho') && line.includes('Em análise')).length, 1)
    assert.equal(transcript.offline.filter(line => line.includes('Sem conexão')).length, 1)
    assert.equal(transcript.checking.filter(line => line.includes('Conferindo alterações')).length, 1)
    assert.equal(transcript.confirmedReconnect.filter(line => line.includes('Ao vivo')).length, 1)
    console.log('Orca verified stage focus, changed counts, silent repeat reads, offline and receipt recovery.')
  } finally {
    await peerBrowser.close()
    await browser.close()
  }
}
run().catch(error => { console.error(error); process.exitCode = 1 })
