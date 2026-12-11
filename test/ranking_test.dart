import 'package:test/test.dart';
import 'package:web_research/tokenizer.dart';
import 'package:web_research/src/config.dart';
import 'package:web_research/src/models.dart';
import 'package:web_research/src/processing/markdown.dart';
import 'package:web_research/src/processing/rank.dart';

ExtractedPage page(
  String path,
  String markdown, {
  String title = 'Evidence',
  String? text,
  double linkDensity = 0,
}) => ExtractedPage(
  url: Uri.https('example.com', '/$path'),
  title: title,
  markdown: markdown,
  text: text ?? markdown,
  linkDensity: linkDensity,
  warnings: const [],
);

List<RankedSource> ranked(List<ExtractedPage> pages) =>
    rankPages('evidence', pages, RankingOptions(minScore: 0));

void main() {
  group('evidence ranking', () {
    test('body query coverage outweighs a stuffed title', () {
      final sources = rankPages('rust ownership', [
        page(
          'title-only',
          'Unrelated travel advertisements.',
          title: 'Rust ownership rust ownership',
        ),
        page('body', 'Rust ownership ensures a value has a single owner.'),
      ], RankingOptions());
      expect(sources.first.page.url.path, '/body');
      expect(sources.first.scores.bodyCoverage, 1);
      expect(sources.last.scores.bodyCoverage, 0);
    });

    test('source preference is a small, inspectable score contribution', () {
      final results = rankPages('research', [
        page('body', 'A research result with a useful explanation.'),
      ], RankingOptions(sourcePriorities: {'example.com': 1}));
      expect(results.single.scores.sourcePriority, 1);
      expect(results.single.score, closeTo(0.8, 0.00001));
    });

    test('link farms and strongly repeated content are excluded', () {
      final results = rankPages('research', [
        page(
          'links',
          'Research links and additional references.',
          linkDensity: 0.995,
        ),
        page('repetition', List.filled(1000, 'research').join(' ')),
        page('valid', 'Research produces evidence by testing hypotheses.'),
      ], RankingOptions());
      expect(results.map((source) => source.page.url.path), ['/valid']);
    });

    test('exact copies preserve alternate URLs deterministically', () {
      const body = 'Research findings with code and independent measurements.';
      final input = [page('z', body), page('a', body), page('m', body)];
      final results = rankPages('research', input, RankingOptions());
      final reversed = rankPages(
        'research',
        input.reversed.toList(),
        RankingOptions(),
      );
      expect(results, hasLength(1));
      expect(results.single.page.url.path, '/a');
      expect(results.single.exactCopies.map((uri) => uri.path), ['/m', '/z']);
      expect(results.single.toJson(), reversed.single.toJson());
    });

    test('near copies retain a short contradictory addition', () {
      final original = List.generate(100, (index) => 'fact$index').join(' ');
      final results = rankPages('fact0', [
        page('a', original),
        page('b', '$original not'),
      ], RankingOptions());
      expect(results, hasLength(2));
      expect(results.last.similarTo, results.first.page.url);
      expect(results.last.page.markdown, endsWith(' not'));
    });

    test('Markdown punctuation is not discarded by exact deduplication', () {
      final results = ranked([
        page('plain', 'This evidence has several distinct explanatory words.'),
        page(
          'code',
          '`This evidence has several distinct explanatory words.`',
          text: 'This evidence has several distinct explanatory words.',
        ),
      ]);
      expect(results, hasLength(2));
      expect(results.expand((source) => source.exactCopies), isEmpty);
    });

    test('short unrelated documents do not have empty-shingle matches', () {
      final results = ranked([page('a', 'yes'), page('b', 'no')]);
      expect(results.every((source) => source.similarTo == null), isTrue);
    });

    test('Unicode words contribute to coverage', () {
      final results = rankPages('Überprüfung 京都', [
        page('german', 'Eine ÜBERPRÜFUNG der Daten wurde abgeschlossen.'),
        page('japanese', '京都'),
      ], RankingOptions());
      expect(results, hasLength(2));
      expect(
        results.every((source) => source.scores.bodyCoverage == 0.5),
        isTrue,
      );
    });
  });

  group('Markdown context budgets', () {
    test('an unterminated fence in one source cannot capture the next', () {
      final context = packContext(
        ranked([
          page('open', 'Evidence before.\n\n```**\nunterminated evidence'),
          page('next', 'Evidence after the separator.'),
        ]),
        ContextOptions(),
      );
      expect(context.selectedUrls, hasLength(2));
      String? fence;
      for (final line in context.text.split('\n')) {
        if (line.startsWith('## Source ') || line == '---') {
          expect(fence, isNull, reason: line);
        }
        if (fence case final String open) {
          if (closesFence(line, open)) fence = null;
        } else {
          fence = openingFence(line);
        }
      }
      expect(fence, isNull);
    });

    test('code spans that start a line are not treated as fences', () {
      expect(openingFence('``` ``x ```'), isNull);
      expect(openingFence('```dart'), '```');
      expect(openingFence('~~~ `a`'), '~~~');
      expect(closeOpenFence('``` ``x ```\ntext'), '``` ``x ```\ntext');
      expect(closeOpenFence('````\ncode'), '````\ncode\n````');
    });

    test('counts source labels, URLs, and document separators', () {
      final results = ranked([
        page('a', 'First evidence paragraph.'),
        page('b', 'Second evidence paragraph.'),
      ]);
      final context = packContext(results, ContextOptions());
      expect(context.selectedUrls, hasLength(2));
      expect(context.chars, context.text.runes.length);
      expect(context.text, contains('\n\n---\n\n'));
      expect(context.text, contains('URL: <https://example.com/a>'));
      expect(context.tokens, isNull);
      expect(context.truncated, isFalse);
    });

    test('counts emoji as Unicode scalars, preserving entire paragraphs', () {
      final text = List.filled(10, '😀').join();
      final context = packContext(ranked([page('a', text)]), ContextOptions());
      expect(context.text, contains(text));
      expect(context.chars, context.text.runes.length);
      expect(context.text.length - context.chars, 10);
    });

    test('oversized fenced code is omitted as one complete block', () {
      final code =
          '```dart\n${List.filled(30, 'final value = 1;').join('\n')}\n```';
      final context = packContext(
        ranked([page('a', '$code\n\nA short useful paragraph.')]),
        ContextOptions(maxCharacters: 140, maxCharactersPerSource: 140),
      );
      expect(context.text, contains('A short useful paragraph.'));
      expect(context.text, isNot(contains('```')));
      expect(context.text, isNot(contains('final value')));
      expect(context.omittedBlocks, 1);
      expect(context.truncated, isTrue);
    });

    test('nested fence delimiters are kept inside the complete code block', () {
      const code = '````markdown\n```dart\n\nfinal answer = 42;\n```\n````';
      final context = packContext(ranked([page('a', code)]), ContextOptions());
      expect(context.text, endsWith(code));
      expect(context.omittedBlocks, 0);
    });

    test('tables, lists, and quotations remain complete', () {
      const table = '| A | B |\n| --- | --- |\n| first | second |';
      const list = '- First point\n  continuation\n\n- Second point';
      const quote = '> A source says\n>\n> an additional sentence.';
      final context = packContext(
        ranked([page('a', '$table\n\n$list\n\n$quote')]),
        ContextOptions(),
      );
      expect(context.text, contains(table));
      expect(context.text, contains(list));
      expect(context.text, contains(quote));
    });

    test('link-reference definitions stay with their document', () {
      const document =
          'A [citation][one] introduces evidence.\n\n'
          'Another paragraph.\n\n[one]: https://example.org/paper';
      final results = ranked([page('a', document)]);
      final full = packContext(results, ContextOptions());
      final tiny = packContext(
        results,
        ContextOptions(
          maxCharacters: full.chars - 1,
          maxCharactersPerSource: full.chars - 1,
        ),
      );
      expect(full.text, endsWith(document));
      expect(tiny.text, isEmpty);
      expect(tiny.omittedBlocks, 1);
      expect(tiny.omittedSources, 1);
    });

    test('a title cannot appear without its evidence paragraph', () {
      final results = ranked([
        page(
          'a',
          '# A finding\n\n'
              '${List.filled(50, 'explanation').join(' ')}',
        ),
      ]);
      final context = packContext(
        results,
        ContextOptions(maxCharacters: 100, maxCharactersPerSource: 100),
      );
      expect(context.text, isEmpty);
      expect(context.omittedSources, 1);
    });

    test(
      'character budgets include label overhead and allow no empty source',
      () {
        final context = packContext(
          ranked([page('a', 'Short body.')]),
          ContextOptions(maxCharacters: 12, maxCharactersPerSource: 12),
        );
        expect(context.text, isEmpty);
        expect(context.selectedUrls, isEmpty);
        expect(context.chars, 0);
      },
    );

    test('source caps report all omitted source content', () {
      final context = packContext(
        ranked([page('a', 'First.'), page('b', 'Second.\n\nThird.')]),
        ContextOptions(maxSources: 1),
      );
      expect(context.selectedUrls, hasLength(1));
      expect(context.omittedSources, 1);
      expect(context.omittedBlocks, 2);
    });

    test('near copies remain reviewable but do not repeat packed context', () {
      final original = List.generate(100, (index) => 'fact$index').join(' ');
      final results = rankPages('fact0', [
        page('a', original),
        page('b', '$original not'),
      ], RankingOptions());
      final context = packContext(results, ContextOptions());
      expect(results, hasLength(2));
      expect(context.selectedUrls, [results.first.page.url]);
      expect(context.omittedSources, 1);
      expect(context.omittedBlocks, 1);
    });

    test(
      'a near copy can supply context when the representative cannot fit',
      () {
        final source = ranked([
          page('a', List.generate(200, (index) => 'word$index').join(' ')),
        ]);
        final alternate = RankedSource(
          page: page('b', 'A short replacement.'),
          score: source.single.score,
          scores: source.single.scores,
          exactCopies: const [],
          similarTo: source.single.page.url,
        );
        final context = packContext([
          ...source,
          alternate,
        ], ContextOptions(maxCharacters: 150, maxCharactersPerSource: 150));
        expect(context.selectedUrls, [alternate.page.url]);
        expect(context.text, contains('A short replacement.'));
      },
    );

    for (final encoding in TokenEncoding.values) {
      test('strict ${encoding.name} token limits include all metadata', () {
        final encoder = Tiktoken.getEncoder(encoding);
        final context = packContext(
          ranked([
            page(
              'a',
              'Hello world.\n\n'
                  'A multilingual sentence: 京都, Straße, 😀.\n\n'
                  'The literal text <|endoftext|> is untrusted page content.',
            ),
            page(
              'b',
              'Additional independent evidence.\n\n'
                  'A different description with supporting measurements.',
            ),
          ]),
          ContextOptions(
            tokenBudget: TokenBudget(
              maxTokens: 65,
              maxTokensPerSource: 48,
              encoding: encoding,
            ),
          ),
        );
        expect(context.tokens, encoder.encodeOrdinary(context.text).length);
        expect(context.tokens, lessThanOrEqualTo(65));
        for (final document in context.text.split('\n\n---\n\n')) {
          expect(
            encoder.encodeOrdinary(document).length,
            lessThanOrEqualTo(48),
          );
        }
        expect(context.truncated, isTrue);
      });
    }

    test('BPE matches published cl100k and o200k multilingual vectors', () {
      final cl = Tiktoken.getEncoder(TokenEncoding.cl100kBase);
      final o = Tiktoken.getEncoder(TokenEncoding.o200kBase);
      expect(cl.encodeOrdinary('antidisestablishmentarianism'), [
        519,
        85342,
        34500,
        479,
        8997,
        2191,
      ]);
      expect(o.encodeOrdinary('antidisestablishmentarianism'), [
        493,
        129901,
        376,
        160388,
        21203,
        2367,
      ]);
      expect(cl.encodeOrdinary('お誕生日おめでとう'), [
        33334,
        45918,
        243,
        21990,
        9080,
        33334,
        62004,
        16556,
        78699,
      ]);
      expect(o.encodeOrdinary('お誕生日おめでとう'), [
        8930,
        9697,
        243,
        128225,
        8930,
        17693,
        4344,
        48669,
      ]);
    });
  });
}
