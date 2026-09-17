/* Developer-only integration runner. The library and worker implementations are Dart. */
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const crypto = require('node:crypto');

const packageRoot = path.resolve(__dirname, '../..');
const playwrightPath = process.env.PLAYWRIGHT_MODULE || require.resolve('playwright', {
  paths: [packageRoot],
});
const { chromium } = require(playwrightPath);
const wasmHarness = process.env.HARNESS_WASM === '1';
const counters = Object.create(null);
const streams = { limitedChunks: 0, limitedAborted: 0, slowAborted: 0, timeoutAborted: 0 };
const servers = [];

function listen(handler) {
  const server = http.createServer(handler);
  servers.push(server);
  return new Promise(resolve => server.listen(0, '127.0.0.1', () => {
    resolve({ server, origin: `http://127.0.0.1:${server.address().port}` });
  }));
}

function cors(response) {
  response.setHeader('Access-Control-Allow-Origin', '*');
  response.setHeader('Access-Control-Expose-Headers', '*');
  response.setHeader('Content-Type', 'text/html; charset=utf-8');
}

async function main() {
  let apiOrigin;
  const api = await listen((request, response) => {
    const uri = new URL(request.url, apiOrigin);
    const key = uri.pathname + (uri.pathname === '/page' ? uri.search : '');
    counters[key] = (counters[key] || 0) + 1;
    if (uri.pathname !== '/no-cors') cors(response);
    if (request.method === 'OPTIONS') {
      response.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
      response.setHeader('Access-Control-Allow-Headers', '*');
      response.writeHead(204).end();
      return;
    }
    if (uri.pathname === '/ok' || uri.pathname === '/no-cors') {
      response.end('<main><p>Research evidence from a cross-origin HTTP fixture.</p></main>');
    } else if (uri.pathname === '/large-declared') {
      response.setHeader('Content-Length', '2048');
      response.end('a'.repeat(2048));
    } else if (uri.pathname === '/large-stream') {
      let sent = 0;
      response.flushHeaders();
      const timer = setInterval(() => {
        streams.limitedChunks++;
        response.write('b'.repeat(512));
        if (++sent === 64) { clearInterval(timer); response.end(); }
      }, 20);
      response.on('close', () => {
        clearInterval(timer);
        if (sent < 64) streams.limitedAborted++;
      });
    } else if (uri.pathname === '/redirect') {
      response.writeHead(302, { Location: `${apiOrigin}/redirect-destination` }).end();
    } else if (uri.pathname === '/redirect-destination') {
      response.end('This endpoint must never be reached by a redirected request.');
    } else if (uri.pathname === '/slow') {
      response.flushHeaders();
      response.write('starting body');
      const timer = setInterval(() => response.write(' more data'), 25);
      response.on('close', () => { clearInterval(timer); streams.slowAborted++; });
    } else if (uri.pathname === '/timeout') {
      response.flushHeaders();
      response.write('body will stall');
      response.on('close', () => streams.timeoutAborted++);
    } else if (uri.pathname === '/serp') {
      response.end(['a#one', 'a#two', 'copy', 'b'].map(id => (
        `<article class="result"><a href="${apiOrigin}/page?id=${id}">Research evidence</a>` +
        '<p class="snippet">A useful research result.</p></article>'
      )).join(''));
    } else if (uri.pathname === '/page') {
      const id = uri.searchParams.get('id');
      const text = id === 'b'
        ? 'Research evidence follows independent measurements and reproducible observations.'
        : 'Research evidence explains ownership and safe concurrency in detailed technical terms.';
      response.end(`<html><head><title>Research evidence</title></head><body><nav>cookie menu noise</nav>` +
        `<main><h1>Research evidence</h1><p>${text}</p></main></body></html>`);
    } else {
      response.writeHead(404).end('Fixture not found');
    }
  });
  apiOrigin = api.origin;

  const assets = new Map([
    ['/browser_harness.js', path.join(packageRoot, 'test/assets/browser_harness.js')],
    ['/browser_harness.mjs', path.join(packageRoot, 'test/assets/browser_harness.mjs')],
    ['/browser_harness.wasm', path.join(packageRoot, 'test/assets/browser_harness.wasm')],
    ['/cpu_fixture_worker.js', path.join(packageRoot, 'test/assets/cpu_fixture_worker.js')],
    ['/web_research_worker.js', path.join(packageRoot, 'web/web_research_worker.js')],
  ]);
  const app = await listen((request, response) => {
    const pathname = new URL(request.url, 'http://localhost').pathname;
    if (pathname === '/') {
      response.setHeader('Content-Type', 'text/html; charset=utf-8');
      const boot = wasmHarness
        ? `<script type="module">
            import {compileStreaming} from '/browser_harness.mjs';
            try {
              const compiled = await compileStreaming(fetch('/browser_harness.wasm'));
              const app = await compiled.instantiate({});
              app.invokeMain();
            } catch (error) {
              globalThis.webResearchBrowserResult = {
                passed: 0, failed: 1,
                tests: [{name: 'Wasm bootstrap', passed: false, error: String(error)}]
              };
            }
          </script>`
        : '<script defer src="/browser_harness.js"></script>';
      response.end('<!doctype html><html><head><meta charset="utf-8"></head><body>' +
        boot + '</body></html>');
      return;
    }
    const file = assets.get(pathname);
    if (!file || !fs.existsSync(file)) { response.writeHead(404).end(); return; }
    response.setHeader('Content-Type', pathname.endsWith('.wasm')
      ? 'application/wasm' : 'text/javascript; charset=utf-8');
    response.setHeader('Cache-Control', 'public, max-age=600');
    fs.createReadStream(file).pipe(response);
  });

  const browser = await chromium.launch({
    headless: true,
    executablePath: process.env.CHROME_EXECUTABLE || undefined,
    args: ['--no-sandbox'],
  });
  let pageErrors = [];
  try {
    const page = await browser.newPage();
    page.on('pageerror', error => pageErrors.push(String(error)));
    await page.goto(`${app.origin}/?api=${encodeURIComponent(apiOrigin)}`);
    await page.waitForFunction(() => globalThis.webResearchBrowserResult !== undefined, undefined, { timeout: 180000 });
    const result = await page.evaluate(() => globalThis.webResearchBrowserResult);
    // Let the server observe connection termination before checking its counters.
    await new Promise(resolve => setTimeout(resolve, 200));
    const serverChecks = {
      redirectWasNeverFollowed: !counters['/redirect-destination'],
      streamingLimitAbortedEarly: streams.limitedAborted > 0 && streams.limitedChunks < 64,
      cancellationAbortedSocket: streams.slowAborted > 0,
      timeoutAbortedSocket: streams.timeoutAborted > 0,
      fragmentVariantsFetchedOnce: counters['/page?id=a'] === 1,
    };
    const serverFailures = Object.values(serverChecks).filter(value => !value).length;
    const workerSha256 = crypto.createHash('sha256')
      .update(fs.readFileSync(assets.get('/web_research_worker.js'))).digest('hex');
    const report = { ...result, target: wasmHarness ? 'wasm' : 'javascript', browser: await browser.version(),
      workerSha256, serverChecks, streams, counters, pageErrors };
    process.stdout.write(JSON.stringify(report, null, 2) + '\n');
    if (result.failed || serverFailures || pageErrors.length) process.exitCode = 1;
  } finally {
    await browser.close();
  }
}

main().catch(error => {
  process.stderr.write(String(error.stack || error) + '\n');
  process.exitCode = 1;
}).finally(async () => {
  for (const server of servers) {
    server.closeAllConnections();
    await new Promise(resolve => server.close(resolve));
  }
});
