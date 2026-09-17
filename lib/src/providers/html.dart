import '../cancellation.dart';
import '../config.dart';
import '../cpu.dart';
import '../errors.dart';
import '../models.dart';
import '../providers.dart';
import '../transport.dart';
import '../wire.dart';

/// A configurable DOM-based search-page adapter.
///
/// Selectors are evaluated only inside a background worker, after applying DOM
/// complexity limits. Scrapers depend on the upstream page structure and can
/// stop returning results when that structure or access policy changes.
class HtmlSearchProvider implements SearchProvider {
  HtmlSearchProvider({
    required this.id,
    required this.endpoint,
    required this.resultSelector,
    this.linkSelector = 'a[href]',
    this.titleSelector,
    this.snippetSelector,
    this.queryParameter = 'q',
    Map<String, String> queryParameters = const {},
    Map<String, String> headers = const {},
    this.languageParameter,
    this.regionParameter,
    this.safeSearchParameter,
  }) : queryParameters = Map.unmodifiable(queryParameters),
       headers = Map.unmodifiable(headers) {
    if (id.trim().isEmpty || id.length > 100 || queryParameter.isEmpty) {
      throw ArgumentError('The provider ID and query parameter must be valid.');
    }
    if ((endpoint.scheme != 'http' && endpoint.scheme != 'https') ||
        endpoint.host.isEmpty ||
        endpoint.userInfo.isNotEmpty) {
      throw ArgumentError('HTML search requires an absolute HTTP(S) endpoint.');
    }
    if (resultSelector.isEmpty || linkSelector.isEmpty) {
      throw ArgumentError('The result and link selectors must not be empty.');
    }
  }

  @override
  final String id;
  final Uri endpoint;
  final String resultSelector;
  final String linkSelector;
  final String? titleSelector;
  final String? snippetSelector;
  final String queryParameter;
  final Map<String, String> queryParameters;
  final Map<String, String> headers;
  final String? languageParameter;
  final String? regionParameter;
  final String? safeSearchParameter;

  /// Identifies the built-in response parser. Override only for a parser format
  /// implemented by the package's worker dispatcher.
  String get responseFormat => 'html';

  Map<String, String> parameters(String query, SearchOptions options) => {
    ...endpoint.queryParameters,
    ...queryParameters,
    queryParameter: query,
    if ((languageParameter, options.language) case (
      final String parameter,
      final String language,
    ))
      parameter: language,
    if ((regionParameter, options.region) case (
      final String parameter,
      final String region,
    ))
      parameter: region,
    if ((safeSearchParameter, options.safeSearch) case (
      final String parameter,
      final bool enabled,
    ))
      parameter: enabled ? '1' : '0',
  };

  @override
  Future<List<SearchHit>> search(
    String query, {
    required SearchOptions options,
    required ResearchTransport transport,
    required CpuExecutor cpu,
    required CancellationToken cancellationToken,
  }) async {
    cancellationToken.throwIfCancelled();
    if (query.trim().isEmpty || query.length > 4096) {
      throw const ResearchException(
        'invalid_query',
        'A search query must contain between 1 and 4096 characters.',
      );
    }
    if (options.limit <= 0) return const [];
    final response = await transport.send(
      TransportRequest(
        url: endpoint.replace(queryParameters: parameters(query, options)),
        headers: {'Accept': 'text/html, application/xhtml+xml', ...headers},
      ),
      cancellationToken: cancellationToken,
    );
    cancellationToken.throwIfCancelled();
    if (response.status < 200 || response.status >= 300) {
      throw ResearchException(
        'provider_http',
        'The HTML search provider returned HTTP ${response.status}.',
      );
    }
    final parsed = await cpu.execute(<String, Object?>{
      'operation': 'parse_search',
      'provider': id,
      'format': responseFormat,
      'body': response.body,
      'baseUrl': response.url.toString(),
      'limit': options.limit,
      'resultSelector': resultSelector,
      'linkSelector': linkSelector,
      'titleSelector': titleSelector,
      'snippetSelector': snippetSelector,
    }, cancellationToken: cancellationToken);
    cancellationToken.throwIfCancelled();
    return List<SearchHit>.unmodifiable([
      for (final hit in wireList(parsed['hits'], 'search hits'))
        SearchHit.fromJson(wireMap(hit, 'search hit')),
    ]);
  }
}

/// DuckDuckGo's public HTML search adapter, without an API credential.
///
/// This is an optional scraper, not a contracted search API. A challenge page
/// produces an empty result set; use a supported API for predictable availability.
final class DuckDuckGoProvider extends HtmlSearchProvider {
  DuckDuckGoProvider({Uri? endpoint, super.headers = const {}})
    : super(
        id: 'duckduckgo',
        endpoint: endpoint ?? Uri.parse('https://html.duckduckgo.com/html/'),
        resultSelector: '.result',
        linkSelector: 'a.result__a',
        titleSelector: 'a.result__a',
        snippetSelector: '.result__snippet',
      );

  @override
  String get responseFormat => 'duckduckgo';

  @override
  Map<String, String> parameters(String query, SearchOptions options) => {
    ...super.parameters(query, options),
    if (options.region case final String region)
      'kl': region.contains('-')
          ? region
          : '$region-${options.language ?? 'en'}',
    if (options.safeSearch case final bool enabled) 'kp': enabled ? '1' : '-2',
  };
}
