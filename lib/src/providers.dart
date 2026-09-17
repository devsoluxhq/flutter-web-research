import 'cancellation.dart';
import 'config.dart';
import 'cpu.dart';
import 'models.dart';
import 'transport.dart';

/// An explicit search adapter. Heavy response parsing belongs in [cpu].
abstract interface class SearchProvider {
  String get id;
  Future<List<SearchHit>> search(
    String query, {
    required SearchOptions options,
    required ResearchTransport transport,
    required CpuExecutor cpu,
    required CancellationToken cancellationToken,
  });
}
