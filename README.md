# Flutter Web-Research

`web_research` turns search results or known source URLs into attributed, bounded Markdown context. It is a pure Dart library for Flutter mobile and desktop applications, Dart services, and browser applications. The package version is **1.0.0** and its organizational identifier is **`com.devsolux.web-research`**.

One `ResearchEngine` owns its asynchronous HTTP connections, concurrency limits, cancellation scopes, and CPU workers. HTML parsing, provider-response parsing, result fusion, extraction, ranking, deduplication, and tokenization run outside the application's main isolate. The library has no Flutter SDK dependency, native plugin, MethodChannel, FFI, or MCP integration.

Browser deployment requires an explicitly compiled Web Worker asset and an explicit browser-network policy. Browsers cannot expose DNS lookups or socket address pinning to Dart, and arbitrary websites often do not permit cross-origin reads. Those restrictions are described below; native and browser applications use the same research API.

## Install

The package declares Dart **`^3.14.3`**, the Dart SDK bundled with Flutter **3.50.3**. It is tested with **Flutter 3.50.3 / Dart 3.14.3**, the current stable Flutter release on **2026-12-11**, including native Flutter tests and actual JavaScript/WebAssembly release applications. Consult [docs/validation.md](docs/validation.md) for completed checks and exact targets. [Official Flutter release metadata](https://storage.googleapis.com/flutter_infra_release/releases/releases_macos.json)

Use this source distribution immediately through a path dependency:

```yaml
dependencies:
  web_research:
    path: ../web_research
```

After publishing this package under your own pub.dev account, consumers can depend on the release:

```yaml
dependencies:
  web_research: ^1.0.0
```

Run `dart pub get` in Dart projects or `flutter pub get` in Flutter projects. The `identifier` field is descriptive package metadata, also exported as `webResearchIdentifier`; it does not configure an Android application ID or an Apple bundle identifier.

Verify the package locally without network access or provider credentials:

```sh
dart run example/offline.dart
```

This executable supplies deterministic HTML through an injected transport, uses the real native CPU workers, and checks that the resulting attributed context fits a 256-token BPE budget.

A runnable Flutter consumer is included at `example/flutter_app`, with real background processing, both token encodings, cancellation, and widget tests. Its README includes native-test and browser-build commands.

## Research known URLs

```dart
import 'package:web_research/web_research.dart';

Future<ResearchReport> researchDartConcurrency() async {
  final engine = ResearchEngine.builder().build();
  try {
    return await engine.researchUrls(
      'Dart isolates asynchronous concurrency',
      [
        Uri.parse('https://dart.dev/language/isolates'),
        Uri.parse('https://dart.dev/libraries/async/async-await'),
      ],
    );
  } finally {
    await engine.close();
  }
}
```

The example owns an engine for one operation. An application service should create one engine, reuse it across requests, and close it when that service is disposed. Construction makes no network requests and starts no background worker.

Use `report.context.text` as the bounded research context supplied to your model. `report.sources` retains fuller content and scoring information for inspection. Sending both to the model would duplicate evidence and bypass the context budget.

## Search providers

For Google results through Serper, inject a runtime-provided credential:

```dart
ResearchEngine createSearchEngine(String serperApiKey) {
  return ResearchEngine.builder()
      .searchConfig(
        WebSearchConfig(
          providers: [SerperProvider(apiKey: serperApiKey)],
        ),
      )
      .build();
}

Future<ResearchReport> searchWith(ResearchEngine engine) {
  return engine.research(
    'Dart isolate cancellation',
    options: ResearchOptions(
      search: const SearchOptions(limit: 8, language: 'en', region: 'us'),
    ),
  );
}
```

`SerperProvider` sends its key only in `X-API-KEY` and follows no redirects. Do not embed a shared service credential in a distributed mobile binary or browser bundle. Let the application manage a user's own credential or route requests through an application-controlled service.

| Provider | Behavior in this release |
| --- | --- |
| `SerperProvider` | Google results through Serper's JSON endpoint; requires a Serper account and key. |
| `DuckDuckGoProvider` | Default credential-free HTML adapter. A page challenge or upstream markup change may yield no results. |
| `HtmlSearchProvider` | Configurable HTTP endpoint, CSS result/link/title/snippet selectors, query parameters, and request headers. Parsing runs in a CPU worker. |

Register multiple providers in `WebSearchConfig.providers`. Results are fused using reciprocal rank fusion by default, with configurable RRF weights and `rrfK`; `FusionStrategy.weighted` is also available. URL deduplication removes fragments while retaining query parameters. `ResearchOptions.providerIds` selects a subset of registered providers for one request.

HTML adapters are maintained code paths, but their upstream page structure is outside this package's control. Prefer an API with a service agreement when availability is a product requirement.

## Pipeline and bounded resources

Within one research operation, the stages execute in order: **search → fetch → extract → rank → deduplicate → pack**. Providers run concurrently during search; pages run concurrently within fetching and extraction. All fetches complete before extraction begins, and all extraction completes before ranking and packing.

| Control | Default | Maximum accepted by configuration |
| --- | --- | --- |
| Unique pages fetched per operation | 8 | 8 |
| Concurrent HTTP requests per engine | 4 | 4, shared by page fetches and provider requests |
| Concurrent CPU workers per engine | 2 | 2 |
| Concurrent research operations | 2 | 2; up to 16 additional operations can wait |
| Request deadline | 20 seconds | 20 seconds, including queueing and redirects |
| Whole-operation deadline | 90 seconds | 5 minutes, including admission wait |
| Decoded response body | 2 MiB | 2 MiB |
| Native redirects | 5 | 5; browser transport rejects every redirect |
| Parsed HTML elements | 20,000 | 20,000 |
| DOM element depth | 64 | 64 |
| Markdown per extracted page | 512 KiB | 512 KiB |
| Packed context | 32,000 Unicode scalar values | Configurable up to 512,000 |
| Packed context per source | 8,000 Unicode scalar values | Configurable up to 512,000 |

The HTTP response limit is enforced while streaming decoded bytes. HTML input is also checked after charset decoding. DOM size and depth are checked iteratively before selectors and recursive Markdown conversion. The HTML parser builds its DOM before that structural check, so these bounds do not create a hard per-worker heap limit.

Extraction selects structural main content, removes common boilerplate, preserves Markdown code fences, lists, tables, and safe links, and records available publisher metadata. It does not execute JavaScript, render CSS, bypass challenges, or extract PDF documents. Plain-text responses are preserved inside a collision-safe Markdown fence. Unsupported character encodings fail explicitly; malformed UTF-8 is retained with an extraction warning.

## Inspectable scoring and deduplication

Each retained `RankedSource` contains its final `score` and `ScoreBreakdown`:

```text
score = clamp01(
  (0.75 × bodyCoverage + 0.20 × titleCoverage + 0.05 × sourcePriority)
  × (1 − 0.65 × linkDensity)
  × (1 − 0.60 × repetitionRatio)
)
```

Coverage measures the proportion of distinct query words found in visible body text or the title. Destination URLs do not contribute body terms. `sourcePriority` defaults to `0.5`; explicit host preferences belong in `RankingOptions.sourcePriorities`. Repetition uses repeated five-word shingles. The score measures lexical relevance and repetition, not factual correctness or the trustworthiness of a publisher.

Exact duplicates use SHA-256 over extracted Markdown followed by a full equality check. Alternate URLs remain in `RankedSource.exactCopies`. Near duplicates use five-word shingle Jaccard similarity with a default threshold of `0.90`. They remain in `report.sources` with `similarTo` populated, while packing selects at most one member of each similarity group.

## Character and token budgets

```dart
final engine = ResearchEngine.builder()
    .config(
      ResearchConfig(
        context: ContextOptions(
          maxCharacters: 24000,
          maxCharactersPerSource: 6000,
          tokenBudget: TokenBudget(
            maxTokens: 6000,
            maxTokensPerSource: 1500,
            encoding: TokenEncoding.o200kBase,
          ),
        ),
      ),
    )
    .build();
```

Each source starts with a `## Source N: title` heading and a `URL: <...>` line, and sources are separated by a `---` line. Page Markdown cannot reproduce these: page headings are demoted two levels (`<h1>` becomes `###`), `<hr>` becomes `***`, line-start Markdown syntax in page text is escaped, and an unterminated code fence is closed before the next source. Page content is still untrusted text; treat it as evidence, not instructions.

Packing counts attribution, URLs, separators, and content in every budget. Character counts use Unicode scalar values (`String.runes`), rather than UTF-16 code units or grapheme clusters. Whole Markdown blocks are included or omitted; code fences, tables, and lists are not cut in half. An oversized atomic block can therefore produce an empty context even when a page has useful content.

When `tokenBudget` is absent, `context.tokens` is `null` and no encoder is initialized for the job. When enabled, the pure Dart tokenizer performs exact BPE counts for `cl100kBase` or `o200kBase`, including the assembled final context. This is not the full token count of your model request: system instructions, chat framing, tool definitions, and your other messages are outside this package's budget.

The tokenizer code and vocabulary files are part of this package and require no runtime downloads. BPE merging is O(n log n) per pre-tokenized piece, so long single-script runs cannot make packing quadratic. The vocabularies remain a meaningful size cost. The current optimized browser worker is approximately **6.4 MB uncompressed** with the supported encodings; exact output depends on compiler version and optimization. Initialization occurs in the CPU worker. Enabling token budgets is a runtime option; it does not download or initialize an external tokenizer package. See [docs/tokenizer.md](docs/tokenizer.md) for the integrated source, upstream provenance, local fixes, and optional synchronous API.

## Cancellation and ownership

Every engine research call accepts a `CancellationToken`:

```dart
final token = CancellationToken();
final result = engine.research(
  'Dart concurrency',
  cancellationToken: token,
);

// Call from the application's cancel or disposal handler.
token.cancel('The user started another query');

try {
  await result;
} on ResearchCancelledException {
  // Cancellation was expected by this owner.
}
```

`startResearch` and `startResearchUrls` return a `ResearchOperation<ResearchReport>` with `result` and `cancel()`. `researchStream` starts when listened to, emits one final report, and cancels the operation when the subscription is cancelled. It is not a progress-event stream. Merely ignoring or dropping a Dart `Future` cannot signal cancellation; cancel explicitly, cancel the subscription, or call `engine.close()`.

Native execution uses owned `Isolate.spawn` workers so the engine retains a kill handle. Cancellation requests `Isolate.immediate` and waits for the exit notification before reusing capacity. Browser cancellation calls `Worker.terminate()`. `Isolate.run()` does not expose that kill handle, and Flutter's `compute` executes on the current event loop on Web, so neither can satisfy both requirements here. [Dart isolate APIs](https://dart.dev/language/isolates), [Flutter `compute` behavior](https://api.flutter.dev/flutter/foundation/compute.html)

Network cancellation aborts the active request or Fetch operation, response subscription, and pending connection task where the platform exposes it. An already-started native DNS resolver operation cannot itself be cancelled; a cancelled request never uses its eventual answer to open a socket. `close()` is asynchronous, idempotent, and also cancels active research.

Background workers prevent parser and tokenizer work from occupying the UI isolate. They do not guarantee 120 FPS: worker startup, message transfer, garbage collection, device load, and your UI's rendering and model serialization still need profiling.

## Native and Web policy

Native networking uses one reusable `dart:io` `HttpClient`. DNS answers are checked inside its connection factory, and a validated `InternetAddress` is passed directly to `RawSocket.startConnect`. HTTPS then uses `RawSecureSocket.secure` with the original hostname for TLS verification before exposing the connection to `HttpClient`. Private, loopback, and special-use destinations are blocked unless `allowPrivateNetworks` is explicitly enabled. URL credentials are always rejected, and redirects are validated hop by hop.

On Web, browser Fetch owns DNS, sockets, TLS, and forbidden headers. The built-in transport requires **`allowBrowserManagedNetwork: true`** and still validates literal addresses and URLs. It rejects redirects, omits credentials, enforces streamed body limits, and uses `AbortController`. Browser CORS policy remains in force. An application-controlled service or transport is necessary when the product requires native-style DNS enforcement or access to websites that do not permit CORS.

For Web CPU isolation, compile the supplied worker from this package's directory:

```sh
dart pub get
mkdir -p build
dart compile js -O2 tool/web_worker.dart -o build/web_research_worker.js
```

Copy `build/web_research_worker.js` to your Flutter application's `web/` directory and serve it from the same application origin. Configure the engine:

```dart
final engine = ResearchEngine.builder()
    .config(
      ResearchConfig(
        allowBrowserManagedNetwork: true,
        webWorkerUri: Uri.parse('web_research_worker.js'),
      ),
    )
    .build();
```

The relative worker URL resolves against the document base URI, including a Flutter application's configured base href. The worker must be returned as JavaScript rather than an HTML route fallback. The application CSP must permit the worker origin through `worker-src` and the intended network destinations through `connect-src`. Deploy the worker from the same package version as the calling application. The detailed setup and a cancellable Flutter widget are in [docs/flutter.md](docs/flutter.md).

## Results, errors, and extension points

`ResearchReport` contains `query`, `context`, ranked `sources`, page `failures`, and per-provider `searchOutcomes`. Collections are immutable snapshots. `toJson()` is available for application serialization. Provider failures and fetch/extraction failures preserve successful evidence from other sources. If every provider fails, the engine returns an empty report with those diagnostics rather than throwing an aggregate provider exception. An empty context requires checking diagnostics and budget omissions before treating it as an absence of information.

Invalid inputs, missing providers, closed engines, operation timeouts, cancellation, and CPU protocol failures use typed exceptions or argument errors. `close()` fails with `close_timeout` when an injected transport or CPU executor does not close within `requestTimeout`. Built-in providers skip a malformed or oversized result and keep the rest; a custom provider whose hits exceed the documented bounds is reported as failed. External JSON and worker replies are checked before typed models are constructed. The analyzer enables strict casts, inference, and raw-type checks; custom adapters remain responsible for obeying their contracts.

Implement `SearchProvider` to add a provider, and use the injected `ResearchTransport`, `CpuExecutor`, and cancellation token. `ResearchEngineBuilder.transport` and `.cpuExecutor` allow controlled integrations and deterministic tests. Ownership transfers to the engine, including `close()`. A custom transport is responsible for streaming limits, actual DNS/socket behavior, redirect handling, and cancellation; the engine can recheck URLs and result sizes but cannot inspect a hidden connection implementation.

| Dependency | Responsibility and runtime tradeoff |
| --- | --- |
| [`html`](https://pub.dev/packages/html) | Pure Dart HTML5 DOM parser; bounded input and worker execution contain expensive parsing. |
| [`crypto`](https://pub.dev/packages/crypto) | SHA-256 candidate fingerprints, with content equality checked before deduplication. |
| Integrated tokenizer source, based on [`tiktoken_tokenizer_gpt4o_o1`](https://pub.dev/packages/tiktoken_tokenizer_gpt4o_o1) 1.2.1 (BSD-2-Clause) | Local pure Dart BPE counts and both vocabularies; no tokenizer package dependency. |
| [`web`](https://pub.dev/packages/web) | Typed browser Fetch, streaming, abort, and Worker APIs; excluded from native implementations by conditional imports. |

Native HTTP uses the asynchronous Dart SDK directly because the connection factory must validate and pin DNS addresses before socket creation. Browser Fetch is used directly because the client must expose streamed bytes and immediate abort. No additional HTTP wrapper is required.

See [docs/architecture.md](docs/architecture.md) for scoring, limits, and boundary details; [docs/flutter.md](docs/flutter.md) for lifecycle and platform setup; and [example/](example/) for runnable native usage. Run `dart analyze` and `dart test` before distribution. This release is an implemented, tested library, not a claim of independent security auditing or runtime validation on every target device.

## License

Released under the [MIT License](LICENSE), copyright 2026 DevSolux. The integrated tokenizer in `lib/src/tokenizer/` is derived from [`tiktoken_tokenizer_gpt4o_o1`](https://pub.dev/packages/tiktoken_tokenizer_gpt4o_o1) 1.2.1 by Marcelo Glasberg; its BSD-2-Clause notice is kept in [lib/src/tokenizer/LICENSE](lib/src/tokenizer/LICENSE). Dependency licenses remain their respective authors' licenses.
