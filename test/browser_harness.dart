import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;
import 'package:web_research/src/cpu.dart';
import 'package:web_research/src/platform/transport_factory.dart';
import 'package:web_research/src/wire.dart';
import 'package:web_research/web_research.dart';

@JS('webResearchBrowserResult')
external set _browserResult(JSAny? value);

final _results = <Map<String, Object?>>[];
final _measurements = <String, Object?>{};

Future<void> main() async {
  final apiText = Uri.base.queryParameters['api'];
  if (apiText == null) {
    throw StateError('The browser fixture API URI is missing.');
  }
  final api = Uri.parse(apiText);
  final worker = Uri.base.resolve('/web_research_worker.js');
  final fixtureWorker = Uri.base.resolve('/cpu_fixture_worker.js');

  await _test('browser worker configuration is explicit', () async {
    _expectSyncError(
      () => createDefaultCpuExecutor(maxWorkers: 1),
      'web_worker_required',
    );
  });

  await _test('production Worker extracts DOM and preserves Unicode', () async {
    final cpu = createDefaultCpuExecutor(maxWorkers: 2, webWorkerUri: worker);
    try {
      final output = await cpu.execute(
        _extractJob(
          '<html><head><title>Evidence 京都 😀</title></head><body>'
          '<nav>navigation noise</nav><main><h1>Evidence 京都 😀</h1>'
          '<p>Research evidence includes Straße and 日本語.</p>'
          '<pre><code>final answer = 42;</code></pre></main></body></html>',
        ),
        cancellationToken: CancellationToken(),
      );
      final page = ExtractedPage.fromJson(wireMap(output['page']));
      _check(
        page.title == 'Evidence 京都 😀',
        'Title changed across the worker boundary.',
      );
      _check(page.markdown.contains('日本語'), 'Unicode body was lost.');
      _check(page.markdown.contains('final answer = 42;'), 'Code was lost.');
      _check(
        !page.markdown.contains('navigation noise'),
        'Navigation leaked into evidence.',
      );
    } finally {
      await cpu.close();
    }
  });

  await _test(
    'production Worker ranks and packs both exact BPE budgets',
    () async {
      final cpu = createDefaultCpuExecutor(maxWorkers: 2, webWorkerUri: worker);
      final tokenizer = createDefaultCpuExecutor(
        maxWorkers: 1,
        webWorkerUri: fixtureWorker,
      );
      try {
        for (final encoding in TokenEncoding.values) {
          final output = await cpu.execute({
            'operation': 'rank_pack',
            'query': 'evidence',
            'pages': [
              _page(
                '/a',
                'Hello world.\n\nA multilingual sentence: 京都, Straße, 😀.\n\n'
                    'Literal text <|endoftext|> is untrusted evidence.',
              ),
              _page(
                '/b',
                'Additional independent evidence.\n\n'
                    'A different description with supporting measurements.',
              ),
            ],
            'ranking': RankingOptions(minScore: 0).toJson(),
            'context': ContextOptions(
              tokenBudget: TokenBudget(
                maxTokens: 65,
                maxTokensPerSource: 48,
                encoding: encoding,
              ),
            ).toJson(),
          }, cancellationToken: CancellationToken());
          final context = ResearchContext.fromJson(wireMap(output['context']));
          final count = await _tokenCount(tokenizer, encoding, context.text);
          _check(
            context.tokens == count,
            'Packed token count differs from encoding the full context.',
          );
          _check(
            count <= 65 && context.chars <= 32000,
            'The global context budget was exceeded.',
          );
          _check(
            context.truncated,
            'The deliberately small budget should truncate whole blocks.',
          );
          for (final source in context.text.split('\n\n---\n\n')) {
            _check(
              await _tokenCount(tokenizer, encoding, source) <= 48,
              'A source exceeded its complete attributed token budget.',
            );
          }
          _measurements['${encoding.name}PackedTokens'] = count;
        }
      } finally {
        await cpu.close();
        await tokenizer.close();
      }
    },
  );

  await _test('browser BPE matches published multilingual vectors', () async {
    final cpu = createDefaultCpuExecutor(
      maxWorkers: 1,
      webWorkerUri: fixtureWorker,
    );
    try {
      final vectors = <(TokenEncoding, String, List<int>)>[
        (
          TokenEncoding.cl100kBase,
          'antidisestablishmentarianism',
          [519, 85342, 34500, 479, 8997, 2191],
        ),
        (
          TokenEncoding.o200kBase,
          'antidisestablishmentarianism',
          [493, 129901, 376, 160388, 21203, 2367],
        ),
        (
          TokenEncoding.cl100kBase,
          'お誕生日おめでとう',
          [33334, 45918, 243, 21990, 9080, 33334, 62004, 16556, 78699],
        ),
        (
          TokenEncoding.o200kBase,
          'お誕生日おめでとう',
          [8930, 9697, 243, 128225, 8930, 17693, 4344, 48669],
        ),
      ];
      for (final (encoding, text, expected) in vectors) {
        final output = await cpu.execute({
          'operation': 'tokenize',
          'encoding': encoding.name,
          'text': text,
        }, cancellationToken: CancellationToken());
        final actual = [
          for (final value in wireList(output['ids'])) wireInt(value),
        ];
        _check(
          jsonEncode(actual) == jsonEncode(expected),
          'BPE vector mismatch for ${encoding.name}: $text',
        );
      }
      final regressions = await cpu.execute({
        'operation': 'integration_regressions',
      }, cancellationToken: CancellationToken());
      final checks = wireMap(regressions['checks']);
      _check(
        checks.length == 18,
        'The integrated tokenizer regression set is incomplete.',
      );
      for (final check in checks.entries) {
        _check(
          check.value == true,
          'Integrated tokenizer regression failed: ${check.key}',
        );
      }
      _measurements['integratedTokenizerRegressionChecks'] = checks.length;
    } finally {
      await cpu.close();
    }
  });

  await _test('cancellation terminates an observed running Worker', () async {
    final cpu = createDefaultCpuExecutor(
      maxWorkers: 1,
      webWorkerUri: fixtureWorker,
    );
    final channelName =
        'web-research-test-${DateTime.now().microsecondsSinceEpoch}';
    final progress = web.BroadcastChannel(channelName);
    final started = Completer<void>();
    progress.onmessage = ((web.MessageEvent event) {
      if (event.data.dartify() == 'started' && !started.isCompleted) {
        started.complete();
      }
    }).toJS;
    final token = CancellationToken();
    final failure = _captureFailure(
      cpu.execute({
        'operation': 'spin',
        'channel': channelName,
      }, cancellationToken: token),
    );
    try {
      await started.future.timeout(const Duration(seconds: 10));
      final clock = Stopwatch()..start();
      token.cancel('Browser test cancelled running CPU work');
      final error = await failure.timeout(const Duration(seconds: 3));
      _check(
        error is ResearchCancelledException,
        'Running Worker did not return typed cancellation.',
      );
      _measurements['runningWorkerCancellationMs'] = clock.elapsedMilliseconds;
      final subsequent = await cpu.execute({
        'operation': 'echo',
      }, cancellationToken: CancellationToken());
      _check(
        subsequent['alive'] == true,
        'A cancelled Worker kept its executor slot.',
      );
    } finally {
      token.cancel();
      progress.onmessage = null;
      progress.close();
      await cpu.close();
    }
  });

  await _test('browser network is fail-closed by default', () async {
    final transport = createDefaultTransport(ResearchConfig());
    try {
      await _expectError(
        transport.send(
          TransportRequest(url: api.resolve('/ok')),
          cancellationToken: CancellationToken(),
        ),
        'browser_network_policy',
      );
    } finally {
      await transport.close();
    }
  });

  await _test(
    'browser opt-in still rejects URL credentials and private IPs',
    () async {
      final transport = createDefaultTransport(
        ResearchConfig(allowBrowserManagedNetwork: true),
      );
      try {
        await _expectError(
          transport.send(
            TransportRequest(url: api.resolve('/ok')),
            cancellationToken: CancellationToken(),
          ),
          'network_policy',
        );
        await _expectError(
          transport.send(
            TransportRequest(
              url: Uri.parse('https://user:secret@example.com/'),
            ),
            cancellationToken: CancellationToken(),
          ),
          'network_policy',
        );
      } finally {
        await transport.close();
      }
    },
  );

  await _test(
    'explicit network opt-in retrieves CORS-permitted bytes',
    () async {
      final transport = _transport();
      try {
        final result = await transport.send(
          TransportRequest(url: api.resolve('/ok')),
          cancellationToken: CancellationToken(),
        );
        _check(result.status == 200, 'The CORS request did not succeed.');
        _check(
          utf8.decode(result.body).contains('Research evidence'),
          'The CORS response body was changed.',
        );
      } finally {
        await transport.close();
      }
    },
  );

  await _test('the browser enforces CORS on inaccessible responses', () async {
    final transport = _transport();
    try {
      await _expectError(
        transport.send(
          TransportRequest(url: api.resolve('/no-cors')),
          cancellationToken: CancellationToken(),
        ),
        'network_error',
      );
    } finally {
      await transport.close();
    }
  });

  await _test(
    'declared and streamed browser bodies obey hard limits',
    () async {
      final transport = _transport();
      try {
        for (final path in ['/large-declared', '/large-stream']) {
          await _expectError(
            transport.send(
              TransportRequest(url: api.resolve(path), maxBytes: 128),
              cancellationToken: CancellationToken(),
            ),
            'body_limit',
          );
        }
      } finally {
        await transport.close();
      }
    },
  );

  await _test('browser redirects are rejected before following', () async {
    final transport = _transport();
    try {
      await _expectError(
        transport.send(
          TransportRequest(url: api.resolve('/redirect')),
          cancellationToken: CancellationToken(),
        ),
        'network_error',
      );
    } finally {
      await transport.close();
    }
  });

  await _test('cancellation aborts an active browser response', () async {
    final transport = _transport();
    final token = CancellationToken();
    final failure = _captureFailure(
      transport.send(
        TransportRequest(url: api.resolve('/slow')),
        cancellationToken: token,
      ),
    );
    try {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      token.cancel();
      final error = await failure.timeout(const Duration(seconds: 3));
      _check(
        error is ResearchCancelledException,
        'Fetch cancellation was not reported as cancellation.',
      );
    } finally {
      token.cancel();
      await transport.close();
    }
  });

  await _test('browser response deadline aborts stalled bodies', () async {
    final transport = _transport();
    try {
      final failure = await _captureFailure(
        transport.send(
          TransportRequest(
            url: api.resolve('/timeout'),
            timeout: const Duration(milliseconds: 150),
          ),
          cancellationToken: CancellationToken(),
        ),
      );
      _check(
        failure is TimeoutException,
        'Stalled browser body did not hit its request deadline.',
      );
    } finally {
      await transport.close();
    }
  });

  await _test(
    'full browser research handles fusion, aliases, ranking and packing',
    () async {
      final engine = ResearchEngine.builder()
          .config(
            ResearchConfig(
              allowPrivateNetworks: true,
              allowBrowserManagedNetwork: true,
              webWorkerUri: worker,
            ),
          )
          .searchConfig(
            WebSearchConfig(
              providers: [
                HtmlSearchProvider(
                  id: 'fixture',
                  endpoint: api.resolve('/serp'),
                  resultSelector: '.result',
                  snippetSelector: '.snippet',
                ),
              ],
            ),
          )
          .build();
      try {
        final report = await engine.research('research evidence');
        _check(
          report.failures.isEmpty,
          'Browser pipeline produced failures: ${report.failures.map((item) => item.code)}',
        );
        _check(
          report.searchOutcomes['fixture']?.status == ProviderStatus.success,
          'The DOM search provider failed.',
        );
        _check(
          report.sources.length == 2,
          'Exact copy deduplication did not retain two unique documents.',
        );
        _check(
          report.sources.expand((source) => source.exactCopies).length == 1,
          'Exact aliases were not preserved.',
        );
        _check(
          report.context.text.contains('Research evidence'),
          'Packed browser evidence is empty.',
        );
        _check(
          report.context.chars <= engine.config.context.maxCharacters,
          'Browser context exceeded its character cap.',
        );
        _check(
          report.sources.every(
            (source) =>
                !source.page.url.hasFragment && source.page.url.hasQuery,
          ),
          'Fusion removed semantic query parameters or retained fragments.',
        );
      } finally {
        await engine.close();
      }
    },
  );

  _browserResult = <String, Object?>{
    'tests': _results,
    'passed': _results.where((result) => result['passed'] == true).length,
    'failed': _results.where((result) => result['passed'] == false).length,
    'measurements': _measurements,
  }.jsify();
}

ResearchTransport _transport() => createDefaultTransport(
  ResearchConfig(allowPrivateNetworks: true, allowBrowserManagedNetwork: true),
);

Map<String, Object?> _extractJob(String html) => {
  'operation': 'extract',
  'body': Uint8List.fromList(utf8.encode(html)),
  'url': 'https://example.com/source',
  'contentType': 'text/html',
  'options': ExtractionOptions().toJson(),
  'fetchedAt': '2026-09-17T00:00:00Z',
};

Map<String, Object?> _page(String path, String markdown) => ExtractedPage(
  url: Uri.https('example.com', path),
  title: 'Evidence',
  markdown: markdown,
  text: markdown,
  linkDensity: 0,
).toJson();

Future<int> _tokenCount(
  CpuExecutor executor,
  TokenEncoding encoding,
  String text,
) async {
  final result = await executor.execute({
    'operation': 'tokenize',
    'encoding': encoding.name,
    'text': text,
  }, cancellationToken: CancellationToken());
  return wireInt(result['count']);
}

Future<void> _test(String name, Future<void> Function() body) async {
  final watch = Stopwatch()..start();
  try {
    await body().timeout(const Duration(seconds: 60));
    _results.add({
      'name': name,
      'passed': true,
      'milliseconds': watch.elapsedMilliseconds,
    });
  } on Object catch (error, stack) {
    _results.add({
      'name': name,
      'passed': false,
      'error': error.toString(),
      'stack': stack.toString(),
      'milliseconds': watch.elapsedMilliseconds,
    });
  }
}

void _check(bool condition, String message) {
  if (!condition) throw StateError(message);
}

void _expectSyncError(Object? Function() action, String code) {
  try {
    action();
  } on ResearchException catch (error) {
    _check(error.code == code, 'Expected $code; received ${error.code}.');
    return;
  }
  throw StateError('Expected $code; no error was thrown.');
}

Future<Object> _captureFailure(Future<Object?> future) async {
  try {
    await future;
  } on Object catch (error) {
    return error;
  }
  return StateError('The operation unexpectedly succeeded.');
}

Future<void> _expectError(Future<Object?> future, String code) async {
  final error = await _captureFailure(future);
  _check(
    error is ResearchException && error.code == code,
    'Expected $code; received $error.',
  );
}
