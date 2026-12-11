# Changelog

## 1.0.0

Initial stable release.

- `ResearchEngine` turns search results or known URLs into attributed, bounded
  Markdown context, with cancellation, operation handles, a single-report
  stream, and per-request and per-operation deadlines.
- Guarded networking: HTTP(S) only, public-address policy with DNS answers
  checked and pinned at socket creation on native platforms, validated
  redirects, and response size limits.
- Search providers: Serper, a credential-free DuckDuckGo HTML adapter, and a
  configurable `HtmlSearchProvider`, fused with reciprocal rank or weighted
  fusion.
- Parsing, extraction, ranking, deduplication, and token counting run in owned
  isolates on native platforms and in a compiled Web Worker in browsers.
- Integrated Tiktoken BPE encoders for `cl100k_base` and `o200k_base`, available
  through `TokenBudget` and the optional `package:web_research/tokenizer.dart`
  library.
- Supports Android, iOS, macOS, Linux, Windows, and Web. Native behavior was
  tested on macOS arm64; Web was tested with Flutter JavaScript and WebAssembly
  release builds in Chrome. Android, iOS, Linux, and Windows were not run on a
  device for this release.
- Requires Dart 3.14.3 or later (Flutter 3.50.3 or later for Flutter apps).
- Known limitations: browser builds need an explicitly deployed worker and opt-in
  browser-managed networking, cannot inspect DNS or pin addresses, and are
  subject to CORS; extraction does not run JavaScript or read PDF documents; HTML
  search adapters depend on upstream page markup.
- MIT License; the integrated tokenizer keeps its BSD-2-Clause notice in
  `lib/src/tokenizer/LICENSE`.
