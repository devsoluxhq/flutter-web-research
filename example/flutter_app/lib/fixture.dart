import 'dart:convert';

import 'package:web_research/web_research.dart';

final class FixtureTransport implements ResearchTransport {
  bool closed = false;

  @override
  Future<TransportResponse> send(
    TransportRequest request, {
    required CancellationToken cancellationToken,
  }) async {
    cancellationToken.throwIfCancelled();
    if (closed) throw StateError('Fixture transport is closed');
    return TransportResponse(
      url: request.url,
      status: 200,
      headers: const {'content-type': 'text/html; charset=utf-8'},
      body: utf8.encode('''
<!doctype html><html><head><title>Flutter background research</title></head>
<body><nav>Navigation menu and cookie banner</nav><main>
<h1>Flutter background research</h1>
<p>A Flutter application keeps asynchronous research ownership explicit.
Worker handles allow cancellation and protect the application event loop.
Evidence budgets include every attribution and document separator.</p>
<p>Unicode evidence: Überprüfung, 京都, مرحبا, 👨‍👩‍👧‍👦.</p>
<pre><code>await engine.close();</code></pre>
</main></body></html>
'''),
    );
  }

  @override
  Future<void> close() async => closed = true;
}

ResearchEngine createFixtureEngine({
  TokenEncoding encoding = TokenEncoding.cl100kBase,
  bool browser = false,
  FixtureTransport? transport,
}) => ResearchEngine.builder()
    .config(
      ResearchConfig(
        allowBrowserManagedNetwork: browser,
        webWorkerUri: browser ? Uri.parse('web_research_worker.js') : null,
        context: ContextOptions(
          maxCharacters: 4000,
          tokenBudget: TokenBudget(
            maxTokens: 256,
            maxTokensPerSource: 256,
            encoding: encoding,
          ),
        ),
      ),
    )
    .transport(transport ?? FixtureTransport())
    .build();

Future<ResearchReport> runFixture(
  ResearchEngine engine, {
  CancellationToken? cancellationToken,
}) => engine.researchUrls('Flutter background research', [
  Uri.parse('https://example.com/evidence'),
], cancellationToken: cancellationToken);
