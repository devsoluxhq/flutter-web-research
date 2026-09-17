# Flutter integration example

This deterministic example runs the complete extraction, ranking, deduplication,
and BPE context-budget pipeline with both bundled encodings. It uses a local
fixture transport, so it requires no API key or external website. Native builds
use real isolates; Web builds use the compiled Dart-authored Worker. The example
owns and cancels its operations when the screen is disposed.

From this directory:

```sh
flutter pub get
dart run tool/copy_worker.dart
flutter analyze
flutter test
flutter run -d chrome
```

`tool/copy_worker.dart` resolves the actual `web_research` dependency and copies
its matching `web/web_research_worker.js` into this application's `web` directory.
Run it again after updating the package. The copied JavaScript is generated from
Dart source; the research package requires no native plugin or FFI.

To rebuild the Worker after changing package source, run from the package root:

```sh
dart compile js -O2 tool/web_worker.dart -o web/web_research_worker.js
```

Then repeat the copy command from this example. To validate both browser output
targets, use `flutter build web` and `flutter build web --wasm`. Use an HTTP server
to serve the generated `build/web` directory, including its Worker asset.

The release checks recorded in the package documentation can also be reproduced
with the included Node/Playwright runner. Install Playwright and Chromium as
developer tools, then run from this directory:

```sh
flutter build web --release --no-web-resources-cdn --no-wasm-dry-run --output build/web-js
node tool/run_browser.cjs build/web-js
flutter build web --wasm --release --no-web-resources-cdn --output build/web-wasm
node tool/run_browser.cjs build/web-wasm
```

Use `PLAYWRIGHT_MODULE` for an absolute Playwright module path and
`CHROME_EXECUTABLE` to select an installed Chromium binary when needed. The runner
serves the build on loopback, confirms both token encodings, records worker
creation and termination, and checks that the Wasm target actually loads Wasm.
Node and Playwright are validation tools, not research-library dependencies.

This example validates Flutter integration; it intentionally supplies fetched
HTML in memory. For actual internet research, remove the fixture transport and
configure search providers. See `docs/flutter.md` in the package for application
service ownership, browser CORS/DNS restrictions, and native network policy.

The example currently includes only its Web platform runner. Add the platform
runners required by your application with Flutter tooling; the underlying
`web_research` Dart package supports native mobile and desktop runtimes.
