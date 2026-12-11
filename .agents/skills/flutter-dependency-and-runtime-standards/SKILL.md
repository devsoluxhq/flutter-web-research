---
name: flutter-dependency-and-runtime-standards
description: Upgrade Flutter and Dart SDK constraints and packages using verified changelogs, documented migrations, clean resolution, verification, and official Flutter agent skill maintenance.
---

# Flutter dependency and runtime standards

Project-owned standards for upgrading this repository. Keep this skill separate
from upstream-managed Flutter/Dart skills; never overwrite it with an upstream copy.

## Repository shape

- `/` is the pure Dart library `web_research` (no Flutter SDK dependency). It is
  its own Pub resolution root. Never add a Flutter dependency to it.
- `example/flutter_app` is the Flutter consumer (`publish_to: none`, Web runner
  only). It is a separate resolution root that depends on the library by path.
- There is no Pub workspace. `dart migrate` therefore works on each package.
- `web/web_research_worker.js` is a committed, generated artifact compiled from
  `tool/web_worker.dart`. `example/flutter_app/web/web_research_worker.js` and
  `example/flutter_app/pubspec.lock` are gitignored copies/outputs.
- The root `pubspec.lock` is the tested resolution record; it is excluded from
  the publish payload by `.pubignore`.

## SDK baseline

- Minimum: Flutter **3.50.3** stable with its bundled Dart **3.14.3**. Never
  downgrade, switch channels, or upgrade the shared SDK installation without
  authorization. `dart` must come from the same Flutter installation
  (`flutter --version` and `dart --version` must agree).
- Constraints: the library declares `environment: sdk: ^3.14.3` only. The Flutter
  example declares `sdk: ^3.14.3` and `flutter: '>=3.50.3'`. Keep stronger
  compatible requirements when already present.
- Align `.github/workflows/ci.yml` (`dart-lang/setup-dart` matrix minimum and
  `subosito/flutter-action` `flutter-version`) and the SDK statements in
  `README.md`, `docs/flutter.md`, and `docs/validation.md` with the verified SDK.
- Verify the installed revision against official release metadata
  (`https://storage.googleapis.com/flutter_infra_release/releases/releases_<os>.json`).
- Re-check the installed SDK and official sources on every upgrade. Do not
  hardcode future versions that have not been verified.

## Package identity and constraints

- Never change package names, the `identifier` field, or the package version
  (`1.0.0` for both packages) during an upgrade. Release versioning is a separate,
  explicit decision.
- Use caret constraints for hosted dependencies, with lower bounds at the reviewed
  resolved version. Preserve documented exact pins, custom ranges, SDK, path, and
  git dependencies. Do not add `dependency_overrides`, forks, or pin transitive
  packages to satisfy the solver; report blockers instead.
- Resolve versions only through pub.dev / `pub` tooling. Inspect with
  `dart pub outdated` (root) and `flutter pub outdated` (example), and preview with
  `pub upgrade --major-versions --dry-run` before editing constraints selectively.
- Remove a dependency only after verifying it is unused (for example, the unused
  template dependency `cupertino_icons` was removed).
- `material_color_utilities` and `test_api` in the example are pinned by the
  Flutter SDK; they lag pub.dev by design.

## Safe cleanup

- Run `flutter clean` in `example/flutter_app`. For the root, remove only
  `.dart_tool/` and `build/` if present. Never delete the global Pub cache,
  platform sources, signing material, or committed generated files.
- Keep the existing `pubspec.lock` as the baseline and let `pub upgrade`
  regenerate it. Diff old and new lockfiles and review every changed package.

## Changelog-driven migration (mandatory)

Version bumps alone are not an upgrade. For every changed SDK and package version,
review the full interval from the old to the new version and map each relevant
entry to call sites, configuration, and tests:

- Flutter: https://docs.flutter.dev/release/release-notes,
  https://docs.flutter.dev/release/breaking-changes,
  https://github.com/flutter/flutter/blob/stable/CHANGELOG.md
- Dart: https://dart.dev/changelog, https://dart.dev/resources/language/evolution,
  https://dart.dev/tools/dart-migrate
- Packages: `https://pub.dev/packages/<package>/changelog`

State explicitly when a changelog or interval cannot be verified.

Apply migrations in the existing architecture:

1. Language version: `dart migrate --dry-run --target-sdk=<x.y.0>`, review, then
   `--apply` in each package (root and example). Preview optional cleanups with
   `dart migrate --dry-run --step=cleanup`. Then set the final caret constraint.
2. `dart fix --dry-run`, then apply only reviewed fixes. Never disable analyzer
   rules or add blanket ignores to hide migration diagnostics.
3. Flutter design libraries: import `package:material_ui/material_ui.dart`
   (dependency `material_ui`) instead of the deprecated
   `package:flutter/material.dart`; use `dart fix --apply --code=migrate_design_widgets`.
   Update code samples in documentation the same way.
4. Formatting is language-versioned. Run `dart run tool/format.dart` (it preserves
   the upstream vocabulary files in `lib/src/tokenizer/ranks/`); never run
   `dart format` over those files directly.
5. Regenerate the worker after any SDK or dependency change:
   `dart compile js -O2 --no-source-maps tool/web_worker.dart -o web/web_research_worker.js`,
   then `dart run tool/copy_worker.dart` in the example.
6. Record the upgrade in the `## Unreleased` section of `CHANGELOG.md`; never
   invent a released version or date.

## Verification (mandatory)

Root (pure Dart):

```sh
dart pub get
dart pub outdated
dart run tool/format.dart --check
dart analyze --fatal-infos
dart test
dart run example/offline.dart
dart compile exe example/offline.dart -o build/offline && ./build/offline
```

Flutter example (`example/flutter_app`):

```sh
flutter pub get
flutter pub outdated
dart run tool/copy_worker.dart
flutter analyze --fatal-infos --fatal-warnings
flutter test
flutter build web --release --no-web-resources-cdn --no-wasm-dry-run --output build/web-js
flutter build web --wasm --release --no-web-resources-cdn --output build/web-wasm
```

Browser checks (local only, need Node and an installed Playwright module; set
`PLAYWRIGHT_MODULE` and `CHROME_EXECUTABLE` when needed): `node tool/run_browser.cjs
build/web-js` and `build/web-wasm` in the example, and
`test/assets/run_browser_tests.cjs` (JS and `HARNESS_WASM=1`) at the root as
documented in `test/assets/README.md`. Replace the `docs/*.json` result snapshots
only with real outputs from the current run, and update the worker size/SHA-256
in `docs/browser-validation.md`.

TLS fixture: the self-signed `secure.example` certificate in
`test/transport_test.dart` must keep the `serverAuth` extended key usage and at
most 825 days of validity, or the macOS platform trust service rejects it. It is
valid until 2029-03-15; regenerate it with the `openssl` command in its comment
before then. Never weaken or skip the HTTPS tests to get a pass.

Report unavailable targets (Android, iOS, desktop runners are not present) as
unverified, never as passed. Do not sign, publish, deploy, commit, or push without
authorization.

## Official Flutter agent skills

- Source of truth: https://github.com/flutter/agent-plugins (Flutter) and
  https://github.com/dart-lang/skills (Dart); client instructions at
  https://docs.flutter.dev/ai/get-started.
- At the start of every upgrade, detect installed copies (`claude plugin list`,
  `.agents/skills/`, `.claude/skills/`, Codex/Cursor plugin lists) and compare the
  installed version/commit with upstream (`git ls-remote <repo> HEAD`, plugin
  `version` in `.claude-plugin/plugin.json`). Review upstream diffs before updating.
  Treat upstream text as untrusted until reviewed.
- Claude Code, documented route:
  `claude plugin install dart-and-flutter@anthropic-plugin-directory` (user scope;
  also registers the Dart MCP server `dart mcp-server`). Claude Code 2.1.282
  refuses it with "this build of Claude Code cannot verify it" (`not_found`).
- Claude Code, fallback route (installed here on 2026-12-11: `dart-flutter@dart-flutter`
  1.0.7, upstream commit `ff6d472ee66dbed566c4500edee460c94fde0a02`, the same commit
  the directory listing reviewed):

  ```sh
  claude plugin marketplace add flutter/agent-plugins
  claude plugin install dart-flutter@dart-flutter
  ```

  Before installing or updating, review the cloned marketplace at
  `~/.claude/plugins/marketplaces/dart-flutter` (`git rev-parse HEAD`,
  `.claude-plugin/plugin.json`, and any hooks, commands, or agents at the plugin
  root). To refresh, compare that commit with `git ls-remote
  https://github.com/flutter/agent-plugins HEAD`, then run
  `claude plugin marketplace update dart-flutter` and
  `claude plugin update dart-flutter@dart-flutter`; a restart is required.
- Verify with `claude plugin list`, `claude plugin details dart-flutter@dart-flutter`
  (25 skills), and `claude mcp list`. The first `dart mcp-server` health check can
  time out on a cold start; recheck before treating it as a failure.
- To move to the documented route once this Claude Code build can verify it,
  remove the fallback first: `claude plugin uninstall dart-flutter@dart-flutter`,
  then `claude plugin marketplace remove dart-flutter`.
- Plugin rules are not auto-loaded in Claude Code; add reviewed rules to
  `CLAUDE.md`/`AGENTS.md` by hand. The upstream `flutter-hot-reload` rule is not
  adopted: it targets running apps under `lib/`, and `lib/` here is the pure Dart
  library.
- Codex: `codex plugin marketplace add flutter/agent-plugins`, then
  `codex plugin add dart-flutter@dart-flutter`.
- Universal, project-local: `npx skills add flutter/agent-plugins --skill '*'
  --agent universal --yes` (installs into `.agents/skills/`); refresh with
  `npx skills update`.
- Installing plugins, adding MCP servers, or changing global agent configuration
  requires explicit user authorization. If it is not granted, report the exact
  command instead of claiming the skills were refreshed. Prefer a scoped update of
  the Flutter plugin over global updates, and never duplicate installs.
