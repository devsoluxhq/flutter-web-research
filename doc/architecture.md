# Architecture and implementation boundaries

`ResearchEngine` is the ownership boundary. An instance contains a single transport, a bounded CPU executor, an admission queue, provider concurrency limits, and the cancellation scopes of active requests. Importing the package starts no work. Building an engine creates its resources without starting background workers or issuing network requests; workers are created when a CPU job is admitted.

## Ordered stages

| Stage | Input | Output | Execution |
| --- | --- | --- | --- |
| Search | Query and selected provider IDs | Fused, unique source URLs and diagnostics | Concurrent asynchronous provider requests; parsing and fusion in workers |
| Fetch | Up to eight URLs | Bounded response bytes, final URL, headers, fetch time | Up to four asynchronous requests shared across the engine |
| Extract | Response bytes and extraction options | Markdown, visible text, metadata, link density, warnings | Up to two CPU workers |
| Rank | Query and extracted pages | Scored candidates with a breakdown | CPU worker |
| Deduplicate | Ordered candidates | Exact aliases and near-duplicate groups | Same CPU job as ranking |
| Pack | Ranked sources and context options | Attributed context and omission counts | Same CPU job; BPE initialized here only when requested |

One operation completes each stage before entering the next. Concurrent operations can occupy different stages. Global engine gates, rather than only per-call futures, bound shared HTTP and CPU work.

`researchUrls` skips only search. It snapshots the caller's URL list before awaiting, considers no more than 1,024 input entries, strips fragments, and fetches the first configured number of unique URLs. Query parameters remain part of URL identity. `research` fuses provider results before the same retrieval pipeline.

The source API returns a report even when individual providers or pages fail, retaining successful evidence. When every provider fails, it returns an empty report with per-provider diagnostics rather than throwing an aggregate exception. Check `searchOutcomes`, `failures`, and `context` together. A successfully fetched page may also be omitted by quality thresholds or context budgets. These are separate from fetch/extraction exceptions.

## Ranking model

Query, body, and title text are split into lowercase Unicode letter/number words. Coverage is the number of distinct query words present in the relevant text divided by the number of distinct query words. The implementation does not perform stemming, embeddings, translation, or factual verification.

For normalized values `B` (body coverage), `T` (title coverage), `P` (source priority), `L` (link density), and `R` (repetition ratio), the score is:

```text
clamp01((0.75B + 0.20T + 0.05P) × (1 − 0.65L) × (1 − 0.60R))
```

Host priorities default to `0.5` and are explicit application preferences. They are not inferred from domains or page metadata. The default minimum score is `0.05`; pages with link density above `0.98` or repetition above `0.98` are rejected. Ranking sorts descending by score, then by URL and Markdown for deterministic ties.

Link density is measured from selected visible DOM text. Link destination paths and query parameters never contribute body coverage. Repetition is `1 − uniqueFiveWordShingles / totalFiveWordShingles`; text shorter than five words has zero repetition.

SHA-256 narrows exact-match candidates, then full extracted-Markdown equality confirms duplication. The representative retains alternate URLs in `exactCopies`. Case changes and whitespace changes are not declared exact matches unless extraction produced exactly equal Markdown.

Near-duplicate detection compares sets of five-word shingles using `intersection / union`, with `0.90` as the default threshold. Near copies remain separate scored sources with a `similarTo` link because small textual differences can change a claim. Context packing includes at most one member of a linked similarity group, allowing a later member when an earlier one cannot fit.

## Markdown context

Attribution includes the source number, a bounded escaped title, and the URL. Sources are separated by `---`. Extraction keeps page Markdown below that structure: page headings are demoted two levels, `<hr>` renders as `***`, line-start block syntax and `~` in page text are escaped, inline wrappers never surround block content, and an unterminated fence is closed. The packer independently closes an unterminated fence in caller-supplied Markdown, so one source cannot capture the attribution of the next. All attribution and separators count toward global and per-source budgets. Character counts use Unicode scalar values, not display graphemes or `String.length`.

The block scanner keeps fences, tables, lists, quotations, and paragraphs together. Reference-link or footnote documents remain atomic so their definitions are not separated. Oversized blocks are omitted rather than truncated mid-syntax. The resulting omission counts are available in `ResearchContext`; an empty result can be a legitimate consequence of a strict budget.

The BPE implementation is integrated under `lib/src/tokenizer` from the published 1.2.1 source and is maintained with this library. It bundles both encoding vocabularies and does not fetch code or vocabulary data at runtime. The normal `web_research.dart` entry point does not export the synchronous tokenizer API; `tokenizer.dart` is an explicit opt-in.

When token budgeting is enabled, complete candidate contexts are counted with the selected pure Dart BPE encoding. Final acceptance enforces both character and token caps. Selection can be conservative around BPE merges between adjacent blocks, but accepted output cannot exceed the measured allowances. Model-specific request framing and additional prompts must be budgeted by the application.

## CPU ownership and cancellation

Native workers are one-shot `Isolate.spawn` tasks. Keeping the isolate handle permits cancellation through `Isolate.immediate`; the executor waits for worker exit before recycling capacity. Browser jobs use the same dispatcher compiled into a dedicated Web Worker, which is terminated on cancellation or completion. A CPU protocol validates transferable input and output values before constructing typed models.

The engine deliberately does not use `Isolate.run` because it hides the kill handle. It also does not use Flutter `compute` as a Web fallback, because that implementation runs on the browser event loop. [Dart isolate documentation](https://dart.dev/language/isolates), [Flutter `compute` documentation](https://api.flutter.dev/flutter/foundation/compute.html)

Public calls accept explicit cancellation. A `ResearchOperation` owns both the result future and its token. A research stream is cold and single-subscription; cancelling its subscription signals the entire operation. Dart futures have no automatic cancellation on lost references.

`close()` first prevents new work, signals all active operations, closes the transport and CPU executor, and waits for tracked research scopes. If the transport or executor does not close within `requestTimeout`, `close()` fails with `close_timeout`. Injected transports and executors transfer ownership to the engine. An application should not share an injected instance between engines unless its ownership model explicitly accommodates that behavior.

Worker creation, message validation and transfer, garbage collection, report handling, and rendering still incur costs. A two-worker ceiling avoids unbounded CPU fan-out; it does not establish a frame-rate guarantee or a per-isolate memory quota. Avoid expensive report serialization and large widget rebuilds in the UI's frame callback.

## Native network policy

The native transport uses one reusable asynchronous `HttpClient`. Its connection factory resolves the hostname, validates the returned address set, and passes a checked address directly to `RawSocket.startConnect`. This prevents a second hostname resolution between validation and connection. For HTTPS, `RawSecureSocket.secure` performs TLS with the original hostname, keeping certificate and hostname verification enabled. A Dart stream/sink adapter supplies the completed connection to `HttpClient`; a custom connection factory cannot assume that `HttpClient` will upgrade an arbitrary plain socket itself.

URL validation rejects credentials, non-HTTP(S) schemes, malformed hosts, and forbidden literal addresses. DNS validation rejects private, loopback, link-local, and designated special-use ranges. `allowPrivateNetworks` explicitly enables otherwise forbidden destinations for trusted application use. It does not permit URL credentials or disable TLS verification.

Each native redirect is manually bounded and validated. Sensitive headers are not propagated across origins, and Serper requests allow no redirects. Direct networking avoids proxy routing that could silently replace the checked destination. Connection pooling is scoped to the owning engine.

Byte limits are checked during response consumption, including decoded compressed bodies. Timeout and cancellation stop active request work and cancel streaming subscriptions. Native DNS lookup has no cancellation primitive; its late completion is ignored before any socket can be created for a cancelled operation.

## Browser network policy

Browser Fetch does not expose DNS answers or socket creation. A browser cannot implement the native policy from pure application Dart or JavaScript. The built-in transport therefore requires explicit `allowBrowserManagedNetwork: true`; literal URL restrictions still apply, but hostname destination enforcement remains a browser responsibility.

Fetch omits credentials, disallows redirects, streams the body within the byte cap, and uses `AbortController`. The browser controls User-Agent and other forbidden headers. CORS and any private-network access restrictions are enforced by the browser; the library cannot grant cross-origin access.

A server-side gateway or custom transport is appropriate when native-style DNS enforcement is required by the product. Its policy must cover target destinations, redirects, response sizes, cancellation, and credential forwarding. Merely adding an HTTP relay URL does not transfer those guarantees automatically.

The CPU worker asset is deployed explicitly from `tool/web_worker.dart`; no hidden listener or service-worker registration is installed. See [flutter.md](flutter.md) for same-origin asset and CSP setup.

## Extraction boundaries

Input is limited to 2 MiB before HTML parsing and again after charset decoding. The DOM walk checks up to 20,000 elements, a depth of 64, and a related total-node cap. These checks precede selectors and recursive rendering, but follow the HTML parser's initial DOM allocation. A hostile document can therefore consume substantial CPU or memory inside the worker before structural rejection; cancellation is not a process memory sandbox.

The extractor favors `<main>`, `[role="main"]`, and `<article>`. Its fallback uses visible content and link density. Boilerplate stripping uses DOM tags, roles, classes, IDs, hidden attributes, and limited inline-style checks. It does not run page scripts or apply external stylesheets. Content-selection heuristics can omit material; use `excludeSelectors` only when the application understands the source's structure.

HTML conversion preserves code with a fence longer than any backtick run in the source. Table cell spans expand into rectangular Markdown with a warning and a 64-column bound. Output beyond 512 KiB fails explicitly. Safe HTTP(S) links are resolved against the page's base URL; script/data links, credential-bearing destinations, and invalid ports are not emitted.

Metadata is publisher-supplied and unverified. UTF-8, Windows-1252 (including HTML's Latin-1 and ASCII labels), and UTF-16 are supported, using the WHATWG Encoding Standard labels. The encoding comes from a byte-order mark, then the `Content-Type` charset, then a `<meta charset>` or `http-equiv` declaration in the first 1024 bytes of HTML, then UTF-8. Malformed UTF-8 is replaced with an explicit warning; unsupported encodings fail with `unsupported_encoding`. Plain-text responses are preserved as literal fenced content and follow the same byte limits.

This library retrieves and organizes source material. It does not independently establish truth, bypass source access restrictions, execute browser automation, or call a model to generate an answer.
