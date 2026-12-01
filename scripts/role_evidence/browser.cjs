// Closed-loop, independent records. Only an isolated loopback app can receive credentials.
const fs = require('node:fs');
const assert = require('node:assert/strict');
const {createHash} = require('node:crypto');
const {performance} = require('node:perf_hooks');
const {chromium} = require(process.env.PLAYWRIGHT_PACKAGE || 'playwright-core');
const port = Number(process.argv[2]);
assert(Number.isInteger(port) && port > 0 && port <= 65535);
const base = 'http://127.0.0.1:' + port;
const ready = page => page.locator('[data-phx-main].phx-connected').waitFor();
const observed = page => page.locator('#section-form-request input[name="observed[revision]"]');
const summary = page => page.locator('#section-request-summary');
const ms = start => Math.round((performance.now() - start) * 1000) / 1000;

async function openDraft(browser, lane) {
  const context = await browser.newContext();
  const page = await context.newPage();
  page.setDefaultTimeout(12000);
  const response = await page.goto(base + '/entrar');
  assert.equal(response.status(), 200);
  assert.equal((await response.serverAddr()).ipAddress, '127.0.0.1');
  await page.locator('#login-form input[type=email]').fill('ana@' + lane + '.example');
  await page.locator('#login-form input[type=password]').fill(process.env.LOCAL_BENCH_PASSWORD);
  await page.locator('#login-submit').click();
  await page.waitForURL(base + '/o/**');
  await page.goto(base + '/o/escola-' + lane + '/solicitacoes');
  await ready(page);
  await page.locator('#queue-create-toggle').click();
  await page.locator('#new-request-form select').selectOption({index: 1});
  await page.locator('#new-request').click();
  await summary(page).waitFor();
  await page.locator('#section-request-justification').fill('Material para atividade de leitura');
  return {context, page, lane};
}

async function measure({page, lane}, repetition, clients, iteration) {
  const value = 'Leitura ' + [lane, repetition, clients, iteration].join('-');
  const before = Number(await observed(page).inputValue());
  await summary(page).fill(value);
  await page.waitForFunction(() =>
    document.querySelector('#section-status-request')?.textContent.includes('Rascunho não salvo'));
  const start = performance.now();
  await page.locator('#save-request').click();
  await page.waitForFunction(revision =>
    Number(document.querySelector('#section-form-request input[name="observed[revision]"]')?.value) === revision,
    before + 1);
  const saveMs = ms(start);
  const reload = performance.now();
  await page.reload({waitUntil: 'domcontentloaded'});
  await ready(page);
  assert.equal(await summary(page).inputValue(), value);
  assert.equal(Number(await observed(page).inputValue()), before + 1);
  return {actor: lane, iteration, save_ack_ms: saveMs, verified_reload_ms: ms(reload)};
}

async function main() {
  const binary = process.env.CHROMIUM_EXECUTABLE;
  const browser = await chromium.launch({headless: true, ...(binary && {executablePath: binary})});
  const report = {browser: browser.version(), node: process.version,
    playwright: require((process.env.PLAYWRIGHT_PACKAGE || 'playwright-core') + '/package.json').version,
    warmups_per_actor: 1, observations_per_actor: 12, endpoint: 'loopback HTTP + WebSocket',
    revision_and_value_asserted_on_reload: true, runs: []};
  try {
    const preflight = await browser.newContext();
    try {
      // Require the served bodies to match this build, even when compressed assets exist locally.
      report.served_asset_sha256 = {};
      for (const asset of ['js/app.js', 'css/app.css']) {
        const response = await preflight.request.get(base + '/assets/' + asset);
        assert.equal(response.status(), 200);
        const body = await response.body();
        assert(body.equals(fs.readFileSync('priv/static/assets/' + asset)));
        report.served_asset_sha256[asset] = createHash('sha256').update(body).digest('hex');
      }
    } finally {
      await preflight.close();
    }
    for (let repetition = 1; repetition <= 3; repetition++) {
      for (const clients of [1, 2]) {
        const sessions = [];
        for (const lane of ['gravacao', 'banca1'].slice(0, clients)) {
          sessions.push(await openDraft(browser, lane));
        }
        try {
          await Promise.all(sessions.map(s => measure(s, repetition, clients, 0)));
          const samples = (await Promise.all(sessions.map(async s => {
            const rows = [];
            for (let index = 1; index <= report.observations_per_actor; index++) {
              rows.push(await measure(s, repetition, clients, index));
            }
            return rows;
          }))).flat();
          report.runs.push({repetition, clients, samples});
        } finally {
          await Promise.all(sessions.map(s => s.context.close()));
        }
      }
    }
    fs.writeFileSync(process.argv[3], JSON.stringify(report, null, 2) + '\n');
  } finally {
    await browser.close();
  }
}
main().catch(error => {console.error(error); process.exitCode = 1;});
