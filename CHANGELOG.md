# Changelog

## Unreleased

- Require Dart `^3.14.3` (language version 3.14), the SDK bundled with Flutter
  3.50.3. The package version is unchanged.
- Applied the Dart 3.13 migration: `NativeResearchTransport` initializes its
  security context through a private named parameter. The public
  `securityContext:` argument is unchanged.
- Reformatted sources with the Dart 3.13+ formatter style.
- Raised dependency lower bounds to the reviewed releases: `characters` 1.4.1,
  `crypto` 3.0.8, `html` 0.15.8, `web` 1.1.2, and `test` 1.34.0.
- Rebuilt `web/web_research_worker.js` with Dart 3.14.3.
- Flutter example: requires Flutter 3.50.3, imports Material widgets from
  `package:material_ui/material_ui.dart` instead of the deprecated
  `package:flutter/material.dart`, and drops the unused `cupertino_icons`
  dependency.
- CI: pinned Dart 3.14.3 as the minimum SDK and Flutter 3.50.3, and runs
  `flutter analyze --fatal-infos --fatal-warnings`.
- Regenerated the HTTPS test certificate with the `serverAuth` extended key usage
  and an 825-day validity (until 2029-03-15) so the macOS platform trust service
  accepts it.
- Relicensed under the MIT License (copyright 2026 DevSolux), replacing The
  Unlicense. `lib/src/tokenizer/LICENSE` keeps the BSD-2-Clause notice of the
  integrated `tiktoken_tokenizer_gpt4o_o1` 1.2.1 tokenizer source.
