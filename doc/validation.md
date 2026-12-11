# Validation for web_research 1.0.0

This record describes checks performed on the delivered package. It is not an independent security audit or a claim that a Flutter application was run on every supported operating system.

## Toolchains and checks

| Check | Result |
| --- | --- |
| Declared Dart SDK | `^3.14.3` (language version 3.14) |
| Minimum and primary SDK, Dart 3.14.3 bundled with Flutter 3.50.3, macOS arm64 | Dependency resolution, `dart analyze --fatal-infos`, and formatting passed; 175 of 176 native tests passed and one optional public-network test skipped; 115 platform-independent tests passed compiled to JavaScript on Node.js 24.24.0 |
| Current Flutter stable, official Flutter 3.50.3 / Dart 3.14.3 | Consumer dependency resolution and `flutter analyze --fatal-infos --fatal-warnings` passed; all 4 native Flutter tests passed, using real isolates and widget rendering |
| Flutter release Web applications | JavaScript and WebAssembly builds passed; both actual applications ran successfully in Chrome, using both encodings and terminating all 4 created research workers per run |
| Native AOT | `example/offline.dart` compiled to a macOS arm64 executable and ran the actual isolate/extraction/ranking/BPE pipeline; output was 269 Unicode characters and 53 cl100k tokens under a 256-token limit |
| Browser JavaScript and WebAssembly, Google Chrome 158.0.8127.108 | Each app target passed 14 browser scenarios and 5 independent server checks with zero page errors; see [browser-validation.md](browser-validation.md) |
| Registry publish validation | `dart pub publish --dry-run` on a clean checkout of the release commit reported no validation warnings; the compressed archive is about 5 MB, most of it the two tokenizer vocabularies and the compiled browser worker |

The native suite covers engine-wide fetch admission, eight-URL selection, partial failures, source fusion, unsafe destinations, DNS answer inspection, address pinning, streamed body caps, gzip expansion, redirects, cancellation, worker cleanup, HTML/plain-text extraction, exact and near deduplication, and strict context budgets. The integrated tokenizer is tested against fixed token-ID vectors for both encodings, including published multilingual vectors and long-piece reference vectors, plus special-token, vocabulary-validation, and API safety regressions and a check that long single-script runs encode without quadratic cost. Extraction tests cover hostile pages that try to leave code fences open, imitate source attribution, split list markers across nodes, declare invalid ports, or declare their charset only in `<meta>`.

The Flutter SDK revision `493b58a7f990b9f69491a0116208c713946ece77` was checked against the official stable release metadata on **2026-12-11**. The SDK is a Homebrew-managed Git checkout, so no release archive hash was checked. The Flutter consumer uses the package through a path dependency. Both release applications packed the same fixture to **95 cl100k tokens** and **83 o200k tokens**, produced no page errors, and made no external requests. The browser's automatic `/favicon.ico` request returns 404 because the example ships no favicon; it is logged as a console message, not a page error. The Wasm check observed `main.dart.wasm` and no request for `main.dart.js`, confirming that the application did not fall back to JavaScript. The research CPU worker itself is Dart compiled to JavaScript in both application targets.

Exact Flutter SDK, dependency, build, and runtime results are in [flutter-validation.json](flutter-validation.json), with separate [JavaScript](flutter-browser-js.json) and [Wasm](flutter-browser-wasm.json) browser records. Minimum-Dart results are in [minimum-dart-validation.json](minimum-dart-validation.json). The Flutter consumer's fixture transport tests Flutter integration; the separate library and browser transport suites test network policy and streaming.

HTTPS tests run a real local TLS server. They confirm success with an explicitly trusted test certificate, original-hostname validation against the pinned connection, hostname mismatch rejection, untrusted-certificate rejection, encrypted request bodies, and TCP closure during a stalled TLS handshake. The test certificate and key are public test fixtures, not application credentials. The default library uses the platform's normal trusted roots.

On macOS, `dart:io` delegates certificate evaluation to the platform trust service, which requires TLS server certificates to carry the `serverAuth` extended key usage and to be valid for at most 825 days. The fixture in `test/transport_test.dart` meets both requirements and is valid until **2029-03-15**; its comment contains the `openssl` command to regenerate it before then.

The optional public `https://example.com/` test remains opt-in through `WEB_RESEARCH_LIVE_TESTS=1` and was skipped. Live Serper or DuckDuckGo availability was not validated with production credentials or relied on by deterministic tests.

## Reproduce native validation

From this package directory:

```sh
dart pub get
dart run tool/format.dart --check
dart analyze --fatal-infos
dart test --reporter expanded
dart test -p node test/cpu_test.dart test/extract_test.dart test/providers_test.dart test/ranking_test.dart test/tokenizer_test.dart test/wire_test.dart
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
| `crypto` | 3.0.8 | 3.4 |
| `html` | 0.15.8 | 3.6 |
| `web` | 1.1.2 | 3.13 |

Development dependencies resolve to `lints` 6.1.0 and `test` 1.34.0. The Flutter consumer additionally resolves `material_ui` 1.13.0, which replaces the deprecated `package:flutter/material.dart` import. `pubspec.lock` identifies the tested resolution; it is excluded from the publish payload for this reusable library. Consumers resolve their own dependency graph within the manifest constraints.

Consumers resolve the package from pub.dev with `web_research: ^1.0.0`; a path dependency on a source checkout also works for development. Registry-side analysis and scoring happen on pub.dev after upload and are not part of these local checks.

## Limits of this evidence

Native tests for this record ran on macOS arm64. iOS, Android, macOS, and Windows application builds and device lifecycle tests remain the integrating application's responsibility. The browser checks use a real browser and two local origins; arbitrary public-site CORS policies, scraper changes, anti-bot challenges, and provider accounts remain external conditions.

Worker execution reduces UI-thread CPU work, but the measured tests do not establish a 120 FPS guarantee. Tokenizer initialization and worker startup have noticeable cold-start costs. Browser networking cannot implement DNS inspection or socket pinning; those platform limits are documented in the README and architecture guide.

Archived browser run records are [JavaScript](browser-javascript-results.json) and [WebAssembly](browser-wasm-results.json). Each records the SHA-256 of the production worker used in that run. Compare that value with the distributed `web/web_research_worker.js` when reproducing the checks.
