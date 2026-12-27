// Runs the app's own browser tests (tests/e2e/*.e2e.mjs) against the real app, after browser-audit.mjs's checks.
// A test file default-exports named tests: export default { 'adds an item': async (t) => { ... } }. Throw to fail.
// t drives the page like a user does (real mouse clicks and key presses through Chrome DevTools), see makeContext.
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

export async function runAppTests({ appRoot, url, send, evaluate, navigate, record, timeoutMs = 8000 }) {
  const dir = path.join(appRoot, 'tests', 'e2e');
  if (!fs.existsSync(dir)) return 0;
  const files = fs.readdirSync(dir).filter((f) => f.endsWith('.e2e.mjs')).sort();
  let count = 0;
  for (const file of files) {
    const id = (name) => `${file.replace(/\.e2e\.mjs$/, '')}: ${name}`;
    let tests;
    try {
      tests = (await import(pathToFileURL(path.join(dir, file)).href)).default;
    } catch (err) {
      record({ type: 'e2e', id: id('import'), viewport: 1440, passed: false, issues: [err.message] });
      continue;
    }
    for (const [name, fn] of Object.entries(tests ?? {})) {
      count++;
      try {
        await fn(makeContext({ url, send, evaluate, navigate, timeoutMs }));
        record({ type: 'e2e', id: id(name), viewport: 1440, passed: true, issues: [] });
      } catch (err) {
        record({ type: 'e2e', id: id(name), viewport: 1440, passed: false, issues: [err.message] });
      }
    }
  }
  return count;
}

// Page functions run in the browser: pass a function plus JSON-serialisable args, e.g. t.eval((s) => document.title, x).
const call = (fn, args) => (typeof fn === 'function' ? `(${fn})(...${JSON.stringify(args)})` : String(fn));

function makeContext({ url, send, evaluate, navigate, timeoutMs }) {
  const t = {
    url,
    /** Opens a page of the app and waits until it has loaded. */
    open: async (pathname = '/') => {
      await navigate(`${url}${pathname}`);
      await t.until(() => document.readyState === 'complete');
    },
    /** Runs a function (or expression) in the page and returns its JSON result; awaits promises. */
    eval: (fn, ...args) => evaluate(call(fn, args)),
    /** Polls a page function until it returns something truthy, then returns that value. */
    until: async (fn, ...args) => {
      const expr = call(fn, args);
      const started = Date.now();
      for (;;) {
        const value = await evaluate(`(async () => { try { return await (${expr}); } catch { return null; } })()`);
        if (value) return value;
        if (Date.now() - started > timeoutMs) throw new Error(`timed out after ${timeoutMs}ms waiting for: ${expr}`);
        await new Promise((r) => setTimeout(r, 40));
      }
    },
    /** Text of the first element matching the selector (null if none). */
    text: (selector) => t.eval((s) => document.querySelector(s)?.textContent ?? null, selector),
    /** A real mouse click in the middle of the element; fails if another element covers that point (a toast over it is
     *  waited out, as a user would). */
    click: async (selector) => {
      const box = await t.until((s) => {
        const el = document.querySelector(s);
        if (!el) return null;
        el.scrollIntoView({ block: 'center' });
        const r = el.getBoundingClientRect();
        if (!r.width || !r.height) return null;
        const x = r.left + r.width / 2, y = r.top + r.height / 2;
        const hit = document.elementFromPoint(x, y);
        if (hit?.closest('.app-toast-stack') && !el.closest('.app-toast-stack')) return null; // transient: wait it out
        return { x, y, covered: !(hit && (el === hit || el.contains(hit))), by: hit ? `${hit.localName}.${[...hit.classList].join('.')}` : 'nothing' };
      }, selector);
      if (box.covered) throw new Error(`click ${selector}: covered by ${box.by}`);
      for (const type of ['mousePressed', 'mouseReleased']) await send('Input.dispatchMouseEvent', { type, x: box.x, y: box.y, button: 'left', clickCount: 1 });
    },
    /** Clicks the field, selects its text and types over it, as a user would. */
    type: async (selector, text) => {
      await t.click(selector);
      await t.eval((s) => document.querySelector(s)?.select?.(), selector);
      await send('Input.insertText', { text });
    },
    /** Presses a key on the focused element: 'Enter', 'Escape', 'Tab'. */
    press: async (key) => {
      const codes = { Enter: [13, '\r'], Escape: [27, ''], Tab: [9, ''] };
      const [keyCode, text] = codes[key] ?? [0, key];
      await send('Input.dispatchKeyEvent', { type: 'keyDown', key, code: key, windowsVirtualKeyCode: keyCode, text });
      await send('Input.dispatchKeyEvent', { type: 'keyUp', key, code: key, windowsVirtualKeyCode: keyCode });
    },
    /** Calls the app's HTTP API from the test (setup and checks); returns parsed JSON, or null for an empty body. */
    api: async (method, pathname, body) => {
      const res = await fetch(`${url}${pathname}`, { method, headers: body ? { 'Content-Type': 'application/json' } : {}, body: body ? JSON.stringify(body) : undefined });
      if (!res.ok) throw new Error(`${method} ${pathname}: ${res.status}`);
      const raw = await res.text();
      return raw ? JSON.parse(raw) : null;
    },
    /** Fails the test with the message unless the condition holds. */
    assert: (condition, message) => {
      if (!condition) throw new Error(message);
    },
  };
  return t;
}
