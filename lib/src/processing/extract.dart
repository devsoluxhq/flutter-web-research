import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import '../config.dart';
import '../errors.dart';
import '../models.dart';
import 'markdown.dart';

/// Decodes one bounded HTML response and extracts its research content.
///
/// This synchronous function belongs inside the engine's CPU worker. Unsupported
/// encodings are reported explicitly instead of silently corrupting evidence.
ExtractedPage extractResponse(
  List<int> bytes,
  String contentType,
  Uri url,
  ExtractionOptions options,
) {
  _validateOptions(options);
  if (bytes.length > options.maxHtmlBytes) {
    throw const ResearchException(
      'extraction_limit',
      'The HTML response exceeds the configured byte limit.',
    );
  }
  final warnings = <String>[];
  final decoded = _decodeResponse(bytes, contentType, warnings);
  if (contentType.split(';').first.trim().toLowerCase() == 'text/plain') {
    return _extractPlainText(decoded, url, options, warnings);
  }
  return _extractHtml(decoded, url, options, warnings);
}

ExtractedPage _extractPlainText(
  String decoded,
  Uri url,
  ExtractionOptions options,
  List<String> warnings,
) {
  _checkInputLength(decoded, options.maxHtmlBytes);
  final content = decoded.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (content.trim().isEmpty) {
    throw const ResearchException(
      'empty_content',
      'The plain-text response contains no usable text.',
    );
  }
  final minimumFence = _longestRun(content, '`') + 1;
  final fence = '`' * (minimumFence < 3 ? 3 : minimumFence);
  final ending = content.endsWith('\n') ? '' : '\n';
  final markdown = '${fence}text\n$content$ending$fence';
  _checkMarkdownLength(markdown, options.maxMarkdownBytes);
  return ExtractedPage(
    url: url,
    title: '',
    markdown: markdown,
    text: _collapseWhitespace(content).trim(),
    linkDensity: 0,
    warnings: warnings,
  );
}

/// Converts bounded HTML into Markdown and independently measured visible text.
///
/// The DOM is checked iteratively before selectors or recursive rendering run.
/// The parser itself still allocates its DOM before that check: an isolate gives
/// cancellation and CPU isolation, not a hard per-task heap limit.
ExtractedPage extractHtml(String html, Uri url, ExtractionOptions options) =>
    _extractHtml(html, url, options, <String>[]);

ExtractedPage _extractHtml(
  String html,
  Uri url,
  ExtractionOptions options,
  List<String> warnings,
) {
  _validateOptions(options);
  _checkInputLength(html, options.maxHtmlBytes);
  final document = html_parser.parse(html, generateSpans: false);
  _checkDom(document, options);
  final metadata = _metadata(document);
  final base = _baseUri(document, url);
  _stripBoilerplate(document, options);

  final body = document.body;
  if (body == null) {
    throw const ResearchException(
      'empty_content',
      'The page has no HTML body.',
    );
  }
  final selected = _selectContent(body, warnings);
  final preferredTitle = metadata.title;
  final title = _boundedMetadata(
    preferredTitle != null && preferredTitle.trim().isNotEmpty
        ? preferredTitle
        : selected.querySelector('h1')?.text ?? '',
  );
  final renderer = _MarkdownRenderer(base, options.maxMarkdownBytes, warnings);
  final markdown = closeOpenFence(
    _normalizeBlankLines(renderer.render(selected)).trim(),
  );
  if (markdown.isEmpty) {
    throw const ResearchException(
      'empty_content',
      'The page contains no usable visible content after cleaning.',
    );
  }
  _checkMarkdownLength(markdown, options.maxMarkdownBytes);
  final stats = _statsFor(selected)[selected] ?? const _Stats();
  return ExtractedPage(
    url: url,
    title: title,
    markdown: markdown,
    text: _visibleText(selected),
    linkDensity: stats.linkDensity,
    warnings: List<String>.unmodifiable(warnings),
    author: metadata.author,
    publishedAt: metadata.publishedAt,
    modifiedAt: metadata.modifiedAt,
    language: metadata.language,
  );
}

void _checkInputLength(String input, int maximum) {
  if (input.length > maximum || utf8.encode(input).length > maximum) {
    throw const ResearchException(
      'extraction_limit',
      'The decoded response exceeds the configured byte limit.',
    );
  }
}

void _validateOptions(ExtractionOptions options) {
  if (options.maxHtmlBytes <= 0 ||
      options.maxElements <= 0 ||
      options.maxMarkdownBytes <= 0 ||
      options.maxDepth < 1 ||
      options.maxDepth > 64) {
    throw const ResearchException(
      'invalid_configuration',
      'Extraction limits must be positive and maximum DOM depth must be 1–64.',
    );
  }
}

String _decodeResponse(
  List<int> bytes,
  String contentType,
  List<String> warnings,
) {
  if (bytes.any((byte) => byte < 0 || byte > 255)) {
    throw const ResearchException(
      'invalid_encoding',
      'The response contains values outside the byte range.',
    );
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xef &&
      bytes[1] == 0xbb &&
      bytes[2] == 0xbf) {
    return _decodeUtf8(bytes.sublist(3), warnings);
  }
  if (bytes.length >= 2 && bytes[0] == 0xff && bytes[1] == 0xfe) {
    return _decodeUtf16(bytes.sublist(2), true);
  }
  if (bytes.length >= 2 && bytes[0] == 0xfe && bytes[1] == 0xff) {
    return _decodeUtf16(bytes.sublist(2), false);
  }
  final declared = _contentTypeCharset(contentType);
  final isHtml =
      contentType.split(';').first.trim().toLowerCase() != 'text/plain';
  var encoding = 'utf-8';
  if (declared != null) {
    encoding = _encodingForLabel(declared) ?? _unsupportedEncoding(declared);
  } else if (isHtml) {
    if (_metaCharset(bytes) case final String label) {
      final meta = _encodingForLabel(label) ?? _unsupportedEncoding(label);
      // A document decoded by its own meta prescan cannot be UTF-16: the
      // declaration was readable as ASCII, so HTML treats it as UTF-8.
      encoding = meta.startsWith('utf-16') ? 'utf-8' : meta;
    }
  }
  return switch (encoding) {
    'windows-1252' => String.fromCharCodes(
      bytes.map((byte) => _windows1252[byte] ?? byte),
    ),
    'utf-16le' => _decodeUtf16(bytes, true),
    'utf-16be' => _decodeUtf16(bytes, false),
    _ => _decodeUtf8(bytes, warnings),
  };
}

String? _contentTypeCharset(String contentType) {
  for (final parameter in contentType.split(';').skip(1)) {
    final equals = parameter.indexOf('=');
    if (equals < 0 ||
        parameter.substring(0, equals).trim().toLowerCase() != 'charset') {
      continue;
    }
    var label = parameter.substring(equals + 1).trim();
    if (label.length >= 2 &&
        ((label.startsWith('"') && label.endsWith('"')) ||
            (label.startsWith("'") && label.endsWith("'")))) {
      label = label.substring(1, label.length - 1);
    }
    return label;
  }
  return null;
}

/// Finds a `<meta charset>` or `http-equiv` charset in the first 1024 bytes,
/// as the HTML encoding prescan does.
String? _metaCharset(List<int> bytes) {
  final head = String.fromCharCodes(bytes.take(1024));
  return _metaCharsetPattern.firstMatch(head)?[1];
}

final _metaCharsetPattern = RegExp(
  r"""<meta\b[^>]*?charset\s*=\s*["']?\s*([A-Za-z0-9._:-]+)""",
  caseSensitive: false,
);

/// Maps a WHATWG Encoding Standard label to a supported encoding.
String? _encodingForLabel(String label) => switch (label.trim().toLowerCase()) {
  'unicode-1-1-utf-8' ||
  'unicode11utf8' ||
  'unicode20utf8' ||
  'utf-8' ||
  'utf8' ||
  'x-unicode20utf8' => 'utf-8',
  // HTML decodes its Latin-1 and ASCII labels as Windows-1252.
  'ansi_x3.4-1968' ||
  'ascii' ||
  'cp1252' ||
  'cp819' ||
  'csisolatin1' ||
  'ibm819' ||
  'iso-8859-1' ||
  'iso-ir-100' ||
  'iso8859-1' ||
  'iso88591' ||
  'iso_8859-1' ||
  'iso_8859-1:1987' ||
  'l1' ||
  'latin1' ||
  'us-ascii' ||
  'windows-1252' ||
  'x-cp1252' => 'windows-1252',
  'csunicode' ||
  'iso-10646-ucs-2' ||
  'ucs-2' ||
  'unicode' ||
  'unicodefeff' ||
  'utf-16' ||
  'utf-16le' => 'utf-16le',
  'unicodefffe' || 'utf-16be' => 'utf-16be',
  _ => null,
};

Never _unsupportedEncoding(String label) {
  final shown = label.trim();
  throw ResearchException(
    'unsupported_encoding',
    'Unsupported HTML character encoding: '
        '${shown.length > 40 ? '${shown.substring(0, 40)}…' : shown}.',
  );
}

String _decodeUtf8(List<int> bytes, List<String> warnings) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    warnings.add('Malformed UTF-8 sequences were replaced with U+FFFD.');
    return utf8.decode(bytes, allowMalformed: true);
  }
}

String _decodeUtf16(List<int> bytes, bool littleEndian) {
  if (bytes.length.isOdd) {
    throw const ResearchException(
      'invalid_encoding',
      'The UTF-16 HTML response contains a truncated code unit.',
    );
  }
  final units = <int>[];
  for (var index = 0; index < bytes.length; index += 2) {
    units.add(
      littleEndian
          ? bytes[index] | bytes[index + 1] << 8
          : bytes[index] << 8 | bytes[index + 1],
    );
  }
  for (var index = 0; index < units.length; index++) {
    final unit = units[index];
    if (unit >= 0xd800 && unit <= 0xdbff) {
      if (++index >= units.length ||
          units[index] < 0xdc00 ||
          units[index] > 0xdfff) {
        throw const ResearchException(
          'invalid_encoding',
          'The UTF-16 HTML response contains an unpaired surrogate.',
        );
      }
    } else if (unit >= 0xdc00 && unit <= 0xdfff) {
      throw const ResearchException(
        'invalid_encoding',
        'The UTF-16 HTML response contains an unpaired surrogate.',
      );
    }
  }
  return String.fromCharCodes(units);
}

const _windows1252 = <int, int>{
  0x80: 0x20ac,
  0x82: 0x201a,
  0x83: 0x0192,
  0x84: 0x201e,
  0x85: 0x2026,
  0x86: 0x2020,
  0x87: 0x2021,
  0x88: 0x02c6,
  0x89: 0x2030,
  0x8a: 0x0160,
  0x8b: 0x2039,
  0x8c: 0x0152,
  0x8e: 0x017d,
  0x91: 0x2018,
  0x92: 0x2019,
  0x93: 0x201c,
  0x94: 0x201d,
  0x95: 0x2022,
  0x96: 0x2013,
  0x97: 0x2014,
  0x98: 0x02dc,
  0x99: 0x2122,
  0x9a: 0x0161,
  0x9b: 0x203a,
  0x9c: 0x0153,
  0x9e: 0x017e,
  0x9f: 0x0178,
};

void _checkDom(Document document, ExtractionOptions options) {
  final pending = <(Node, int)>[(document, 0)];
  var elements = 0;
  var nodes = 0;
  while (pending.isNotEmpty) {
    final (node, depth) = pending.removeLast();
    nodes++;
    final nextDepth = node is Element ? depth + 1 : depth;
    if (node is Element) elements++;
    if (elements > options.maxElements ||
        nodes > options.maxElements * 4 ||
        nextDepth > options.maxDepth) {
      throw const ResearchException(
        'extraction_limit',
        'The parsed HTML exceeds the configured DOM size or depth limit.',
      );
    }
    for (final child in node.nodes) {
      pending.add((child, nextDepth));
    }
  }
}

typedef _Metadata = ({
  String? title,
  String? author,
  String? publishedAt,
  String? modifiedAt,
  String? language,
});

_Metadata _metadata(Document document) {
  final values = <String, String>{};
  for (final meta in document.querySelectorAll('meta')) {
    final key =
        (meta.attributes['property'] ??
                meta.attributes['name'] ??
                meta.attributes['itemprop'] ??
                '')
            .toLowerCase();
    final content = meta.attributes['content'];
    if (key.isNotEmpty && content != null && content.trim().isNotEmpty) {
      values.putIfAbsent(key, () => _boundedMetadata(content));
    }
  }
  return (
    title:
        values['og:title'] ??
        values['twitter:title'] ??
        document.querySelector('title')?.text,
    author: values['author'] ?? values['article:author'],
    publishedAt:
        values['article:published_time'] ??
        values['datepublished'] ??
        values['date'],
    modifiedAt: values['article:modified_time'] ?? values['datemodified'],
    language: switch (document.documentElement?.attributes['lang']) {
      final String lang when lang.trim().isNotEmpty => _boundedMetadata(lang),
      _ => values['content-language'],
    },
  );
}

String _boundedMetadata(String value) {
  final compact = _collapseWhitespace(value).trim();
  return String.fromCharCodes(compact.runes.take(512));
}

Uri _baseUri(Document document, Uri url) {
  final href = document.querySelector('base[href]')?.attributes['href'];
  return _safeLink(href, url) ?? url;
}

const _discardTags = <String>{
  'script',
  'style',
  'noscript',
  'template',
  'nav',
  'footer',
  'form',
  'input',
  'button',
  'select',
  'textarea',
  'iframe',
  'object',
  'embed',
  'canvas',
  'svg',
  'audio',
  'video',
};
const _discardRoles = <String>{
  'navigation',
  'banner',
  'contentinfo',
  'complementary',
  'dialog',
  'alertdialog',
  'search',
};
const _discardMarkers = <String>{
  'cookie-banner',
  'cookiebanner',
  'cookie-notice',
  'cookie-notification',
  'cookie-consent',
  'cookieconsent',
  'consent-banner',
  'consent-dialog',
  'gdpr-banner',
  'privacy-banner',
  'onetrust-banner-sdk',
  'onetrust-consent-sdk',
  'advertisement',
  'advertising',
  'ad-container',
  'ad-slot',
  'newsletter',
  'newsletter-signup',
  'subscribe-widget',
  'subscription-banner',
  'social-share',
  'share-buttons',
  'sharing-buttons',
  'site-nav',
  'site-navigation',
  'site-header',
  'site-footer',
  'sidebar',
  'sidenav',
  'related-posts',
  'related-articles',
};

void _stripBoilerplate(Document document, ExtractionOptions options) {
  final pending = <Node>[document];
  while (pending.isNotEmpty) {
    final node = pending.removeLast();
    if (node case final Element element) {
      final tag = element.localName ?? '';
      final role = (element.attributes['role'] ?? '').trim().toLowerCase();
      final markers = <String>{
        element.id.toLowerCase().replaceAll('_', '-'),
        ...element.classes.map(
          (value) => value.toLowerCase().replaceAll('_', '-'),
        ),
      };
      final topHeader =
          tag == 'header' &&
          !_insideMainOrArticle(element) &&
          (element.parent?.localName == 'body' ||
              element.querySelector('nav') != null);
      if (_discardTags.contains(tag) ||
          _discardRoles.contains(role) ||
          topHeader ||
          element.attributes.containsKey('hidden') ||
          element.attributes['aria-hidden']?.toLowerCase() == 'true' ||
          _hiddenStyle(element.attributes['style'] ?? '') ||
          markers.any(_discardMarkers.contains)) {
        element.remove();
        continue;
      }
    }
    pending.addAll(node.nodes);
  }
  for (final selector in options.excludeSelectors) {
    try {
      for (final element in document.querySelectorAll(selector)) {
        element.remove();
      }
    } on Object {
      throw ResearchException(
        'invalid_selector',
        'An extraction exclusion is not a supported CSS selector: $selector.',
      );
    }
  }
}

bool _insideMainOrArticle(Element element) {
  var parent = element.parent;
  while (parent != null) {
    if (const {'main', 'article'}.contains(parent.localName) ||
        parent.attributes['role'] == 'main') {
      return true;
    }
    parent = parent.parent;
  }
  return false;
}

bool _hiddenStyle(String style) {
  for (final declaration in style.split(';')) {
    final colon = declaration.indexOf(':');
    if (colon < 0) continue;
    final key = declaration.substring(0, colon).trim().toLowerCase();
    final value = declaration
        .substring(colon + 1)
        .split('!')
        .first
        .trim()
        .toLowerCase();
    if ((key == 'display' && value == 'none') ||
        (key == 'visibility' && (value == 'hidden' || value == 'collapse'))) {
      return true;
    }
  }
  return false;
}

final class _Stats {
  final int characters;
  final int linkedCharacters;
  final int contentBlocks;

  const _Stats({
    this.characters = 0,
    this.linkedCharacters = 0,
    this.contentBlocks = 0,
  });

  double get linkDensity =>
      characters == 0 ? 0 : (linkedCharacters / characters).clamp(0.0, 1.0);

  double get contentScore =>
      characters * (1 - linkDensity) * (1 - linkDensity) + contentBlocks * 30;
}

Map<Node, _Stats> _statsFor(Node root) {
  final values = <Node, _Stats>{};
  final pending = <(Node, bool)>[(root, false)];
  while (pending.isNotEmpty) {
    final (node, visited) = pending.removeLast();
    if (node case final Text text) {
      values[node] = _Stats(
        characters: _collapseWhitespace(text.data).trim().length,
      );
      continue;
    }
    if (!visited) {
      pending.add((node, true));
      for (final child in node.nodes) {
        pending.add((child, false));
      }
      continue;
    }
    var characters = 0;
    var linked = 0;
    var blocks = 0;
    for (final child in node.nodes) {
      final stats = values[child] ?? const _Stats();
      characters += stats.characters;
      linked += stats.linkedCharacters;
      blocks += stats.contentBlocks;
    }
    if (node case final Element element) {
      if (element.localName == 'a') linked = characters;
      if (const {
        'p',
        'pre',
        'li',
        'table',
        'blockquote',
      }.contains(element.localName)) {
        blocks++;
      }
    }
    values[node] = _Stats(
      characters: characters,
      linkedCharacters: linked,
      contentBlocks: blocks,
    );
  }
  return values;
}

Element _selectContent(Element body, List<String> warnings) {
  final stats = _statsFor(body);
  for (final selector in const ['main, [role="main"]', 'article']) {
    Element? best;
    var score = -1.0;
    for (final candidate in body.querySelectorAll(selector)) {
      final candidateStats = stats[candidate] ?? const _Stats();
      if (candidateStats.characters > 0 &&
          candidateStats.contentScore > score) {
        best = candidate;
        score = candidateStats.contentScore;
      }
    }
    if (best != null) return best;
  }
  warnings.add(
    'No non-empty main/article element was found; content was selected by text and link density.',
  );
  final candidates = <Element>[body, ...body.querySelectorAll('div, section')];
  var highest = 0.0;
  for (final candidate in candidates) {
    final score = stats[candidate]?.contentScore ?? 0;
    if (score > highest) highest = score;
  }
  var chosen = body;
  var chosenSize = stats[body]?.characters ?? 0;
  for (final candidate in candidates) {
    final candidateStats = stats[candidate] ?? const _Stats();
    if (candidateStats.characters >= 80 &&
        candidateStats.contentScore >= highest * 0.9 &&
        candidateStats.characters < chosenSize) {
      chosen = candidate;
      chosenSize = candidateStats.characters;
    }
  }
  return chosen;
}

String _visibleText(Node root) {
  final out = StringBuffer();
  final pending = <(Node, bool)>[(root, false)];
  while (pending.isNotEmpty) {
    final (node, exiting) = pending.removeLast();
    if (node case final Text text) {
      out.write(text.data);
    } else if (node case final Element element) {
      final block = _blockTags.contains(element.localName);
      if (block) out.write(' ');
      if (exiting) continue;
      if (element.localName == 'img') {
        out.write(element.attributes['alt'] ?? '');
      }
      pending.add((node, true));
      for (final child in node.nodes.reversed) {
        pending.add((child, false));
      }
    }
  }
  return _collapseWhitespace(out.toString()).trim();
}

const _blockTags = <String>{
  'address',
  'article',
  'aside',
  'blockquote',
  'br',
  'caption',
  'dd',
  'details',
  'div',
  'dl',
  'dt',
  'figcaption',
  'figure',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'header',
  'hr',
  'li',
  'main',
  'ol',
  'p',
  'pre',
  'section',
  'summary',
  'table',
  'td',
  'th',
  'tr',
  'ul',
};

final class _MarkdownRenderer {
  final Uri base;
  final int maxBytes;
  final List<String> warnings;

  _MarkdownRenderer(this.base, this.maxBytes, this.warnings);

  String render(Node node) {
    final value = _renderNode(node);
    _checkMarkdownLength(value, maxBytes);
    return value;
  }

  String _children(Node node) {
    final out = StringBuffer();
    for (final child in node.nodes) {
      out.write(render(child));
      // UTF-16 code units are a cheap lower bound on UTF-8 output bytes.
      if (out.length > maxBytes) _outputLimit();
    }
    return out.toString();
  }

  String _renderNode(Node node) {
    if (node case final Text text) {
      return _escapeText(_collapseWhitespace(text.data));
    }
    if (node is! Element) return '';
    final tag = node.localName ?? '';
    switch (tag) {
      case 'pre':
        final content = node.text
            .replaceAll('\r\n', '\n')
            .replaceAll('\r', '\n');
        final minimumFence = _longestRun(content, '`') + 1;
        final fence = '`' * (minimumFence < 3 ? 3 : minimumFence);
        var language = '';
        final code = node.querySelector('code');
        if (code != null) {
          for (final value in code.classes) {
            final candidate = value.startsWith('language-')
                ? value.substring(9)
                : value.startsWith('lang-')
                ? value.substring(5)
                : '';
            if (candidate.isNotEmpty &&
                candidate.length <= 40 &&
                candidate.codeUnits.every(_languageCharacter)) {
              language = candidate;
              break;
            }
          }
        }
        final body = content.endsWith('\n')
            ? content.substring(0, content.length - 1)
            : content;
        return '\n\n$fence$language\n$body\n$fence\n\n';
      case 'code':
      case 'kbd':
      case 'samp':
        final content = _collapseWhitespace(node.text);
        if (content.isEmpty) return '';
        final delimiter = '`' * (_longestRun(content, '`') + 1);
        final padding =
            content.startsWith('`') ||
                content.endsWith('`') ||
                (content.startsWith(' ') && content.endsWith(' '))
            ? ' '
            : '';
        return '$delimiter$padding$content$padding$delimiter';
      case 'br':
        return '  \n';
      case 'hr':
        // Not `---`: that line separates sources in packed research context.
        return '\n\n***\n\n';
      case 'img':
        return _escapeText(_collapseWhitespace(node.attributes['alt'] ?? ''));
      case 'a':
        final label = _children(node);
        final target = _safeLink(node.attributes['href'], base);
        if (target == null || label.trim().isEmpty) return label;
        final destination = _markdownDestination(target);
        // A link label cannot hold block content; keep the URL after it.
        if (label.contains('\n')) return '$label\n\n<$destination>\n\n';
        return '[$label](<$destination>)';
      case 'strong':
      case 'b':
        return _emphasis(_children(node), '**');
      case 'em':
      case 'i':
        return _emphasis(_children(node), '*');
      case 'del':
      case 's':
        return _emphasis(_children(node), '~~');
      case 'h1':
      case 'h2':
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
        final content = _children(node).trim();
        if (content.isEmpty) return '';
        // A heading is one line; block content inside it stays a block.
        if (content.contains('\n')) return '\n\n$content\n\n';
        // Page headings nest under the `## Source N` heading of packed context,
        // so h1 becomes ### and no page heading can imitate that attribution.
        final level = tag.codeUnitAt(1) - 48 + 2;
        return '\n\n${'#' * (level > 6 ? 6 : level)} $content\n\n';
      case 'ol':
      case 'ul':
        return _list(node, ordered: tag == 'ol');
      case 'blockquote':
        final body = _normalizeBlankLines(_children(node)).trim();
        if (body.isEmpty) return '';
        return '\n\n${body.split('\n').map((line) => '> $line').join('\n')}\n\n';
      case 'table':
        return _table(node);
      case 'dt':
      case 'summary':
        return '\n\n${_emphasis(_children(node), '**')}\n\n';
      default:
        final content = _children(node);
        if (_blockTags.contains(tag)) return '\n\n${content.trim()}\n\n';
        return content;
    }
  }

  String _list(Element node, {required bool ordered}) {
    final items = <String>[];
    final start = node.attributes['start'] ?? '1';
    var number = start.length <= 10 ? int.tryParse(start) ?? 1 : 1;
    for (final item in node.children.where(
      (child) => child.localName == 'li',
    )) {
      final content = _normalizeBlankLines(_children(item)).trim();
      if (content.isEmpty) continue;
      final prefix = ordered ? '${number++}. ' : '- ';
      final lines = content.split('\n');
      final rest = lines
          .skip(1)
          .map((line) => line.isEmpty ? '' : '${' ' * prefix.length}$line');
      items.add('$prefix${lines.first}\n${rest.join('\n')}'.trimRight());
    }
    return items.isEmpty ? '' : '\n\n${items.join('\n')}\n\n';
  }

  String _table(Element table) {
    final rowElements = <Element>[];
    final pending = <Element>[table];
    while (pending.isNotEmpty) {
      final element = pending.removeLast();
      if (element != table && element.localName == 'table') continue;
      if (element.localName == 'tr') rowElements.add(element);
      pending.addAll(element.children.reversed);
    }
    final rows = <List<String>>[];
    var hasHeader = false;
    var spansSeen = false;
    final activeSpans = <int, (int, String)>{};
    var width = 0;
    for (final row in rowElements) {
      final values = <int, String>{};
      final nextSpans = <int, (int, String)>{};
      for (final entry in activeSpans.entries) {
        final (remaining, value) = entry.value;
        values[entry.key] = value;
        if (remaining > 1) nextSpans[entry.key] = (remaining - 1, value);
      }
      var column = 0;
      final cells = row.children
          .where((child) => const {'td', 'th'}.contains(child.localName))
          .toList(growable: false);
      if (rows.isEmpty) {
        hasHeader =
            cells.isNotEmpty &&
            (cells.every((cell) => cell.localName == 'th') ||
                row.parent?.localName == 'thead');
      }
      for (final cell in cells) {
        final colspan = _tableSpan(cell.attributes['colspan']);
        final rowspan = _tableSpan(cell.attributes['rowspan']);
        while (List<int>.generate(
          colspan,
          (offset) => column + offset,
        ).any(values.containsKey)) {
          column++;
        }
        spansSeen |= colspan > 1 || rowspan > 1;
        final content = _escapeTablePipes(
          _normalizeBlankLines(_children(cell)).trim().replaceAll('\n', ' '),
        );
        for (var offset = 0; offset < colspan; offset++) {
          if (column >= 64) _tableLimit();
          values[column] = offset == 0 ? content : '';
          if (rowspan > 1) {
            nextSpans[column] = (rowspan - 1, offset == 0 ? content : '');
          }
          column++;
        }
      }
      activeSpans
        ..clear()
        ..addAll(nextSpans);
      if (values.isEmpty) continue;
      final count = values.keys.reduce((a, b) => a > b ? a : b) + 1;
      if (count > 64) _tableLimit();
      if (count > width) width = count;
      rows.add(List<String>.generate(count, (index) => values[index] ?? ''));
    }
    if (rows.isEmpty || width == 0) return '';
    if (spansSeen) {
      warnings.add(
        'Merged table cells were expanded into a rectangular Markdown table.',
      );
    }
    for (final row in rows) {
      while (row.length < width) {
        row.add('');
      }
    }
    if (!hasHeader) {
      rows.insert(
        0,
        List<String>.generate(width, (index) => 'Column ${index + 1}'),
      );
    }
    final out = StringBuffer('\n\n');
    final caption = table.children.where(
      (child) => child.localName == 'caption',
    );
    if (caption.isNotEmpty) out.write('${_children(caption.first).trim()}\n\n');
    for (var index = 0; index < rows.length; index++) {
      out.writeln('| ${rows[index].join(' | ')} |');
      if (index == 0) {
        out.writeln('| ${List.filled(width, '---').join(' | ')} |');
      }
      if (out.length > maxBytes) _outputLimit();
    }
    out.write('\n');
    return out.toString();
  }
}

Never _tableLimit() => throw const ResearchException(
  'extraction_limit',
  'The HTML table exceeds the maximum supported width of 64 columns.',
);

int _tableSpan(String? value) {
  if (value == null) return 1;
  final result = value.length <= 5 ? int.tryParse(value) : null;
  if (result == null || result < 1) return 1;
  if (result > 64) _tableLimit();
  return result;
}

String _emphasis(String content, String marker) {
  final trimmed = content.trim();
  // Inline markers around block content would attach to its first and last
  // lines, turning a closing code fence into an opening one.
  if (trimmed.isEmpty || trimmed.contains('\n')) return content;
  final leading = content.startsWith(' ') ? ' ' : '';
  final trailing = content.endsWith(' ') ? ' ' : '';
  return '$leading$marker$trimmed$marker$trailing';
}

String _escapeTablePipes(String content) {
  final out = StringBuffer();
  var slashes = 0;
  for (final rune in content.runes) {
    if (rune == 124 && slashes.isEven) out.write('\\');
    out.writeCharCode(rune);
    slashes = rune == 92 ? slashes + 1 : 0;
  }
  return out.toString();
}

Uri? _safeLink(String? href, Uri base) {
  if (href == null || href.trim().isEmpty || href.length > 8192) return null;
  final parsed = Uri.tryParse(href.trim());
  if (parsed == null) return null;
  try {
    final resolved = base.resolveUri(parsed);
    if (!const {'http', 'https'}.contains(resolved.scheme) ||
        resolved.host.isEmpty ||
        resolved.userInfo.isNotEmpty ||
        (resolved.hasPort && (resolved.port < 1 || resolved.port > 65535))) {
      return null;
    }
    return resolved;
  } on FormatException {
    // Resolution and the port getter reject malformed authorities lazily.
    return null;
  }
}

String _markdownDestination(Uri uri) => uri
    .toString()
    .replaceAll('<', '%3C')
    .replaceAll('>', '%3E')
    .replaceAll('\\', '%5C');

bool _languageCharacter(int unit) =>
    (unit >= 48 && unit <= 57) ||
    (unit >= 65 && unit <= 90) ||
    (unit >= 97 && unit <= 122) ||
    const {43, 45, 95}.contains(unit);

int _longestRun(String value, String character) {
  var longest = 0;
  var current = 0;
  final expected = character.codeUnitAt(0);
  for (final unit in value.codeUnits) {
    current = unit == expected ? current + 1 : 0;
    if (current > longest) longest = current;
  }
  return longest;
}

String _escapeText(String text) {
  final out = StringBuffer();
  var atStart = true;
  var leadingDigits = 0;
  for (final rune in text.runes) {
    final accidentalList =
        atStart &&
        (rune == 45 ||
            rune == 43 ||
            rune == 61 ||
            // `.` and `)` also when the digits came from a preceding node.
            rune == 46 ||
            rune == 41);
    if (accidentalList ||
        const {
          33,
          35,
          42,
          60,
          62,
          91,
          92,
          93,
          95,
          96,
          124,
          126,
        }.contains(rune)) {
      out.write('\\');
    }
    out.writeCharCode(rune);
    if (atStart && rune >= 48 && rune <= 57) {
      leadingDigits++;
    } else if (!_isWhitespace(rune) || leadingDigits > 0) {
      atStart = false;
    }
  }
  return out.toString();
}

bool _isWhitespace(int rune) =>
    rune == 0x20 ||
    (rune >= 0x09 && rune <= 0x0d) ||
    rune == 0x85 ||
    rune == 0xa0 ||
    rune == 0x1680 ||
    (rune >= 0x2000 && rune <= 0x200a) ||
    rune == 0x2028 ||
    rune == 0x2029 ||
    rune == 0x202f ||
    rune == 0x205f ||
    rune == 0x3000;

String _collapseWhitespace(String input) {
  final out = StringBuffer();
  var previousSpace = false;
  for (final rune in input.runes) {
    final whitespace = _isWhitespace(rune);
    if (!whitespace || !previousSpace) {
      out.writeCharCode(whitespace ? 0x20 : rune);
    }
    previousSpace = whitespace;
  }
  return out.toString();
}

String _normalizeBlankLines(String value) {
  final lines = <String>[];
  var blanks = 0;
  String? fence;
  for (final line in value.split('\n')) {
    final open = fence;
    if (open == null) {
      fence = openingFence(line);
    } else if (closesFence(line, open)) {
      fence = null;
    }
    if (open != null || fence != null || line.trim().isNotEmpty) {
      blanks = 0;
      lines.add(line);
    } else if (++blanks <= 1) {
      lines.add('');
    }
  }
  return lines.join('\n');
}

void _checkMarkdownLength(String value, int maximum) {
  if (value.length > maximum || utf8.encode(value).length > maximum) {
    _outputLimit();
  }
}

Never _outputLimit() => throw const ResearchException(
  'extraction_limit',
  'The converted Markdown exceeds the configured output byte limit.',
);
