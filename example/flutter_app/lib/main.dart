import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web_research/web_research.dart';

import 'fixture.dart';

void main() => runApp(const CompatibilityApp());

final class CompatibilityApp extends StatefulWidget {
  const CompatibilityApp({super.key});

  @override
  State<CompatibilityApp> createState() => _CompatibilityAppState();
}

final class _CompatibilityAppState extends State<CompatibilityApp> {
  String _result = 'Running research in a background worker…';
  final CancellationToken _cancellation = CancellationToken();
  ResearchEngine? _activeEngine;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    try {
      for (final encoding in TokenEncoding.values) {
        _cancellation.throwIfCancelled();
        final engine = createFixtureEngine(encoding: encoding, browser: kIsWeb);
        _activeEngine = engine;
        try {
          final report = await runFixture(
            engine,
            cancellationToken: _cancellation,
          );
          if (report.sources.length != 1 ||
              report.failures.isNotEmpty ||
              report.context.text.isEmpty ||
              report.context.tokens == null ||
              report.context.tokens! > 256) {
            throw StateError('Invalid research report: ${report.toJson()}');
          }
          debugPrint(
            'WEB_RESEARCH_COMPAT_ENCODING ${encoding.name} '
            'tokens=${report.context.tokens}',
          );
        } finally {
          await engine.close();
          if (identical(_activeEngine, engine)) _activeEngine = null;
        }
      }
      if (mounted) {
        setState(() => _result = 'Research completed with both BPE encodings.');
      }
      debugPrint('WEB_RESEARCH_COMPAT_SUCCESS');
    } on ResearchCancelledException {
      if (mounted) setState(() => _result = 'Research cancelled.');
    } catch (error, stackTrace) {
      if (mounted) setState(() => _result = 'Research failed: $error');
      debugPrint('WEB_RESEARCH_COMPAT_FAILURE $error\n$stackTrace');
    }
  }

  @override
  void dispose() {
    _cancellation.cancel('The research screen was disposed');
    final engine = _activeEngine;
    if (engine != null) {
      unawaited(
        engine.close().catchError((Object error, StackTrace stackTrace) {
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: error,
              stack: stackTrace,
              library: 'web_research example',
            ),
          );
        }),
      );
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      appBar: AppBar(title: const Text('web_research compatibility')),
      body: Center(child: Text(_result)),
    ),
  );
}
