import 'dart:async';
import 'dart:typed_data';

import '../cancellation.dart';
import '../cpu.dart';
import '../errors.dart';

/// Per-engine scheduling. A slot remains occupied until the worker has exited.
abstract class BoundedCpuExecutor implements CpuExecutor {
  BoundedCpuExecutor({required this.maxWorkers}) {
    if (maxWorkers < 1 || maxWorkers > 2) {
      throw ArgumentError.value(maxWorkers, 'maxWorkers', 'Must be 1 or 2.');
    }
  }

  final int maxWorkers;
  static const _maxQueuedJobs = 64;
  final _queue = <_CpuJob>{};
  final _running = <_CpuJob>{};
  bool _closed = false;
  Future<void>? _closing;

  @override
  Future<Map<String, Object?>> execute(
    Map<String, Object?> job, {
    required CancellationToken cancellationToken,
  }) async {
    cancellationToken.throwIfCancelled();
    if (_closed) {
      throw ResearchException('engine_closed', 'The CPU executor is closed.');
    }
    if (_queue.length >= _maxQueuedJobs) {
      throw ResearchException('cpu_busy', 'The CPU worker queue is full.');
    }
    final pending = _CpuJob(validateCpuMap(job));
    pending.registration = cancellationToken.onCancel(
      () => _cancel(pending, cancellationToken.reason),
    );
    if (!pending.token.isCancelled) {
      _queue.add(pending);
      _pump();
    }
    return pending.result.future;
  }

  /// Implementations must release all handles before completing this future.
  Future<Map<String, Object?>> runWorker(
    Map<String, Object?> job,
    CancellationToken cancellationToken,
  );

  void _cancel(_CpuJob job, String reason) {
    job.token.cancel(reason);
    if (!job.started && !job.result.isCompleted) {
      _queue.remove(job);
      job.result.completeError(ResearchCancelledException(reason));
      job.registration?.dispose();
      job.finished.complete();
    }
  }

  void _pump() {
    if (_closed) return;
    while (_running.length < maxWorkers && _queue.isNotEmpty) {
      final job = _queue.first;
      _queue.remove(job);
      job.started = true;
      _running.add(job);
      unawaited(_run(job));
    }
  }

  Future<void> _run(_CpuJob job) async {
    try {
      job.token.throwIfCancelled();
      final result = await runWorker(job.value, job.token);
      job.token.throwIfCancelled();
      job.result.complete(result);
    } on Object catch (error, stack) {
      job.result.completeError(error, stack);
    } finally {
      job.registration?.dispose();
      _running.remove(job);
      job.finished.complete();
      _pump();
    }
  }

  @override
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    for (final job in _queue.toList(growable: false)) {
      _cancel(job, 'The CPU executor was closed.');
    }
    final active = _running.toList(growable: false);
    for (final job in active) {
      _cancel(job, 'The CPU executor was closed.');
    }
    await Future.wait(active.map((job) => job.finished.future));
  }
}

final class _CpuJob {
  _CpuJob(this.value);

  final Map<String, Object?> value;
  final token = CancellationToken();
  final result = Completer<Map<String, Object?>>();
  final finished = Completer<void>();
  CancellationRegistration? registration;
  bool started = false;
}

/// Validate the cross-platform worker protocol without unchecked casts.
///
/// Browser structured-clone values and native isolate values share this subset.
/// Depth and item limits also reject cyclic/custom caller-provided messages.
Map<String, Object?> validateCpuMap(Object? input) {
  var remaining = 250000;
  Object? visit(Object? value, int depth) {
    if (depth > 64 || --remaining < 0) {
      throw ResearchException(
        'cpu_protocol',
        'The CPU message is too complex.',
      );
    }
    switch (value) {
      case null || bool() || String():
        return value;
      // dart2js represents Infinity and unsafe integers as `int`; check
      // finiteness for every number rather than only for doubles.
      case num() when value.isFinite:
        return value;
      case Uint8List():
        return value;
      case List<Object?>():
        return [for (final item in value) visit(item, depth + 1)];
      case Map<Object?, Object?>():
        final result = <String, Object?>{};
        for (final entry in value.entries) {
          final key = entry.key;
          if (key is! String) {
            throw ResearchException(
              'cpu_protocol',
              'CPU map keys must be strings.',
            );
          }
          result[key] = visit(entry.value, depth + 1);
        }
        return result;
      default:
        throw ResearchException(
          'cpu_protocol',
          'Unsupported CPU message value.',
        );
    }
  }

  final value = visit(input, 0);
  if (value is Map<String, Object?>) return value;
  throw ResearchException('cpu_protocol', 'A CPU message must be a map.');
}

Map<String, Object?> decodeCpuReply(Object? message) {
  final envelope = validateCpuMap(message);
  switch (envelope) {
    case {'ok': true, 'result': final Object? result}:
      return validateCpuMap(result);
    case {'ok': false, 'code': final String code, 'message': final String text}:
      throw ResearchException(code, text);
    default:
      throw ResearchException('cpu_protocol', 'Malformed CPU worker reply.');
  }
}
