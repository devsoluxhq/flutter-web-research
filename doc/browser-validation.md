# Browser validation for web_research 1.0.0

The browser integration suite uses a real headless Chromium process and the
compiled production Dart worker. It verifies the complete research pipeline
against two local HTTP origins, so the browser enforces its normal CORS rules.
The runner also inspects HTTP server counters independently of the Dart results.

The verified environment is **Dart 3.14.3 (Flutter 3.50.3) on macOS arm64**,
with **Google Chrome 158.0.8127.108** driven by Playwright 1.64.1. Both the
**JavaScript and Wasm application targets passed all 14 browser scenarios and
all 5 independent server checks**, with no unexpected
browser page errors. Their machine-readable results are generated at
`build/browser-results.json` and `build/browser-wasm-results.json`, including the
SHA-256 fingerprint of the exact production worker used for each run. The verified
result snapshots are included as
[`browser-javascript-results.json`](browser-javascript-results.json) and
[`browser-wasm-results.json`](browser-wasm-results.json).

The production worker rebuilt with Dart 3.14.3 is **6,436,678 bytes**, with
SHA-256 `112e609c90bcd0d0601d539cfb4f53c132aa33adda4449b4788c9e45c628c088`.
Both result snapshots record this exact fingerprint and all 18 tokenizer
integration assertions passing. These measurements describe the Dart 3.14.3
optimized JavaScript artifact; another compiler version may produce different
bytes while preserving behavior.

## Integrated tokenizer coverage

The production worker and test tokenizer worker compile the local
`package:web_research/tokenizer.dart` implementation.

The tokenizer conformance scenario also executes 18 integration assertions in a
real worker: repeated and skipped special markers, explicit special-marker
permission, overlapping custom markers, Unicode and malformed-surrogate
round trips, defensive token bytes, immutable vocabulary maps, a custom marker
named `all`, and unsigned token ranks. The same assertions run through both the
JavaScript and Wasm application messaging paths.

## Reproduce the suite

Install Node.js and Playwright as developer tooling, then install Chromium with
`npx playwright install chromium`. Playwright and the Node runner are not runtime
dependencies of the Dart library. From the package root:

```sh
dart pub get
dart compile js -O2 --no-source-maps tool/web_worker.dart -o web/web_research_worker.js
dart compile js -O2 --no-source-maps test/browser_harness.dart -o test/assets/browser_harness.js
dart compile js -O2 --no-source-maps test/assets/cpu_fixture_worker.dart -o test/assets/cpu_fixture_worker.js
mkdir -p build
node test/assets/run_browser_tests.cjs > build/browser-results.json
dart compile wasm --no-source-maps test/browser_harness.dart -o test/assets/browser_harness.wasm
HARNESS_WASM=1 node test/assets/run_browser_tests.cjs > build/browser-wasm-results.json
```

The runner resolves an installed `playwright` package through normal Node module
resolution. If Playwright is installed in a separate tooling directory, set
`PLAYWRIGHT_MODULE` to its absolute module path. Set `CHROME_EXECUTABLE` to use a
specific Chromium executable. `TMPDIR` can select an alternative temporary
directory for the browser process.

The Wasm test loads the generated `.mjs` bootstrap, compiles the `.wasm` response
with `compileStreaming`, instantiates it, and invokes the Dart entry point. The
CPU worker stays JavaScript compiled from the same Dart production source. This
tests the Wasm-to-JavaScript worker boundary, including JavaScript integer values
that `dartify` represents as Dart doubles on the Wasm target.

The runner starts both fixture servers, launches Chromium, waits for the Dart
harness, prints JSON, and closes the browser and servers. A failed Dart assertion,
an unexpected browser page error, or a failed server-side check produces a
nonzero exit status.

## Verified behavior

| Scenario | Assertion |
| --- | --- |
| Explicit worker configuration | Missing `webWorkerUri` fails with `web_worker_required`. |
| Production HTML worker | DOM extraction removes navigation while preserving Unicode, title, and code. |
| Ranking and BPE packing | Both supported encodings count the complete attributed context and enforce global and per-source token limits. |
| Tokenizer conformance | `cl100kBase` and `o200kBase` match the English and Japanese token-ID vectors in the [OpenAI tokenizer examples](https://developers.openai.com/cookbook/examples/how_to_count_tokens_with_tiktoken). |
| Running worker cancellation | A test worker announces that its CPU loop has started; cancellation terminates it and releases the executor slot. |
| Default browser policy | Browser-managed networking remains disabled unless explicitly accepted. |
| URL policy after opt-in | URL credentials and private literal addresses remain blocked without the corresponding private-network opt-in. |
| CORS success | Cross-origin HTML bytes are read successfully when the server permits them. |
| CORS rejection | A response without CORS permission produces a typed network failure. |
| Response limits | Declared and streamed over-limit bodies are rejected. |
| Redirect restrictions | Browser redirects fail instead of reaching a destination that was not validated. |
| HTTP cancellation | Cancelling an active streamed response produces typed cancellation. |
| HTTP deadline | A stalled response body is aborted when its deadline expires. |
| Complete engine pipeline | HTML search, fusion, fragment removal, fetch, extraction, ranking, exact aliases, and context packing work together. |

The fixture server separately verifies that:

1. The redirect destination receives no request.
2. The streamed body limit closes the response before all scheduled chunks are sent.
3. Explicit cancellation closes its streamed response.
4. The request deadline closes its stalled response.
5. URL variants that differ only by fragment fetch the semantic query URL once.

## Interpretation boundaries

This suite establishes behavior for the tested Chromium build. It does not
establish compatibility with every Safari or Firefox version, mobile WebView,
Content Security Policy, or application deployment. Live search services and
their changing access policies are outside these fixture tests.

Browsers do not expose pre-socket DNS inspection or address pinning. Default
browser networking therefore fails closed. The explicit browser-network option
accepts that platform boundary and still relies on CORS and the implemented URL
and redirect restrictions. Native DNS enforcement is tested separately.

All parser and tokenizer work executes in background workers. The suite does
not measure or guarantee a Flutter application's frame rate. Cold BPE startup
can take seconds because each cancellable one-shot worker loads its own encoding
tables. Cancellation timing in the JSON report is an observation on this host,
not a wall-clock guarantee for every browser or device.

The test-only worker contains tokenizer checks and an infinite CPU loop used to
verify cancellation after execution begins. These extra operations are absent
from the production worker dispatcher.
