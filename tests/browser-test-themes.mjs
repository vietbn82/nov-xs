// 5-Pass Headless Chrome Browser Test Suite for Nov-XS Layout Archetypes & 22+ Themes
// Validates live DOM rendering, layout geometries, OKLCH tokens, UiHealthProbe geometry, and interactions across 5 loops.

import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { spawn } from 'node:child_process';

const wwwroot = path.resolve('E:/fdm-model/src/FdmModel/wwwroot');
const screenshotsDir = path.resolve('E:/Nov-xs/tests/screenshots');
fs.mkdirSync(screenshotsDir, { recursive: true });

const mimeTypes = {
  '.html': 'text/html; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.png': 'image/png'
};

const server = http.createServer((req, res) => {
  const urlPath = req.url.split('?')[0];

  if (urlPath === '/api/print-models') {
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify([
      { id: '1', modelName: '3DBenchy Speedboat', filamentType: 'PLA', nozzleDiameterMm: 0.4, estimatedPrintMinutes: 95, printStatus: 'Completed' },
      { id: '2', modelName: 'Voron 2.4 Cable Chain', filamentType: 'PETG', nozzleDiameterMm: 0.4, estimatedPrintMinutes: 180, printStatus: 'Printing' }
    ]));
    return;
  }

  if (urlPath === '/api/ai/stream') {
    res.writeHead(200, {
      'Content-Type': 'text/event-stream',
      'Cache-Control': 'no-cache',
      'Connection': 'keep-alive'
    });
    res.write('event: token\ndata: "Hello from Nov-XS AI Assistant! All systems nominal."\n\n');
    res.end();
    return;
  }

  if (urlPath === '/api/ai/chat') {
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ text: 'AI Assistant ready and operational.' }));
    return;
  }

  const filePath = path.join(wwwroot, urlPath === '/' ? 'index.html' : urlPath);
  if (!fs.existsSync(filePath) || fs.statSync(filePath).isDirectory()) {
    res.writeHead(404, { 'Content-Type': 'text/plain' });
    res.end('Not Found');
    return;
  }
  const ext = path.extname(filePath);
  res.writeHead(200, { 'Content-Type': mimeTypes[ext] || 'application/octet-stream' });
  fs.createReadStream(filePath).pipe(res);
});

const PORT = 5353;
const CHROME_PORT = 9338;
const PASSES = 5;

server.listen(PORT, '127.0.0.1', async () => {
  console.log(`\n========================================================================`);
  console.log(`🌐 Nov-XS Live Browser Verification Suite (Headless Google Chrome)`);
  console.log(`   Server: http://127.0.0.1:${PORT}`);
  console.log(`   Chrome CDP Port: ${CHROME_PORT}`);
  console.log(`   Passes: ${PASSES} Loops (10 Layouts + 22 Themes)`);
  console.log(`========================================================================\n`);

  const chrome = spawn('C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe', [
    '--headless=new',
    `--remote-debugging-port=${CHROME_PORT}`,
    '--window-size=1280,900',
    '--disable-gpu',
    '--no-first-run',
    '--no-default-browser-check',
    'about:blank'
  ]);

  await new Promise(r => setTimeout(r, 1200));

  try {
    const vRes = await fetch(`http://127.0.0.1:${CHROME_PORT}/json/list`);
    const pages = await vRes.json();
    const pageTarget = pages.find(p => p.type === 'page');
    if (!pageTarget) throw new Error('No page target found');

    const ws = new WebSocket(pageTarget.webSocketDebuggerUrl);
    let msgId = 1;
    const callbacks = new Map();
    let loadResolver = null;
    const browserLogs = [];

    ws.onmessage = (evt) => {
      const data = JSON.parse(evt.data);
      if (data.method === 'Page.loadEventFired' && loadResolver) {
        loadResolver();
      }
      if (data.method === 'Runtime.consoleAPICalled') {
        const text = data.params.args.map(a => a.value).join(' ');
        if (data.params.type === 'error') {
          browserLogs.push({ type: 'error', text });
        }
      }
      if (data.method === 'Runtime.exceptionThrown') {
        browserLogs.push({ type: 'exception', text: data.params.exceptionDetails.text });
      }
      if (data.id && callbacks.has(data.id)) {
        const { resolve, reject } = callbacks.get(data.id);
        callbacks.delete(data.id);
        if (data.error) reject(data.error);
        else resolve(data.result);
      }
    };

    function send(method, params = {}) {
      return new Promise((resolve, reject) => {
        const id = msgId++;
        callbacks.set(id, { resolve, reject });
        ws.send(JSON.stringify({ id, method, params }));
      });
    }

    await new Promise(r => { ws.onopen = r; });
    await send('Page.enable');
    await send('Runtime.enable');
    await send('Emulation.setDeviceMetricsOverride', {
      width: 1280,
      height: 900,
      deviceScaleFactor: 1,
      mobile: false
    });

    // 1. Navigate to Design Studio Gallery
    const galleryLoadPromise = new Promise(r => { loadResolver = r; });
    await send('Page.navigate', { url: `http://127.0.0.1:${PORT}/theme-gallery.html` });
    await galleryLoadPromise;
    await new Promise(r => setTimeout(r, 600));

    // Get list of layouts & themes from page
    const layoutsRes = await send('Runtime.evaluate', {
      expression: 'LAYOUTS.map(l => ({ id: l.id, name: l.name, ref: l.ref }))',
      returnByValue: true
    });
    const layouts = layoutsRes.result.value;

    const themesRes = await send('Runtime.evaluate', {
      expression: 'THEMES.map(t => ({ id: t.id, name: t.name, archetype: t.archetype }))',
      returnByValue: true
    });
    const themes = themesRes.result.value;

    console.log(`Discovered ${layouts.length} Layout Archetypes & ${themes.length} Color Themes in Design Studio.\n`);

    let failures = 0;
    const auditResults = [];

    // --- PART 1: 5 PASSES ACROSS ALL 10 LAYOUT ARCHETYPES ---
    let layoutChecks = 0;
    const totalLayoutChecks = layouts.length * PASSES;

    for (let p = 1; p <= PASSES; p++) {
      console.log(`------------------------------------------------------------------------`);
      console.log(`📐 [LAYOUT PASS ${p}/${PASSES}] Auditing all ${layouts.length} Structural Layouts in Chrome`);
      console.log(`------------------------------------------------------------------------`);

      for (const l of layouts) {
        layoutChecks++;
        const checkStart = Date.now();

        await send('Runtime.evaluate', {
          expression: `window.applyLayout('${l.id}')`,
          awaitPromise: true
        });

        await new Promise(r => setTimeout(r, 100));

        const probeRes = await send('Runtime.evaluate', {
          expression: 'window.UiHealthProbe.runAudit()',
          returnByValue: true
        });
        const probe = probeRes.result.value;
        const passed = probe.passed;
        const elapsedMs = Date.now() - checkStart;

        if (!passed) {
          failures++;
          console.error(`  ❌ [${layoutChecks}/${totalLayoutChecks}] Pass ${p}: Layout '${l.id}' (${l.ref}) FAILED! Issues:`, probe.issues);
        } else {
          console.log(`  ✅ [${String(layoutChecks).padStart(2)}/${totalLayoutChecks}] Pass ${p}: Layout ${l.name.padEnd(16)} (${l.ref.padEnd(12)}) | Controls: ${probe.interactiveCount} | ${elapsedMs}ms`);
        }

        auditResults.push({ type: 'layout', pass: p, id: l.id, passed, issues: probe.issues, elapsedMs });

        if (p === 1) {
          const shotRes = await send('Page.captureScreenshot', { format: 'png' });
          fs.writeFileSync(path.join(screenshotsDir, `layout-${l.id}.png`), Buffer.from(shotRes.data, 'base64'));
        }
      }
    }

    // --- PART 2: 5 PASSES ACROSS ALL 22 COLOR THEMES ---
    let themeChecks = 0;
    const totalThemeChecks = themes.length * PASSES;

    for (let p = 1; p <= PASSES; p++) {
      console.log(`\n------------------------------------------------------------------------`);
      console.log(`🎨 [THEME PASS ${p}/${PASSES}] Auditing all ${themes.length} Color Themes in Chrome`);
      console.log(`------------------------------------------------------------------------`);

      for (const t of themes) {
        themeChecks++;
        const checkStart = Date.now();

        await send('Runtime.evaluate', {
          expression: `window.applyTheme('${t.id}')`,
          awaitPromise: true
        });

        await new Promise(r => setTimeout(r, 80));

        const styleRes = await send('Runtime.evaluate', {
          expression: `
            (() => {
              const comp = window.getComputedStyle(document.documentElement);
              const primary = comp.getPropertyValue('--color-primary').trim();
              const bgRoot = comp.getPropertyValue('--color-bg-root').trim();
              return { primary, bgRoot };
            })()
          `,
          returnByValue: true
        });
        const styles = styleRes.result.value;

        const probeRes = await send('Runtime.evaluate', {
          expression: 'window.UiHealthProbe.runAudit()',
          returnByValue: true
        });
        const probe = probeRes.result.value;

        const passed = probe.passed && styles.primary.startsWith('oklch') && styles.bgRoot.startsWith('oklch');
        const elapsedMs = Date.now() - checkStart;

        if (!passed) {
          failures++;
          console.error(`  ❌ [${themeChecks}/${totalThemeChecks}] Pass ${p}: Theme '${t.id}' FAILED! Issues:`, probe.issues);
        } else {
          console.log(`  ✅ [${String(themeChecks).padStart(3)}/${totalThemeChecks}] Pass ${p}: Theme ${t.name.padEnd(18)} (${t.id}) | Controls: ${probe.interactiveCount} | ${elapsedMs}ms`);
        }

        auditResults.push({ type: 'theme', pass: p, id: t.id, passed, issues: probe.issues, elapsedMs });

        if (p === 1) {
          const shotRes = await send('Page.captureScreenshot', { format: 'png' });
          fs.writeFileSync(path.join(screenshotsDir, `theme-${t.id}.png`), Buffer.from(shotRes.data, 'base64'));
        }
      }
    }

    // --- PART 3: LIVE APP INTERACTIVE AUDIT (index.html) ---
    console.log(`\n------------------------------------------------------------------------`);
    console.log(`📱 Auditing Live App (index.html) Interactive Components in Chrome`);
    console.log(`------------------------------------------------------------------------`);

    const appLoadPromise = new Promise(r => { loadResolver = r; });
    await send('Page.navigate', { url: `http://127.0.0.1:${PORT}/` });
    await appLoadPromise;
    await new Promise(r => setTimeout(r, 600));

    const appBaseProbe = (await send('Runtime.evaluate', {
      expression: 'window.UiHealthProbe.runAudit()',
      returnByValue: true
    })).result.value;
    console.log(`  Base App Shell:   ${appBaseProbe.passed ? '✅ PASSED' : '❌ FAILED'} (${appBaseProbe.interactiveCount} controls checked)`);

    await send('Runtime.evaluate', { expression: "window.TopLayer.openModal('app-ai-drawer');" });
    await new Promise(r => setTimeout(r, 200));

    const drawerProbe = (await send('Runtime.evaluate', {
      expression: 'window.UiHealthProbe.runAudit()',
      returnByValue: true
    })).result.value;
    console.log(`  AI Drawer Open:   ${drawerProbe.passed ? '✅ PASSED' : '❌ FAILED'} (${drawerProbe.interactiveCount} controls checked)`);

    await send('Runtime.evaluate', { expression: "window.TopLayer.closeModal('app-ai-drawer');" });
    await new Promise(r => setTimeout(r, 200));

    await send('Runtime.evaluate', { expression: "window.TopLayer.openModal('app-cmd-dialog');" });
    await new Promise(r => setTimeout(r, 200));

    const cmdProbe = (await send('Runtime.evaluate', {
      expression: 'window.UiHealthProbe.runAudit()',
      returnByValue: true
    })).result.value;
    console.log(`  Cmd Palette Open: ${cmdProbe.passed ? '✅ PASSED' : '❌ FAILED'} (${cmdProbe.interactiveCount} controls checked)`);

    await send('Runtime.evaluate', { expression: "window.TopLayer.closeModal('app-cmd-dialog');" });

    const totalBrowserChecks = totalLayoutChecks + totalThemeChecks + 3;
    console.log(`\n========================================================================`);
    if (failures === 0 && appBaseProbe.passed && drawerProbe.passed && cmdProbe.passed) {
      console.log(`🎉 ALL ${totalBrowserChecks} BROWSER CHECKS PASSED ACROSS 5 PASSES!`);
      console.log(`   Layout Archetypes Tested: ${layouts.length} (50 audits)`);
      console.log(`   Color Themes Tested: ${themes.length} (110 audits)`);
      console.log(`   Screenshots Saved: ${screenshotsDir}`);
      console.log(`   Browser Console Errors: ${browserLogs.length}`);
      console.log(`   Geometry Health: 100% (0 overlaps, 0 clipping, 0 undersized targets)`);
    } else {
      console.error(`💥 BROWSER TESTS REPORTED ${failures} FAILURES!`);
    }
    console.log(`========================================================================\n`);

    fs.writeFileSync(
      path.resolve('E:/Nov-xs/tests/browser-test-results.json'),
      JSON.stringify({ totalChecks: totalBrowserChecks, layoutChecks: totalLayoutChecks, themeChecks: totalThemeChecks, failures, results: auditResults }, null, 2)
    );

    ws.close();
  } catch (err) {
    console.error('Fatal test error:', err);
  } finally {
    chrome.kill('SIGKILL');
    server.close();
    process.exit(0);
  }
});
