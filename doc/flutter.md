# Flutter mobile, desktop, and Web integration

`web_research` is a Dart package. Add it to a Flutter application whose bundled Dart SDK satisfies `^3.14.3` (Flutter 3.50.3 or later); no plugin registration, native build script, FFI library, or MethodChannel is needed. The package's `com.devsolux.web-research` identifier is metadata and does not replace the application's platform bundle IDs.

```yaml
dependencies:
  flutter:
    sdk: flutter
  material_ui: ^1.13.0
  web_research: ^1.0.0
```

`material_ui` is only needed for the Material widgets in the example below. Flutter 3.50 deprecates `package:flutter/material.dart` in favor of the standalone `package:material_ui/material_ui.dart`; the package itself has no Flutter or design-library dependency.

The package is tested with **Flutter 3.50.3 / Dart 3.14.3**, the stable release verified on **2026-12-11** against [official release metadata](https://storage.googleapis.com/flutter_infra_release/releases/releases_macos.json). Detailed native test and JavaScript/WebAssembly release results are recorded in [validation.md](validation.md).

Run `flutter pub get`. To develop against a local checkout of this repository, replace the version constraint with a `path:` dependency.

## Run the included Flutter application

The source distribution includes a deterministic consumer at `example/flutter_app`. It uses both locally integrated BPE encodings, real native isolates or the browser worker, lifecycle cancellation, and a fixture transport that needs no network credential.

```sh
cd example/flutter_app
flutter pub get
dart run tool/copy_worker.dart
flutter analyze
flutter test
flutter run -d chrome
```

The copy helper resolves this application's actual package dependency and copies its matching compiled worker. Run it again after updating the package or rebuilding the worker. Use `flutter build web` and `flutter build web --wasm` for the two Web release targets. The example includes a Web runner; use Flutter tooling to add platform runners when creating a native application.

The package's pure Dart analyzer excludes this nested Flutter consumer because it requires the Flutter SDK. A separate Flutter CI job analyzes, tests, and builds that application; the library and its integrated vocabulary sources remain covered by the root analyzer.

## Own one engine per application service or screen

Construct an engine outside `build()`. Reuse it for all operations owned by that service or screen, cancel a previous operation when it is superseded, and close the engine when its owner ends. If an application-level service owns the engine, individual widgets should cancel their operations without closing the shared service.

The example below owns the engine in a screen. Native builds use a public Dart documentation page. Web builds use a same-origin fixture so the example does not rely on an external site's CORS policy. It renders the packed Markdown as selectable text, avoiding another UI dependency.

```dart
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web_research/web_research.dart';

void main() => runApp(const MaterialApp(home: ResearchScreen()));

class ResearchScreen extends StatefulWidget {
  const ResearchScreen({super.key});

  @override
  State<ResearchScreen> createState() => _ResearchScreenState();
}

class _ResearchScreenState extends State<ResearchScreen> {
  late final ResearchEngine _engine;
  ResearchOperation<ResearchReport>? _active;
  ResearchReport? _report;
  String? _message;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _engine = ResearchEngine.builder()
        .config(
          ResearchConfig(
            allowBrowserManagedNetwork: kIsWeb,
            allowPrivateNetworks: kIsWeb && kDebugMode,
            webWorkerUri: kIsWeb
                ? Uri.parse('web_research_worker.js')
                : null,
            context: ContextOptions(
              maxCharacters: 16000,
              maxCharactersPerSource: 8000,
            ),
          ),
        )
        .build();
  }

  Future<void> _research() async {
    _active?.cancel('A new operation replaced this query');
    final operation = _engine.startResearchUrls(
      'Dart isolates concurrency cancellation',
      [
        kIsWeb
            ? Uri.base
                .resolve(
                  const String.fromEnvironment(
                    'APP_BASE_HREF',
                    defaultValue: '/',
                  ),
                )
                .resolve('research-source.html')
            : Uri.parse('https://dart.dev/language/isolates'),
      ],
    );
    _active = operation;
    setState(() {
      _busy = true;
      _message = null;
      _report = null;
    });
    try {
      final report = await operation.result;
      if (!mounted || !identical(_active, operation)) return;
      setState(() => _report = report);
    } on ResearchCancelledException {
      if (!mounted || !identical(_active, operation)) return;
      setState(() => _message = 'Research cancelled.');
    } on ResearchException catch (error) {
      if (!mounted || !identical(_active, operation)) return;
      setState(() => _message = '${error.code}: ${error.message}');
    } on Object {
      if (!mounted || !identical(_active, operation)) return;
      setState(() => _message = 'The research request could not be completed.');
    } finally {
      if (mounted && identical(_active, operation)) {
        setState(() {
          _active = null;
          _busy = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _active?.cancel('The research screen was disposed');
    unawaited(
      _engine.close().catchError((Object error, StackTrace stack) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stack,
            library: 'web_research application integration',
            context: ErrorDescription('while closing the research engine'),
          ),
        );
      }),
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    final message = _message;
    return Scaffold(
      appBar: AppBar(title: const Text('Web research')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                FilledButton(
                  onPressed: () => unawaited(_research()),
                  child: Text(_busy ? 'Restart research' : 'Research'),
                ),
                const SizedBox(width: 12),
                TextButton(
                  onPressed: _busy
                      ? () => _active?.cancel('The user pressed Cancel')
                      : null,
                  child: const Text('Cancel'),
                ),
              ],
            ),
            if (_busy) const LinearProgressIndicator(),
            if (message != null) Text(message),
            if (report != null) ...[
              Text(
                '${report.context.selectedUrls.length} context sources, '
                '${report.context.chars} characters, '
                '${report.failures.length} page failures',
              ),
              const SizedBox(height: 12),
              Expanded(
                child: SingleChildScrollView(
                  child: SelectableText(
                    report.context.text.isEmpty
                        ? 'No content fit the extraction and context settings.'
                        : report.context.text,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
```

`State.dispose()` cannot await; this example starts engine shutdown and reports unexpected shutdown errors. An application service with an asynchronous shutdown hook should `await engine.close()` there. A completed older request cannot overwrite a newer one because the widget checks operation identity as well as `mounted`.

For search, register providers in the builder and use `startResearch(query)` instead of `startResearchUrls`. Supply provider credentials through the application's credential policy; build-time constants are not secret storage in distributed apps. Use the report's `searchOutcomes` when rendering search availability, including an all-provider failure.

## Native platform setup

Android release manifests need network permission:

```xml
<uses-permission android:name="android.permission.INTERNET" />
```

Place it under `<manifest>` in `android/app/src/main/AndroidManifest.xml`, outside `<application>`. Sandboxed macOS builds need the following in both `macos/Runner/DebugProfile.entitlements` and `macos/Runner/Release.entitlements`:

```xml
<key>com.apple.security.network.client</key>
<true/>
```

These are application-level networking requirements, not package plugin configuration. [Flutter networking setup](https://docs.flutter.dev/cookbook/networking/fetch-data)

Use HTTPS endpoints. The application's iOS/Android transport policy, enterprise network policy, and platform entitlements remain independent of `allowPrivateNetworks`. Enabling private addresses in this library does not grant operating-system permissions or disable TLS checks. Windows and Linux use the native Dart networking implementation without a package-specific native plugin.

## Browser worker deployment

The package ships a compiled worker at `web/web_research_worker.js`; the example's `tool/copy_worker.dart` copies the resolved package's worker into an application. To rebuild it, compile the worker from a **`web_research` source checkout** of the same release that the application depends on:

```sh
dart pub get
mkdir -p build
dart compile js -O2 tool/web_worker.dart -o build/web_research_worker.js
```

Copy the generated `build/web_research_worker.js` into the Flutter application's `web/web_research_worker.js`. For sibling package and application directories, the copy command from the package directory is:

```sh
cp build/web_research_worker.js ../my_flutter_app/web/web_research_worker.js
```

The compiler may also emit a `.deps` file and source map; the worker entry point itself is `web_research_worker.js`. Add `--no-source-maps` for deployment when source maps are not needed. `dart compile js` is the standard Dart-to-JavaScript compiler. [Dart compile documentation](https://dart.dev/tools/dart-compile)

Create `web/research-source.html` in the Flutter application for the preceding widget example:

```html
<!doctype html>
<html lang="en">
  <head><meta charset="utf-8"><title>Dart concurrency fixture</title></head>
  <body>
    <nav>Application navigation</nav>
    <main>
      <h1>Dart isolates and cancellation</h1>
      <p>This local test fixture exercises DOM extraction and context packing.</p>
      <p>Dart isolates run independent computations. Explicit cancellation lets
      an application release work when the user starts another query.</p>
    </main>
  </body>
</html>
```

Build or run the Flutter Web application and verify that both files are served under its actual base path. The worker's relative URL follows the document base URI, so nested client-side routes do not become worker directories. The fixture request is an absolute URL, using the example's `APP_BASE_HREF` value. For an application hosted under `/research/`, align that value with Flutter's base href:

```sh
flutter build web --base-href /research/ --dart-define=APP_BASE_HREF=/research/
```

The widget explicitly enables private addresses only in debug Web builds so a localhost fixture can load. Release/profile builds retain private-address blocking. This development opt-in does not bypass browser CORS rules.

The worker response must contain JavaScript and use an appropriate JavaScript content type. A development server that rewrites a missing asset to `index.html` will cause worker startup to fail. Build the worker in CI whenever the package version, worker protocol, tokenizer, or processing implementation changes; deploy it alongside the matching application.

Permit the same-origin worker in the application's CSP with `worker-src 'self'`. `connect-src` must allow the intended page or API destinations; CORS must also allow the origin. Preserve the rest of your application's CSP instead of replacing it with these isolated directives. The package starts dedicated workers on demand and does not register a service worker.

## Browser network differences

Set both `webWorkerUri` and `allowBrowserManagedNetwork: true` when using the built-in browser implementations. Omitting the worker URI is a configuration failure. Omitting the browser-network opt-in prevents requests. This distinction makes the browser's destination policy explicit.

Browsers cannot expose DNS answers or open a socket to a library-selected IP address. Browser Fetch therefore cannot duplicate the native DNS validation and address pinning. Fetch still rejects literal forbidden destinations and URL credentials, rejects redirects, omits cookies, limits streamed body bytes, and supports abort. The browser owns User-Agent, TLS, DNS, CORS, and related destination policies.

Most arbitrary web pages do not grant a Flutter Web application cross-origin read permission. `allowBrowserManagedNetwork` does not bypass that. Use same-origin content, CORS-enabled APIs, or an application service that enforces the required destination and content policy. Do not forward shared provider credentials to an untrusted relay.

## Performance and validation

HTML, ranking, deduplication, and tokenizer work runs in native isolates or browser Workers. Widget creation, result marshalling, model use, and text layout remain application work. Profile actual target devices and browsers in release/profile builds before promising a frame rate.

The supplied tests exercise the Dart library; this integration sample does not establish that a complete Flutter application has been built or run on every mobile and desktop platform. Run the application's own analyzer, widget tests, platform builds, and lifecycle tests with its selected Flutter SDK and deployment settings.
