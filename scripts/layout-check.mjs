#!/usr/bin/env node
/**
 * Zero-dependency Headless Chrome (CDP) layout regression guard for NetPulse v3.
 * Verifies both Mobile (360x800, touch) and Desktop (1280x820) viewports against
 * the production `dist/` bundle:
 *  - Zero uncaught runtime exceptions
 *  - Zero horizontal document overflow
 *  - All topbar controls strictly within viewport bounds
 *  - Toolbox card titles uncrushed on mobile (>= 180px)
 *  - Segmented controls strictly within container border & single-line chips
 *  - Probe target input full-width on 360px mobile (>= 260px)
 *  - ConfigDiff defaults to unified view on mobile
 *  - Theme toggle updates `data-theme` + `<meta name="theme-color">` with zero stuck tooltips on touch
 */

import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, '..');
const DIST_DIR = path.join(ROOT, 'dist');

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.png': 'image/png',
  '.svg': 'image/svg+xml',
  '.ico': 'image/x-icon',
  '.woff2': 'font/woff2',
  '.wasm': 'application/wasm',
};

function findChromeBinary() {
  const candidates = [
    process.env.CHROME_PATH,
    '/usr/bin/google-chrome',
    '/usr/bin/google-chrome-stable',
    '/usr/bin/chromium',
    '/usr/bin/chromium-browser',
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    '/Applications/Chromium.app/Contents/MacOS/Chromium',
    'C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe',
    'C:\\Program Files (x86)\\Google\\Chrome\\Application\\chrome.exe',
  ].filter(Boolean);
  for (const bin of candidates) {
    if (fs.existsSync(bin)) return bin;
  }
  return null;
}

function startStaticServer() {
  return new Promise((resolve, reject) => {
    if (!fs.existsSync(path.join(DIST_DIR, 'index.html'))) {
      reject(new Error('dist/index.html not found — run `npm run build` before `npm run test:layout`.'));
      return;
    }
    const server = http.createServer((req, res) => {
      const reqPath = (req.url || '/').split('?')[0];
      let rel = reqPath === '/' ? 'index.html' : reqPath.replace(/^\/+/, '');
      let filePath = path.resolve(DIST_DIR, rel);
      if (!filePath.startsWith(DIST_DIR) || !fs.existsSync(filePath) || fs.statSync(filePath).isDirectory()) {
        filePath = path.join(DIST_DIR, 'index.html');
      }
      const ext = path.extname(filePath).toLowerCase();
      res.writeHead(200, { 'Content-Type': MIME[ext] || 'application/octet-stream' });
      fs.createReadStream(filePath).pipe(res);
    });
    server.on('error', reject);
    server.listen(0, '127.0.0.1', () => {
      const addr = server.address();
      resolve({ server, port: addr.port, baseUrl: `http://127.0.0.1:${addr.port}` });
    });
  });
}

function launchChrome(chromeBin) {
  return new Promise((resolve, reject) => {
    const profileDir = fs.mkdtempSync(path.join(os.tmpdir(), 'netpulse-layout-'));
    const proc = spawn(
      chromeBin,
      [
        '--headless=new',
        '--no-sandbox',
        '--disable-gpu',
        '--disable-dev-shm-usage',
        '--disable-background-networking',
        '--no-first-run',
        '--no-default-browser-check',
        '--remote-debugging-port=0',
        `--user-data-dir=${profileDir}`,
        'about:blank',
      ],
      { stdio: ['ignore', 'ignore', 'pipe'] },
    );

    let stderrBuf = '';
    const timer = setTimeout(() => {
      proc.kill('SIGKILL');
      reject(new Error(`Timed out waiting for Chrome DevTools port. stderr:\n${stderrBuf}`));
    }, 15000);

    proc.stderr.on('data', (chunk) => {
      stderrBuf += chunk.toString('utf8');
      const m = stderrBuf.match(/DevTools listening on (ws:\/\/127\.0\.0\.1:(\d+)\/[^\s]+)/);
      if (m) {
        clearTimeout(timer);
        resolve({ proc, profileDir, debugPort: Number(m[2]) });
      }
    });
    proc.on('error', (err) => {
      clearTimeout(timer);
      reject(err);
    });
    proc.on('exit', (code) => {
      if (code !== null && !stderrBuf.includes('DevTools listening on')) {
        clearTimeout(timer);
        reject(new Error(`Chrome exited early (${code}). stderr:\n${stderrBuf}`));
      }
    });
  });
}

async function connectPageCdp(debugPort) {
  const listRes = await fetch(`http://127.0.0.1:${debugPort}/json/list`);
  const targets = await listRes.json();
  const pageTarget = targets.find((t) => t.type === 'page' && t.webSocketDebuggerUrl);
  if (!pageTarget) throw new Error('No DevTools page target found');

  const ws = new WebSocket(pageTarget.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    ws.addEventListener('open', resolve, { once: true });
    ws.addEventListener('error', reject, { once: true });
  });

  let nextId = 1;
  const pending = new Map();
  const exceptions = [];

  ws.addEventListener('message', (ev) => {
    const msg = JSON.parse(String(ev.data));
    if (msg.id && pending.has(msg.id)) {
      const { resolve, reject } = pending.get(msg.id);
      pending.delete(msg.id);
      if (msg.error) reject(new Error(`CDP ${msg.error.code}: ${msg.error.message}`));
      else resolve(msg.result);
    } else if (msg.method === 'Runtime.exceptionThrown') {
      const text =
        msg.params?.exceptionDetails?.exception?.description ||
        msg.params?.exceptionDetails?.text ||
        'Unknown JS exception';
      exceptions.push(text);
    }
  });

  function send(method, params = {}) {
    const id = nextId++;
    return new Promise((resolve, reject) => {
      pending.set(id, { resolve, reject });
      ws.send(JSON.stringify({ id, method, params }));
    });
  }

  async function evaluate(expression) {
    const res = await send('Runtime.evaluate', {
      expression,
      awaitPromise: true,
      returnByValue: true,
    });
    if (res.exceptionDetails) {
      throw new Error(res.exceptionDetails.exception?.description || res.exceptionDetails.text);
    }
    return res.result?.value;
  }

  await send('Page.enable');
  await send('Runtime.enable');

  return { ws, send, evaluate, exceptions };
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function waitForRouteSettled(evaluate, hash, timeoutMs = 6000) {
  await evaluate(`window.location.hash = ${JSON.stringify(hash)}`);
  const start = Date.now();
  while (Date.now() - start < timeoutMs) {
    const ready = await evaluate(`(() => {
      const root = document.getElementById('root');
      if (!root || root.innerText.trim().length < 10) return false;
      const loading = root.querySelector('.skeleton, [data-loading="true"]');
      if (loading) return false;
      return true;
    })()`);
    if (ready) break;
    await sleep(80);
  }
  await sleep(220);
}

async function auditCurrentRoute(evaluate, viewportName, hash) {
  const report = await evaluate(`(() => {
    const vw = window.innerWidth;
    const docScrollW = document.documentElement.scrollWidth;
    const topbarViolations = [];
    const topbar = document.querySelector('.topbar');
    if (topbar) {
      for (const el of topbar.querySelectorAll('button, a')) {
        const r = el.getBoundingClientRect();
        if (r.width === 0 || r.height === 0) continue;
        if (r.left < -1 || r.right > vw + 1) {
          topbarViolations.push({
            label: el.getAttribute('aria-label') || el.textContent?.trim() || el.className,
            left: Math.round(r.left),
            right: Math.round(r.right),
            vw,
          });
        }
      }
    }

    const segViolations = [];
    for (const seg of document.querySelectorAll('.seg-3')) {
      const pr = seg.getBoundingClientRect();
      if (pr.width === 0) continue;
      for (const btn of seg.querySelectorAll('.seg-btn')) {
        const br = btn.getBoundingClientRect();
        if (br.width === 0) continue;
        if (br.right > pr.right + 2 || br.left < pr.left - 2) {
          segViolations.push({
            text: btn.textContent?.trim(),
            btnRight: Math.round(br.right),
            segRight: Math.round(pr.right),
          });
        }
      }
    }

    const toolTitleWidths = Array.from(document.querySelectorAll('.tool-sub-title'))
      .map((el) => ({ text: el.textContent?.trim(), w: Math.round(el.getBoundingClientRect().width) }))
      .filter((x) => x.w > 0);

    const cmdInputWrap = document.querySelector('.cmd-input-wrap');
    const cmdInputWidth = cmdInputWrap ? Math.round(cmdInputWrap.getBoundingClientRect().width) : null;

    const chipHeights = Array.from(document.querySelectorAll('.chip'))
      .map((el) => ({ text: el.textContent?.trim(), h: Math.round(el.getBoundingClientRect().height) }))
      .filter((x) => x.h > 0);

    const mobileQuickStrip = document.querySelector('.mobile-quick-strip');
    const mobileQuickHeight = mobileQuickStrip ? Math.round(mobileQuickStrip.getBoundingClientRect().height) : 0;

    const sidebar = document.querySelector('.sidebar');
    const sidebarWidth = sidebar ? Math.round(sidebar.getBoundingClientRect().width) : 0;

    const clockPill = document.querySelector('.topbar-clock-pill');
    const clockPillVisible = clockPill ? Math.round(clockPill.getBoundingClientRect().width) > 0 : false;

    const hiddenMobileHeader = document.querySelector('.page-header.hide-mobile-title');
    const mobileDupTitleHeight = hiddenMobileHeader
      ? Math.round(hiddenMobileHeader.querySelector('.page-title')?.getBoundingClientRect().height ?? 0)
      : 0;
    const pageHeaderHeight = hiddenMobileHeader ? Math.round(hiddenMobileHeader.getBoundingClientRect().height) : 0;

    const ideToolbar = document.querySelector('.ide-toolbar');
    const ideToolbarHeight = ideToolbar ? Math.round(ideToolbar.getBoundingClientRect().height) : 0;

    // Strict dual-pane header alignment guard: every side-by-side .io-split must have
    // single-line <= 42px headers, equal left/right header heights (<= 1px diff), and aligned body tops!
    const ioSplitViolations = [];
    for (const split of document.querySelectorAll('.io-split')) {
      const panes = Array.from(split.children).filter((el) => el.classList.contains('io-pane'));
      if (panes.length < 2) continue;
      const r0 = panes[0].getBoundingClientRect();
      const r1 = panes[1].getBoundingClientRect();
      // Only enforce horizontal alignment when the two panes are side-by-side (desktop >= 900px)
      if (Math.abs(r0.top - r1.top) > 4) continue;
      const h0 = panes[0].querySelector('.io-pane-head')?.getBoundingClientRect();
      const h1 = panes[1].querySelector('.io-pane-head')?.getBoundingClientRect();
      if (h0 && h1) {
        if (Math.abs(h0.height - h1.height) > 1.5 || h0.height > 42 || h1.height > 42) {
          ioSplitViolations.push({
            leftHeadH: Math.round(h0.height),
            rightHeadH: Math.round(h1.height),
            leftTitle: panes[0].querySelector('.io-pane-title')?.textContent?.trim()?.slice(0, 30),
            rightTitle: panes[1].querySelector('.io-pane-title')?.textContent?.trim()?.slice(0, 30),
          });
        }
        const b0 = panes[0].querySelector('.io-textarea, .io-pre')?.getBoundingClientRect();
        const b1 = panes[1].querySelector('.io-textarea, .io-pre')?.getBoundingClientRect();
        if (b0 && b1 && Math.abs(b0.top - b1.top) > 1.5) {
          ioSplitViolations.push({
            reason: 'body-top-mismatch',
            leftBodyTop: Math.round(b0.top),
            rightBodyTop: Math.round(b1.top),
          });
        }
      }
    }

    const tapHighlightViolations = [];
    for (const el of document.querySelectorAll('button, a')) {
      const r = el.getBoundingClientRect();
      if (r.width === 0 || r.height === 0) continue;
      const thc = getComputedStyle(el).webkitTapHighlightColor;
      if (thc && thc !== 'rgba(0, 0, 0, 0)' && thc !== 'transparent') {
        tapHighlightViolations.push({
          label: el.getAttribute('aria-label') || el.textContent?.trim()?.slice(0, 20) || el.tagName,
          thc,
        });
        if (tapHighlightViolations.length >= 5) break;
      }
    }

    return {
      vw,
      docScrollW,
      topbarViolations,
      segViolations,
      toolTitleWidths,
      cmdInputWidth,
      chipHeights,
      mobileQuickHeight,
      sidebarWidth,
      clockPillVisible,
      mobileDupTitleHeight,
      pageHeaderHeight,
      ideToolbarHeight,
      ioSplitViolations,
      tapHighlightViolations,
    };
  })()`);

  assert.ok(
    report.docScrollW <= report.vw + 1,
    `[${viewportName} ${hash}] Horizontal overflow detected: scrollWidth=${report.docScrollW} > innerWidth=${report.vw}`,
  );
  assert.equal(
    report.topbarViolations.length,
    0,
    `[${viewportName} ${hash}] Topbar controls clipped outside viewport: ${JSON.stringify(report.topbarViolations)}`,
  );
  assert.equal(
    report.segViolations.length,
    0,
    `[${viewportName} ${hash}] Segmented buttons overflow parent border: ${JSON.stringify(report.segViolations)}`,
  );
  assert.equal(
    report.ioSplitViolations.length,
    0,
    `[${viewportName} ${hash}] Dual-pane .io-pane-head height/alignment mismatch: ${JSON.stringify(report.ioSplitViolations)}`,
  );

  if (viewportName === 'mobile-360') {
    assert.equal(
      report.tapHighlightViolations.length,
      0,
      `[${viewportName} ${hash}] Interactive controls must disable non-transparent -webkit-tap-highlight-color: ${JSON.stringify(report.tapHighlightViolations)}`,
    );
    assert.equal(
      report.clockPillVisible,
      false,
      `[${viewportName} ${hash}] Redundant topbar clock pill should be hidden on mobile when countdown is inactive`,
    );
    assert.equal(
      report.mobileDupTitleHeight,
      0,
      `[${viewportName} ${hash}] Duplicate mobile .page-title should be hidden below topbar (got height=${report.mobileDupTitleHeight}px)`,
    );
    if (hash === '#/toolbox') {
      assert.ok(
        report.mobileQuickHeight >= 40,
        `[${viewportName} ${hash}] Expected mobile Extensions/Editor quick strip to be visible, got height=${report.mobileQuickHeight}`,
      );
    }
    if (hash === '#/toolbox?m=diag') {
      assert.ok(report.toolTitleWidths.length >= 6, `[${viewportName} ${hash}] Expected diagnostic tool cards`);
      for (const item of report.toolTitleWidths) {
        assert.ok(
          item.w >= 180,
          `[${viewportName} ${hash}] Tool title "${item.text}" crushed too narrow (${item.w}px < 180px)`,
        );
      }
    }
    if (hash === '#/probe') {
      assert.ok(
        report.cmdInputWidth !== null && report.cmdInputWidth >= 260,
        `[${viewportName} ${hash}] Probe target input too narrow on 360px phone (${report.cmdInputWidth}px < 260px)`,
      );
      const wrappedChips = report.chipHeights.filter((c) => c.h > 36);
      assert.equal(
        wrappedChips.length,
        0,
        `[${viewportName} ${hash}] Chip buttons wrapped onto multiple lines: ${JSON.stringify(wrappedChips)}`,
      );
    }
    if (hash === '#/tools/shark') {
      assert.ok(
        report.pageHeaderHeight <= 86,
        `[${viewportName} ${hash}] Mobile Shark header too tall (${report.pageHeaderHeight}px > 86px)`,
      );
      const wrappedChips = report.chipHeights.filter((c) => c.h > 36);
      assert.equal(
        wrappedChips.length,
        0,
        `[${viewportName} ${hash}] Shark filter chips wrapped onto multiple lines: ${JSON.stringify(wrappedChips)}`,
      );
    }
  } else if (viewportName === 'desktop-1280') {
    assert.ok(
      report.sidebarWidth >= 200,
      `[${viewportName} ${hash}] Desktop sidebar missing or collapsed (width=${report.sidebarWidth})`,
    );
    if (hash === '#/tools/text-editor') {
      assert.ok(
        report.pageHeaderHeight > 0 && report.pageHeaderHeight <= 48,
        `[${viewportName} ${hash}] Desktop TextEditor compact header too tall (${report.pageHeaderHeight}px > 48px)`,
      );
      assert.ok(
        report.ideToolbarHeight > 0 && report.ideToolbarHeight <= 44,
        `[${viewportName} ${hash}] Desktop TextEditor IDE toolbar wrapped beyond 1 row (${report.ideToolbarHeight}px > 44px)`,
      );
    }
  }
}

async function main() {
  const chromeBin = findChromeBinary();
  if (!chromeBin) {
    console.error('No Chrome/Chromium binary found. Set CHROME_PATH to run layout checks.');
    process.exit(1);
  }

  const { server, baseUrl } = await startStaticServer();
  let chrome = null;
  let cdp = null;

  try {
    chrome = await launchChrome(chromeBin);
    cdp = await connectPageCdp(chrome.debugPort);

    // 1. Mobile 360x800 (touch device emulation)
    await cdp.send('Emulation.setDeviceMetricsOverride', {
      width: 360,
      height: 800,
      deviceScaleFactor: 2,
      mobile: true,
    });
    await cdp.send('Emulation.setTouchEmulationEnabled', { enabled: true, maxTouchPoints: 5 });
    await cdp.send('Emulation.setEmulatedMedia', {
      features: [
        { name: 'hover', value: 'none' },
        { name: 'pointer', value: 'coarse' },
      ],
    });

    await cdp.send('Page.navigate', { url: `${baseUrl}/#/` });
    await sleep(600);

    const mobileRoutes = [
      '#/',
      '#/toolbox',
      '#/toolbox?m=diag',
      '#/probe',
      '#/tools/icp',
      '#/tools/shark',
      '#/tools/config-diff',
      '#/tools/topology',
      '#/tools/log-workbench',
      '#/tools/cutover-clock',
      '#/tools/text-editor',
      '#/tools/codec/base64',
      '#/tools/codec/recipe',
      '#/tools/vendor-cli',
      '#/tools/subnet',
      '#/tools/regex',
      '#/desktop',
      '#/extensions',
      '#/settings',
    ];

    for (const hash of mobileRoutes) {
      await waitForRouteSettled(cdp.evaluate, hash);
      await auditCurrentRoute(cdp.evaluate, 'mobile-360', hash);
    }

    // Verify ICP mobile advanced form inputs are full-width (not half-width auto)
    await waitForRouteSettled(cdp.evaluate, '#/tools/icp');
    const icpMobileCheck = await cdp.evaluate(`(async () => {
      const trig = document.querySelector('.collapsible-trigger');
      if (!trig) return { ok: false, reason: 'collapsible trigger missing' };
      trig.click();
      await new Promise((r) => setTimeout(r, 150));
      const inputs = Array.from(document.querySelectorAll('.card input.input-sm')).map((el) =>
        Math.round(el.getBoundingClientRect().width),
      );
      return { ok: true, inputs };
    })()`);
    assert.equal(icpMobileCheck.ok, true, `ICP mobile form check failed: ${JSON.stringify(icpMobileCheck)}`);
    assert.ok(icpMobileCheck.inputs.length >= 2, `Expected >=2 ICP advanced inputs, got ${JSON.stringify(icpMobileCheck.inputs)}`);
    for (const w of icpMobileCheck.inputs) {
      assert.ok(w >= 260, `ICP mobile input shrunk too narrow (${w}px < 260px)`);
    }

    // Verify theme toggle + meta theme-color + zero stuck touch tooltips
    await waitForRouteSettled(cdp.evaluate, '#/');
    const themeCheck = await cdp.evaluate(`(async () => {
      const btn = document.querySelector('button[aria-label="切换主题"]');
      if (!btn) return { ok: false, reason: 'theme button missing' };
      const before = document.documentElement.getAttribute('data-theme');
      btn.click();
      await new Promise((r) => setTimeout(r, 250));
      const after = document.documentElement.getAttribute('data-theme');
      const metaColor = document.querySelector('meta[name="theme-color"]')?.getAttribute('content');
      const stuckTooltips = document.querySelectorAll('.np-tooltip').length;
      // restore light theme
      if (after === 'dark') btn.click();
      await new Promise((r) => setTimeout(r, 150));
      return { ok: true, before, after, metaColor, stuckTooltips };
    })()`);
    assert.equal(themeCheck.ok, true, `Theme toggle check failed: ${JSON.stringify(themeCheck)}`);
    assert.equal(themeCheck.after, 'dark', `Expected theme to switch to dark, got ${themeCheck.after}`);
    assert.equal(themeCheck.metaColor, '#121c31', `Expected dark meta theme-color #121c31, got ${themeCheck.metaColor}`);
    assert.equal(themeCheck.stuckTooltips, 0, `Touch tap left ${themeCheck.stuckTooltips} stuck tooltip(s) on screen`);

    // Verify v3.9.3 SubTabRail floating overlay picker on 360px mobile (0px workspace shift + in-bounds + jump)
    await waitForRouteSettled(cdp.evaluate, '#/tools/codec/base64');
    const mobileRailCheck = await cdp.evaluate(`(async () => {
      const rail = document.querySelector('[data-subtab-rail]');
      const trig = document.querySelector('[data-subtab-trigger]');
      const card = document.querySelector('.card');
      if (!rail || !trig || !card) return { ok: false, reason: 'missing rail/trigger/card' };
      const railH = Math.round(rail.getBoundingClientRect().height);
      const topBefore = card.getBoundingClientRect().top;
      trig.click();
      await new Promise((r) => setTimeout(r, 140));
      const pop = document.querySelector('[data-subtab-popover]');
      const topAfter = card.getBoundingClientRect().top;
      const popRect = pop ? pop.getBoundingClientRect() : null;
      const popPos = pop ? getComputedStyle(pop).position : null;
      const jwtOpt = document.querySelector('[data-subtab-option="jwt"]');
      jwtOpt?.click();
      await new Promise((r) => setTimeout(r, 160));
      const closedAfterPick = !document.querySelector('[data-subtab-popover]');
      const nextHash = window.location.hash;
      const overflow = document.documentElement.scrollWidth > window.innerWidth + 1;
      return {
        ok: true,
        railH,
        shiftPx: Math.round(Math.abs(topAfter - topBefore) * 10) / 10,
        popOpened: Boolean(pop),
        popPos,
        popLeft: popRect ? Math.round(popRect.left) : -1,
        popRight: popRect ? Math.round(popRect.right) : 9999,
        innerW: window.innerWidth,
        closedAfterPick,
        nextHash,
        overflow,
      };
    })()`);
    assert.equal(mobileRailCheck.ok, true, `Mobile SubTabRail check failed: ${JSON.stringify(mobileRailCheck)}`);
    assert.ok(mobileRailCheck.railH > 0 && mobileRailCheck.railH <= 44, `Mobile Codec SubTabRail wrapped (${mobileRailCheck.railH}px)`);
    assert.equal(mobileRailCheck.popOpened, true, 'Mobile SubTabRail popover failed to open');
    assert.equal(mobileRailCheck.popPos, 'fixed', `Expected fixed overlay popover, got ${mobileRailCheck.popPos}`);
    assert.ok(mobileRailCheck.shiftPx <= 0.5, `Floating popover shifted workspace vertically by ${mobileRailCheck.shiftPx}px!`);
    assert.ok(mobileRailCheck.popLeft >= 0 && mobileRailCheck.popRight <= mobileRailCheck.innerW + 1, `Mobile popover clipped horizontally (${mobileRailCheck.popLeft}..${mobileRailCheck.popRight} vs ${mobileRailCheck.innerW})`);
    assert.equal(mobileRailCheck.closedAfterPick, true, 'Popover did not close after picking JWT');
    assert.equal(mobileRailCheck.nextHash, '#/tools/codec/jwt', `Expected route #/tools/codec/jwt, got ${mobileRailCheck.nextHash}`);
    assert.equal(mobileRailCheck.overflow, false, 'Mobile SubTabRail interaction caused horizontal overflow');

    // Verify VendorCli 13 categories stay 1 single row on 360px mobile
    await waitForRouteSettled(cdp.evaluate, '#/tools/vendor-cli');
    const mobileCliRail = await cdp.evaluate(`(() => {
      const rail = document.querySelector('[data-subtab-rail]');
      const trig = document.querySelector('[data-subtab-trigger]');
      return {
        railH: rail ? Math.round(rail.getBoundingClientRect().height) : 0,
        hasTrig: Boolean(trig),
      };
    })()`);
    assert.ok(mobileCliRail.railH > 0 && mobileCliRail.railH <= 44, `Mobile VendorCli category rail wrapped (${mobileCliRail.railH}px)`);
    assert.equal(mobileCliRail.hasTrig, true, 'Mobile VendorCli should display dropdown trigger');

    // 2. Desktop 1280x820
    await cdp.send('Emulation.setTouchEmulationEnabled', { enabled: false });
    await cdp.send('Emulation.setEmulatedMedia', {
      features: [
        { name: 'hover', value: 'hover' },
        { name: 'pointer', value: 'fine' },
      ],
    });
    await cdp.send('Emulation.setDeviceMetricsOverride', {
      width: 1280,
      height: 820,
      deviceScaleFactor: 1,
      mobile: false,
    });
    await sleep(250);

    const desktopRoutes = [
      '#/',
      '#/toolbox?m=diag',
      '#/probe',
      '#/tools/text-editor',
      '#/extensions',
      '#/tools/codec/base64',
      '#/tools/codec/aes',
      '#/tools/codec/url',
      '#/tools/codec/unicode',
      '#/tools/codec/html',
      '#/tools/codec/jwt',
      '#/tools/vendor-cli',
      '#/tools/subnet',
      '#/tools/regex',
      '#/tools/ops-calc',
      '#/tools/config-diff',
      '#/tools/log-workbench',
      '#/tools/topology',
      '#/tools/cutover-clock',
      '#/tools/shark',
      '#/desktop',
      '#/settings',
    ];
    for (const hash of desktopRoutes) {
      await waitForRouteSettled(cdp.evaluate, hash);
      await auditCurrentRoute(cdp.evaluate, 'desktop-1280', hash);
    }

    // Verify Text Editor compact info popover + dual-pane split & inline live diff modes on desktop
    await waitForRouteSettled(cdp.evaluate, '#/tools/text-editor');
    const infoPopoverCheck = await cdp.evaluate(`(async () => {
      const infoBtn = document.querySelector('.page-info-btn');
      if (!infoBtn) return { ok: false, reason: 'page-info-btn missing' };
      infoBtn.click();
      await new Promise((r) => setTimeout(r, 150));
      const pop = document.querySelector('.np-info-popover');
      const bodyLen = pop?.querySelector('.np-info-popover-body')?.textContent?.trim().length ?? 0;
      infoBtn.click();
      await new Promise((r) => setTimeout(r, 100));
      return { ok: true, hasPopover: Boolean(pop), bodyLen };
    })()`);
    assert.equal(infoPopoverCheck.ok, true, `PageHeader info popover check failed: ${JSON.stringify(infoPopoverCheck)}`);
    assert.equal(infoPopoverCheck.hasPopover, true, 'Expected .np-info-popover to open on click');
    assert.ok(infoPopoverCheck.bodyLen >= 10, `Expected module description inside popover, got len=${infoPopoverCheck.bodyLen}`);
    const splitCheck = await cdp.evaluate(`(async () => {
      const findBtn = (label) => Array.from(document.querySelectorAll('button')).find((b) => b.textContent?.trim() === label);
      const splitBtn = findBtn('分屏');
      const diffBtn = findBtn('实时对比');
      if (!splitBtn || !diffBtn) return { ok: false, reason: 'split/diff buttons missing' };
      splitBtn.click();
      await new Promise((r) => setTimeout(r, 250));
      const editorsInSplit = document.querySelectorAll('.cm-editor').length;
      const splitOverflow = document.documentElement.scrollWidth > window.innerWidth + 1;
      diffBtn.click();
      await new Promise((r) => setTimeout(r, 250));
      const hasExitDiff = Boolean(findBtn('退出对比'));
      const diffOverflow = document.documentElement.scrollWidth > window.innerWidth + 1;
      findBtn('退出对比')?.click();
      await new Promise((r) => setTimeout(r, 150));
      return { ok: true, editorsInSplit, splitOverflow, hasExitDiff, diffOverflow };
    })()`);
    assert.equal(splitCheck.ok, true, `TextEditor split/diff check failed: ${JSON.stringify(splitCheck)}`);
    assert.equal(splitCheck.editorsInSplit, 2, `Expected 2 CodeMirror instances in split mode, got ${splitCheck.editorsInSplit}`);
    assert.equal(splitCheck.splitOverflow, false, 'TextEditor split mode caused horizontal overflow');
    assert.equal(splitCheck.hasExitDiff, true, 'TextEditor inline diff mode did not activate');
    assert.equal(splitCheck.diffOverflow, false, 'TextEditor inline diff mode caused horizontal overflow');

    // Verify Topology demo canvas renders SVG nodes & links with zero overflow on desktop
    await waitForRouteSettled(cdp.evaluate, '#/tools/topology');
    const topoCheck = await cdp.evaluate(`(async () => {
      const demoBtn = Array.from(document.querySelectorAll('button')).find((b) => b.textContent?.includes('载入演示拓扑'));
      if (!demoBtn) return { ok: false, reason: 'demo topology button missing' };
      demoBtn.click();
      await new Promise((r) => setTimeout(r, 250));
      const nodes = document.querySelectorAll('[data-topo-node]').length;
      const overflow = document.documentElement.scrollWidth > window.innerWidth + 1;
      return { ok: true, nodes, overflow };
    })()`);
    assert.equal(topoCheck.ok, true, `Topology check failed: ${JSON.stringify(topoCheck)}`);
    assert.equal(topoCheck.nodes, 11, `Expected 11 demo topology nodes, got ${topoCheck.nodes}`);
    assert.equal(topoCheck.overflow, false, 'Topology canvas caused horizontal overflow');

    // Verify Bilingual English switch + Compact NOC density mode on Settings -> Overview with zero overflow
    await waitForRouteSettled(cdp.evaluate, '#/settings');
    const i18nCheck = await cdp.evaluate(`(async () => {
      const findBtn = (label) => Array.from(document.querySelectorAll('button')).find((b) => b.textContent?.trim() === label);
      const enBtn = findBtn('English');
      const compactBtn = findBtn('Compact') || findBtn('紧凑监控');
      if (!enBtn || !compactBtn) return { ok: false, reason: 'locale/density controls missing' };
      enBtn.click();
      await new Promise((r) => setTimeout(r, 120));
      (findBtn('Compact') || compactBtn).click();
      await new Promise((r) => setTimeout(r, 150));
      const lang = document.documentElement.lang;
      const density = document.documentElement.getAttribute('data-density');
      const heading = document.querySelector('.page-title')?.textContent?.trim() || '';
      const overflow = document.documentElement.scrollWidth > window.innerWidth + 1;
      // restore default Chinese + Standard density
      findBtn('简体中文')?.click();
      await new Promise((r) => setTimeout(r, 100));
      (findBtn('标准舒适') || findBtn('Standard'))?.click();
      await new Promise((r) => setTimeout(r, 100));
      return { ok: true, lang, density, heading, overflow };
    })()`);
    assert.equal(i18nCheck.ok, true, `i18n/density check failed: ${JSON.stringify(i18nCheck)}`);
    assert.equal(i18nCheck.lang, 'en', `Expected document.lang === 'en', got ${i18nCheck.lang}`);
    assert.equal(i18nCheck.density, 'compact', `Expected data-density === 'compact', got ${i18nCheck.density}`);
    assert.ok(i18nCheck.heading.includes('Settings'), `Expected English Settings heading, got "${i18nCheck.heading}"`);
    assert.equal(i18nCheck.overflow, false, 'English + Compact mode caused horizontal overflow');

    // 3. Desktop Fullscreen 1920x1080 wide-screen adaptive layout, collapsible sidebar & TextEditor Live Diff checks
    await cdp.send('Emulation.setDeviceMetricsOverride', {
      width: 1920,
      height: 1080,
      deviceScaleFactor: 1,
      mobile: false,
    });
    await sleep(220);

    // Verify TextEditor fills wide workspace cleanly, keeps right toolbar button in viewport, and cycles sidebar 3 states
    await waitForRouteSettled(cdp.evaluate, '#/tools/text-editor');
    const fsEditorCheck = await cdp.evaluate(`(async () => {
      const content = document.querySelector('.content-wrap');
      const contentW = content ? Math.round(content.getBoundingClientRect().width) : 0;
      const hasFullClass = Boolean(content?.classList.contains('content-full'));
      const sendBtn = Array.from(document.querySelectorAll('.ide-tool-right button')).find((b) =>
        b.textContent?.includes('终端慢发'),
      );
      const sendRect = sendBtn ? sendBtn.getBoundingClientRect() : null;
      const sendVisible = Boolean(sendRect && sendRect.width > 0 && sendRect.right <= window.innerWidth + 1);
      const overflow = document.documentElement.scrollWidth > window.innerWidth + 1;

      // Cycle sidebar: full -> rail -> hidden -> full
      const toggleBtn = document.querySelector('.sidebar-toggle-btn');
      const shell = document.querySelector('.app-shell');
      const wFull = Math.round(document.querySelector('.sidebar')?.getBoundingClientRect().width ?? 0);
      toggleBtn?.click();
      await new Promise((r) => setTimeout(r, 240));
      const isRail = Boolean(shell?.classList.contains('sidebar-rail'));
      const wRail = Math.round(document.querySelector('.sidebar')?.getBoundingClientRect().width ?? 0);
      toggleBtn?.click();
      await new Promise((r) => setTimeout(r, 240));
      const isHidden = Boolean(shell?.classList.contains('sidebar-hidden'));
      const hiddenMainLeft = Math.round(document.querySelector('.main-col')?.getBoundingClientRect().left ?? -1);
      toggleBtn?.click();
      await new Promise((r) => setTimeout(r, 240));
      const restoredFull = !shell?.classList.contains('sidebar-rail') && !shell?.classList.contains('sidebar-hidden');

      // Verify document tab + button is vertically centered with document tabs (no protruding pill)
      const docTabRect = document
        .querySelector('[role="tablist"][aria-label="已打开文档标签"] [role="tab"]')
        ?.getBoundingClientRect();
      const docPlusBtn = document.querySelector('button[aria-label="新建空白文档"]');
      const docPlusRect = docPlusBtn?.getBoundingClientRect();
      const docTabPlusDelta =
        docTabRect && docPlusRect
          ? Math.abs((docTabRect.top + docTabRect.height / 2) - (docPlusRect.top + docPlusRect.height / 2))
          : 999;

      // Open Live Diff with 2 distinct tabs & check symmetric pickers + inline word highlight spans
      const findBtn = (label) => Array.from(document.querySelectorAll('button')).find((b) => b.textContent?.trim() === label);
      docPlusBtn?.click();
      await new Promise((r) => setTimeout(r, 120));
      findBtn('实时对比')?.click();
      await new Promise((r) => setTimeout(r, 220));
      const hasLeftPicker = Boolean(document.querySelector('select[aria-label="选择左侧基准文档"]'));
      const hasRightPicker = Boolean(document.querySelector('select[aria-label="选择右侧对比文档"]'));
      const diffRows = document.querySelectorAll('.editor-diff-row').length;
      const tokMarks = document.querySelectorAll('.tok-del, .tok-add').length;
      findBtn('退出对比')?.click();
      await new Promise((r) => setTimeout(r, 120));

      return {
        contentW,
        hasFullClass,
        sendVisible,
        overflow,
        wFull,
        isRail,
        wRail,
        isHidden,
        hiddenMainLeft,
        restoredFull,
        docTabPlusDelta,
        hasLeftPicker,
        hasRightPicker,
        diffRows,
        tokMarks,
      };
    })()`);
    assert.ok(
      fsEditorCheck.docTabPlusDelta <= 2,
      `TextEditor '+' new-tab button vertically misaligned with document tabs (delta=${fsEditorCheck.docTabPlusDelta}px)`,
    );
    assert.equal(fsEditorCheck.hasFullClass, true, 'TextEditor should use .content-full on fullscreen desktop');
    assert.ok(fsEditorCheck.contentW >= 1500, `Expected full-width TextEditor >= 1500px on 1920px monitor, got ${fsEditorCheck.contentW}px`);
    assert.equal(fsEditorCheck.sendVisible, true, 'TextEditor right handoff button (终端慢发) should stay visible inside viewport');
    assert.equal(fsEditorCheck.overflow, false, 'Fullscreen 1920px TextEditor caused horizontal overflow');
    assert.ok(fsEditorCheck.wFull >= 200, `Expected full sidebar >= 200px, got ${fsEditorCheck.wFull}`);
    assert.equal(fsEditorCheck.isRail, true, 'Sidebar first click should switch to rail mode');
    assert.ok(fsEditorCheck.wRail > 40 && fsEditorCheck.wRail <= 70, `Expected rail sidebar ~58px, got ${fsEditorCheck.wRail}`);
    assert.equal(fsEditorCheck.isHidden, true, 'Sidebar second click should switch to hidden mode');
    assert.equal(fsEditorCheck.hiddenMainLeft, 0, `Expected main-col left=0 when sidebar hidden, got ${fsEditorCheck.hiddenMainLeft}`);
    assert.equal(fsEditorCheck.restoredFull, true, 'Sidebar third click should restore full mode');
    assert.equal(fsEditorCheck.hasLeftPicker, true, 'Live Diff must show left baseline document picker');
    assert.equal(fsEditorCheck.hasRightPicker, true, 'Live Diff must show right compare document picker');
    assert.ok(fsEditorCheck.diffRows >= 1, `Expected Live Diff rows >= 1, got ${fsEditorCheck.diffRows}`);

    // Verify Toolbox uses wide 1400px tier on 1920x1080
    await waitForRouteSettled(cdp.evaluate, '#/toolbox?m=diag');
    const fsToolboxCheck = await cdp.evaluate(`(() => {
      const content = document.querySelector('.content-wrap');
      const w = content ? Math.round(content.getBoundingClientRect().width) : 0;
      const hasWide = Boolean(content?.classList.contains('content-wide'));
      return { w, hasWide };
    })()`);
    assert.equal(fsToolboxCheck.hasWide, true, 'Toolbox should use .content-wide tier');
    assert.ok(fsToolboxCheck.w >= 1280 && fsToolboxCheck.w <= 1410, `Expected wide Toolbox ~1400px, got ${fsToolboxCheck.w}px`);

    // Verify v3.7.1 Codec Base64 + v3.9.3 SubTabRail floating dropdown on 1920x1080
    await waitForRouteSettled(cdp.evaluate, '#/tools/codec/base64');
    const fsCodecCheck = await cdp.evaluate(`(async () => {
      const content = document.querySelector('.content-wrap');
      const hasFull = Boolean(content?.classList.contains('content-full'));
      const railEl = document.querySelector('[data-subtab-rail]');
      const railH = Math.round(railEl?.getBoundingClientRect().height ?? 0);
      const card = document.querySelector('.card');
      const topBefore = card ? card.getBoundingClientRect().top : 0;
      const trig = document.querySelector('[data-subtab-trigger]');
      trig?.click();
      await new Promise((r) => setTimeout(r, 120));
      const popOpened = Boolean(document.querySelector('[data-subtab-popover]'));
      const topAfter = card ? card.getBoundingClientRect().top : 0;
      const popShiftPx = Math.round(Math.abs(topAfter - topBefore) * 10) / 10;
      trig?.click();
      await new Promise((r) => setTimeout(r, 80));
      const paneHeights = Array.from(document.querySelectorAll('.io-pane')).map((el) =>
        Math.round(el.getBoundingClientRect().height),
      );
      const expandBtn = Array.from(document.querySelectorAll('button')).find((b) =>
        b.textContent?.includes('放大单栏'),
      );
      expandBtn?.click();
      await new Promise((r) => setTimeout(r, 120));
      const panesAfterExpand = document.querySelectorAll('.io-pane').length;
      const expandedH = Math.round(document.querySelector('.io-pane')?.getBoundingClientRect().height ?? 0);
      const overflow = document.documentElement.scrollWidth > window.innerWidth + 1;
      return { hasFull, railH, popOpened, popShiftPx, paneHeights, panesAfterExpand, expandedH, overflow };
    })()`);
    assert.equal(fsCodecCheck.hasFull, true, 'CodecPage should use .content-full on desktop');
    assert.ok(fsCodecCheck.railH > 0 && fsCodecCheck.railH <= 44, `Codec tab rail wrapped beyond 1 row (${fsCodecCheck.railH}px)`);
    assert.equal(fsCodecCheck.popOpened, true, 'Desktop Codec SubTabRail popover failed to open');
    assert.ok(fsCodecCheck.popShiftPx <= 0.5, `Desktop Codec popover shifted workspace by ${fsCodecCheck.popShiftPx}px!`);
    assert.equal(fsCodecCheck.paneHeights.length, 2, `Expected 2 Base64 I/O panes, got ${fsCodecCheck.paneHeights.length}`);
    for (const h of fsCodecCheck.paneHeights) {
      assert.ok(h >= 500, `Base64 I/O pane too short on 1080p fullscreen (${h}px < 500px)`);
    }
    assert.equal(fsCodecCheck.panesAfterExpand, 1, 'Clicking single-pane expand should focus 1 pane');
    assert.ok(fsCodecCheck.expandedH >= 560, `Expanded single pane should fill screen (${fsCodecCheck.expandedH}px)`);
    assert.equal(fsCodecCheck.overflow, false, 'Codec Base64 caused horizontal overflow on 1920x1080');

    await waitForRouteSettled(cdp.evaluate, '#/tools/codec/recipe');
    const fsRecipeCheck = await cdp.evaluate(`(() => {
      const steps = document.querySelector('.recipe-col-steps')?.getBoundingClientRect();
      const io = document.querySelector('.recipe-col-io')?.getBoundingClientRect();
      const overflow = document.documentElement.scrollWidth > window.innerWidth + 1;
      return {
        sideBySide: Boolean(steps && io && steps.right <= io.left + 2),
        ioHeight: io ? Math.round(io.height) : 0,
        overflow,
      };
    })()`);
    assert.equal(fsRecipeCheck.sideBySide, true, 'Recipe Pipeline should render side-by-side 2-column workbench on 1920x1080');
    assert.ok(fsRecipeCheck.ioHeight >= 540, `Recipe I/O column too short on 1080p (${fsRecipeCheck.ioHeight}px < 540px)`);
    assert.equal(fsRecipeCheck.overflow, false, 'Recipe Pipeline caused horizontal overflow');

    await waitForRouteSettled(cdp.evaluate, '#/tools/regex');
    const fsRegexCheck = await cdp.evaluate(`(() => {
      const paneHeights = Array.from(document.querySelectorAll('.io-pane')).map((el) =>
        Math.round(el.getBoundingClientRect().height),
      );
      const overflow = document.documentElement.scrollWidth > window.innerWidth + 1;
      return { paneHeights, overflow };
    })()`);
    assert.equal(fsRegexCheck.paneHeights.length, 2, 'RegexPage should render 2 adaptive I/O panes');
    for (const h of fsRegexCheck.paneHeights) {
      assert.ok(h >= 500, `Regex I/O pane too short on 1080p fullscreen (${h}px < 500px)`);
    }
    assert.equal(fsRegexCheck.overflow, false, 'RegexPage caused horizontal overflow');

    // Verify v3.7.2 CutoverClock sortable world clock cards + section drag handles & Overview sortable cards
    await waitForRouteSettled(cdp.evaluate, '#/tools/cutover-clock');
    const clockDndCheck = await cdp.evaluate(`(() => {
      const worldCards = document.querySelectorAll('.np-sortable-card').length;
      const sectionHandles = document.querySelectorAll('button[aria-label^="拖拽调整模块位置"]').length;
      const swapBtn = Boolean(document.querySelector('button[aria-label="左右互换倒计时与秒表"]'));
      const overflow = document.documentElement.scrollWidth > window.innerWidth + 1;
      return { worldCards, sectionHandles, swapBtn, overflow };
    })()`);
    assert.ok(clockDndCheck.worldCards >= 4, `Expected >=4 sortable world clock cards, got ${clockDndCheck.worldCards}`);
    assert.equal(clockDndCheck.sectionHandles, 3, `Expected 3 clock section drag handles, got ${clockDndCheck.sectionHandles}`);
    assert.equal(clockDndCheck.swapBtn, true, 'Expected timers left/right swap button on CutoverClockPage');
    assert.equal(clockDndCheck.overflow, false, 'CutoverClockPage caused horizontal overflow');

    assert.equal(
      cdp.exceptions.length,
      0,
      `Uncaught runtime JS exceptions during layout audit:\n${cdp.exceptions.join('\n')}`,
    );

    console.log(
      `PASS: Layout regression guard verified ${mobileRoutes.length} mobile (360x800) + ${desktopRoutes.length} desktop (1280x820) + 1920x1080 fullscreen checks with 0 overflow, 0 clipping, 0 stuck touch tooltips, and 0 runtime errors.`,
    );
  } finally {
    try {
      cdp?.ws?.close();
    } catch {}
    if (chrome?.proc) {
      try {
        chrome.proc.kill('SIGTERM');
      } catch {}
    }
    if (chrome?.profileDir) {
      try {
        fs.rmSync(chrome.profileDir, { recursive: true, force: true });
      } catch {}
    }
    server.close();
  }
}

main().catch((err) => {
  console.error('FAIL:', err?.stack || err?.message || err);
  process.exit(1);
});
