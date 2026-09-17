# Real browser integration tests

The library and both workers are authored in Dart. The Node script in this
directory is developer tooling for launching Chromium and hosting local HTTP
fixtures on two different origins. It is not used by the library at runtime.

Install Playwright as developer tooling, then install its Chromium browser using
`npx playwright install chromium`. From the Dart package root, run:

```sh
dart pub get
dart compile js -O2 --no-source-maps tool/web_worker.dart -o web/web_research_worker.js
dart compile js -O2 --no-source-maps test/browser_harness.dart -o test/assets/browser_harness.js
dart compile js -O2 --no-source-maps test/assets/cpu_fixture_worker.dart -o test/assets/cpu_fixture_worker.js
node test/assets/run_browser_tests.cjs
dart compile wasm --no-source-maps test/browser_harness.dart -o test/assets/browser_harness.wasm
HARNESS_WASM=1 node test/assets/run_browser_tests.cjs
```

The runner normally resolves the installed `playwright` module and uses its
Chromium installation. Set `PLAYWRIGHT_MODULE` to an absolute Playwright module
path when it is installed outside the normal Node module search path. Set
`CHROME_EXECUTABLE` to use an explicitly installed Chromium executable. Set
`TMPDIR` when the operating system's default temporary directory is unavailable.

`HARNESS_WASM=1` boots the generated Wasm application and its `.mjs` loader. The
same production JavaScript Worker handles CPU jobs, exercising both directions
of the Wasm/JavaScript messaging boundary.

The runner prints JSON and exits nonzero on a failed assertion, a browser page
error, or an independent server-side verification failure. Redirect targets must
remain untouched, streamed over-limit bodies must stop early, cancellation and
deadlines must close their responses, and fragment variants must fetch once.

The Dart harness verifies the actual production Worker, Unicode extraction, both
BPE context budgets, published tokenizer vectors, configurable network policy,
CORS, body limits, cancellation, and the complete HTML-provider research flow.
The separate test worker also starts an observable infinite CPU loop. The parent
waits for its start notification before cancelling it; this proves termination
of running work rather than merely cancellation of a queued request.

Only Chromium is exercised by this runner. It does not establish support for
every browser version or measure application frame rate. Cold tokenizer startup
can take seconds, especially because each cancellable one-shot Worker loads its
own encoding tables. All tokenizer work remains off the UI thread.
