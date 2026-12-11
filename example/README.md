# Native Dart examples

Run these commands from the package directory after `dart pub get`:

```sh
dart run example/offline.dart
dart run example/research_urls.dart
dart run example/serper.dart "Dart isolate cancellation"
dart run example/cancellation.dart
```

`offline.dart` exercises deterministic HTML extraction, real native CPU workers, ranking, and a strict 256-token budget without network requests or credentials. `research_urls.dart` fetches a known Dart documentation page without a search credential. Optional command-line arguments replace its source URLs. `serper.dart` reads `SERPER_API_KEY` from the process environment, searches through Serper, and enables exact BPE context budgets. `cancellation.dart` owns an operation handle and requests cancellation after 100 milliseconds; an operation that finishes sooner can return normally.

Each example closes its engine in `finally`. These executables use `dart:io` only for command-line input and output; the library itself selects native or browser implementations through conditional imports.

A complete Flutter consumer with widget tests is in [`flutter_app/`](https://github.com/devsoluxhq/flutter-web-research/tree/v1.0.0/example/flutter_app); it is a separate package so this pure Dart library does not acquire a Flutter SDK dependency. The ownership pattern, platform permission setup, and Web Worker deployment steps are in the [Flutter integration guide](https://github.com/devsoluxhq/flutter-web-research/blob/v1.0.0/doc/flutter.md).
