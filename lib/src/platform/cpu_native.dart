import 'dart:async';
import 'dart:isolate';

import '../cancellation.dart';
import '../cpu.dart';
import '../errors.dart';
import '../processing/dispatch.dart';
import 'cpu_pool.dart';

CpuExecutor createDefaultCpuExecutor({
  required int maxWorkers,
  Uri? webWorkerUri,
}) => NativeCpuExecutor(maxWorkers: maxWorkers);

/// Owns cancellable, one-shot isolates; importing this file starts no work.
///
/// Isolate.spawn gives the engine a kill handle that Isolate.run does not expose.
/// Immediate cancellation requests VM termination, then waits for the exit event.
final class NativeCpuExecutor extends BoundedCpuExecutor {
  NativeCpuExecutor({required super.maxWorkers});

  @override
  Future<Map<String, Object?>> runWorker(
    Map<String, Object?> job,
    CancellationToken cancellationToken,
  ) async {
    cancellationToken.throwIfCancelled();
    final events = ReceivePort();
    final exited = Completer<void>();
    Map<String, Object?>? result;
    Object? failure;
    StackTrace? failureStack;
    Isolate? isolate;
    final subscription = events.listen((Object? event) {
      if (event == null) {
        if (!exited.isCompleted) exited.complete();
        return;
      }
      try {
        if (event is List<Object?>) {
          failure = ResearchException(
            'cpu_worker_failed',
            'The CPU isolate terminated with an unhandled error.',
          );
        } else {
          result = decodeCpuReply(event);
        }
      } on Object catch (error, stack) {
        failure = error;
        failureStack = stack;
        isolate?.kill(priority: Isolate.immediate);
      }
    });
    final registration = cancellationToken.onCancel(() {
      isolate?.kill(priority: Isolate.immediate);
    });
    try {
      final Isolate worker;
      try {
        worker = await Isolate.spawn<(SendPort, Map<String, Object?>)>(
          _runCpuJob,
          (events.sendPort, job),
          paused: true,
          errorsAreFatal: true,
          onExit: events.sendPort,
          onError: events.sendPort,
          debugName: 'web-research-cpu',
        );
        isolate = worker;
      } on Object {
        cancellationToken.throwIfCancelled();
        throw ResearchException('cpu_spawn', 'Could not start a CPU isolate.');
      }
      if (cancellationToken.isCancelled) {
        worker.kill(priority: Isolate.immediate);
      } else {
        final capability = worker.pauseCapability;
        if (capability == null) {
          failure = ResearchException(
            'cpu_spawn',
            'The CPU isolate cannot be resumed.',
          );
          worker.kill(priority: Isolate.immediate);
        } else {
          worker.resume(capability);
        }
      }
      await exited.future;
      cancellationToken.throwIfCancelled();
      final error = failure;
      if (error != null) {
        Error.throwWithStackTrace(error, failureStack ?? StackTrace.current);
      }
      final value = result;
      if (value == null) {
        throw ResearchException(
          'cpu_worker_exited',
          'The CPU isolate exited without a reply.',
        );
      }
      return value;
    } finally {
      registration.dispose();
      isolate?.kill(priority: Isolate.immediate);
      await subscription.cancel();
      events.close();
    }
  }
}

@pragma('vm:entry-point')
void _runCpuJob((SendPort, Map<String, Object?>) input) {
  final (reply, job) = input;
  Map<String, Object?> envelope;
  try {
    envelope = {'ok': true, 'result': dispatchCpuJob(job)};
  } on ResearchException catch (error) {
    envelope = {'ok': false, 'code': error.code, 'message': error.message};
  } on Object {
    envelope = {
      'ok': false,
      'code': 'cpu_processing',
      'message': 'The CPU job failed while processing the supplied content.',
    };
  }
  Isolate.exit(reply, envelope);
}
