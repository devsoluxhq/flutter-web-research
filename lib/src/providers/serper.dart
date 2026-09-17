import 'dart:convert';

import '../cancellation.dart';
import '../config.dart';
import '../cpu.dart';
import '../errors.dart';
import '../models.dart';
import '../providers.dart';
import '../transport.dart';
import '../wire.dart';

/// Google search through Serper's JSON API.
///
/// Credentials are sent only in the `X-API-KEY` header. Requests never follow
/// redirects, preventing the key from being forwarded to another destination.
/// In browser applications, keep shared service credentials on a trusted server.
final class SerperProvider implements SearchProvider {
  SerperProvider({required String apiKey, Uri? endpoint})
    : _apiKey = apiKey.trim(),
      endpoint = endpoint ?? Uri.parse('https://google.serper.dev/search') {
    if (_apiKey.isEmpty || _apiKey.contains('\r') || _apiKey.contains('\n')) {
      throw ArgumentError(
        'A nonempty, single-line Serper API key is required.',
      );
    }
    if ((this.endpoint.scheme != 'http' && this.endpoint.scheme != 'https') ||
        this.endpoint.host.isEmpty ||
        this.endpoint.userInfo.isNotEmpty) {
      throw ArgumentError('Serper requires an absolute HTTP(S) endpoint.');
    }
  }

  final String _apiKey;
  final Uri endpoint;

  @override
  String get id => 'serper';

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
    final requestBody = <String, Object?>{
      'q': query,
      'num': options.limit.clamp(1, 100),
      if (options.language case final String language) 'hl': language,
      if (options.region case final String region) 'gl': region,
      if (options.safeSearch case final bool enabled)
        'safe': enabled ? 'active' : 'off',
    };
    final response = await transport.send(
      TransportRequest(
        url: endpoint,
        method: 'POST',
        headers: <String, String>{
          'X-API-KEY': _apiKey,
          'Content-Type': 'application/json; charset=utf-8',
          'Accept': 'application/json',
        },
        body: utf8.encode(jsonEncode(requestBody)),
        maxRedirects: 0,
      ),
      cancellationToken: cancellationToken,
    );
    cancellationToken.throwIfCancelled();
    if (response.status < 200 || response.status >= 300) {
      throw ResearchException(
        'provider_http',
        'Serper returned HTTP ${response.status}.',
      );
    }
    final parsed = await cpu.execute(<String, Object?>{
      'operation': 'parse_search',
      'provider': id,
      'format': 'serper',
      'body': response.body,
      'limit': options.limit,
    }, cancellationToken: cancellationToken);
    cancellationToken.throwIfCancelled();
    return List<SearchHit>.unmodifiable([
      for (final hit in wireList(parsed['hits'], 'search hits'))
        SearchHit.fromJson(wireMap(hit, 'search hit')),
    ]);
  }
}
