---
name: flutter-release-and-publishing
description: Prepare, gate, publish, and verify a web_research release on pub.dev under the verified publisher devsolux.com and as a GitHub release, using local checks only. Use when preparing a new version, publishing to pub.dev, tagging, or recovering an interrupted release.
---

# Release and publishing standards

Project-owned standards for releasing `web_research`. Keep this skill separate
from upstream-managed Flutter/Dart skills. SDK and dependency upgrades follow
[`flutter-dependency-and-runtime-standards`](../flutter-dependency-and-runtime-standards/SKILL.md).

## Authority

- Every release needs explicit authorization from the maintainer for that exact
  version. An earlier authorization never carries over to a later release.
- Pushing, tagging, publishing to pub.dev, creating GitHub releases, changing
  repository visibility or settings, and pub.dev publisher administration are
  external writes. Do none of them without that authorization.
- Never retract, delete, or overwrite a published version, move or delete a tag,
  force-push, rewrite history, or bump a version to hide a failure.

## Fixed identity

| Item | Value |
| --- | --- |
| Repository | `devsoluxhq/flutter-web-research` on github.com, default branch `main` |
| Package | `web_research`, at the repository root (pure Dart, not a Flutter plugin) |
| Registry | `https://pub.dev` only; no `publish_to`, no custom hosted URL |
| Verified publisher | `devsolux.com` (`https://pub.dev/publishers/devsolux.com/packages`) |
| Tag format | `vX.Y.Z`, annotated, on the release commit |

Always pass the repository explicitly to `gh` (`-R devsoluxhq/flutter-web-research`
or `--repo`). The package already belongs to `devsolux.com`; later releases need
no transfer. Ownership is managed on pub.dev, never through pubspec fields.

## Versioning and metadata

- Follow semantic versioning. Move the `## Unreleased` changelog entries under the
  new version heading; do not invent history or dates.
- Keep `webResearchVersion` in `lib/web_research.dart` equal to `pubspec.yaml`.
- `pubspec.yaml`: description 60–180 characters; at most five valid `topics`;
  real `repository` and `issue_tracker` URLs; keep `identifier` unchanged.
- `README.md` links to repository files with absolute URLs pinned to the release
  tag (`https://github.com/devsoluxhq/flutter-web-research/blob/vX.Y.Z/...`) so
  they work on pub.dev and stay versioned. Update the tag in every link for each
  release. Badges must use live data (shields.io pub endpoints), never fixed
  scores.
- Update `doc/validation.md` and `doc/browser-validation.md` only with results
  from the current run. Report platforms that were not run as not run.
- Release source files must be final before tagging and publishing. Do not edit
  them afterwards to record publication results.

## Local gates (no hosted CI)

`.github/workflows/ci.yml` is manual (`workflow_dispatch`) only, with pinned
actions and read-only permissions. Do not add push, pull request, tag, release,
schedule, or publishing triggers, and do not add automated publishing.

Run from the repository root and require every command to pass:

```sh
dart pub get
dart pub outdated
dart run tool/format.dart --check
dart analyze --fatal-infos
dart test
dart test -p node test/cpu_test.dart test/extract_test.dart test/providers_test.dart test/ranking_test.dart test/tokenizer_test.dart test/wire_test.dart
dart run example/offline.dart
dart doc --output <temporary directory outside the repository>
```

Then in `example/flutter_app`: `flutter pub get`, `dart run tool/copy_worker.dart`,
`flutter analyze --fatal-infos --fatal-warnings`, `flutter test`, and both
`flutter build web` targets (JavaScript and `--wasm`). Rebuild
`web/web_research_worker.js` after any SDK, dependency, or worker-code change and
record its size and SHA-256.

Also check the declared lower bounds: in a temporary copy outside the
repository, run `dart pub downgrade`, `dart analyze --fatal-infos`, and
`dart test`. Compile README snippets against the package before release.

## Security and exposure gates

- Scan history and files with `gitleaks git --log-opts=--all --redact` and
  `gitleaks dir --redact`, and run `trivy fs` on the lockfiles. Never print secret
  values. The `secure.example` TLS certificate and key in
  `test/transport_test.dart` are a public, self-signed test fixture.
- Lint the workflow with `actionlint` and `zizmor --offline`.
- Review `.pubignore` (Pub ignores `.gitignore` in the root because `.pubignore`
  exists). Maintainer-only files (`AGENTS.md`, `CLAUDE.md`, `.agents/`,
  `Makefile`, `.github/`) and `test/` stay out of the upload. The compiled
  `web/web_research_worker.js` and `lib/src/tokenizer/LICENSE` must stay in.

## Publication preflight

1. Commit the reviewed release changes on `main` and push with
   `git push origin main` (no force). The release commit (`RELEASE_SHA`) is the
   verified tip of `origin/main`.
2. Clone the remote repository into a temporary directory outside the working
   tree, check out `RELEASE_SHA`, and run `dart pub publish --dry-run` there.
   Require zero warnings. Inspect the complete file list, and record the path
   and SHA-256 of every file to upload in a manifest outside the repository.
3. Confirm the package version does not already exist:
   `https://pub.dev/api/packages/web_research/versions/X.Y.Z` must return 404
   before the first upload attempt.

## Publishing

- Publish from that clean clone with `dart pub publish` (or `flutter pub publish`),
  signed in with a Google account that is an authorized member of the
  `devsolux.com` publisher. Never use `--force`, never skip validation, and
  answer the confirmation prompt only after reviewing the file list.
- If the command fails or its outcome is unclear, query the version endpoint
  before any retry. Never upload the same version twice.

## Post-publication verification

1. `https://pub.dev/api/packages/web_research/versions/X.Y.Z` returns the
   expected version, and `https://pub.dev/api/packages/web_research/publisher`
   returns `devsolux.com`.
2. Download the exact-version archive from the `archive_url` in that response,
   verify its `archive_sha256`, extract it into an empty directory, and compare
   every file's SHA-256 with the preflight manifest. Pub adds no source files;
   any difference blocks the release.
3. In a temporary consumer project outside the repository, depend on
   `web_research: X.Y.Z` from pub.dev (no path, git, or overrides), run
   `dart pub get`, check that `pubspec.lock` resolves the hosted version, and
   compile and run a program that uses the public API.

## GitHub release

1. Create an annotated tag on `RELEASE_SHA` and push only that tag:
   `git tag -a vX.Y.Z -m "Release vX.Y.Z" <RELEASE_SHA>` and
   `git push origin refs/tags/vX.Y.Z`. Verify the peeled remote tag.
2. Write release notes from `CHANGELOG.md` in a file outside the repository.
3. `gh release create vX.Y.Z --repo devsoluxhq/flutter-web-research --verify-tag --title "vX.Y.Z" --notes-file <file> --draft`,
   review it, then publish with
   `gh release edit vX.Y.Z --repo devsoluxhq/flutter-web-research --draft=false --latest`.
   Attach no binaries; GitHub provides source archives.

## Recovery

Treat each external state separately and read it before acting:

| Observed state | Next action |
| --- | --- |
| Version not on pub.dev | Repeat preflight, then publish once. |
| Version on pub.dev, archive not yet verified | Verify; never re-upload. |
| Version on pub.dev under another publisher or with unexpected contents | Stop and report. |
| Tag exists | Reuse it only if it peels to `RELEASE_SHA`; otherwise stop and report. |
| Draft release exists | Verify its tag and notes, then finish it; do not create a second one. |

Never claim that a published package or public repository can be rolled back.
