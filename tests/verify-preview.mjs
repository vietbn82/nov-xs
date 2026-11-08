import { spawn } from 'node:child_process';

const chrome = spawn('C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe', [
  '--headless=new',
  '--remote-debugging-port=9344',
  '--disable-gpu',
  '--allow-file-access-from-files',
  'about:blank'
]);

await new Promise(r => setTimeout(r, 1200));

try {
  const pages = await (await fetch('http://127.0.0.1:9344/json/list')).json();
  const page = pages.find(p => p.type === 'page');
  const ws = new WebSocket(page.webSocketDebuggerUrl);
  let msgId = 1;
  const callbacks = new Map();
  let loadResolver;

  ws.onmessage = (e) => {
    const d = JSON.parse(e.data);
    if (d.method === 'Page.loadEventFired' && loadResolver) loadResolver();
    if (d.id && callbacks.has(d.id)) {
      callbacks.get(d.id)(d.result);
      callbacks.delete(d.id);
    }
  };

  function send(method, params = {}) {
    return new Promise(r => {
      const id = msgId++;
      callbacks.set(id, r);
      ws.send(JSON.stringify({ id, method, params }));
    });
  }

  await new Promise(r => { ws.onopen = r; });
  await send('Page.enable');
  await send('Runtime.enable');

  // Test 1: HTTP URL
  console.log('=== TEST 1: http://127.0.0.1:5252/ ===');
  let p1 = new Promise(r => { loadResolver = r; });
  await send('Page.navigate', { url: 'http://127.0.0.1:5252/' });
  await p1;
  await new Promise(r => setTimeout(r, 600));

  const httpRes = (await send('Runtime.evaluate', {
    expression: `
      (() => {
        const bodyBg = window.getComputedStyle(document.body).backgroundColor;
        const primary = window.getComputedStyle(document.documentElement).getPropertyValue('--color-primary').trim();
        const probe = window.UiHealthProbe ? window.UiHealthProbe.runAudit() : null;
        const activeTheme = document.getElementById('active-theme-name')?.textContent;
        const activeLayout = document.getElementById('active-layout-name')?.textContent;
        return { bodyBg, primary, activeTheme, activeLayout, probePassed: probe?.passed, issues: probe?.issues };
      })()
    `,
    returnByValue: true
  })).result.value;
  console.log('HTTP URL result:\n', JSON.stringify(httpRes, null, 2));

  // Test 2: file:/// URL
  console.log('\n=== TEST 2: file:///C:/Users/Asus/AppData/Local/Temp/nov-xs-theme-preview/index.html ===');
  let p2 = new Promise(r => { loadResolver = r; });
  await send('Page.navigate', { url: 'file:///C:/Users/Asus/AppData/Local/Temp/nov-xs-theme-preview/index.html' });
  await p2;
  await new Promise(r => setTimeout(r, 600));

  const fileRes = (await send('Runtime.evaluate', {
    expression: `
      (() => {
        const bodyBg = window.getComputedStyle(document.body).backgroundColor;
        const primary = window.getComputedStyle(document.documentElement).getPropertyValue('--color-primary').trim();
        const probe = window.UiHealthProbe ? window.UiHealthProbe.runAudit() : null;
        const activeTheme = document.getElementById('active-theme-name')?.textContent;
        const activeLayout = document.getElementById('active-layout-name')?.textContent;
        const inlinedCore = document.getElementById('nov-xs-core-styles')?.textContent.length;
        return { bodyBg, primary, activeTheme, activeLayout, inlinedCore, probePassed: probe?.passed, issues: probe?.issues };
      })()
    `,
    returnByValue: true
  })).result.value;
  console.log('file:/// URL result:\n', JSON.stringify(fileRes, null, 2));

  ws.close();
} finally {
  chrome.kill('SIGKILL');
  process.exit(0);
}
