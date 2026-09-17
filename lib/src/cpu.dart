import 'cancellation.dart';
export 'platform/cpu_factory.dart' show createDefaultCpuExecutor;

/// An engine-owned background executor. Implementations must never run CPU jobs
/// inline on the UI isolate and must terminate their owned workers on cancel.
abstract interface class CpuExecutor {
  Future<Map<String, Object?>> execute(
    Map<String, Object?> job, {
    required CancellationToken cancellationToken,
  });
  Future<void> close();
}
