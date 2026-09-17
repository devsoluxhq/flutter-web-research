import 'dart:convert';
import 'dart:io';

import 'package:web_research/web_research.dart';

/// Exercises the complete native CPU pipeline with deterministic local content.
Future<void> main() async {
  final engine = ResearchEngine.builder()
      .config(
        ResearchConfig(
          context: ContextOptions(
            maxCharacters: 4000,
            tokenBudget: TokenBudget(maxTokens: 256, maxTokensPerSource: 256),
          ),
        ),
      )
      .transport(_FixtureTransport())
      .build();
  try {
    final report = await engine.researchUrls('Dart worker cancellation', [
      Uri.parse('https://example.com/research'),
    ]);
    final tokens = report.context.tokens;
    if (report.sources.length != 1 ||
        report.context.text.isEmpty ||
        report.failures.isNotEmpty ||
        tokens == null ||
        tokens > 256) {
      throw StateError('The offline pipeline did not produce bounded evidence');
    }
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(report.toJson()));
  } finally {
    await engine.close();
  }
}

final class _FixtureTransport implements ResearchTransport {
  @override
  Future<TransportResponse> send(
    TransportRequest request, {
    required CancellationToken cancellationToken,
  }) async {
    cancellationToken.throwIfCancelled();
    return TransportResponse(
      url: request.url,
      status: 200,
      headers: {'content-type': 'text/html; charset=utf-8'},
      body: utf8.encode('''
<!doctype html><html><head><title>Dart worker cancellation</title></head>
<body><nav>Navigation and advertisements</nav><main>
<h1>Dart worker cancellation</h1>
<p>A research engine owns its worker handles. Cancellation stops a running
worker and aborts the associated asynchronous network request.</p>
<pre><code>operation.cancel();</code></pre>
</main></body></html>
'''),
    );
  }

  @override
  Future<void> close() async {}
}
