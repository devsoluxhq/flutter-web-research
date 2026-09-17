# Validation for web_research 0.1.0

This record describes checks performed on the delivered package. It is not an independent security audit or a claim that a Flutter application was run on every supported operating system.

## Toolchains and checks

| Check | Result |
| --- | --- |
| Declared Dart SDK | `>=3.11.0 <4.0.0` |
| Minimum SDK, official Dart 3.11.0 | Locked dependency resolution, strict analysis, and formatting passed; 198 native tests passed; one optional public-network test skipped |
| Primary SDK, official Dart 3.13.4, Linux x64 | Strict analysis and formatting passed; 198 native tests passed; one optional public-network test skipped |
| Current Flutter stable, official Flutter 3.47.4 / Dart 3.13.3 | Consumer dependency resolution and analysis passed; all 4 native Flutter tests passed, using real isolates and widget rendering |
| Flutter release Web applications | JavaScript and WebAssembly builds passed; both actual applications ran successfully in Chromium, using both encodings and terminating all 4 created research workers per run |
| Native AOT | `example/offline.dart` compiled to a Linux executable and ran the actual isolate/extraction/ranking/BPE pipeline; output was 267 Unicode characters and 53 cl100k tokens under a 256-token limit |
| Browser JavaScript and WebAssembly, Chromium 151.0.7922.34 | Each app target passed 14 browser scenarios and 5 independent server checks with zero page errors; see [browser-validation.md](browser-validation.md) |
| Registry publish validation | Not completed for this update: automatic approval review blocked `dart pub publish --dry-run` because it could contact pub.dev with project metadata or package contents |

The native suite covers engine-wide fetch admission, eight-URL selection, partial failures, source fusion, provider retirement, unsafe destinations, DNS answer inspection, address pinning, streamed body caps, gzip expansion, redirects, cancellation, worker cleanup, HTML/plain-text extraction, exact and near deduplication, and strict context budgets. The locally integrated tokenizer is tested against 46 fixed upstream 1.2.1 token-ID vectors, API safety regressions, and SHA-256 provenance checks for all 31 embedded vocabulary files. Both encodings are exercised.

The Flutter SDK was checked against the official stable release metadata on **2026-09-17**, and the downloaded archive's SHA-256 matched that metadata. The Flutter consumer uses the package through a path dependency. Both release applications packed the same fixture to **95 cl100k tokens** and **83 o200k tokens**, produced no page errors, and made no external requests. The Wasm check observed `main.dart.wasm` and no request for `main.dart.js`, confirming that the application did not fall back to JavaScript. The research CPU worker itself is Dart compiled to JavaScript in both application targets.

Exact Flutter SDK, dependency, build, and runtime results are in [flutter-validation.json](flutter-validation.json), with separate [JavaScript](flutter-browser-js.json) and [Wasm](flutter-browser-wasm.json) browser records. Minimum-Dart results are in [minimum-dart-validation.json](minimum-dart-validation.json). The Flutter consumer's fixture transport tests Flutter integration; the separate library and browser transport suites test network policy and streaming.

HTTPS tests run a real local TLS server. They confirm success with an explicitly trusted test certificate, original-hostname validation against the pinned connection, hostname mismatch rejection, untrusted-certificate rejection, encrypted request bodies, and TCP closure during a stalled TLS handshake. The test certificate and key are public test fixtures, not application credentials. The default library uses the platform's normal trusted roots.

The optional public `https://example.com/` test was attempted separately but the environment's OS resolver returned `EAI_AGAIN`. It remains opt-in through `WEB_RESEARCH_LIVE_TESTS=1`. Live Serper or DuckDuckGo availability was not validated with production credentials or relied on by deterministic tests.

## Reproduce native validation

From this package directory:

```sh
dart pub get
dart run tool/format.dart --check
dart analyze --fatal-infos
dart test --reporter expanded
dart run example/offline.dart
mkdir -p build
dart compile exe example/offline.dart -o build/offline
./build/offline
```

On Windows, use an `.exe` output name and the appropriate shell invocation. Use a separate checkout when comparing SDKs so package configuration and build outputs do not race between toolchains. The formatting helper preserves the original vocabulary-file bytes; strict analysis includes those files, and the provenance test verifies their hashes.

The Flutter consumer has its own commands in [example/flutter_app/README.md](../example/flutter_app/README.md). Root analysis excludes only that separate Flutter application; its own Flutter analyzer and CI job cover it. A JavaScript or Wasm release application still deploys the matching `web/web_research_worker.js` generated from this package's Dart source.

## Dependencies

| Runtime dependency | Resolved version | Declared minimum Dart |
| --- | --- | --- |
| `characters` | 1.4.1 | 3.4 |
| `crypto` | 3.0.7 | 3.4 |
| `html` | 0.15.7 | 3.6 |
| `web` | 1.1.1 | 3.4 |

The development test dependency requires Dart 3.11, matching the package's declared minimum. `pubspec.lock` is included in the source archive to identify the tested resolution; it is excluded from the publish payload for this reusable library. Consumers resolve their own dependency graph within the manifest constraints.

This distribution is usable through a path dependency. It has not been published to pub.dev, and registry-side package validation and name availability are not established by the local checks.

## Limits of this evidence

Native tests ran on Linux x64. iOS, Android, macOS, and Windows application builds and device lifecycle tests remain the integrating application's responsibility. The browser checks use a real browser and two local origins; arbitrary public-site CORS policies, scraper changes, anti-bot challenges, and provider accounts remain external conditions.

Worker execution reduces UI-thread CPU work, but the measured tests do not establish a 120 FPS guarantee. Tokenizer initialization and worker startup have noticeable cold-start costs. Browser networking cannot implement DNS inspection or socket pinning; those platform limits are documented in the README and architecture guide.

Archived browser run records are [JavaScript](browser-javascript-results.json) and [WebAssembly](browser-wasm-results.json). Each records the SHA-256 of the production worker used in that run. Compare that value with the distributed `web/web_research_worker.js` when reproducing the checks.
