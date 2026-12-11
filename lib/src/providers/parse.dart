import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import '../errors.dart';

/// Decodes a provider response inside the engine's CPU worker.
///
/// This function accepts only transferable values. The engine never parses
/// provider JSON or HTML on the UI isolate.
Map<String, Object?> parseSearchJob(Map<String, Object?> job) {
  final bytes = _bytes(job['body']);
  final provider = _requiredString(job['provider'], 'provider');
  final limit = switch (job['limit']) {
    // dart2wasm workers receive JavaScript numbers as doubles.
    final num value when value.isFinite => value.toInt().clamp(0, 100),
    _ => 8,
  };
  if (limit == 0) return <String, Object?>{'hits': <Object?>[]};
  return switch (job['format']) {
    'serper' => _serper(bytes, provider, limit),
    'html' || 'duckduckgo' => _html(bytes, provider, limit, job),
    _ => throw const ResearchException(
      'invalid_provider_response',
      'The search response format is not supported.',
    ),
  };
}

Map<String, Object?> _serper(List<int> bytes, String provider, int limit) {
  final Object? decoded;
  try {
    decoded = jsonDecode(utf8.decode(bytes));
  } on FormatException {
    throw const ResearchException(
      'invalid_provider_response',
      'The search provider returned malformed JSON.',
    );
  }
  if (decoded is! Map<String, Object?>) {
    throw const ResearchException(
      'invalid_provider_response',
      'The search provider returned an unexpected JSON value.',
    );
  }
  // Serper error messages can echo account or request information; do not
  // propagate arbitrary remote text into diagnostics.
  if (decoded['error'] != null || decoded['message'] is String) {
    throw const ResearchException(
      'provider_rejected',
      'The search provider rejected the request.',
    );
  }
  final organic = decoded['organic'];
  if (organic == null) {
    // A valid search can return no organic results.
    return <String, Object?>{'hits': <Object?>[]};
  }
  if (organic is! List<Object?>) {
    throw const ResearchException(
      'invalid_provider_response',
      'The search result collection is not a JSON array.',
    );
  }
  final hits = <Map<String, Object?>>[];
  final seen = <String>{};
  for (var index = 0; index < organic.length && hits.length < limit; index++) {
    final entry = organic[index];
    if (entry is! Map<String, Object?>) continue;
    final url = _httpUri(entry['link']);
    if (url == null || !seen.add(url.toString())) continue;
    final title = entry['title'];
    final snippet = entry['snippet'];
    hits.add(<String, Object?>{
      'url': url.toString(),
      'title': title is String ? _field(title, _maxTitle) : '',
      'snippet': snippet is String ? _field(snippet, _maxSnippet) : '',
      'provider': provider,
      'rank': index + 1,
      'sources': <String>[provider],
    });
  }
  return <String, Object?>{'hits': hits};
}

Map<String, Object?> _html(
  List<int> bytes,
  String provider,
  int limit,
  Map<String, Object?> job,
) {
  final baseUrl = _httpUri(job['baseUrl']);
  if (baseUrl == null) {
    throw const ResearchException(
      'invalid_provider_response',
      'The search page has an invalid base URL.',
    );
  }
  final document = html.parse(bytes, sourceUrl: baseUrl.toString());
  _boundDom(document);
  final effectiveBase =
      _httpUri(
        document.querySelector('base[href]')?.attributes['href'],
        base: baseUrl,
      ) ??
      baseUrl;
  for (final node in document.querySelectorAll('script, style, noscript')) {
    node.remove();
  }
  final resultSelector = _requiredString(
    job['resultSelector'],
    'resultSelector',
  );
  final linkSelector = _requiredString(job['linkSelector'], 'linkSelector');
  final titleSelector = job['titleSelector'];
  final snippetSelector = job['snippetSelector'];
  final hits = <Map<String, Object?>>[];
  final seen = <String>{};
  final List<Element> cards;
  try {
    cards = document.querySelectorAll(resultSelector);
  } on Object {
    throw const ResearchException(
      'invalid_selector',
      'The HTML search result selector is invalid.',
    );
  }
  for (var index = 0; index < cards.length && hits.length < limit; index++) {
    final card = cards[index];
    final Element? link;
    final Element? title;
    final Element? snippet;
    try {
      link =
          card.localName == 'a' &&
              (linkSelector == 'a' || linkSelector == 'a[href]')
          ? card
          : card.querySelector(linkSelector);
      title = titleSelector is String && titleSelector.isNotEmpty
          ? card.querySelector(titleSelector)
          : link;
      snippet = snippetSelector is String && snippetSelector.isNotEmpty
          ? card.querySelector(snippetSelector)
          : null;
    } on Object {
      throw const ResearchException(
        'invalid_selector',
        'An HTML search field selector is invalid.',
      );
    }
    final href = link?.attributes['href'];
    var url = _httpUri(href, base: effectiveBase);
    if (url == null) continue;
    if (job['format'] == 'duckduckgo') {
      if (_duckDuckGoHost(url.host) && url.path.startsWith('/l/')) {
        url = _httpUri(_queryParameter(url, 'uddg'));
      } else if (_duckDuckGoHost(url.host)) {
        // Exclude ads, internal navigation, and unrecognized redirect forms.
        continue;
      }
    }
    if (url == null || !seen.add(url.toString())) continue;
    final titleText = _field(title?.text ?? link?.text ?? '', _maxTitle);
    if (titleText.isEmpty) continue;
    hits.add(<String, Object?>{
      'url': url.toString(),
      'title': titleText,
      'snippet': _field(snippet?.text ?? '', _maxSnippet),
      'provider': provider,
      'rank': index + 1,
      'sources': <String>[provider],
    });
  }
  return <String, Object?>{'hits': hits};
}

bool _duckDuckGoHost(String host) =>
    host == 'duckduckgo.com' || host.endsWith('.duckduckgo.com');

// The engine rejects a provider's whole result set when one hit exceeds these
// bounds, so the built-in parsers skip or truncate oversized hits first.
const _maxUrl = 8192;
const _maxTitle = 8192;
const _maxSnippet = 16384;

Uri? _httpUri(Object? value, {Uri? base}) {
  if (value is! String || value.trim().isEmpty || value.length > _maxUrl) {
    return null;
  }
  final uri = Uri.tryParse(value.trim());
  if (uri == null) return null;
  try {
    final resolved = (base?.resolveUri(uri) ?? uri).removeFragment();
    if ((resolved.scheme != 'http' && resolved.scheme != 'https') ||
        resolved.host.isEmpty ||
        resolved.userInfo.isNotEmpty ||
        resolved.authority.contains('@') ||
        (resolved.hasPort && (resolved.port < 1 || resolved.port > 65535)) ||
        // Normalization percent-encodes, so measure the final form.
        resolved.toString().length > _maxUrl) {
      return null;
    }
    return resolved;
  } on FormatException {
    // Resolution and the port getter reject malformed authorities lazily.
    return null;
  }
}

/// Reads one query parameter, or null when the query is not valid UTF-8.
String? _queryParameter(Uri uri, String name) {
  try {
    return uri.queryParameters[name];
  } on FormatException {
    return null;
  }
}

/// Collapses whitespace and truncates to [maximum] UTF-16 code units without
/// splitting a surrogate pair.
String _field(String text, int maximum) {
  final collapsed = _collapseWhitespace(text);
  if (collapsed.length <= maximum) return collapsed;
  var end = maximum;
  final last = collapsed.codeUnitAt(end - 1);
  if (last >= 0xd800 && last <= 0xdbff) end--;
  return collapsed.substring(0, end);
}

List<int> _bytes(Object? value) {
  if (value is! List<Object?> || value.length > 2 * 1024 * 1024) {
    throw const ResearchException(
      'invalid_provider_response',
      'The search response exceeds the 2 MiB input limit.',
    );
  }
  final bytes = <int>[];
  for (final item in value) {
    if (item is! int || item < 0 || item > 255) {
      throw const ResearchException(
        'invalid_provider_response',
        'The search response contains invalid bytes.',
      );
    }
    bytes.add(item);
  }
  return bytes;
}

String _requiredString(Object? value, String field) {
  if (value is String && value.isNotEmpty && value.length <= 8192) return value;
  throw ResearchException(
    'invalid_provider_response',
    'The search parser requires a valid $field.',
  );
}

void _boundDom(Document document) {
  final stack = <(Node, int)>[(document, 0)];
  var count = 0;
  while (stack.isNotEmpty) {
    final (node, depth) = stack.removeLast();
    if (++count > 20000 || depth > 64) {
      throw const ResearchException(
        'html_complexity',
        'The search HTML exceeds the DOM complexity limit.',
      );
    }
    for (final child in node.nodes.reversed) {
      if (stack.length + count >= 20000) {
        throw const ResearchException(
          'html_complexity',
          'The search HTML exceeds the DOM complexity limit.',
        );
      }
      stack.add((child, depth + 1));
    }
  }
}

String _collapseWhitespace(String text) {
  final buffer = StringBuffer();
  var pendingSpace = false;
  for (final rune in text.runes) {
    final whitespace =
        rune <= 0x20 ||
        rune == 0x85 ||
        rune == 0xa0 ||
        rune == 0x1680 ||
        (rune >= 0x2000 && rune <= 0x200a) ||
        rune == 0x2028 ||
        rune == 0x2029 ||
        rune == 0x202f ||
        rune == 0x205f ||
        rune == 0x3000;
    if (whitespace) {
      pendingSpace = buffer.isNotEmpty;
    } else {
      if (pendingSpace) buffer.write(' ');
      buffer.writeCharCode(rune);
      pendingSpace = false;
    }
  }
  return buffer.toString();
}
