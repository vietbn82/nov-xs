// Headless Chrome verification for Nov-XS layouts, themes and app shell.
// Usage: node .agents/skills/ui-dod-audit/scripts/browser-audit.mjs --web-root src/<App>/wwwroot [--out .ui-audit]
//        [--app-dll src/<App>/bin/Debug/net10.0/<App>.dll]  (also runs the CRUD + AI flows and the app's own
//        tests/e2e/*.e2e.mjs browser tests against the real app; see e2e-runner.mjs)
// Checks per viewport (375px, 1440px): UiHealthProbe geometry for every layout and theme,
// WCAG contrast (text, muted text, button text) for every theme, console + CSP errors (served under the app's
// production CSP from Program.cs), the app shell overlays, and accessible names of every interactive control.
// Writes screenshots + results.json to --out (default ./.ui-audit). Exit code: 0 = all green, 1 = any failure.

import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { startApp } from './real-backend.mjs';
import { runAppTests } from './e2e-runner.mjs';

const arg = (name) => { const i = process.argv.indexOf(name); return i > 0 ? process.argv[i + 1] : undefined; };
const webRoot = path.resolve(arg('--web-root') ?? process.env.NOVXS_WEB_ROOT ?? '');
if (!arg('--web-root') && !process.env.NOVXS_WEB_ROOT || !fs.existsSync(path.join(webRoot, 'theme-gallery.html'))) {
  console.error('Usage: node browser-audit.mjs --web-root <app>/src/<App>/wwwroot [--out <dir>] (web root must contain theme-gallery.html)');
  process.exit(2);
}
const outDir = path.resolve(arg('--out') ?? '.ui-audit');
const appDll = arg('--app-dll') && path.resolve(arg('--app-dll'));
fs.mkdirSync(outDir, { recursive: true });

// Serve the app under its production Content-Security-Policy (read from ../Program.cs), so a CSP violation fails the suite.
const programCs = path.join(webRoot, '..', 'Program.cs');
const policy = (name, fallback) => (fs.existsSync(programCs) && fs.readFileSync(programCs, 'utf8').match(new RegExp(`${name} = "([^"]+)"`))?.[1]) || fallback;
const STRICT_CSP = policy('StrictCsp', "default-src 'self'");
const GALLERY_CSP = policy('GalleryCsp', "default-src 'self'; style-src 'self' 'unsafe-inline'");

// Interactive roles that screen readers announce by name; an empty name is a WCAG 4.1.2 failure.
const NAMED_ROLES = new Set(['button', 'link', 'textbox', 'searchbox', 'combobox', 'listbox', 'checkbox', 'radio', 'switch', 'slider', 'tab', 'menuitem', 'dialog']);

const VIEWPORTS = [{ width: 375, height: 812, mobile: true }, { width: 1440, height: 900, mobile: false }];
const MIN_CONTRAST = { text: 4.5, muted: 4.5, onPrimary: 4.5 };
const TIMEOUT_MS = 15000;

const chromePath = [
  process.env.CHROME_PATH,
  'C:/Program Files/Google/Chrome/Application/chrome.exe',
  'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe',
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  '/usr/bin/google-chrome', '/usr/bin/chromium', '/usr/bin/chromium-browser'
].find((p) => p && fs.existsSync(p));
if (!chromePath) { console.error('Chrome/Edge not found. Set CHROME_PATH.'); process.exit(2); }

// --- Static server + API mocks shaped like the scaffold's real endpoints ---
const mime = { '.html': 'text/html; charset=utf-8', '.css': 'text/css; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.json': 'application/json' };
const server = http.createServer((req, res) => {
  const urlPath = decodeURIComponent(req.url.split('?')[0]);
  if (urlPath === '/__mock/ai-requests') return json(res, 200, aiRequests);
  if (urlPath.startsWith('/api/ai/')) {
    // AG-UI mock of POST /api/ai/agui. Records each RunAgentInput so behaviour checks can assert what the assistant
    // sent (e.g. the thread); any other /api/ai route is gone, so a client still calling it gets a 404.
    let raw = '';
    req.on('data', (chunk) => (raw += chunk));
    req.on('end', () => {
      const body = JSON.parse(raw || '{}');
      aiRequests.push({ path: urlPath, ...body });
      if (urlPath !== '/api/ai/agui') return json(res, 404, { title: 'Not Found', status: 404 });
      if (body.messages?.at(-1)?.content === 'rate-limit-probe') return json(res, 429, { title: 'Too Many Requests', status: 429 });
      const send = (event) => res.write(`data: ${JSON.stringify(event)}\n\n`);
      res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-cache' });
      send({ type: 'RUN_STARTED', threadId: body.threadId, runId: body.runId });
      send({ type: 'TEXT_MESSAGE_START', messageId: 'm1', role: 'assistant' });
      for (const delta of ['Hello ', 'from ', 'the ', 'mock.']) send({ type: 'TEXT_MESSAGE_CONTENT', messageId: 'm1', delta });
      send({ type: 'TEXT_MESSAGE_END', messageId: 'm1' });
      // usage[].model = the offline model must flip the status line, never reach the bubble
      send({ type: 'RUN_FINISHED', threadId: body.threadId, runId: body.runId, outcome: { type: 'success' }, usage: [{ model: 'offline-v1' }] });
      res.end();
    });
    return;
  }
  const slice = urlPath.match(/^\/api\/([\w-]+)(?:\/([\w-]+))?$/);
  if (slice) return mockSlice(req, res, slice[1], slice[2]);

  const file = path.join(webRoot, urlPath === '/' ? 'index.html' : urlPath);
  if (!file.startsWith(webRoot + path.sep) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) {
    res.writeHead(404); return res.end('Not Found');
  }
  res.writeHead(200, {
    'Content-Type': mime[path.extname(file)] ?? 'application/octet-stream',
    'X-Content-Type-Options': 'nosniff',
    'Content-Security-Policy': urlPath === '/theme-gallery.html' ? GALLERY_CSP : STRICT_CSP
  });
  fs.createReadStream(file).pipe(res);
});
const json = (res, status, body) => { res.writeHead(status, { 'Content-Type': 'application/json' }); res.end(JSON.stringify(body)); };
const aiRequests = [];
// In-memory slice store with the generated endpoints' verbs: GET list, POST create, PUT replace, DELETE (+ If-Match/412).
const stores = new Map();
let nextId = 1;
function mockSlice(req, res, name, id) {
  const store = stores.get(name) ?? stores.set(name, new Map()).get(name);
  if (req.method === 'GET' && !id) return json(res, 200, [...store.values()]);
  const stale = id && req.headers['if-match'] && store.has(id) && req.headers['if-match'] !== `"${store.get(id).version}"`;
  if (stale) return json(res, 412, { title: 'Item changed since you loaded it' });
  if (req.method === 'DELETE') return store.delete(id) ? (res.writeHead(204), res.end()) : json(res, 404, {});
  let raw = '';
  req.on('data', (chunk) => (raw += chunk));
  req.on('end', () => {
    const body = JSON.parse(raw || '{}'); // typed fields (vibe slice -Fields) are kept as sent
    if (req.method === 'POST') { const item = { ...body, id: `m${nextId++}`, notes: body.notes ?? '', version: 1 }; store.set(item.id, item); return json(res, 201, item); }
    if (req.method === 'PUT' && store.has(id)) { const old = store.get(id); const item = { ...old, ...body, id, notes: body.notes ?? '', version: old.version + 1 }; store.set(id, item); return json(res, 200, item); }
    json(res, 404, {});
  });
}

// --- Minimal CDP client ---
// Cold Chrome starts on shared CI runners occasionally miss the deadline or die early; one retry with a fresh
// profile absorbs that, and a real failure reports Chrome's own exit code and stderr instead of a bare timeout.
async function launchChrome(attempt = 1) {
  try {
    return await startChrome();
  } catch (err) {
    if (attempt >= 2) throw err;
    console.warn(`Chrome launch failed (${err.message}); retrying once.`);
    return launchChrome(attempt + 1);
  }
}

async function startChrome() {
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'novxs-chrome-'));
  // CI Linux runners (Ubuntu 24.04 AppArmor) block Chrome's user-namespace sandbox; small /dev/shm crashes renderers.
  const ciLinux = process.platform === 'linux' && process.env.CI ? ['--no-sandbox', '--disable-dev-shm-usage'] : [];
  const proc = spawn(chromePath, ['--headless=new', '--disable-gpu', '--remote-debugging-port=0', `--user-data-dir=${profile}`, '--no-first-run', '--no-default-browser-check', ...ciLinux, 'about:blank']);
  let stderr = '';
  let exited = null;
  proc.stderr.on('data', (chunk) => { stderr = (stderr + chunk).slice(-2000); });
  proc.on('exit', (code) => { exited = code; });
  const portFile = path.join(profile, 'DevToolsActivePort');
  const deadline = Date.now() + TIMEOUT_MS * 2;
  // Missing, half-written, or locked while Chrome writes it (EBUSY on Windows): all mean "not ready yet".
  const readPort = () => { try { const s = fs.readFileSync(portFile, 'utf8'); return s.includes('\n') ? s.split('\n')[0] : null; } catch { return null; } };
  let port;
  while (!(port = readPort())) {
    if (exited !== null || Date.now() > deadline) {
      proc.kill();
      throw new Error(`Chrome did not start (${exited !== null ? `exit ${exited}` : 'no DevToolsActivePort'}): ${stderr.trim().split('\n').slice(-3).join(' | ')}`);
    }
    await new Promise((r) => setTimeout(r, 50));
  }
  const pages = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
  const ws = new WebSocket(pages.find((p) => p.type === 'page').webSocketDebuggerUrl);
  await new Promise((resolve, reject) => { ws.onopen = resolve; ws.onerror = reject; });
  return { proc, ws, profile };
}

function cdp(ws) {
  let id = 0;
  const pending = new Map();
  const listeners = new Set();
  ws.onmessage = ({ data }) => {
    const msg = JSON.parse(data);
    if (msg.id && pending.has(msg.id)) {
      const { resolve, reject, timer } = pending.get(msg.id);
      clearTimeout(timer); pending.delete(msg.id);
      msg.error ? reject(new Error(msg.error.message)) : resolve(msg.result);
    } else listeners.forEach((fn) => fn(msg));
  };
  const send = (method, params = {}) => new Promise((resolve, reject) => {
    const msgId = ++id;
    const timer = setTimeout(() => { pending.delete(msgId); reject(new Error(`CDP timeout: ${method}`)); }, TIMEOUT_MS);
    pending.set(msgId, { resolve, reject, timer });
    ws.send(JSON.stringify({ id: msgId, method, params }));
  });
  const evaluate = async (expression) => {
    const r = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
    if (r.exceptionDetails) throw new Error(`${expression}: ${r.exceptionDetails.exception?.description ?? r.exceptionDetails.text}`);
    return r.result.value;
  };
  return { send, evaluate, on: (fn) => (listeners.add(fn), () => listeners.delete(fn)) };
}

// Resolves tokens through the cascade, paints them on a canvas (sRGB) and returns WCAG ratios.
const CONTRAST_JS = `(() => {
  const g = Object.assign(document.createElement('canvas'), { width: 1, height: 1 }).getContext('2d', { willReadFrequently: true });
  const resolve = (v) => {
    const el = document.body.appendChild(document.createElement('span'));
    el.style.cssText = 'transition: none; color: var(' + v + ')';
    const color = getComputedStyle(el).color;
    el.remove();
    return color;
  };
  const paint = (cols) => { g.clearRect(0, 0, 1, 1); for (const c of cols) { g.fillStyle = c; g.fillRect(0, 0, 1, 1); } return [...g.getImageData(0, 0, 1, 1).data].slice(0, 3); };
  const lum = (rgb) => rgb.map((v) => (v /= 255) <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4).reduce((s, v, i) => s + v * [0.2126, 0.7152, 0.0722][i], 0);
  const ratio = (fg, bg) => {
    const base = [resolve('--color-bg-root'), resolve(bg)];
    const [a, b] = [lum(paint([...base, resolve(fg)])), lum(paint(base))].sort((x, y) => y - x);
    return Math.round(((a + 0.05) / (b + 0.05)) * 100) / 100;
  };
  const out = { text: ratio('--color-text-main', '--color-bg-surface'), muted: ratio('--color-text-muted', '--color-bg-surface'), onPrimary: ratio('--color-on-primary', '--color-primary'),
    resolved: ['--color-bg-surface', '--color-text-main', '--color-primary', '--color-on-primary'].map(resolve) };
  return out;
})()`;

async function main() {
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  const base = `http://127.0.0.1:${server.address().port}`;
  const { proc, ws, profile } = await launchChrome();
  const { send, evaluate, on } = cdp(ws);
  const errors = [];
  on((m) => {
    if (m.method === 'Runtime.exceptionThrown') errors.push(m.params.exceptionDetails.exception?.description ?? m.params.exceptionDetails.text);
    if (m.method === 'Runtime.consoleAPICalled' && m.params.type === 'error') errors.push(m.params.args.map((a) => a.value ?? a.description).join(' '));
    // Browser-side errors that never reach console.*: CSP violations, blocked resources, deprecations turned errors.
    if (m.method === 'Log.entryAdded' && m.params.entry.level === 'error' && m.params.entry.source !== 'network') errors.push(`[${m.params.entry.source}] ${m.params.entry.text}`);
  });
  const results = [];
  const record = (entry) => {
    results.push(entry);
    console.log(`${entry.passed ? '✅' : '❌'} ${entry.viewport}px ${entry.type.padEnd(8)} ${entry.id.padEnd(18)} ${entry.passed ? '' : JSON.stringify(entry.issues)}`);
  };
  // Chrome's computed accessibility tree (what assistive tech gets), not a DOM heuristic.
  const unnamedControls = async () => {
    const { nodes } = await send('Accessibility.getFullAXTree');
    const unnamed = nodes.filter((n) => !n.ignored && NAMED_ROLES.has(n.role?.value) && !n.name?.value?.trim());
    return Promise.all(unnamed.map(async (n) => {
      const { node } = await send('DOM.describeNode', { backendNodeId: n.backendDOMNodeId }).catch(() => ({ node: {} }));
      const attrs = Object.fromEntries((node.attributes ?? []).reduce((pairs, v, i, a) => (i % 2 ? pairs : [...pairs, [v, a[i + 1]]]), []));
      return { type: 'NO_ACCESSIBLE_NAME', detail: `${n.role.value} <${node.localName ?? '?'}${attrs.class ? ` class="${attrs.class}"` : ''}>` };
    }));
  };
  const navigate = async (url) => {
    let off;
    const loaded = new Promise((r) => { off = on((m) => m.method === 'Page.loadEventFired' && r()); });
    await send('Page.navigate', { url });
    await loaded;
    off();
    await evaluate('customElements.whenDefined("app-toast")');
  };

  try {
    await send('Page.enable');
    await send('Runtime.enable');
    await send('Log.enable');
    for (const vp of VIEWPORTS) {
      await send('Emulation.setDeviceMetricsOverride', { ...vp, deviceScaleFactor: 1 });
      await navigate(`${base}/theme-gallery.html`);
      await evaluate(`window.galleryReady || new Promise((r) => addEventListener('gallery-ready', r, { once: true }))`);
      const layouts = await evaluate('window.LAYOUTS.map((l) => l.id)');
      const themes = await evaluate('window.THEMES.map((t) => t.id)');

      for (const id of layouts) {
        await evaluate(`window.applyLayout('${id}')`);
        const probe = await evaluate('window.UiHealthProbe.runAudit()');
        const shell = await evaluate(`!!document.querySelector('#preview-stage .app-shell--${id}')`);
        const issues = [...probe.issues, ...(shell ? [] : [{ type: 'MISSING_MARKUP', detail: `no .app-shell--${id} in preview` }])];
        record({ type: 'layout', id, viewport: vp.width, passed: issues.length === 0, issues });
        await screenshot(send, `layout-${id}-${vp.width}`);
      }
      await evaluate(`window.applyLayout('${layouts[0]}')`);
      for (const id of themes) {
        await evaluate(`window.applyTheme('${id}')`);
        const probe = await evaluate('window.UiHealthProbe.runAudit()');
        const contrast = await evaluate(CONTRAST_JS);
        const low = Object.entries(MIN_CONTRAST).filter(([k, min]) => contrast[k] < min).map(([k, min]) => ({ type: 'LOW_CONTRAST', detail: `${k} ${contrast[k]} < ${min}` }));
        record({ type: 'theme', id, viewport: vp.width, passed: probe.passed && low.length === 0, issues: [...probe.issues, ...low], contrast });
        if (vp.width === 1440) await screenshot(send, `theme-${id}`);
      }

      await navigate(`${base}/`);
      // Probe the rendered app, not the loading skeletons: wait until every slice finished its first load.
      await evaluate(`new Promise((ok) => { const t = Date.now(); (function poll() { if (!document.querySelector('.skeleton') || Date.now() - t > 5000) ok(); else setTimeout(poll, 25); })(); })`);
      for (const [id, open] of [['app-shell', null], ['ai-drawer', 'app-ai-drawer'], ['cmd-palette', 'app-cmd-dialog']]) {
        if (open) await evaluate(`window.TopLayer.openModal('${open}')`);
        const probe = await evaluate('window.UiHealthProbe.runAudit()');
        const unnamed = await unnamedControls();
        if (open) await evaluate(`window.TopLayer.closeModal('${open}')`);
        record({ type: 'app', id, viewport: vp.width, passed: probe.passed, issues: probe.issues });
        record({ type: 'a11y', id, viewport: vp.width, passed: unnamed.length === 0, issues: unnamed });
      }
    }
    // Behaviour checks on the app shell (last viewport): keyboard combobox, real backdrop click, toast role, slice CRUD, AI stream.
    const until = (expr, ms = 3000) => evaluate(`new Promise((ok, fail) => { const t = Date.now(); (function poll() { if (${expr}) ok(true); else if (Date.now() - t > ${ms}) fail(new Error('timeout: ' + ${JSON.stringify(expr)})); else setTimeout(poll, 25); })(); })`);
    const behaviour = async (id, fn) => {
      try { await fn(); record({ type: 'behaviour', id, viewport: 1440, passed: true, issues: [] }); }
      catch (err) { record({ type: 'behaviour', id, viewport: 1440, passed: false, issues: [err.message] }); }
    };
    const key = (k) => `document.querySelector('#app-cmd-dialog input').dispatchEvent(new KeyboardEvent('keydown', { key: '${k}', bubbles: true }))`;
    await behaviour('cmd-palette-keyboard', async () => {
      await evaluate(`document.querySelector('app-cmd-palette').open()`);
      await evaluate(key('ArrowDown'));
      await until(`document.querySelector('#app-cmd-dialog input').getAttribute('aria-activedescendant') === 'app-cmd-open-inspector'`);
      await evaluate(key('Enter'));
      await until(`document.getElementById('app-inspector-drawer').open && !document.getElementById('app-cmd-dialog').open`);
    });
    await behaviour('drawer-backdrop-dismiss', async () => {
      for (const type of ['mousePressed', 'mouseReleased']) await send('Input.dispatchMouseEvent', { type, x: 20, y: 400, button: 'left', clickCount: 1 });
      await until(`!document.getElementById('app-inspector-drawer').open`);
    });
    await behaviour('drawer-panel-click-stays-open', async () => {
      await evaluate(`window.TopLayer.openModal('app-inspector-drawer')`);
      const box = await evaluate(`(() => { const r = document.querySelector('#app-inspector-drawer .app-dialog__panel').getBoundingClientRect(); return { x: r.left + 4, y: r.top + 4 }; })()`);
      for (const type of ['mousePressed', 'mouseReleased']) await send('Input.dispatchMouseEvent', { type, ...box, button: 'left', clickCount: 1 });
      await until(`document.getElementById('app-inspector-drawer').open`);
      await evaluate(`window.TopLayer.closeModal('app-inspector-drawer')`);
    });
    await behaviour('danger-toast-is-alert', async () => {
      await evaluate(`window.AppToast.show({ title: 'Boom', variant: 'danger' })`);
      await until(`document.querySelector('.app-toast--danger[role="alert"]')`);
    });
    await behaviour('toast-usable-over-modal', async () => {
      // A modal dialog makes the rest of the page inert: a toast drawn over it must still take clicks and be announced.
      // Close + reopen in one turn: the first close event arrives after the reopen and must not strand the stack.
      await evaluate(`window.TopLayer.openModal('app-inspector-drawer'); window.TopLayer.closeModal('app-inspector-drawer'); window.TopLayer.openModal('app-inspector-drawer'); window.AppToast.show({ title: 'Over a modal', variant: 'danger' })`);
      const toast = `[...document.querySelectorAll('.app-toast')].find((t) => t.textContent.includes('Over a modal'))`;
      await until(toast);
      const { nodes } = await send('Accessibility.getFullAXTree');
      if (!nodes.some((n) => !n.ignored && n.role?.value === 'alert')) throw new Error('the alert is hidden from screen readers (inert)');
      const box = await evaluate(`(() => { const r = ${toast}.querySelector('button').getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()`);
      for (const type of ['mousePressed', 'mouseReleased']) await send('Input.dispatchMouseEvent', { type, ...box, button: 'left', clickCount: 1 });
      await until(`!(${toast})`);
      await evaluate(`window.TopLayer.closeModal('app-inspector-drawer')`);
      await until(`document.querySelector('app-toast > .app-toast-stack')`); // back home once the modal closes
    });
    // Create -> inline edit (If-Match) -> notes survive the PUT -> delete; run against the mock and the real app.
    // Valid values for the slice's typed fields (js/slice-kit.js), so slices with required fields pass too.
    const withFields = (s, body) => `({ ...(await import('/js/slice-kit.js')).exampleValues(${s}.fields ?? []), ...${JSON.stringify(body)} })`;
    const crudFlow = async (ms) => {
      const s = `document.querySelector('.slice-host')`;
      await evaluate(`(async () => { const s = ${s}; await fetch(s.apiBase, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(${withFields(s, { title: 'audit item', notes: 'keep me' })}) }); await s.loadItems(); })()`);
      await evaluate(`${s}.querySelector('button[data-action="edit"]').click()`);
      await until(`document.activeElement?.matches('[data-role="edit-input"]')`, ms);
      await evaluate(`(() => { const i = document.activeElement; i.value = 'audit item edited'; i.form.requestSubmit(); })()`);
      await until(`${s}.querySelector('[data-role="title"]')?.textContent === 'audit item edited' && document.activeElement?.dataset.action === 'edit'`, ms);
      const saved = await evaluate(`fetch(${s}.apiBase).then((r) => r.json())`);
      if (saved[0]?.notes !== 'keep me') throw new Error(`PUT dropped notes: ${JSON.stringify(saved[0])}`);
      await evaluate(`${s}.querySelector('button[data-action="delete"]').click()`);
      await until(`${s}.querySelector('.empty-state')`, ms);
    };
    await behaviour('slice-crud-inline-edit', () => crudFlow());
    await behaviour('slice-stale-edit-412', async () => {
      // Someone else saves while we edit: our PUT carries the old ETag, gets 412, and the UI reloads the winner.
      const s = `document.querySelector('.slice-host')`;
      const api = (method, url, body) => `fetch(${url}, { method: '${method}', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(${JSON.stringify(body)}) }).then((r) => r.json())`;
      const id = await evaluate(`(async () => { const s = ${s}; const item = await fetch(s.apiBase, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(${withFields(s, { title: 'race item' })}) }).then((r) => r.json()); await s.loadItems(); return item.id; })()`);
      await evaluate(`${s}.querySelector('button[data-action="edit"]').click()`);
      await until(`document.activeElement?.matches('[data-role="edit-input"]')`);
      await evaluate(`${api('PUT', `${s}.apiBase + '/${id}'`, { title: 'saved elsewhere' })}`);
      await evaluate(`(() => { const i = document.activeElement; i.value = 'my stale edit'; i.form.requestSubmit(); })()`);
      await until(`${s}.querySelector('[data-role="title"]')?.textContent === 'saved elsewhere' && document.querySelector('app-toast').textContent.includes('Changed elsewhere')`);
      await evaluate(`${s}.querySelector('button[data-action="delete"]').click()`);
      await until(`${s}.querySelector('.empty-state')`);
    });
    await behaviour('ai-stream-reply', async () => {
      await evaluate(`window.TopLayer.openModal('app-ai-drawer')`);
      await evaluate(`(() => { const a = document.querySelector('#app-ai-drawer app-ai-assistant'); a.querySelector('input').value = 'hi'; a.querySelector('form').requestSubmit(); })()`);
      await until(`[...document.querySelectorAll('#app-ai-drawer .ai-bubble--bot')].some((b) => b.textContent === 'Hello from the mock.') && document.querySelector('#app-ai-drawer [role="log"]').getAttribute('aria-busy') === 'false' && document.querySelector('#app-ai-drawer [data-role="status"]').textContent.includes('offline')`);
    });
    await behaviour('ai-multi-turn-history', async () => {
      // Second turn: the request must carry the first exchange as history (the server is stateless).
      await evaluate(`(() => { const a = document.querySelector('#app-ai-drawer app-ai-assistant'); a.querySelector('input').value = 'and then?'; a.querySelector('form').requestSubmit(); })()`);
      await until(`document.querySelectorAll('#app-ai-drawer .ai-bubble--bot').length >= 3 && document.querySelector('#app-ai-drawer [role="log"]').getAttribute('aria-busy') === 'false'`);
      const sent = await evaluate(`fetch('/__mock/ai-requests').then((r) => r.json())`);
      const [first, last] = sent.slice(-2);
      const m = last?.messages ?? [];
      const ok = last?.path === '/api/ai/agui' && last.threadId === first.threadId && last.runId !== first.runId && m.length === 3
        && m[0].role === 'user' && m[0].content === 'hi' && m[1].role === 'assistant' && m[1].content === 'Hello from the mock.'
        && m[2].role === 'user' && m[2].content === 'and then?';
      if (!ok) throw new Error(`unexpected second-turn AG-UI input: ${JSON.stringify(last)}`);
    });
    const ask = (prompt) => evaluate(`(() => { const a = document.querySelector('#app-ai-drawer app-ai-assistant'); a.querySelector('input').value = ${JSON.stringify(prompt)}; a.querySelector('form').requestSubmit(); })()`);
    const lastBot = `[...document.querySelectorAll('#app-ai-drawer .ai-bubble--bot')].at(-1)`;
    const idle = `document.querySelector('#app-ai-drawer [role="log"]').getAttribute('aria-busy') === 'false'`;
    await behaviour('ai-rate-limit-no-retry', async () => {
      // A 429 must surface, not silently spend a second request.
      await ask('rate-limit-probe');
      await until(`${lastBot}?.classList.contains('ai-bubble--error') && ${lastBot}.textContent.includes('Too Many') && ${idle}`);
      const sent = await evaluate(`fetch('/__mock/ai-requests').then((r) => r.json())`);
      const tries = sent.filter((r) => JSON.stringify(r).includes('rate-limit-probe')).length;
      if (tries !== 1) throw new Error(`a 429 was retried (${tries} requests)`);
    });
    await behaviour('ai-chat-follows-latest', async () => {
      // The log scrolls itself: after many turns the newest reply and the prompt box are still on screen.
      for (let i = 0; i < 10; i++) {
        const before = await evaluate(`document.querySelectorAll('#app-ai-drawer .ai-bubble').length`);
        await ask(`turn ${i}`);
        await until(`document.querySelectorAll('#app-ai-drawer .ai-bubble').length >= ${before + 2} && ${lastBot}.textContent && ${idle}`);
      }
      const r = await evaluate(`(() => { const d = document.querySelector('#app-ai-drawer'); return { reply: ${lastBot}.getBoundingClientRect().bottom, form: d.querySelector('.ai-chat__form').getBoundingClientRect().bottom, height: innerHeight }; })()`);
      if (r.reply > r.height || r.form > r.height) throw new Error(`below the fold: reply ends at ${Math.round(r.reply)}px, prompt box at ${Math.round(r.form)}px, viewport ${r.height}px`);
    });

    // Real backend: the same flows against the actual app, under its real CSP, API validation and offline AI agent.
    if (appDll) {
      const app = await startApp(appDll, path.dirname(path.dirname(path.dirname(path.dirname(appDll)))));
      try {
        const REAL_MS = 12000; // first requests JIT + open SQLite; under the 15s CDP call timeout so `until` reports the expression
        const s = `document.querySelector('.slice-host')`;
        await behaviour('real-app-loads', async () => {
          await navigate(`${app.url}/`);
          await until(`${s} && !document.querySelector('.skeleton') && ${s}.querySelector('.empty-state, [data-role="title"]') && !${s}.querySelector('[data-action="retry"]')`, REAL_MS); // loaded, not the error state
        });
        await behaviour('real-slice-crud', () => crudFlow(REAL_MS));
        const slug = await evaluate(`${s}.apiBase.split('/').pop()`);
        await behaviour('real-ai-tool-loop', async () => {
          await evaluate(`(async () => (await fetch(${s}.apiBase, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(${withFields(s, { title: 'Real chat item' })}) })).status)()`);
          await evaluate(`window.TopLayer.openModal('app-ai-drawer')`);
          await ask(`list ${slug}`);
          await until(`${lastBot}?.textContent.includes('Real chat item') && ${idle} && document.querySelector('#app-ai-drawer [data-role="status"]').textContent.includes('offline')`, REAL_MS);
        });
        await behaviour('real-ai-approval', async () => {
          // The write tool waits for the user (AG-UI interrupt): Approve resumes the run and the item is created.
          await ask(`add Approved by audit to ${slug}`);
          await until(`document.querySelector('#app-ai-drawer .ai-approval button') && ${idle}`, REAL_MS);
          const before = await evaluate(`fetch(${s}.apiBase).then((r) => r.text())`);
          if (before.includes('Approved by audit')) throw new Error('write tool ran before approval');
          await evaluate(`document.querySelector('#app-ai-drawer .ai-approval button').click()`);
          await until(`!document.querySelector('#app-ai-drawer .ai-approval') && ${lastBot}?.textContent.includes('Approved by audit') && ${idle}`, REAL_MS);
          const after = await evaluate(`fetch(${s}.apiBase).then((r) => r.text())`);
          if (!after.includes('Approved by audit')) throw new Error('approved call did not create the item');
        });
        // The app's own browser tests (tests/e2e/*.e2e.mjs): one file per slice from `vibe slice`, plus any you add.
        const appRoot = path.resolve(webRoot, '..', '..', '..');
        const ran = await runAppTests({ appRoot, url: app.url, send, evaluate, navigate, record, timeoutMs: REAL_MS });
        if (!ran && fs.existsSync(path.join(appRoot, 'tests', 'e2e'))) record({ type: 'e2e', id: 'tests/e2e', viewport: 1440, passed: false, issues: ['no tests found in tests/e2e/*.e2e.mjs'] });
      } finally {
        await app.stop(path.join(outDir, 'app.log'));
      }
    }
    if (errors.length) record({ type: 'console', id: 'errors', viewport: 0, passed: false, issues: errors });
  } finally {
    ws.close();
    const exited = proc.exitCode !== null ? Promise.resolve() : new Promise((r) => proc.once('exit', r));
    proc.kill();
    server.close();
    await Promise.race([exited, new Promise((r) => setTimeout(r, 5000))]); // Chrome holds the profile until it exits
    try { fs.rmSync(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }); } catch { /* a child process may still hold a file */ }
  }

  const failures = results.filter((r) => !r.passed).length;
  fs.writeFileSync(path.join(outDir, 'results.json'), JSON.stringify({ failures, total: results.length, results }, null, 2));
  console.log(`\n${failures ? '❌' : '✅'} ${results.length - failures}/${results.length} browser checks passed.`);
  return failures;
}

async function screenshot(send, name) {
  const { data } = await send('Page.captureScreenshot', { format: 'png' });
  fs.writeFileSync(path.join(outDir, `${name}.png`), Buffer.from(data, 'base64'));
}

main().then((failures) => process.exit(failures ? 1 : 0), (err) => { console.error('Fatal:', err); process.exit(1); });
