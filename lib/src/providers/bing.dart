import '../cancellation.dart';
import '../config.dart';
import '../cpu.dart';
import '../errors.dart';
import '../models.dart';
import '../providers.dart';
import '../transport.dart';

/// Permanently disabled compatibility adapter for retired classic Bing APIs.
///
/// Microsoft decommissioned these APIs on August 11, 2025. Existing credentials
/// cannot restore service in 2026. This adapter never makes network requests.
final class RetiredBingProvider implements SearchProvider {
  const RetiredBingProvider();

  static const retiredOn = '2025-08-11';

  @override
  String get id => 'bing';

  @override
  Future<List<SearchHit>> search(
    String query, {
    required SearchOptions options,
    required ResearchTransport transport,
    required CpuExecutor cpu,
    required CancellationToken cancellationToken,
  }) async {
    cancellationToken.throwIfCancelled();
    throw const ResearchException(
      'provider_retired',
      'The classic Bing Search APIs were retired on 2025-08-11. '
          'The bing adapter is permanently disabled and cannot be used in 2026.',
    );
  }
}
