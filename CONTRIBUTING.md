# Contributing

Thank you for helping improve `web_research`. Bug reports, documentation fixes,
and focused pull requests are welcome.

## Before you start

- Search the [issue tracker](https://github.com/devsoluxhq/flutter-web-research/issues)
  first. For larger changes, open an issue to discuss the approach before writing
  code.
- Report security vulnerabilities privately as described in
  [SECURITY.md](SECURITY.md), not in public issues.
- Read [doc/architecture.md](doc/architecture.md) before changing behavior.

## Repository layout

- The repository root is the pure Dart package `web_research`. It must not depend
  on the Flutter SDK.
- `example/flutter_app` is a separate Flutter consumer (`publish_to: none`) that
  depends on the library by path.
- `web/web_research_worker.js` is a committed artifact generated from
  `tool/web_worker.dart`.
- The tokenizer vocabularies in `lib/src/tokenizer/ranks/` are upstream files
  kept byte-for-byte; do not reformat or edit them.

## Development setup

Use Flutter 3.50.3 or later on the stable channel, with its bundled Dart 3.14.3
or later. Then run `dart pub get` in the repository root.

## Checks

Checks run locally; pull requests do not trigger hosted CI. Run these from the
repository root before submitting a change:

```sh
dart run tool/format.dart --check
dart analyze --fatal-infos
dart test
dart test -p node test/cpu_test.dart test/extract_test.dart test/providers_test.dart test/ranking_test.dart test/tokenizer_test.dart test/wire_test.dart
```

Format code with `dart run tool/format.dart`, which leaves the vocabulary files
untouched. The Node.js command requires Node.js to be installed.

If you change the Flutter example, run in `example/flutter_app`:

```sh
flutter pub get
dart run tool/copy_worker.dart
flutter analyze --fatal-infos --fatal-warnings
flutter test
```

Use `package:material_ui/material_ui.dart` instead of
`package:flutter/material.dart` in Flutter code and documentation samples.

If you change code that runs in the browser worker, regenerate it and record the
new size and SHA-256 in [doc/browser-validation.md](doc/browser-validation.md):

```sh
dart compile js -O2 --no-source-maps tool/web_worker.dart -o web/web_research_worker.js
```

Browser integration tests are described in
[test/assets/README.md](test/assets/README.md).

## Pull requests

- Keep each pull request focused on one change, with tests for new behavior and
  bug fixes.
- Update `README.md`, the documentation in `doc/`, and `CHANGELOG.md` (under an
  `## Unreleased` heading) when behavior or public API changes.
- Do not change the package version; releases are prepared by the maintainers.

By contributing, you agree that your contributions are licensed under the
project's [MIT License](LICENSE).
