const fs = require('node:fs');
const path = require('node:path');
const http = require('node:http');
const crypto = require('node:crypto');
const {chromium} = require(process.env.PLAYWRIGHT_MODULE || 'playwright');
const root = path.resolve(process.argv[2]);
const requests = [];
const contentTypes = {
  '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8', '.json': 'application/json',
  '.wasm': 'application/wasm', '.ttf': 'font/ttf', '.otf': 'font/otf',
};
const server = http.createServer((request, response) => {
  const url = new URL(request.url, 'http://localhost');
  requests.push(url.pathname);
  const file = path.resolve(root, '.' + (url.pathname === '/' ? '/index.html' : url.pathname));
  if (!file.startsWith(root + path.sep) || !fs.existsSync(file)) {
    response.writeHead(404).end('not found'); return;
  }
  response.setHeader('Content-Type', contentTypes[path.extname(file)] || 'application/octet-stream');
  response.setHeader('Cross-Origin-Opener-Policy', 'same-origin');
  response.setHeader('Cross-Origin-Embedder-Policy', 'require-corp');
  fs.createReadStream(file).pipe(response);
});

(async () => {
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const origin = `http://127.0.0.1:${server.address().port}`;
  const browser = await chromium.launch({
    executablePath: process.env.CHROME_EXECUTABLE,
    headless: true,
    args: ['--no-sandbox', '--enable-features=WebAssemblyGarbageCollection'],
  });
  const messages = [], errors = [], remoteRequests = [];
  try {
    const page = await browser.newPage();
    await page.addInitScript(() => {
      const OriginalWorker = globalThis.Worker;
      globalThis.researchWorkerStats = {created: 0, terminated: 0};
      globalThis.Worker = new Proxy(OriginalWorker, {
        construct(target, args) {
          const worker = Reflect.construct(target, args);
          if (String(args[0]).includes('web_research_worker.js')) {
            globalThis.researchWorkerStats.created++;
            const terminate = worker.terminate.bind(worker);
            worker.terminate = () => {
              globalThis.researchWorkerStats.terminated++;
              terminate();
            };
          }
          return worker;
        },
      });
    });
    page.on('console', message => messages.push(message.text()));
    page.on('pageerror', error => errors.push(String(error)));
    page.on('request', request => {if (!request.url().startsWith(origin) && !request.url().startsWith('blob:')) remoteRequests.push(request.url());});
    await page.goto(origin);
    const deadline = Date.now() + 180000;
    while (!messages.some(message => /WEB_RESEARCH_COMPAT_(SUCCESS|FAILURE)/.test(message))) {
      if (Date.now() > deadline) throw new Error('Flutter browser research timed out: ' + messages.join('\n'));
      await page.waitForTimeout(100);
    }
    const workers = await page.evaluate(() => globalThis.researchWorkerStats);
    const usedWasm = requests.includes('/main.dart.wasm');
    const usedJavaScript = requests.includes('/main.dart.js');
    const expectedWasm = path.basename(root) === 'web-wasm';
    const workerSha256 = crypto.createHash('sha256')
      .update(fs.readFileSync(path.join(root, 'web_research_worker.js')))
      .digest('hex');
    const encodingTokens = Object.fromEntries(messages.flatMap(message => {
      const match = /^WEB_RESEARCH_COMPAT_ENCODING (\w+) tokens=(\d+)$/.exec(message);
      return match ? [[match[1], Number(match[2])]] : [];
    }));
    const report = {
      encodingTokens,
      usedWasm, usedJavaScript, workerSha256,
      target: path.basename(root), browser: await browser.version(), messages, errors,
      workers, remoteRequests,
      passed: messages.includes('WEB_RESEARCH_COMPAT_SUCCESS') && errors.length === 0 &&
        workers.created >= 4 && workers.created === workers.terminated &&
        (expectedWasm ? usedWasm && !usedJavaScript : usedJavaScript && !usedWasm),
    };
    process.stdout.write(JSON.stringify(report, null, 2) + '\n');
    if (!report.passed) process.exitCode = 1;
  } finally {await browser.close();}
})().catch(error => {
  process.stderr.write(String(error.stack || error) + '\n'); process.exitCode = 1;
}).finally(() => {server.closeAllConnections(); server.close();});
