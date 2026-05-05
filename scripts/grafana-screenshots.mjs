import { chromium } from 'playwright';
import { execSync } from 'child_process';
import path from 'path';

const BASE      = 'http://localhost:3000';
const PROM      = 'http://localhost:9090';
const OUT       = '/Users/valeriomc/Projects/vmcforge/repo/vmcforge/public/grafana-walkthrough';
const LOKI_UID  = 'P8E80F9AEF21F6940';
const TEMPO_UID = 'tempo';

// Generate fresh traffic
console.log('Generating traffic...');
execSync('make -C /Users/valeriomc/Projects/vmcforge/repo/observability-demo seed', { stdio: 'pipe' });
console.log('Waiting 20s for Tempo ingestion...');
await new Promise(r => setTimeout(r, 20000));

const browser = await chromium.launch({ headless: true });

async function newPage(w = 1400, h = 900) {
  const ctx = await browser.newContext({ viewport: { width: w, height: h } });
  const p   = await ctx.newPage();
  await p.goto(`${BASE}/login`);
  await p.fill('[name=user]', 'admin');
  await p.fill('[name=password]', 'admin');
  await p.click('[type=submit]');
  await p.waitForTimeout(2000);
  const skip = p.locator('button:has-text("Skip")');
  if (await skip.count() > 0) await skip.click().catch(() => {});
  return p;
}

// Remove visible error/toast banners from the DOM before screenshotting
async function hideAlerts(p) {
  await p.evaluate(() => {
    [
      '[role="alert"]',
      '[data-testid*="Alert"]',
      '[class*="alert--error"]',
      '[class*="alert--warning"]',
      '[class*="notification"]',
      '[class*="Toast"]',
      '[aria-label*="Close alert"]',
    ].forEach(sel => {
      document.querySelectorAll(sel).forEach(el => {
        // Walk up to the dismissible container (typically role=alert's parent)
        const root = el.closest('[role="alert"]') ?? el;
        root.style.display = 'none';
      });
    });
  });
  await p.waitForTimeout(200);
}

function lokiURL(expr) {
  const panes = encodeURIComponent(JSON.stringify({
    abc: { datasource: LOKI_UID,
      queries: [{ refId: 'A', expr, queryType: 'range', datasource: { type: 'loki', uid: LOKI_UID } }],
      range: { from: 'now-30m', to: 'now' } }
  }));
  return `${BASE}/explore?schemaVersion=1&panes=${panes}&orgId=1`;
}

function tempoURL(queryType, extra = {}) {
  const panes = encodeURIComponent(JSON.stringify({
    abc: { datasource: TEMPO_UID,
      queries: [{ refId: 'A', queryType, datasource: { type: 'tempo', uid: TEMPO_UID }, ...extra }],
      range: { from: 'now-30m', to: 'now' } }
  }));
  return `${BASE}/explore?schemaVersion=1&panes=${panes}&orgId=1`;
}

// ── Get a fresh POST /orders trace ID via Tempo API ───────────────────────────
console.log('Finding a POST /orders trace via Tempo API...');
let TRACE_ID = '';
{
  const TEMPO_API = 'http://localhost:3200';
  const url = `${TEMPO_API}/api/search?q=${encodeURIComponent('{name="http post /orders"}')}&limit=5`;
  try {
    const res = await fetch(url);
    const data = await res.json();
    const traces = data.traces || [];
    if (traces.length > 0) TRACE_ID = traces[0].traceID;
  } catch (e) {
    console.warn('Tempo API lookup failed:', e.message);
  }
}
console.log('Trace ID found:', TRACE_ID || '(none)');

// ── 01: Loki — order-service logs ─────────────────────────────────────────────
{
  console.log('01 Loki: order-service logs');
  const p = await newPage();
  await p.goto(lokiURL('{namespace="apps",app="order-service"}'));
  await p.waitForTimeout(5000);
  await hideAlerts(p);
  await p.screenshot({ path: path.join(OUT, '01-loki-order-service-logs.png') });
  console.log('✓ 01');
  await p.context().close();
}

// ── 02: Loki — expanded log row showing traceId field ─────────────────────────
{
  console.log('02 Loki: expanded log row');
  const p = await newPage();
  await p.goto(lokiURL('{namespace="apps",app="order-service"}'));
  await p.waitForTimeout(5000);
  await hideAlerts(p);
  const row = p.locator('[data-testid="logRows"] div div').first();
  if (await row.count() > 0) { await row.click(); await p.waitForTimeout(2000); }
  await p.evaluate(() => window.scrollBy(0, 200));
  await p.waitForTimeout(300);
  await hideAlerts(p);
  await p.screenshot({ path: path.join(OUT, '02-loki-log-row-expanded.png') });
  console.log('✓ 02');
  await p.context().close();
}

// ── 03: Tempo — trace waterfall ────────────────────────────────────────────────
if (TRACE_ID) {
  console.log('03 Tempo: trace waterfall for', TRACE_ID);
  const p = await newPage(1400, 1100);
  await p.goto(tempoURL('traceql', { query: TRACE_ID }));
  await p.waitForTimeout(8000);
  await hideAlerts(p);
  await p.evaluate(() => {
    const el = document.querySelector('.trace-page-content') ||
               [...document.querySelectorAll('h2,h3')].find(e => e.textContent.trim() === 'Trace');
    if (el) el.scrollIntoView({ block: 'start' });
    else window.scrollTo(0, 380);
  });
  await p.waitForTimeout(400);
  await p.screenshot({ path: path.join(OUT, '03-tempo-trace-flamegraph.png') });
  console.log('✓ 03');
  await p.context().close();
}

// ── 04: Tempo — span detail (click span row to open attributes) ────────────────
if (TRACE_ID) {
  console.log('04 Tempo: span detail');
  const p = await newPage(1400, 1100);
  await p.goto(tempoURL('traceql', { query: TRACE_ID }));
  await p.waitForTimeout(9000);
  await hideAlerts(p);

  await p.mouse.click(590, 851);
  console.log('  clicked span row at (590, 851)');
  await p.waitForTimeout(2500);

  await hideAlerts(p);
  await p.evaluate(() => window.scrollTo(0, 380));
  await p.waitForTimeout(300);
  await p.screenshot({ path: path.join(OUT, '04-tempo-span-detail.png') });
  console.log('✓ 04');
  await p.context().close();
}

// ── 05: Tempo Search — POST /orders traces via TraceQL ────────────────────────
{
  console.log('05 Tempo: TraceQL search for POST /orders traces');
  const p = await newPage();
  await p.goto(tempoURL('traceql', { query: '{name="http post /orders"}' }));
  await p.waitForTimeout(7000);
  await hideAlerts(p);
  await p.screenshot({ path: path.join(OUT, '05-tempo-search-traces.png') });
  console.log('✓ 05');
  await p.context().close();
}

// ── 06: Prometheus — service UP metrics in Grafana Explore ────────────────────
{
  console.log('06 Prometheus: up{namespace="apps"} in Grafana Explore');
  const PROM_UID = 'prometheus';
  const panes = encodeURIComponent(JSON.stringify({
    abc: {
      datasource: PROM_UID,
      queries: [{
        refId: 'A',
        expr: 'up{kubernetes_namespace="apps"}',
        datasource: { type: 'prometheus', uid: PROM_UID },
        instant: true,
      }],
      range: { from: 'now-5m', to: 'now' },
    }
  }));
  const p = await newPage();
  await p.goto(`${BASE}/explore?schemaVersion=1&panes=${panes}&orgId=1`);
  await p.waitForTimeout(6000);
  await hideAlerts(p);
  await p.screenshot({ path: path.join(OUT, '06-prometheus-targets.png') });
  console.log('✓ 06');
  await p.context().close();
}

await browser.close();
console.log('\nAll screenshots saved to', OUT);
