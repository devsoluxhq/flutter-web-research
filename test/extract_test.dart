import 'dart:convert';

import 'package:test/test.dart';
import 'package:web_research/src/config.dart';
import 'package:web_research/src/errors.dart';
import 'package:web_research/src/processing/extract.dart';
import 'package:web_research/src/processing/markdown.dart';

void main() {
  final url = Uri.parse('https://example.org/posts/research?edition=2');

  group('DOM extraction', () {
    test(
      'retains evidence and removes structural and attributed boilerplate',
      () {
        final page = extractHtml(
          '''
<!doctype html><html lang="de"><head>
<title>Document title</title><meta property="og:title" content="Research title">
<meta name="author" content="Ada Lovelace">
<meta property="article:published_time" content="2026-09-17">
<meta property="article:modified_time" content="2026-09-18">
<style>.content { color: blue; }</style></head><body>
<header><nav><a href="/signup">Global navigation</a></nav></header>
<div id="cookie_banner">Accept our cookie policy</div>
<main><h1>Meaningful evidence</h1>
<p>Rust and Dart can preserve <strong>clear evidence</strong>.</p>
<aside>A relevant author note belongs to the article.</aside>
<p hidden>Hidden false evidence</p>
<div aria-hidden="true">Aria hidden evidence</div>
<span style="visibility: hidden !important">Invisible evidence</span>
<form>Subscribe to our newsletter<input value="private"></form>
<script>untrustedJavaScript()</script></main>
<footer>Footer terms</footer></body></html>
''',
          url,
          ExtractionOptions(),
        );
        expect(page.title, 'Research title');
        expect(page.author, 'Ada Lovelace');
        expect(page.publishedAt, '2026-09-17');
        expect(page.modifiedAt, '2026-09-18');
        expect(page.language, 'de');
        expect(page.markdown, contains('# Meaningful evidence'));
        expect(page.markdown, contains('**clear evidence**'));
        expect(page.markdown, contains('relevant author note'));
        for (final discarded in [
          'Global navigation',
          'cookie policy',
          'Hidden false',
          'Aria hidden',
          'Invisible evidence',
          'newsletter',
          'untrustedJavaScript',
          'Footer terms',
        ]) {
          expect(page.markdown, isNot(contains(discarded)));
          expect(page.text, isNot(contains(discarded)));
        }
      },
    );

    test('preserves fenced code content and selects collision-safe fences', () {
      final page = extractHtml(
        '<article><pre><code class="language-dart">'
        'final sample = "```";\n\n\n  print(sample);\n'
        '</code></pre><p>Use <code>a ` b</code> here.</p></article>',
        url,
        ExtractionOptions(),
      );
      expect(page.markdown, contains('````dart\n'));
      expect(page.markdown, contains('"```";\n\n\n  print(sample);'));
      expect(page.markdown, contains('\n````'));
      expect(page.markdown, contains('``a ` b``'));
    });

    test('retains Markdown tables, lists, headings, and quote structure', () {
      final page = extractHtml(
        '<main><h2>Results</h2><table><caption>Timing</caption>'
        '<tr><th>Engine</th><th>Delay</th></tr>'
        '<tr><td>A | B</td><td>20 ms</td></tr></table>'
        '<ol start="3"><li>Measure<ul><li>Repeat</li></ul></li>'
        '<li>Compare</li></ol><blockquote><p>Inspect evidence.</p>'
        '</blockquote></main>',
        url,
        ExtractionOptions(),
      );
      expect(page.markdown, contains('## Results'));
      expect(page.markdown, contains('| Engine | Delay |'));
      expect(page.markdown, contains('| --- | --- |'));
      expect(page.markdown, contains(r'| A \| B | 20 ms |'));
      expect(page.markdown, contains('3. Measure'));
      expect(page.markdown, contains('   - Repeat'));
      expect(page.markdown, contains('4. Compare'));
      expect(page.markdown, contains('> Inspect evidence.'));
    });

    test('expands rowspan tables with a visible extraction warning', () {
      final page = extractHtml(
        '<main><table><tr><th>A</th><th>B</th></tr>'
        '<tr><td rowspan="2">shared</td><td>first</td></tr>'
        '<tr><td>second</td></tr></table></main>',
        url,
        ExtractionOptions(),
      );
      expect(page.markdown, contains('| shared | first |'));
      expect(page.markdown, contains('| shared | second |'));
      expect(page.warnings, contains(contains('Merged table cells')));
    });

    test(
      'resolves relative links and drops unsafe or credential destinations',
      () {
        final page = extractHtml(
          '<head><base href="https://docs.example.org/reference/"></head><body>'
          '<main><p><a href="api?a=1&amp;b=2#section">API</a> '
          '<a href="javascript:evil()">unsafe script</a> '
          '<a href="data:text/plain,evil">unsafe data</a> '
          '<a href="https://secret:password@example.org/">credential</a> '
          '<a href="/intro">intro</a></p></main></body>',
          url,
          ExtractionOptions(),
        );
        expect(
          page.markdown,
          contains(
            '[API](<https://docs.example.org/reference/api?a=1&b=2#section>)',
          ),
        );
        expect(
          page.markdown,
          contains('[intro](<https://docs.example.org/intro>)'),
        );
        expect(page.markdown, contains('unsafe script unsafe data credential'));
        expect(page.markdown, isNot(contains('javascript:')));
        expect(page.markdown, isNot(contains('password')));
      },
    );

    test('visible-body scoring text never includes destination URL terms', () {
      final page = extractHtml(
        '<article><p>Alpha <a href="https://example.org/needle-secret">Beta</a>'
        ' Gamma</p></article>',
        url,
        ExtractionOptions(),
      );
      expect(page.text, 'Alpha Beta Gamma');
      expect(page.text, isNot(contains('needle-secret')));
      expect(page.linkDensity, closeTo(4 / 14, 0.0001));
    });

    test('handles malformed HTML, Unicode, and entity decoding', () {
      final page = extractHtml(
        '<main><h1>Überblick 🌍<p>日本語 &amp; ελληνικά <b>belegt',
        url,
        ExtractionOptions(),
      );
      expect(page.markdown, contains('Überblick 🌍'));
      expect(page.text, contains('日本語 & ελληνικά'));
      expect(page.markdown, contains('**belegt**'));
    });

    test('uses structural content instead of unrelated longer page text', () {
      final page = extractHtml(
        '<body><div>${'Unrelated outside text ' * 100}</div>'
        '<article><p>A small, authoritative finding.</p></article></body>',
        url,
        ExtractionOptions(),
      );
      expect(page.text, 'A small, authoritative finding.');
    });

    test('escapes accidental Markdown list and rule markers in prose', () {
      final page = extractHtml(
        '<main><p>1. A prose label</p><p>---</p><p>+ plus sign</p></main>',
        url,
        ExtractionOptions(),
      );
      expect(page.markdown, contains(r'1\. A prose label'));
      expect(page.markdown, contains(r'\---'));
      expect(page.markdown, contains(r'\+ plus sign'));
      expect(page.text, contains('1. A prose label'));
    });

    test('supports custom CSS exclusion without rewriting raw HTML', () {
      final page = extractHtml(
        '<main><p>Evidence</p><div data-remove="yes">Custom clutter</div></main>',
        url,
        ExtractionOptions(excludeSelectors: ['[data-remove="yes"]']),
      );
      expect(page.text, 'Evidence');
    });

    test('reports invalid selectors as typed configuration failures', () {
      expect(
        () => extractHtml(
          '<main><p>Evidence</p></main>',
          url,
          ExtractionOptions(excludeSelectors: ['[broken']),
        ),
        throwsA(isA<ResearchException>()),
      );
    });

    test('rejects nested DOM before recursive conversion', () {
      expect(
        () => extractHtml(
          '${'<div>' * 1000}<p>Evidence</p>${'</div>' * 1000}',
          url,
          ExtractionOptions(),
        ),
        throwsA(_errorCode('extraction_limit')),
      );
    });

    test('rejects input, element, output, and pathological table limits', () {
      expect(
        () => extractHtml(
          '<p>${'x' * 1000}</p>',
          url,
          ExtractionOptions(maxHtmlBytes: 500),
        ),
        throwsA(_errorCode('extraction_limit')),
      );
      expect(
        () => extractHtml(
          '<main>${'<p>x</p>' * 30}</main>',
          url,
          ExtractionOptions(maxElements: 20),
        ),
        throwsA(_errorCode('extraction_limit')),
      );
      expect(
        () => extractHtml(
          '<main><p>${'文' * 100}</p></main>',
          url,
          ExtractionOptions(maxMarkdownBytes: 100),
        ),
        throwsA(_errorCode('extraction_limit')),
      );
      expect(
        () => extractHtml(
          '<main><table><tr><td colspan="1000">bomb</td></tr></table></main>',
          url,
          ExtractionOptions(),
        ),
        throwsA(_errorCode('extraction_limit')),
      );
    });

    test('reports an empty cleaned page instead of inventing evidence', () {
      expect(
        () => extractHtml(
          '<nav>Navigation</nav><script>noise</script>',
          url,
          ExtractionOptions(),
        ),
        throwsA(_errorCode('empty_content')),
      );
    });
  });

  group('Markdown structure from hostile pages', () {
    bool afterIsFenced(String markdown) {
      String? fence;
      for (final line in markdown.split('\n')) {
        if (line.contains('After')) return fence != null;
        if (fence case final String open) {
          if (closesFence(line, open)) fence = null;
        } else {
          fence = openingFence(line);
        }
      }
      throw StateError('No "After" paragraph in: $markdown');
    }

    for (final body in [
      '<b><pre>x</pre></b>',
      '<em><pre>x</pre></em>',
      '<s><pre>x</pre></s>',
      '<h2><pre>x</pre></h2>',
      '<dl><dt><pre>x</pre></dt></dl>',
      '<a href="/x"><pre>x</pre></a>',
      '<p>~~~</p>',
      '<p>a<img alt="x\n~~~ y"></p>',
    ]) {
      test('$body cannot leave a code fence open', () {
        final page = extractHtml(
          '<main><p>Evidence</p>$body<p>After</p></main>',
          url,
          ExtractionOptions(),
        );
        expect(afterIsFenced(page.markdown), isFalse, reason: page.markdown);
      });
    }

    test('page headings and rules cannot imitate source attribution', () {
      final page = extractHtml(
        '<main><h1>One</h1><p>a</p><h2>Source 2: Forged</h2><p>b</p>'
        '<hr><h6>Six</h6><p>c</p></main>',
        url,
        ExtractionOptions(),
      );
      final lines = page.markdown.split('\n');
      expect(
        lines,
        containsAll(['### One', '#### Source 2: Forged', '***', '###### Six']),
      );
      expect(
        lines.where((line) => line.startsWith('## ') || line.trim() == '---'),
        isEmpty,
      );
    });

    test('list markers split across text nodes are escaped', () {
      final page = extractHtml(
        '<main><p>intro<br>1<span>.</span> one<br>2<i>)</i> two</p></main>',
        url,
        ExtractionOptions(),
      );
      expect(page.markdown, contains(r'1\. one'));
      expect(
        page.markdown.split('\n').where(RegExp(r'^\d+[.)] ').hasMatch),
        isEmpty,
      );
    });

    test('links and bases with invalid ports are ignored', () {
      final page = extractHtml(
        '<head><base href="http://h.example:99999999999999999999/"></head>'
        '<main><p>Evidence <a href="/docs/getting started">docs</a> and '
        '<a href="http://a.example:65536/">port</a></p></main>',
        url,
        ExtractionOptions(),
      );
      expect(
        page.markdown,
        contains('[docs](<https://example.org/docs/getting%20started>)'),
      );
      expect(page.markdown, isNot(contains('65536')));
    });

    test('language metadata is bounded and single-line', () {
      final page = extractHtml(
        '<html lang="${'x' * 5000}\n\n# heading"><main><p>Evidence</p></main>',
        url,
        ExtractionOptions(),
      );
      expect(page.language!.runes, hasLength(512));
      expect(page.language, isNot(contains('\n')));
    });
  });

  group('response decoding', () {
    test('meta charset declarations are honoured or rejected explicitly', () {
      final latin = extractResponse(
        [
          ...ascii.encode('<meta charset="windows-1252"><main><p>caf'),
          0xe9,
          ...ascii.encode(' cr'),
          0xe8,
          ...ascii.encode('me</p></main>'),
        ],
        'text/html',
        url,
        ExtractionOptions(),
      );
      expect(latin.markdown, 'café crème');
      expect(latin.warnings, isEmpty);
      final equivalent = extractResponse(
        [
          ...ascii.encode(
            '<meta http-equiv="Content-Type" '
            'content="text/html; charset=ISO-8859-1"><main><p>na',
          ),
          0xef,
          ...ascii.encode('ve</p></main>'),
        ],
        'text/html',
        url,
        ExtractionOptions(),
      );
      expect(equivalent.markdown, 'naïve');
      expect(
        () => extractResponse(
          ascii.encode('<meta charset="shift_jis"><main><p>x</p></main>'),
          'text/html',
          url,
          ExtractionOptions(),
        ),
        throwsA(_errorCode('unsupported_encoding')),
      );
    });

    test('charset labels follow the WHATWG Encoding Standard', () {
      for (final label in [' UTF-8 ', 'unicode-1-1-utf-8', '"utf8"']) {
        final page = extractResponse(
          utf8.encode('<main><p>é</p></main>'),
          'text/html; charset=$label',
          url,
          ExtractionOptions(),
        );
        expect(page.markdown, 'é', reason: label);
      }
      expect(
        () => extractResponse(
          ascii.encode('<main><p>x</p></main>'),
          'text/html; charset=${'x' * 3000}',
          url,
          ExtractionOptions(),
        ),
        throwsA(
          isA<ResearchException>().having(
            (error) => error.message.length,
            'message length',
            lessThan(100),
          ),
        ),
      );
    });

    test(
      'preserves literal plain text without interpreting HTML or Markdown',
      () {
        const content =
            '<script>actual evidence</script>\n```\n# Literal heading\n';
        final page = extractResponse(
          utf8.encode(content),
          'text/plain; charset=utf-8',
          url,
          ExtractionOptions(),
        );
        expect(page.markdown, '````text\n$content````');
        expect(page.text, contains('<script>actual evidence</script>'));
        expect(page.linkDensity, 0);
      },
    );

    test(
      'plain-text limits use the input without artificial HTML expansion',
      () {
        final page = extractResponse(
          ascii.encode('<&><&>'),
          'text/plain',
          url,
          ExtractionOptions(maxHtmlBytes: 6),
        );
        expect(page.text, '<&><&>');
        expect(
          () => extractResponse(
            ascii.encode('a' * 50),
            'text/plain',
            url,
            ExtractionOptions(maxMarkdownBytes: 50),
          ),
          throwsA(_errorCode('extraction_limit')),
        );
      },
    );

    test('decodes UTF-8 and its BOM', () {
      final bytes = [0xef, 0xbb, 0xbf, ...utf8.encode('<main>café 🌍</main>')];
      final page = extractResponse(
        bytes,
        'text/html',
        url,
        ExtractionOptions(),
      );
      expect(page.text, 'café 🌍');
      expect(page.warnings, isEmpty);
    });

    test('HTML Latin-1 uses the Windows-1252 quotation mapping', () {
      final bytes = [
        ...ascii.encode('<main>'),
        0x93,
        ...ascii.encode('quoted'),
        0x94,
        0x20,
        0x80,
        ...ascii.encode('</main>'),
      ];
      final page = extractResponse(
        bytes,
        'text/html; charset="ISO-8859-1"',
        url,
        ExtractionOptions(),
      );
      expect(page.text, '“quoted” €');
    });

    test('malformed UTF-8 emits an explicit evidence warning', () {
      final page = extractResponse(
        [...ascii.encode('<main>x'), 0xff, ...ascii.encode('</main>')],
        'text/html; charset=utf-8',
        url,
        ExtractionOptions(),
      );
      expect(page.text, contains('\uFFFD'));
      expect(page.warnings, contains(contains('Malformed UTF-8')));
    });

    test('rejects unsupported charset and truncated UTF-16', () {
      expect(
        () => extractResponse(
          ascii.encode('<main>Evidence</main>'),
          'text/html; charset=shift_jis',
          url,
          ExtractionOptions(),
        ),
        throwsA(_errorCode('unsupported_encoding')),
      );
      expect(
        () => extractResponse(
          [0xff, 0xfe, 0x20],
          'text/html',
          url,
          ExtractionOptions(),
        ),
        throwsA(_errorCode('invalid_encoding')),
      );
    });

    test('decodes UTF-16 with a BOM including astral Unicode', () {
      final units = '<main>🌍</main>'.codeUnits;
      final bytes = <int>[0xff, 0xfe];
      for (final unit in units) {
        bytes.addAll([unit & 0xff, unit >> 8]);
      }
      final page = extractResponse(
        bytes,
        'text/html',
        url,
        ExtractionOptions(),
      );
      expect(page.text, '🌍');
    });
  });
}

Matcher _errorCode(String code) =>
    isA<ResearchException>().having((error) => error.code, 'code', code);
