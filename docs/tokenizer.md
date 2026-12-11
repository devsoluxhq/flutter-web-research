# Integrated tokenizer in web_research 0.1.0

Applications install only `web_research`; no tokenizer download, model-data request, Flutter plugin, native bridge, or FFI initialization is required.

The integration remains part of **web_research 0.1.0**. The upstream version identifies the source snapshot; it is not a separate dependency or a new version of this library.

## Use through the research engine

The preferred API for research context is unchanged:

```dart
import 'package:web_research/web_research.dart';

final engine = ResearchEngine.builder()
    .config(
      ResearchConfig(
        context: ContextOptions(
          maxCharacters: 24000,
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

Packing uses ordinary-text BPE encoding. Marker-like strings inside fetched pages remain ordinary page text. The worker counts the final assembled Markdown, including attribution, URLs, and separators, before returning it. `ResearchContext.tokens` is the count of that context alone; model-message framing and other prompt inputs are outside the budget.

Native jobs initialize and use the encoder inside an owned isolate. Browser jobs do so inside the compiled Dart Web Worker. The main library entry point deliberately does not export the synchronous tokenizer API into the application's UI import graph. Existing Web deployments must rebuild and replace their worker asset when adopting this source update; a worker from an older build would continue executing the older code.

## Optional direct tokenizer API

Applications that need encode/decode functions outside the research pipeline can explicitly import:

```dart
import 'package:web_research/tokenizer.dart';

void encodeExample() {
  final encoder = Tiktoken.getEncoder(TiktokenEncodingType.o200k_base);
  final tokens = encoder.encodeOrdinary('hello world');
  final restored = encoder.decode(tokens);
  assert(restored == 'hello world');
  assert(tokens.length == 2);
}
```

This API is synchronous. Run initialization and substantial inputs in an application-owned isolate or Web Worker. Importing or calling it directly on a Flutter UI isolate bypasses the engine's CPU isolation and cancellation management. The lazy encoder cache contains only data and is local to its Dart isolate; it starts no listener or background runtime.

The integration retains `Tiktoken`, `TiktokenEncoder`, `TiktokenEncodingType`, `OpenAiModel`, `SpecialTokensSet`, `ByteArray`, `TiktokenError`, and `WordCounter`. Legacy enum spellings such as `o200k_base` are preserved. The research engine continues using its existing camel-case `TokenEncoding.o200kBase` and `TokenEncoding.cl100kBase` configuration values.

`OpenAiModel` retains the model names present in upstream 1.2.1. It is not a current registry of every model family. Select an encoding explicitly and verify the target model's encoding when adding a model that is absent from that enum.

`encode()` rejects known special markers by default. Use `encodeOrdinary()` for untrusted text, or opt into selected special tokens through `SpecialTokensSet` when deliberately constructing that token stream. `WordCounter` is a separate Latin-script-oriented word-count helper and uses `characters` for grapheme iteration; it is not a token-budget estimator.

## Source layout and provenance

| Path | Content |
| --- | --- |
| `lib/tokenizer.dart` | Optional public API |
| `lib/src/tokenizer/` | Locally maintained BPE implementation and support types |
| `lib/src/tokenizer/ranks/cl100k_base/` | All 11 populated upstream cl100k vocabulary files |
| `lib/src/tokenizer/ranks/o200k_base/` | All 20 populated upstream o200k vocabulary files |

The source is derived from [`tiktoken_tokenizer_gpt4o_o1`](https://pub.dev/packages/tiktoken_tokenizer_gpt4o_o1) 1.2.1 by Marcelo Glasberg, licensed under BSD-2-Clause. Its copyright notice and license are kept in [lib/src/tokenizer/LICENSE](../lib/src/tokenizer/LICENSE), which also covers the compiled worker.

All **31 populated vocabulary files** remain byte-for-byte identical to the published 1.2.1 archive. The unused `ranks/index.dart` and its two empty `*.tiktoken.dart` imports are omitted; the functional constructors import the populated split vocabularies directly. Generated vocabulary files are preserved verbatim rather than reformatted. Strict static analysis still covers them.

## Repairs included in this integration

The BPE vocabulary and ordinary-text encoding behavior are preserved while the implementation receives the following fixes:

- JSON parsing checks value types and reports malformed input with `FormatException`.
- Special-token scanning tracks absolute offsets correctly, including repeated markers and markers skipped by an allow-list.
- Overlapping custom special markers are matched against the registered allow-list, longest first; an unallowed shorter marker cannot hide an allowed longer marker.
- A custom token named `all` is distinct from the all-special-tokens sentinel.
- Unknown token IDs produce `TiktokenError` rather than a null-assertion failure.
- Custom vocabularies require complete byte coverage, unique valid token IDs, and nonempty special markers. Empty special-token dictionaries are supported.
- Cached vocabulary maps, byte keys, special sets, and exposed token-byte data cannot be mutated to corrupt later encodings.
- Byte hashing uses bounded arithmetic suitable for JavaScript, and BPE priority selection supports unsigned token IDs above the signed 32-bit range.
- Custom split patterns cannot silently discard unmatched text; internal multiple-value results use Dart records.

Intentional validation failures can now be reported earlier than in upstream 1.2.1. This is a compatibility repair for invalid input, not a promise to preserve upstream crashes or writable access to shared internal data.

## Validate and maintain

From the package root:

```sh
dart pub get
dart run tool/format.dart --check
dart analyze --fatal-infos
dart test test/tokenizer_test.dart test/ranking_test.dart
```

Use `dart run tool/format.dart` when formatting this repository: it skips only the preserved vocabulary data and generated build directories. Updating an encoding requires an explicit source review, revised provenance and licenses where needed, new reference vectors, and rebuilt worker assets. Do not silently replace vocabularies under an existing encoding name.

Both vocabularies increase source and compiled worker size. Lazy initialization avoids constructing an encoder for jobs without a token budget, but it does not remove vocabulary data from the distributed worker. Direct-tokenizer callers must bound their own inputs and manage execution deadlines; the engine applies its configured input limits and can terminate an active CPU worker.
