# web_research

[![pub package](https://img.shields.io/pub/v/web_research.svg)](https://pub.dev/packages/web_research)
[![pub points](https://img.shields.io/pub/points/web_research)](https://pub.dev/packages/web_research/score)
[![publisher](https://img.shields.io/pub/publisher/web_research)](https://pub.dev/publishers/devsolux.com/packages)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](https://github.com/devsoluxhq/flutter-web-research/blob/v1.0.0/LICENSE)

Turn web search results or known URLs into attributed, size-bounded Markdown
context for language-model applications, in pure Dart.

`web_research` searches, fetches, extracts, ranks, deduplicates, and packs web
pages into a context string with a hard character and optional exact token
budget. It runs in Flutter apps on mobile, desktop, and Web, and in Dart
command-line tools and servers. Parsing, ranking, and tokenization run in
cancellable isolates on native platforms and in a compiled Web Worker in
browsers, so they stay off the UI isolate.

The package has no Flutter SDK dependency, native plugin code, MethodChannel, or
FFI.

## Features

- **One pipeline:** search → fetch → extract → rank → deduplicate → pack, owned
  by a single reusable `ResearchEngine`.
- **Search providers:** Serper (Google results, API key), a credential-free
  DuckDuckGo HTML adapter, and a configurable `HtmlSearchProvider`. Multiple
  providers are fused with reciprocal rank fusion or weighted fusion.
- **Guarded networking:** HTTP(S) only, URL credentials rejected, private and
  special-use addresses blocked by default, redirects validated hop by hop, and
  streamed response size limits. On native platforms DNS answers are checked and
  the validated address is pinned when the socket is created.
- **Main-content extraction:** boilerplate removal and Markdown output that keeps
  code fences, lists, tables, and safe links, with publisher metadata.
- **Inspectable ranking:** lexical relevance scores with a full `ScoreBreakdown`,
  exact (SHA-256 plus equality) and near-duplicate (shingle Jaccard) detection.
- **Context budgets:** character limits and exact BPE token counts for
  `cl100k_base` and `o200k_base`, with an integrated tokenizer that needs no
  runtime downloads.
- **Cancellation and deadlines:** `CancellationToken`, operation handles,
  per-request and per-operation deadlines, and bounded concurrency.
- **Typed results:** immutable reports with ranked sources, page failures, and
  per-provider diagnostics, serializable with `toJson()`.

## Platform support

| Platform | Implementation | Verified for 1.0.0 |
| --- | --- | --- |
| Android | `dart:io` transport, owned isolates | Not run on a device |
| iOS | `dart:io` transport, owned isolates | Not run on a device |
| macOS | `dart:io` transport, owned isolates | Native test suite and an AOT executable on macOS arm64 |
| Linux | `dart:io` transport, owned isolates | Not run |
| Windows | `dart:io` transport, owned isolates | Not run |
| Web | Browser Fetch, compiled Web Worker (explicit setup) | Flutter JavaScript and WebAssembly release apps in Chrome 158 |

All native platforms share one implementation. Minimum operating-system versions
are those of your Flutter or Dart SDK; this package adds none of its own. Web use
requires deploying a compiled worker and opting in to browser-managed networking;
see [Web setup](#web-setup). Exact checks and their limits are recorded in
[doc/validation.md](https://github.com/devsoluxhq/flutter-web-research/blob/v1.0.0/doc/validation.md).

## Requirements

- Dart **3.14.3** or later (`sdk: ^3.14.3`).
- Flutter **3.50.3** or later when used in a Flutter app.

## Installation

```sh
dart pub add web_research
```

or, in a Flutter app:

```sh
flutter pub add web_research
```

This adds a dependency like:

```yaml
dependencies:
  web_research: ^1.0.0
```

Android release builds need the `android.permission.INTERNET` permission, and
sandboxed macOS apps need the `com.apple.security.network.client` entitlement.
The [Flutter integration guide](https://github.com/devsoluxhq/flutter-web-research/blob/v1.0.0/doc/flutter.md#native-platform-setup)
shows both.

## Quick start

Research a known set of URLs without a search provider:

```dart
import 'package:web_research/web_research.dart';

Future<void> main() async {
  final engine = ResearchEngine.builder().build();
  try {
    final report = await engine.researchUrls(
      'Dart isolates asynchronous concurrency',
      [
        Uri.parse('https://dart.dev/language/isolates'),
        Uri.parse('https://dart.dev/libraries/async/async-await'),
      ],
    );

    // Bounded, attributed Markdown to pass to your model.
    print(report.context.text);

    for (final failure in report.failures) {
      print('Skipped ${failure.url}: ${failure.code}');
    }
  } finally {
    await engine.close();
  }
}
```

Use `report.context.text` as the research context for your model.
`report.sources` keeps fuller content and scoring details for inspection; sending
both would duplicate evidence and bypass the budget.

Construction makes no network requests and starts no worker. In an application,
create one engine per service or screen, reuse it across requests, and close it
when its owner is disposed.

The package also includes offline examples that need no network access or
credentials:

```sh
dart run example/offline.dart
```

## Search the web

Pass a Serper API key provided at runtime:

```dart
import 'package:web_research/web_research.dart';

ResearchEngine createSearchEngine(String serperApiKey) {
  return ResearchEngine.builder()
      .searchConfig(
        WebSearchConfig(providers: [SerperProvider(apiKey: serperApiKey)]),
      )
      .build();
}

Future<ResearchReport> search(ResearchEngine engine) {
  return engine.research(
    'Dart isolate cancellation',
    options: ResearchOptions(
      search: const SearchOptions(limit: 8, language: 'en', region: 'us'),
    ),
  );
}
```

`SerperProvider` sends its key only in the `X-API-KEY` header and follows no
redirects. Do not embed a shared service key in a distributed mobile app or
browser bundle; use the user's own key or route requests through a service you
control.

| Provider | Behavior |
| --- | --- |
| `SerperProvider` | Google results through Serper's JSON API. Requires a Serper account and key. |
| `DuckDuckGoProvider` | Default credential-free HTML adapter. A challenge page or markup change upstream can yield no results. |
| `HtmlSearchProvider` | Configurable endpoint, CSS selectors for results, links, titles, and snippets, query parameters, and headers. |

Register several providers in `WebSearchConfig.providers`. Results use reciprocal
rank fusion by default, with configurable weights and `rrfK`;
`FusionStrategy.weighted` is also available. `ResearchOptions.providerIds`
selects a subset of providers for one request. HTML adapters depend on upstream
page structure outside this package's control; prefer an API with a service
agreement when availability matters.

## Character and token budgets

```dart
import 'package:web_research/web_research.dart';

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

Each source starts with a `## Source N: title` heading and a `URL: <...>` line,
and sources are separated by `---`. Page Markdown cannot imitate this framing:
page headings are demoted two levels, `<hr>` becomes `***`, line-start Markdown in
page text is escaped, and unterminated code fences are closed. Page content is
still untrusted text; treat it as evidence, not instructions.

Budgets count attribution, URLs, separators, and content. Character counts use
Unicode scalar values (`String.runes`). Whole Markdown blocks are included or
omitted, so code fences, tables, and lists are never cut in half. A single
oversized block can therefore leave the context empty.

When `tokenBudget` is set, `report.context.tokens` holds the exact BPE count of
the final context; otherwise it is `null` and no encoder is loaded. The count
covers only this context, not your system prompt or other messages. The
vocabularies are a meaningful size cost: the optimized browser worker is about
6.4 MB uncompressed. The synchronous encoders are also available through
`package:web_research/tokenizer.dart`; see
[doc/tokenizer.md](https://github.com/devsoluxhq/flutter-web-research/blob/v1.0.0/doc/tokenizer.md).

## Cancellation and lifecycle

Every research call accepts a `CancellationToken`:

```dart
import 'package:web_research/web_research.dart';

Future<void> runCancellable(ResearchEngine engine) async {
  final token = CancellationToken();
  final result = engine.research('Dart concurrency', cancellationToken: token);

  // Call from the application's cancel or dispose handler.
  token.cancel('The user started another query');

  try {
    await result;
  } on ResearchCancelledException {
    // Cancellation was expected by this owner.
  }
}
```

`startResearch` and `startResearchUrls` return a `ResearchOperation` with
`result` and `cancel()`. `researchStream` starts when listened to, emits one final
report, and cancels the operation when the subscription is cancelled. Dropping a
`Future` does not cancel work: cancel the token, cancel the subscription, or call
`engine.close()`.

On native platforms the engine owns `Isolate.spawn` workers and kills them on
cancellation; in browsers it calls `Worker.terminate()`. Network cancellation
aborts the active request and response stream. `close()` is asynchronous and
idempotent, and cancels any active research. Background workers keep parsing and
tokenization off the UI isolate, but they do not guarantee a frame rate; profile
your app.

## Web setup

Browser builds need two explicit steps.

1. Copy the compiled worker into your Flutter app's `web/` directory. The
   package ships it at `web/web_research_worker.js`, built from
   `tool/web_worker.dart`. The example app's
   [`tool/copy_worker.dart`](https://github.com/devsoluxhq/flutter-web-research/blob/v1.0.0/example/flutter_app/tool/copy_worker.dart)
   locates the resolved package and copies its worker; run it again after every
   package upgrade so the worker always matches the package version. To rebuild
   the worker yourself, run this from a checkout of the matching release tag:

   ```sh
   dart pub get
   mkdir -p build
   dart compile js -O2 --no-source-maps tool/web_worker.dart -o build/web_research_worker.js
   ```

2. Configure the engine:

   ```dart
   import 'package:web_research/web_research.dart';

   final engine = ResearchEngine.builder()
       .config(
         ResearchConfig(
           allowBrowserManagedNetwork: true,
           webWorkerUri: Uri.parse('web_research_worker.js'),
         ),
       )
       .build();
   ```

In browsers, Fetch controls DNS, sockets, and TLS, so DNS inspection and address
pinning are not possible. The browser transport therefore stays disabled until
`allowBrowserManagedNetwork` is set, still validates URLs and literal addresses,
rejects redirects, omits credentials, and enforces streamed size limits. Browser
CORS rules apply: most arbitrary websites do not allow cross-origin reads, so use
CORS-enabled sources or a service you control. Your Content Security Policy must
allow the worker (`worker-src`) and the network destinations (`connect-src`).
The [Flutter integration guide](https://github.com/devsoluxhq/flutter-web-research/blob/v1.0.0/doc/flutter.md#browser-worker-deployment)
covers base hrefs, hosting, and a complete cancellable widget.

## Limits

| Control | Default | Maximum |
| --- | --- | --- |
| Unique pages fetched per operation | 8 | 8 |
| Concurrent HTTP requests per engine | 4 | 4, shared by page fetches and providers |
| Concurrent CPU workers per engine | 2 | 2 |
| Concurrent research operations | 2 | 2; up to 16 more can wait |
| Request deadline | 20 seconds | 20 seconds, including queueing and redirects |
| Operation deadline | 90 seconds | 5 minutes, including admission wait |
| Decoded response body | 2 MiB | 2 MiB |
| Native redirects | 5 | 5; the browser transport rejects all redirects |
| Parsed HTML elements | 20,000 | 20,000 |
| DOM element depth | 64 | 64 |
| Markdown per extracted page | 512 KiB | 512 KiB |
| Packed context | 32,000 characters | 512,000 |
| Packed context per source | 8,000 characters | 512,000 |

Extraction does not execute JavaScript, render CSS, bypass bot challenges, or read
PDF documents. Plain-text responses are kept inside a collision-safe code fence.
Unsupported character encodings fail explicitly; malformed UTF-8 is kept with an
extraction warning.

## Scoring and deduplication

Each `RankedSource` has a `score` and a `ScoreBreakdown`:

```text
score = clamp01(
  (0.75 × bodyCoverage + 0.20 × titleCoverage + 0.05 × sourcePriority)
  × (1 − 0.65 × linkDensity)
  × (1 − 0.60 × repetitionRatio)
)
```

Coverage is the share of distinct query words found in the visible body text or
title. `sourcePriority` defaults to `0.5`; set host preferences with
`RankingOptions.sourcePriorities`. The score measures lexical relevance and
repetition, not factual accuracy or publisher trustworthiness.

Exact duplicates are grouped by SHA-256 of the extracted Markdown, confirmed by
full equality, and listed in `RankedSource.exactCopies`. Near duplicates (five-word
shingle Jaccard similarity of 0.90 or more by default) stay in `report.sources`
with `similarTo` set, and packing selects at most one source from each group.

## Results, errors, and extension points

`ResearchReport` contains `query`, `context`, ranked `sources`, page `failures`,
and per-provider `searchOutcomes`. Failures of one provider or page keep the
evidence from others. If every provider fails, the engine returns an empty report
with diagnostics instead of throwing. Check diagnostics and budget omissions
before treating an empty context as "no information".

Invalid input, missing providers, closed engines, timeouts, cancellation, and
worker protocol failures raise `ResearchException` (with a `code`),
`ResearchCancelledException`, or `ArgumentError`.

To extend the engine:

- Implement `SearchProvider` to add a search source.
- Pass a custom `ResearchTransport` to `ResearchEngineBuilder.transport` or a
  `CpuExecutor` to `.cpuExecutor` for controlled integrations and deterministic
  tests. The engine takes ownership and closes them. A custom transport is
  responsible for its own limits, DNS and socket behavior, redirects, and
  cancellation.

`webResearchVersion` and `webResearchIdentifier` (`com.devsolux.web-research`)
are exported as descriptive constants; the identifier does not configure an
Android application ID or Apple bundle identifier.

## Examples

The [`example/`](https://github.com/devsoluxhq/flutter-web-research/tree/v1.0.0/example)
directory contains runnable Dart programs:

| Example | What it shows |
| --- | --- |
| `offline.dart` | Full pipeline on deterministic local HTML with a 256-token budget; no network. |
| `research_urls.dart` | Research known documentation URLs without a search key. |
| `serper.dart` | Search through Serper using `SERPER_API_KEY` and exact token budgets. |
| `cancellation.dart` | Cancel a running operation through its handle. |

[`example/flutter_app`](https://github.com/devsoluxhq/flutter-web-research/tree/v1.0.0/example/flutter_app)
is a Flutter consumer with widget tests, both token encodings, lifecycle
cancellation, and JavaScript and WebAssembly builds.

## Documentation

- [API reference](https://pub.dev/documentation/web_research/latest/)
- [Architecture and implementation boundaries](https://github.com/devsoluxhq/flutter-web-research/blob/v1.0.0/doc/architecture.md)
- [Flutter integration guide](https://github.com/devsoluxhq/flutter-web-research/blob/v1.0.0/doc/flutter.md)
- [Integrated tokenizer](https://github.com/devsoluxhq/flutter-web-research/blob/v1.0.0/doc/tokenizer.md)
- [Validation record](https://github.com/devsoluxhq/flutter-web-research/blob/v1.0.0/doc/validation.md)
  and [browser validation](https://github.com/devsoluxhq/flutter-web-research/blob/v1.0.0/doc/browser-validation.md)

## Dependencies

| Package | Purpose |
| --- | --- |
| [`html`](https://pub.dev/packages/html) | Pure Dart HTML5 parser. |
| [`crypto`](https://pub.dev/packages/crypto) | SHA-256 fingerprints for exact deduplication. |
| [`web`](https://pub.dev/packages/web) | Typed browser Fetch, streaming, abort, and Worker APIs (Web only). |

Native HTTP uses `dart:io` directly so that DNS answers can be validated and
pinned before socket creation.

## Contributing

Issues and pull requests are welcome on
[GitHub](https://github.com/devsoluxhq/flutter-web-research/issues). See
[CONTRIBUTING.md](https://github.com/devsoluxhq/flutter-web-research/blob/v1.0.0/CONTRIBUTING.md)
for the local checks to run before submitting a change.

## Security

Please report vulnerabilities privately as described in
[SECURITY.md](https://github.com/devsoluxhq/flutter-web-research/blob/v1.0.0/SECURITY.md),
not in public issues. This release has not had an independent security audit.

## License

Released under the [MIT License](https://github.com/devsoluxhq/flutter-web-research/blob/v1.0.0/LICENSE),
copyright 2026 DevSolux. The integrated tokenizer in `lib/src/tokenizer/` is
derived from
[`tiktoken_tokenizer_gpt4o_o1`](https://pub.dev/packages/tiktoken_tokenizer_gpt4o_o1)
1.2.1 by Marcelo Glasberg and keeps its BSD-2-Clause notice in
[lib/src/tokenizer/LICENSE](https://github.com/devsoluxhq/flutter-web-research/blob/v1.0.0/lib/src/tokenizer/LICENSE).
