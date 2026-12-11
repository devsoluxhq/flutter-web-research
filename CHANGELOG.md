# Changelog

## 1.0.0

Initial release.

- `ResearchEngine` turns search results or known URLs into attributed, bounded
  Markdown context, with streaming progress, cancellation, and per-operation
  deadlines.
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
- Requires Dart 3.14.3 or later (Flutter 3.50.3 or later for Flutter apps).
- MIT License; the integrated tokenizer keeps its BSD-2-Clause notice in
  `lib/src/tokenizer/LICENSE`.
