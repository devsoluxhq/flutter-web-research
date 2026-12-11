import 'dart:convert';

import 'package:test/test.dart';
import 'package:web_research/src/cancellation.dart';
import 'package:web_research/src/config.dart';
import 'package:web_research/src/cpu.dart';
import 'package:web_research/src/errors.dart';
import 'package:web_research/src/models.dart';
import 'package:web_research/src/providers/fusion.dart';
import 'package:web_research/src/providers/html.dart';
import 'package:web_research/src/providers/parse.dart';
import 'package:web_research/src/providers/serper.dart';
import 'package:web_research/src/transport.dart';
import 'package:web_research/src/wire.dart';

void main() {
  group('Serper', () {
    test(
      'uses header authentication and offloads checked JSON decoding',
      () async {
        final transport = _RecordingTransport(
          jsonEncode({
            'organic': [
              {
                'title': ' Dart  ownership ',
                'link': 'https://example.com/page?a=1&a=2#section',
                'snippet': 'Pure\nDart',
              },
              {'title': 'Unsafe', 'link': 'javascript:alert(1)'},
              {'title': 123, 'link': 'https://example.org/'},
              {
                'title': 'Credentials',
                'link': 'https://name:pass@example.net/',
              },
            ],
          }),
        );
        final cpu = _RecordingCpu();
        final results = await SerperProvider(apiKey: 'private-test-key').search(
          'Dart ownership',
          options: const SearchOptions(
            limit: 4,
            language: 'en',
            region: 'us',
            safeSearch: true,
          ),
          transport: transport,
          cpu: cpu,
          cancellationToken: CancellationToken(),
        );
        expect(transport.requests, hasLength(1));
        final request = transport.requests.single;
        expect(request.method, 'POST');
        expect(request.url.toString(), isNot(contains('private-test-key')));
        expect(request.headers['X-API-KEY'], 'private-test-key');
        expect(request.maxRedirects, 0);
        expect(jsonDecode(utf8.decode(request.body ?? [])), {
          'q': 'Dart ownership',
          'num': 4,
          'hl': 'en',
          'gl': 'us',
          'safe': 'active',
        });
        expect(cpu.jobs.single['operation'], 'parse_search');
        expect(cpu.jobs.single['format'], 'serper');
        expect(results, hasLength(2));
        expect(
          results.first.url.toString(),
          'https://example.com/page?a=1&a=2',
        );
        expect(results.first.title, 'Dart ownership');
        expect(results.first.snippet, 'Pure Dart');
        expect(results.last.rank, 3);
        expect(results.last.title, '');
      },
    );

    test(
      'redacts remote error content and skips parsing failed HTTP',
      () async {
        final transport = _RecordingTransport('private-test-key', status: 401);
        final cpu = _RecordingCpu();
        await expectLater(
          SerperProvider(apiKey: 'private-test-key').search(
            'query',
            options: const SearchOptions(),
            transport: transport,
            cpu: cpu,
            cancellationToken: CancellationToken(),
          ),
          throwsA(
            isA<ResearchException>()
                .having((error) => error.code, 'code', 'provider_http')
                .having(
                  (error) => error.message,
                  'message',
                  isNot(contains('private-test-key')),
                ),
          ),
        );
        expect(cpu.jobs, isEmpty);
      },
    );

    test(
      'honors cancellation between network completion and CPU submission',
      () async {
        final token = CancellationToken();
        final transport = _RecordingTransport(
          '{"organic":[]}',
          onSend: token.cancel,
        );
        final cpu = _RecordingCpu();
        await expectLater(
          SerperProvider(apiKey: 'key').search(
            'query',
            options: const SearchOptions(),
            transport: transport,
            cpu: cpu,
            cancellationToken: token,
          ),
          throwsA(isA<ResearchCancelledException>()),
        );
        expect(cpu.jobs, isEmpty);
      },
    );

    test('zero limit and precancelled calls never use the transport', () async {
      final transport = _RecordingTransport('{"organic":[]}');
      final provider = SerperProvider(apiKey: 'key');
      expect(
        await provider.search(
          'query',
          options: const SearchOptions(limit: 0),
          transport: transport,
          cpu: _RecordingCpu(),
          cancellationToken: CancellationToken(),
        ),
        isEmpty,
      );
      await expectLater(
        provider.search(
          'query',
          options: const SearchOptions(),
          transport: transport,
          cpu: _RecordingCpu(),
          cancellationToken: CancellationToken()..cancel(),
        ),
        throwsA(isA<ResearchCancelledException>()),
      );
      expect(transport.requests, isEmpty);
    });
  });

  test(
    'HTML adapter preserves parameters and uses structural selectors',
    () async {
      final transport = _RecordingTransport('''
      <section class=hit><h3><a title="x" href="../article?a=1&amp;b=2#part">
        Dart <strong>Streams</strong></a></h3>
        <p class=summary>Native <script>bad()</script> asynchronous APIs</section>
      <section class=hit><h3><a href="mailto:editor@example.com">Contact</a></h3>
        <p class=summary>Not an article</section>
      ''', url: Uri.parse('https://example.com/search/results'));
      final provider = HtmlSearchProvider(
        id: 'custom',
        endpoint: Uri.parse('https://example.com/search?existing=yes'),
        resultSelector: 'section.hit',
        linkSelector: 'h3 a',
        snippetSelector: '.summary',
        queryParameter: 'search',
        languageParameter: 'lang',
        headers: const {'User-Agent': 'application-test/1.0'},
      );
      final cpu = _RecordingCpu();
      final results = await provider.search(
        'Dart & streams',
        options: const SearchOptions(language: 'en'),
        transport: transport,
        cpu: cpu,
        cancellationToken: CancellationToken(),
      );
      expect(transport.requests.single.url.queryParameters, {
        'existing': 'yes',
        'search': 'Dart & streams',
        'lang': 'en',
      });
      expect(
        transport.requests.single.headers['User-Agent'],
        'application-test/1.0',
      );
      expect(results, hasLength(1));
      expect(
        results.single.url.toString(),
        'https://example.com/article?a=1&b=2',
      );
      expect(results.single.title, 'Dart Streams');
      expect(results.single.snippet, 'Native asynchronous APIs');
      expect(cpu.jobs.single['format'], 'html');
    },
  );

  test(
    'DuckDuckGo unwraps its redirects while excluding internal navigation',
    () async {
      final transport = _RecordingTransport('''
      <div class=result><a class=result__a href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2F%3Fa%3D1%26b%3D2%23part">Result</a>
      <a class=result__snippet>Evidence snippet</a></div>
      <div class=result><a class=result__a href="https://duckduckgo.com/about">About</a></div>
      <div class=result><a class=result__a href="https://example.org/">Direct</a></div>
      ''', url: Uri.parse('https://html.duckduckgo.com/html/'));
      final result = await DuckDuckGoProvider().search(
        'query',
        options: const SearchOptions(
          region: 'us',
          language: 'en',
          safeSearch: true,
        ),
        transport: transport,
        cpu: _RecordingCpu(),
        cancellationToken: CancellationToken(),
      );
      expect(result.map((hit) => hit.url.toString()), [
        'https://example.com/?a=1&b=2',
        'https://example.org/',
      ]);
      expect(transport.requests.single.url.queryParameters['kl'], 'us-en');
      expect(transport.requests.single.url.queryParameters['kp'], '1');
    },
  );

  group('checked CPU parser', () {
    test('one malformed or oversized result does not discard the others', () {
      final parsed = parseSearchJob(
        _htmlJob('''
          <main><a href="https://bad.example:99999999999999999999/">Port</a></main>
          <main><a href="https://example.com/${'é' * 1500}">Long</a></main>
          <main><a href="https://example.com/title">${'T' * 9000}</a></main>
          <main><a href="https://example.com/good">Good</a></main>
        '''),
      );
      final hits = [for (final hit in wireList(parsed['hits'])) wireMap(hit)];
      expect(hits.map((hit) => hit['url']), [
        'https://example.com/title',
        'https://example.com/good',
      ]);
      expect(wireString(hits.first['title']), hasLength(8192));
    });

    test('DuckDuckGo redirects with invalid UTF-8 are skipped', () {
      final parsed = parseSearchJob({
        ..._htmlJob('''
          <div class="result"><a class="result__a"
            href="//duckduckgo.com/l/?uddg=%FF">Bad</a></div>
          <div class="result"><a class="result__a"
            href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fgood">Good</a></div>
        '''),
        'format': 'duckduckgo',
        'resultSelector': '.result',
        'linkSelector': 'a.result__a',
      });
      expect(wireList(parsed['hits']).map((hit) => wireMap(hit)['url']), [
        'https://example.com/good',
      ]);
    });

    test('oversized Serper fields are truncated instead of failing', () {
      final parsed = parseSearchJob(
        _serperJob(
          jsonEncode({
            'organic': [
              {
                'link': 'https://example.com/',
                'title': 'Title',
                'snippet': 's' * 17000,
              },
            ],
          }),
        ),
      );
      final hit = wireMap(wireList(parsed['hits']).single);
      expect(wireString(hit['snippet']), hasLength(16384));
    });

    test('a fractional limit from a Wasm worker is honoured', () {
      final parsed = parseSearchJob({
        ..._htmlJob(
          '<main><a href="https://example.com/a">A</a></main>'
          '<main><a href="https://example.com/b">B</a></main>',
        ),
        'limit': 1.0,
      });
      expect(wireList(parsed['hits']), hasLength(1));
    });

    for (final value in ['[]', '{"organic":"invalid"}', '{malformed']) {
      test('rejects invalid response shape: $value', () {
        expect(
          () => parseSearchJob(_serperJob(value)),
          throwsA(isA<ResearchException>()),
        );
      });
    }
    test('tolerates malformed individual results without runtime casts', () {
      final parsed = parseSearchJob(
        _serperJob(
          jsonEncode({
            'organic': [
              1,
              null,
              <Object?>[],
              {'link': false},
              {'link': 'https://example.com/'},
            ],
          }),
        ),
      );
      expect(wireList(parsed['hits']), hasLength(1));
    });
    test('rejects invalid byte values with typed failures', () {
      expect(
        () => parseSearchJob({
          ..._serperJob('{}'),
          'body': [1, '2', 3],
        }),
        throwsA(isA<ResearchException>()),
      );
    });
    test('rejects excessive DOM depth before selector traversal', () {
      final content =
          '${List.filled(100, '<div>').join()}deep'
          '${List.filled(100, '</div>').join()}';
      expect(
        () => parseSearchJob(_htmlJob(content)),
        throwsA(
          isA<ResearchException>().having(
            (error) => error.code,
            'code',
            'html_complexity',
          ),
        ),
      );
    });
    test(
      'resolves relative result links against a valid HTML base element',
      () {
        final parsed = parseSearchJob(
          _htmlJob('''
        <head><base href="https://evidence.example/resources/"></head>
        <main><a href="article?language=en#details">Evidence</a></main>
        '''),
        );
        final hit = wireMap(wireList(parsed['hits']).single);
        expect(
          hit['url'],
          'https://evidence.example/resources/article?language=en',
        );
      },
    );
    test('reports malformed selectors as typed failures', () {
      expect(
        () => parseSearchJob({
          ..._htmlJob('<main>text</main>'),
          'resultSelector': '[',
        }),
        throwsA(
          isA<ResearchException>().having(
            (error) => error.code,
            'code',
            'invalid_selector',
          ),
        ),
      );
    });
  });

  group('result fusion', () {
    test('RRF counts only one vote per provider and preserves provenance', () {
      final result = fuseResults({
        'zeta': [_hit('https://example.com/a#one', 'zeta', 1)],
        'alpha': [
          _hit('https://example.com/a#two', 'alpha', 2),
          _hit('https://example.com/a#three', 'alpha', 3),
          _hit('https://example.com/b', 'alpha', 1),
        ],
      });
      expect(result.first.url.toString(), 'https://example.com/a');
      expect(result.first.score, closeTo(1 / 61 + 1 / 62, 1e-12));
      expect(result.first.sources, ['alpha', 'zeta']);
      expect(result.first.provider, 'zeta');
      expect(result, hasLength(2));
    });
    test(
      'query order, repeated parameters, paths, and schemes stay distinct',
      () {
        final urls = [
          'https://example.com/a?x=1&x=2',
          'https://example.com/a?x=2&x=1',
          'https://example.com/a?x=1',
          'https://example.com/a/',
          'https://example.com/A',
          'http://example.com/a',
        ];
        final result = fuseResults({
          'one': [
            for (var i = 0; i < urls.length; i++) _hit(urls[i], 'one', i + 1),
          ],
        });
        expect(result.map((hit) => hit.url.toString()), urls);
      },
    );
    test(
      'zero weights suppress a provider and extreme weights stay finite',
      () {
        final result = fuseResults(
          {
            'disabled': [_hit('https://example.com/disabled', 'disabled', 1)],
            'a': [_hit('https://example.com/a', 'a', 1)],
            'b': [_hit('https://example.com/a', 'b', 1)],
          },
          weights: {'disabled': 0, 'a': 1e308, 'b': 1e308},
          strategy: FusionStrategy.weighted,
        );
        expect(result, hasLength(1));
        expect(result.single.score, 2);
        expect(result.single.sources, ['a', 'b']);
      },
    );
    test('output is deterministic regardless of provider insertion order', () {
      final left = <String, List<SearchHit>>{
        'b': [_hit('https://example.com/b', 'b', 1)],
        'a': [_hit('https://example.com/a', 'a', 1)],
      };
      final right = Map<String, List<SearchHit>>.fromEntries(
        left.entries.toList().reversed,
      );
      expect(
        fuseResults(left).map((hit) => hit.toJson()).toList(),
        fuseResults(right).map((hit) => hit.toJson()).toList(),
      );
    });
    test('worker fusion entry point applies the same validated algorithm', () {
      final result = fuseSearchJob({
        'groups': {
          'one': [_hit('https://example.com/#part', 'one', 1).toJson()],
        },
        'strategy': 'weighted',
        'weights': {'one': 2},
        'rrfK': 60,
        'limit': 1,
      });
      final hits = wireList(result['hits']);
      expect(hits, hasLength(1));
      expect(wireMap(hits.single)['url'], 'https://example.com/');
    });
  });
}

Map<String, Object?> _serperJob(String content) => {
  'provider': 'serper',
  'format': 'serper',
  'body': utf8.encode(content),
  'limit': 8,
};

Map<String, Object?> _htmlJob(String content) => {
  'provider': 'custom',
  'format': 'html',
  'body': utf8.encode(content),
  'baseUrl': 'https://example.com/',
  'resultSelector': 'main',
  'linkSelector': 'a',
  'limit': 8,
};

SearchHit _hit(String url, String provider, int rank) => SearchHit(
  url: Uri.parse(url),
  title: '$provider result',
  snippet: '',
  provider: provider,
  rank: rank,
  sources: [provider],
);

final class _RecordingTransport implements ResearchTransport {
  _RecordingTransport(this.content, {this.status = 200, this.url, this.onSend});
  final String content;
  final int status;
  final Uri? url;
  final void Function()? onSend;
  final List<TransportRequest> requests = [];

  @override
  Future<TransportResponse> send(
    TransportRequest request, {
    required CancellationToken cancellationToken,
  }) async {
    cancellationToken.throwIfCancelled();
    requests.add(request);
    onSend?.call();
    return TransportResponse(
      url: url ?? request.url,
      status: status,
      headers: const {},
      body: utf8.encode(content),
    );
  }

  @override
  Future<void> close() async {}
}

final class _RecordingCpu implements CpuExecutor {
  final List<Map<String, Object?>> jobs = [];

  @override
  Future<Map<String, Object?>> execute(
    Map<String, Object?> job, {
    required CancellationToken cancellationToken,
  }) async {
    cancellationToken.throwIfCancelled();
    jobs.add(job);
    return parseSearchJob(job);
  }

  @override
  Future<void> close() async {}
}
