// Starts the real app (Kestrel + SQLite + the offline AI agent) for browser-audit.mjs's real-backend checks, so drift
// between the web components and the actual API cannot hide behind the suite's mock server.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';

export async function startApp(dll, contentRoot) {
  if (!fs.existsSync(dll)) throw new Error(`app not built: ${dll} (run dotnet build or ./vibe.ps1 check)`);
  const dataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'novxs-app-'));
  // Empty Ai__* beats user-secrets: the checks always run on the deterministic offline agent, never a paid provider.
  const env = { ...process.env, ASPNETCORE_ENVIRONMENT: 'Development', DatabasePath: path.join(dataDir, 'app.db'), Ai__Model: '', Ai__EmbeddingModel: '' };
  const proc = spawn('dotnet', [dll, '--urls', 'http://127.0.0.1:0', '--contentRoot', contentRoot], { cwd: contentRoot, env });
  let log = '';
  const url = await new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(`app did not start in 60s: ${log.slice(-500)}`)), 60000);
    proc.stdout.on('data', (chunk) => {
      log += chunk;
      const m = log.match(/Now listening on: (http:\/\/127\.0\.0\.1:\d+)/);
      if (m) { clearTimeout(timer); resolve(m[1]); }
    });
    proc.stderr.on('data', (chunk) => { log += chunk; });
    proc.on('exit', (code) => { clearTimeout(timer); reject(new Error(`app exited (${code}): ${log.slice(-500)}`)); });
  });
  for (let i = 0; i < 100 && !(await fetch(`${url}/health`).then((r) => r.ok, () => false)); i++) await new Promise((r) => setTimeout(r, 100));
  return {
    url,
    /** Stops the app; writes everything it logged to logFile (if given) for debugging a failed check. */
    async stop(logFile) {
      const exited = proc.exitCode !== null ? Promise.resolve() : new Promise((r) => proc.once('exit', r));
      proc.kill();
      await Promise.race([exited, new Promise((r) => setTimeout(r, 5000))]); // the files are free only once it has exited
      if (logFile) fs.writeFileSync(logFile, log);
      try { fs.rmSync(dataDir, { recursive: true, force: true }); } catch { /* SQLite may still hold the file for a moment */ }
    }
  };
}
