@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';

import 'package:test/test.dart';
import 'package:web_research/web_research.dart';

void main() {
  test(
    'researchUrls executes extraction, ranking, and packing in real workers',
    () async {
      final transport = _FixtureTransport(
        (request, token) => _response(request.url, '''
          <html lang="en"><head><title>Dart async research</title>
            <meta name="author" content="Research Editor">
            <meta property="article:published_time" content="2026-09-17">
          </head><body><nav>Cookie navigation</nav><main>
            <h1>Dart async research</h1>
            <p>Dart async tasks share evidence through cancellation-aware APIs.</p>
            <pre><code class="language-dart">await research();</code></pre>
          </main><footer>Unrelated footer</footer></body></html>
          '''),
      );
      final engine = ResearchEngine.builder().transport(transport).build();
      addTearDown(engine.close);

      final report = await engine.researchUrls('  Dart async  ', [
        _uri('/guide'),
      ]);

      expect(report.query, 'Dart async');
      expect(report.failures, isEmpty);
      expect(report.searchOutcomes, isEmpty);
      expect(report.sources, hasLength(1));
      final source = report.sources.single;
      expect(source.page.author, 'Research Editor');
      expect(source.page.publishedAt, '2026-09-17');
      expect(source.page.language, 'en');
      expect(source.page.fetchedAt, isNotNull);
      expect(source.scores.bodyCoverage, 1);
      expect(source.scores.titleCoverage, 1);
      expect(source.page.markdown, contains('```dart'));
      expect(source.page.markdown, isNot(contains('Cookie navigation')));
      expect(source.page.markdown, isNot(contains('Unrelated footer')));
      expect(report.context.text, contains('https://example.com/guide'));
      expect(report.context.text, contains('await research();'));
      expect(report.context.chars, report.context.text.runes.length);
      expect(report.context.tokens, isNull);
      expect(jsonDecode(jsonEncode(report.toJson())), report.toJson());
    },
  );

  test(
    'fragment duplicates share the eight-URL allowance; queries stay distinct',
    () async {
      final transport = _FixtureTransport(
        (request, token) =>
            _response(request.url, _article(request.url.toString())),
      );
      final engine = ResearchEngine.builder().transport(transport).build();
      addTearDown(engine.close);
      final urls = [
        _uri('/page?a=1&b=2#first'),
        _uri('/page?a=1&b=2#second'),
        _uri('/page?b=2&a=1'),
        for (var index = 0; index < 10; index++) _uri('/unique$index'),
      ];

      await engine.researchUrls('Dart evidence', urls);

      expect(transport.requests, hasLength(8));
      expect(
        transport.requests.map((request) => request.url.toString()),
        unorderedEquals([
          'https://example.com/page?a=1&b=2',
          'https://example.com/page?b=2&a=1',
          for (var index = 0; index < 6; index++)
            'https://example.com/unique$index',
        ]),
      );
      expect(transport.maximumActive, lessThanOrEqualTo(4));
    },
  );

  test(
    'a single four-request gate bounds two concurrent research operations',
    () async {
      final release = Completer<void>();
      final transport = _FixtureTransport((request, token) async {
        await _cancelAware(release.future, token);
        return _response(request.url, _article(request.url.path));
      });
      final engine = ResearchEngine.builder().transport(transport).build();
      addTearDown(engine.close);
      final first = engine.researchUrls('Dart evidence', [
        for (var index = 0; index < 8; index++) _uri('/first$index'),
      ]);
      final second = engine.researchUrls('Dart evidence', [
        for (var index = 0; index < 8; index++) _uri('/second$index'),
      ]);
      await transport.waitForRequests(4);
      expect(transport.active, 4);
      release.complete();

      final reports = await Future.wait([first, second]);

      expect(transport.requests, hasLength(16));
      expect(transport.maximumActive, 4);
      expect(transport.active, 0);
      expect(reports.every((report) => report.sources.isNotEmpty), isTrue);
    },
  );

  test(
    'fetch and extraction failures preserve independently successful pages',
    () async {
      final transport = _FixtureTransport(
        (request, token) => switch (request.url.path) {
          '/missing' => _response(request.url, 'Not found', status: 404),
          '/binary' => _response(
            request.url,
            '%PDF-data',
            contentType: 'application/pdf',
          ),
          '/empty' => _response(
            request.url,
            '<html><body><script>onlyScript()</script></body></html>',
          ),
          _ => _response(request.url, _article('independent evidence')),
        },
      );
      final engine = ResearchEngine.builder().transport(transport).build();
      addTearDown(engine.close);

      final report = await engine.researchUrls('Dart evidence', [
        _uri('/missing'),
        _uri('/binary'),
        _uri('/empty'),
        _uri('/good'),
      ]);

      expect(report.sources.single.page.url, _uri('/good'));
      expect(report.failures.map((failure) => failure.code), [
        'unsupported_content',
        'empty_content',
        'http_status',
      ]);
      expect(report.failures.map((failure) => failure.stage), [
        'fetch',
        'extract',
        'fetch',
      ]);
      expect(report.context.selectedUrls, [_uri('/good')]);
    },
  );

  test(
    'initial URL policy rejects credentials and private destinations',
    () async {
      final transport = _FixtureTransport(
        (request, token) => _response(request.url, _article('public')),
      );
      final engine = ResearchEngine.builder().transport(transport).build();
      addTearDown(engine.close);

      final report = await engine.researchUrls('Dart evidence', [
        Uri.parse('https://name:secret@example.com/credentialed'),
        Uri.parse('http://127.0.0.1/private'),
        Uri.parse('http://169.254.169.254/metadata'),
        _uri('/public'),
      ]);

      expect(transport.requests.single.url, _uri('/public'));
      expect(report.sources.single.page.url, _uri('/public'));
      expect(report.failures, hasLength(3));
      expect(
        report.failures.every((failure) => failure.code == 'network_policy'),
        isTrue,
      );
      expect(
        report.failures.every((failure) => !failure.message.contains('secret')),
        isTrue,
      );
    },
  );

  test(
    'custom transports cannot bypass final-URL or response-body limits',
    () async {
      final transport = _FixtureTransport(
        (request, token) => request.url.path == '/redirected'
            ? _response(
                Uri.parse('http://127.0.0.1/secret'),
                _article('private'),
              )
            : _response(request.url, 'x' * 1025),
      );
      final engine = ResearchEngine.builder()
          .transport(transport)
          .config(ResearchConfig(maxResponseBytes: 1024))
          .build();
      addTearDown(engine.close);

      final report = await engine.researchUrls('Dart', [
        _uri('/redirected'),
        _uri('/oversized'),
      ]);

      expect(report.sources, isEmpty);
      expect(report.failures.map((failure) => failure.code), [
        'body_limit',
        'network_policy',
      ]);
      expect(
        transport.requests.every((request) => request.maxBytes == 1024),
        isTrue,
      );
    },
  );

  test(
    'mixed provider outcomes preserve success, retirement, and typed failures',
    () async {
      final transport = _FixtureTransport(
        (request, token) =>
            _response(request.url, _article('provider evidence')),
      );
      final success = _StaticProvider('fixture', [_hit('/research')]);
      final failure = _StaticProvider(
        'quota',
        const [],
        failure: const ResearchException('quota_exceeded', 'Quota exhausted'),
      );
      final engine = ResearchEngine.builder()
          .transport(transport)
          .searchConfig(
            WebSearchConfig(
              providers: [const RetiredBingProvider(), success, failure],
            ),
          )
          .build();
      addTearDown(engine.close);

      final report = await engine.research('Dart evidence');

      expect(report.sources, hasLength(1));
      expect(report.searchOutcomes['fixture']?.status, ProviderStatus.success);
      expect(report.searchOutcomes['fixture']?.resultCount, 1);
      expect(report.searchOutcomes['bing']?.status, ProviderStatus.retired);
      expect(report.searchOutcomes['bing']?.errorCode, 'provider_retired');
      expect(report.searchOutcomes['quota']?.status, ProviderStatus.error);
      expect(report.searchOutcomes['quota']?.errorCode, 'quota_exceeded');
      expect(transport.requests.single.url, _uri('/research'));
    },
  );

  test(
    'provider selection excludes unselected adapters and rejects unknown IDs',
    () async {
      final selected = _StaticProvider('selected', [_hit('/selected')]);
      final excluded = _StaticProvider('excluded', [_hit('/excluded')]);
      final transport = _FixtureTransport(
        (request, token) => _response(request.url, _article(request.url.path)),
      );
      final engine = ResearchEngine.builder()
          .transport(transport)
          .searchConfig(WebSearchConfig(providers: [selected, excluded]))
          .build();
      addTearDown(engine.close);

      final report = await engine.research(
        'Dart evidence',
        options: ResearchOptions(providerIds: ['selected']),
      );
      expect(report.searchOutcomes.keys, ['selected']);
      expect(selected.calls, 1);
      expect(excluded.calls, 0);
      await expectLater(
        engine.research(
          'Dart evidence',
          options: ResearchOptions(providerIds: ['not_registered']),
        ),
        throwsA(_researchError('unknown_provider')),
      );
      expect(transport.requests, hasLength(1));
    },
  );

  test(
    'malformed custom provider results cannot abort healthy provider evidence',
    () async {
      final transport = _FixtureTransport(
        (request, token) =>
            _response(request.url, _article('valid provider evidence')),
      );
      final invalidUrl = _StaticProvider('relative', [
        SearchHit(
          url: Uri.parse('/relative'),
          title: 'Invalid result',
          snippet: '',
          provider: 'relative',
          rank: 1,
        ),
      ]);
      final invalidScore = _StaticProvider('nonfinite', [
        SearchHit(
          url: _uri('/nonfinite'),
          title: 'Invalid score',
          snippet: '',
          provider: 'nonfinite',
          rank: 1,
          score: double.nan,
        ),
      ]);
      final engine = ResearchEngine.builder()
          .transport(transport)
          .searchConfig(
            WebSearchConfig(
              providers: [
                invalidUrl,
                invalidScore,
                _StaticProvider('valid', [_hit('/valid')]),
              ],
            ),
          )
          .build();
      addTearDown(engine.close);

      final report = await engine.research('Dart evidence');

      expect(report.sources.single.page.url, _uri('/valid'));
      expect(report.searchOutcomes['valid']?.status, ProviderStatus.success);
      expect(report.searchOutcomes['relative']?.status, ProviderStatus.error);
      expect(report.searchOutcomes['nonfinite']?.status, ProviderStatus.error);
      expect(transport.requests.single.url, _uri('/valid'));
    },
  );

  test(
    'exact aliases and near copies remain inspectable without repeated context',
    () async {
      final vocabulary = List.generate(110, (index) => 'term$index').join(' ');
      final exact = _article('Dart evidence $vocabulary final conclusion');
      final near = exact.replaceFirst('term50', 'replacement');
      final transport = _FixtureTransport(
        (request, token) => _response(request.url, switch (request.url.path) {
          '/a' || '/b' => exact,
          '/c' => near,
          _ => _article(
            'Dart evidence includes independent methods, '
            'observable cancellation, and structured source attribution.',
          ),
        }),
      );
      final engine = ResearchEngine.builder().transport(transport).build();
      addTearDown(engine.close);

      final report = await engine.researchUrls('Dart evidence', [
        _uri('/a'),
        _uri('/b'),
        _uri('/c'),
        _uri('/d'),
      ]);

      expect(report.sources, hasLength(3));
      final original = report.sources.singleWhere(
        (source) => source.page.url == _uri('/a'),
      );
      final nearCopy = report.sources.singleWhere(
        (source) => source.page.url == _uri('/c'),
      );
      expect(original.exactCopies, [_uri('/b')]);
      expect(nearCopy.similarTo, _uri('/a'));
      expect(
        report.context.selectedUrls,
        unorderedEquals([_uri('/a'), _uri('/d')]),
      );
      expect(report.context.text, isNot(contains('replacement')));
      expect(report.context.omittedSources, 1);
    },
  );

  test(
    'mixed-case content type headers preserve literal text/plain evidence',
    () async {
      final transport = _FixtureTransport(
        (request, token) => TransportResponse(
          url: request.url,
          status: 200,
          headers: const {'Content-Type': 'text/plain; charset=utf-8'},
          body: utf8.encode(
            'Dart evidence uses List<String> and a < b comparisons.',
          ),
        ),
      );
      final engine = ResearchEngine.builder().transport(transport).build();
      addTearDown(engine.close);

      final report = await engine.researchUrls('Dart evidence', [
        _uri('/plain'),
      ]);

      expect(report.failures, isEmpty);
      expect(report.sources.single.page.text, contains('List<String>'));
      expect(report.sources.single.page.text, contains('a < b'));
    },
  );

  test(
    'explicit cancellation aborts active requests and removes queued fetches',
    () async {
      final transport = _FixtureTransport((request, token) async {
        await _untilCancelled(token);
        return _response(request.url, _article('unreachable'));
      });
      final engine = ResearchEngine.builder().transport(transport).build();
      addTearDown(engine.close);
      final token = CancellationToken();
      final pending = engine.researchUrls('Dart evidence', [
        for (var index = 0; index < 8; index++) _uri('/cancel$index'),
      ], cancellationToken: token);
      final outcome = expectLater(
        pending,
        throwsA(isA<ResearchCancelledException>()),
      );
      await transport.waitForRequests(4);

      token.cancel('Owner disposed');
      await outcome;

      expect(transport.requests, hasLength(4));
      expect(transport.active, 0);
      expect(transport.cancelledRequests, 4);
    },
  );

  test('cancelling a research stream aborts its owned operation', () async {
    final transport = _FixtureTransport((request, token) async {
      await _untilCancelled(token);
      return _response(request.url, _article('unreachable'));
    });
    final engine = ResearchEngine.builder()
        .transport(transport)
        .searchConfig(
          WebSearchConfig(
            providers: [
              _StaticProvider('fixture', [_hit('/stream')]),
            ],
          ),
        )
        .build();
    addTearDown(engine.close);
    final stream = engine.researchStream('Dart evidence');
    expect(transport.requests, isEmpty);
    final reports = <ResearchReport>[];
    final errors = <Object>[];
    final subscription = stream.listen(reports.add, onError: errors.add);
    await transport.waitForRequests(1);

    await subscription.cancel();
    await engine.close();

    expect(reports, isEmpty);
    expect(errors, isEmpty);
    expect(transport.cancelledRequests, 1);
    expect(transport.active, 0);
  });

  test(
    'operation handles cancel and close is idempotent during active work',
    () async {
      final transport = _FixtureTransport((request, token) async {
        await _untilCancelled(token);
        return _response(request.url, _article('unreachable'));
      });
      final engine = ResearchEngine.builder().transport(transport).build();
      addTearDown(engine.close);
      final first = engine.startResearchUrls('Dart evidence', [_uri('/first')]);
      final firstOutcome = expectLater(
        first.result,
        throwsA(isA<ResearchCancelledException>()),
      );
      await transport.waitForRequests(1);
      first.cancel();
      await firstOutcome;

      final second = engine.startResearchUrls('Dart evidence', [
        _uri('/second'),
      ]);
      final secondOutcome = expectLater(
        second.result,
        throwsA(isA<ResearchCancelledException>()),
      );
      await transport.waitForRequests(2);
      final closing = engine.close();
      expect(identical(closing, engine.close()), isTrue);
      await Future.wait([closing, secondOutcome]);
      expect(transport.closeCalls, 1);
      expect(transport.active, 0);
      await expectLater(
        engine.researchUrls('Dart', [_uri('/after_close')]),
        throwsA(_researchError('engine_closed')),
      );
    },
  );

  test(
    'admission queue cancellation starts no additional network requests',
    () async {
      final transport = _FixtureTransport((request, token) async {
        await _untilCancelled(token);
        return _response(request.url, _article('unreachable'));
      });
      final engine = ResearchEngine.builder()
          .transport(transport)
          .config(ResearchConfig(maxConcurrentResearch: 1))
          .build();
      addTearDown(engine.close);
      final active = engine.startResearchUrls('Dart', [_uri('/active')]);
      final activeOutcome = expectLater(
        active.result,
        throwsA(isA<ResearchCancelledException>()),
      );
      await transport.waitForRequests(1);
      final queued = engine.startResearchUrls('Dart', [_uri('/queued')]);
      final queuedOutcome = expectLater(
        queued.result,
        throwsA(isA<ResearchCancelledException>()),
      );

      queued.cancel();
      await queuedOutcome;
      active.cancel();
      await activeOutcome;

      expect(transport.requests.single.url, _uri('/active'));
    },
  );

  test(
    'research deadline cancels owned requests with a stable timeout code',
    () async {
      final transport = _FixtureTransport((request, token) async {
        await _untilCancelled(token);
        return _response(request.url, _article('unreachable'));
      });
      final engine = ResearchEngine.builder()
          .transport(transport)
          .config(
            ResearchConfig(researchTimeout: const Duration(milliseconds: 40)),
          )
          .build();
      addTearDown(engine.close);

      await expectLater(
        engine.researchUrls('Dart', [_uri('/timeout')]),
        throwsA(_researchError('research_timeout')),
      );
      expect(transport.active, 0);
      expect(transport.cancelledRequests, 1);
    },
  );

  test(
    'builder transfers resources once; invalid limits fail before work',
    () async {
      final transport = _FixtureTransport(
        (request, token) => _response(request.url, _article('unused')),
      );
      final builder = ResearchEngine.builder().transport(transport);
      final engine = builder.build();
      addTearDown(engine.close);
      expect(builder.build, throwsStateError);
      expect(() => ResearchConfig(maxPages: 9), throwsArgumentError);
      expect(() => ResearchConfig(fetchConcurrency: 5), throwsArgumentError);
      expect(
        () => ResearchConfig(maxResponseBytes: 2 * 1024 * 1024 + 1),
        throwsArgumentError,
      );
      expect(() => ResearchConfig(maxRedirects: 6), throwsArgumentError);
      expect(
        () => ResearchConfig(requestTimeout: const Duration(seconds: 21)),
        throwsArgumentError,
      );
      for (final invalidByte in [-1, 256]) {
        expect(
          () => TransportResponse(
            url: _uri('/invalid_byte'),
            status: 200,
            headers: const {},
            body: [invalidByte],
          ),
          throwsArgumentError,
        );
      }
      await expectLater(
        engine.researchUrls('   ', [_uri('/unused')]),
        throwsA(_researchError('invalid_query')),
      );
      await expectLater(
        engine.research(
          'Dart',
          options: ResearchOptions(search: const SearchOptions(limit: 9)),
        ),
        throwsArgumentError,
      );
      expect(transport.requests, isEmpty);
    },
  );
  test('an uncooperative transport cannot hold the engine past its logical deadline', () async {
    final pendingResponse = Completer<TransportResponse>();
    final transport = _FixtureTransport(
      (request, token) => pendingResponse.future,
    );
    final engine = ResearchEngine.builder()
        .transport(transport)
        .config(
          ResearchConfig(
            requestTimeout: const Duration(milliseconds: 250),
            researchTimeout: const Duration(seconds: 3),
          ),
        )
        .build();
    addTearDown(engine.close);
    try {
      final report = await engine
          .researchUrls('Dart evidence', [_uri('/uncooperative')])
          .timeout(const Duration(seconds: 5));
      expect(report.sources, isEmpty);
      expect(report.failures.single.code, 'timeout');
      expect(pendingResponse.isCompleted, isFalse);
      await engine.close().timeout(const Duration(seconds: 2));
      expect(transport.closeCalls, 1);
    } finally {
      // A custom transport owns its physical work. Let this fixture settle after
      // verifying that the engine stopped waiting for it.
      pendingResponse.complete(
        _response(_uri('/uncooperative'), _article('late')),
      );
    }
  });

  test(
    'a synchronous transport-close failure still disposes the CPU executor',
    () async {
      final transport = _FixtureTransport(
        (request, token) => _response(request.url, _article('unused')),
        closeFailure: StateError('Fixture transport close failed'),
      );
      final cpu = _CloseTrackingCpu();
      final engine = ResearchEngine.builder()
          .transport(transport)
          .cpuExecutor(cpu)
          .build();

      final closing = engine.close();
      await expectLater(closing, throwsStateError);
      expect(identical(closing, engine.close()), isTrue);
      expect(transport.closeCalls, 1);
      expect(cpu.closeCalls, 1);
    },
  );

  test('an owned resource that never closes yields a typed timeout', () async {
    final transport = _FixtureTransport(
      (request, token) => _response(request.url, _article('unused')),
      closeResult: Completer<void>().future,
    );
    final cpu = _CloseTrackingCpu();
    final engine = ResearchEngine.builder()
        .transport(transport)
        .cpuExecutor(cpu)
        .config(
          ResearchConfig(requestTimeout: const Duration(milliseconds: 100)),
        )
        .build();

    await expectLater(
      engine.close(),
      throwsA(
        isA<ResearchException>().having(
          (error) => error.code,
          'code',
          'close_timeout',
        ),
      ),
    );
    expect(cpu.closeCalls, 1);
  });

  test('a registration disposed during cancellation is not invoked', () {
    final token = CancellationToken();
    final calls = <String>[];
    late final CancellationRegistration second;
    token.onCancel(() {
      calls.add('first');
      second.dispose();
    });
    second = token.onCancel(() => calls.add('second'));
    token.onCancel(() => calls.add('third'));

    token.cancel();

    expect(calls, ['first', 'third']);
    token.onCancel(() => calls.add('late'));
    expect(calls, ['first', 'third', 'late']);
  });

  test(
    'validated provider hits are snapshotted before another provider completes',
    () async {
      final mutableHits = [_hit('/snapshot')];
      final otherStarted = Completer<void>();
      final releaseOther = Completer<void>();
      final transport = _FixtureTransport(
        (request, token) =>
            _response(request.url, _article('snapshot evidence')),
      );
      final engine = ResearchEngine.builder()
          .transport(transport)
          .searchConfig(
            WebSearchConfig(
              providers: [
                _StaticProvider('mutable', mutableHits),
                _StaticProvider(
                  'waiting',
                  const [],
                  started: otherStarted,
                  barrier: releaseOther.future,
                ),
              ],
            ),
          )
          .build();
      addTearDown(engine.close);
      final pending = engine.research('Dart evidence');
      await otherStarted.future;
      await Future<void>.delayed(Duration.zero);
      mutableHits
        ..clear()
        ..add(
          SearchHit(
            url: Uri.parse('/invalid_late_mutation'),
            title: 'Mutated after return',
            snippet: '',
            provider: 'mutable',
            rank: 1,
            score: double.nan,
          ),
        );
      releaseOther.complete();

      final report = await pending;

      expect(report.sources.single.page.url, _uri('/snapshot'));
      expect(report.searchOutcomes['mutable']?.status, ProviderStatus.success);
      expect(transport.requests.single.url, _uri('/snapshot'));
    },
  );
}

Uri _uri(String path) => Uri.parse('https://example.com$path');

SearchHit _hit(String path) => SearchHit(
  url: _uri(path),
  title: 'Dart evidence',
  snippet: 'Independent evidence for Dart applications.',
  provider: 'fixture',
  rank: 1,
);

String _article(String body) =>
    '''
  <!doctype html><html><head><title>Dart evidence</title></head>
  <body><main><h1>Dart evidence</h1><p>$body</p>
  <p>Dart asynchronous research provides inspectable source attribution.</p>
  </main></body></html>
  ''';

TransportResponse _response(
  Uri url,
  String content, {
  int status = 200,
  String contentType = 'text/html; charset=utf-8',
}) => TransportResponse(
  url: url,
  status: status,
  headers: {'content-type': contentType},
  body: utf8.encode(content),
);

Matcher _researchError(String code) =>
    isA<ResearchException>().having((error) => error.code, 'code', code);

Future<void> _untilCancelled(CancellationToken token) async {
  await token.whenCancelled;
  token.throwIfCancelled();
}

Future<void> _cancelAware(Future<void> future, CancellationToken token) async {
  final output = Completer<void>();
  final registration = token.onCancel(() {
    if (!output.isCompleted) {
      output.completeError(ResearchCancelledException(token.reason));
    }
  });
  unawaited(
    future.then<void>(
      (_) {
        if (!output.isCompleted) output.complete();
      },
      onError: (Object error, StackTrace stack) {
        if (!output.isCompleted) output.completeError(error, stack);
      },
    ),
  );
  try {
    await output.future;
  } finally {
    registration.dispose();
  }
}

final class _FixtureTransport implements ResearchTransport {
  _FixtureTransport(this.respond, {this.closeFailure, this.closeResult});
  final FutureOr<TransportResponse> Function(
    TransportRequest,
    CancellationToken,
  )
  respond;
  final Object? closeFailure;
  final Future<void>? closeResult;
  final List<TransportRequest> requests = [];
  final List<(int, Completer<void>)> _waiters = [];
  int active = 0;
  int maximumActive = 0;
  int cancelledRequests = 0;
  int closeCalls = 0;

  Future<void> waitForRequests(int minimum) {
    if (requests.length >= minimum) return Future.value();
    final completer = Completer<void>();
    _waiters.add((minimum, completer));
    return completer.future.timeout(const Duration(seconds: 10));
  }

  @override
  Future<TransportResponse> send(
    TransportRequest request, {
    required CancellationToken cancellationToken,
  }) async {
    cancellationToken.throwIfCancelled();
    requests.add(request);
    active++;
    if (active > maximumActive) maximumActive = active;
    for (final waiter in _waiters.toList()) {
      if (requests.length >= waiter.$1) {
        _waiters.remove(waiter);
        waiter.$2.complete();
      }
    }
    try {
      return await respond(request, cancellationToken);
    } on ResearchCancelledException {
      cancelledRequests++;
      rethrow;
    } finally {
      active--;
    }
  }

  @override
  Future<void> close() {
    closeCalls++;
    if (closeFailure case final Object error) throw error;
    return closeResult ?? Future.value();
  }
}

final class _StaticProvider implements SearchProvider {
  _StaticProvider(
    this.id,
    this.results, {
    this.failure,
    this.started,
    this.barrier,
  });
  @override
  final String id;
  final List<SearchHit> results;
  final ResearchException? failure;
  final Completer<void>? started;
  final Future<void>? barrier;
  int calls = 0;

  @override
  Future<List<SearchHit>> search(
    String query, {
    required SearchOptions options,
    required ResearchTransport transport,
    required CpuExecutor cpu,
    required CancellationToken cancellationToken,
  }) async {
    cancellationToken.throwIfCancelled();
    calls++;
    if (started case final Completer<void> signal) {
      if (!signal.isCompleted) signal.complete();
    }
    if (barrier case final Future<void> waitFor) {
      await _cancelAware(waitFor, cancellationToken);
    }
    if (failure case final ResearchException error) throw error;
    return results;
  }
}

final class _CloseTrackingCpu implements CpuExecutor {
  int closeCalls = 0;

  @override
  Future<Map<String, Object?>> execute(
    Map<String, Object?> job, {
    required CancellationToken cancellationToken,
  }) => Future.error(
    StateError('This lifecycle fixture must not receive CPU jobs'),
  );

  @override
  Future<void> close() async {
    closeCalls++;
  }
}
