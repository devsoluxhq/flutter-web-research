# Agent instructions

`web_research` is a pure Dart library (repository root) with a Flutter Web
consumer in `example/flutter_app`. Read `README.md`, `doc/architecture.md`, and
`doc/validation.md` before changing behavior.

## Standards

- SDK and dependency upgrades follow the project skill
  [`flutter-dependency-and-runtime-standards`](.agents/skills/flutter-dependency-and-runtime-standards/SKILL.md):
  Flutter 3.50.3+ stable with bundled Dart 3.14.3+, unchanged package names and
  versions, caret constraints, protected pins, changelog-driven migrations, no
  compatibility shims, and mandatory analysis, tests, and builds.
- Releases (versioning, local gates, pub.dev publication under the verified
  publisher `devsolux.com`, tags, and GitHub releases) follow the project skill
  [`flutter-release-and-publishing`](.agents/skills/flutter-release-and-publishing/SKILL.md).
  Each release needs its own explicit authorization.
- Keep the root package free of Flutter dependencies. Use
  `package:material_ui/material_ui.dart`, not `package:flutter/material.dart`, in
  Flutter code and documentation samples.
- Format with `dart run tool/format.dart`; it preserves the upstream vocabulary
  files under `lib/src/tokenizer/ranks/`.
- Regenerate `web/web_research_worker.js` with
  `dart compile js -O2 --no-source-maps tool/web_worker.dart -o web/web_research_worker.js`
  after SDK or dependency changes, and record the new size and SHA-256 in
  `doc/browser-validation.md`.

## Checks

```sh
dart run tool/format.dart --check
dart analyze --fatal-infos
dart test
dart test -p node test/cpu_test.dart test/extract_test.dart test/providers_test.dart test/ranking_test.dart test/tokenizer_test.dart test/wire_test.dart
```

In `example/flutter_app`:

```sh
flutter analyze --fatal-infos --fatal-warnings
flutter test
```

## Git workflow

- `main` is the only branch, locally and on `origin`. Do not create feature,
  topic, or release branches or worktrees; commit directly on `main`.
- Split work into logical commits (for example SDK/dependency upgrade,
  formatting, example migration, generated artifacts, CI, documentation, agent
  instructions), each passing the checks above where practical.
- Push with `git push origin main`. If another branch appears, merge or discard
  its work on `main`, then delete it locally and on `origin`.
- Do not commit, push, publish, or deploy without explicit authorization.
