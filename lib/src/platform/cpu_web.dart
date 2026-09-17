import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import '../cancellation.dart';
import '../cpu.dart';
import '../errors.dart';
import 'cpu_pool.dart';

CpuExecutor createDefaultCpuExecutor({
  required int maxWorkers,
  Uri? webWorkerUri,
}) {
  if (webWorkerUri == null) {
    throw ResearchException(
      'web_worker_required',
      'Web research requires an explicit webWorkerUri pointing to the compiled '
          'tool/web_worker.dart asset. CPU processing never falls back to the UI thread.',
    );
  }
  if (webWorkerUri.userInfo.isNotEmpty ||
      webWorkerUri.hasFragment ||
      (webWorkerUri.hasScheme &&
          webWorkerUri.scheme != 'https' &&
          webWorkerUri.scheme != 'http')) {
    throw ArgumentError.value(
      webWorkerUri,
      'webWorkerUri',
      'Use a relative or HTTP(S) worker asset URL without credentials or fragments.',
    );
  }
  return BrowserCpuExecutor(maxWorkers: maxWorkers, workerUri: webWorkerUri);
}

/// Engine-owned browser Workers running the same pure Dart processing code.
///
/// The embedding app compiles the supplied worker entry point to JavaScript and
/// serves it as an asset. Worker creation remains subject to its CSP and origin.
final class BrowserCpuExecutor extends BoundedCpuExecutor {
  BrowserCpuExecutor({required super.maxWorkers, required this.workerUri});

  final Uri workerUri;

  @override
  Future<Map<String, Object?>> runWorker(
    Map<String, Object?> job,
    CancellationToken cancellationToken,
  ) async {
    cancellationToken.throwIfCancelled();
    final web.Worker worker;
    try {
      worker = web.Worker(
        workerUri.toString().toJS,
        web.WorkerOptions(type: 'classic', name: 'web-research-cpu'),
      );
    } on Object {
      throw ResearchException(
        'cpu_spawn',
        'Could not start a browser Worker. Check the worker asset URL and Content Security Policy.',
      );
    }
    final reply = Completer<Map<String, Object?>>();
    final registration = cancellationToken.onCancel(() {
      worker.terminate();
      if (!reply.isCompleted) {
        reply.completeError(
          ResearchCancelledException(cancellationToken.reason),
        );
      }
    });
    try {
      worker.onmessage = ((web.MessageEvent event) {
        if (reply.isCompleted) return;
        try {
          reply.complete(decodeCpuReply(event.data.dartify()));
        } on Object catch (error, stack) {
          reply.completeError(error, stack);
        }
      }).toJS;
      worker.onmessageerror = ((web.Event event) {
        if (!reply.isCompleted) {
          reply.completeError(
            ResearchException(
              'cpu_protocol',
              'Could not decode the browser Worker reply.',
            ),
          );
        }
      }).toJS;
      worker.onerror = ((web.Event event) {
        event.preventDefault();
        if (!reply.isCompleted) {
          reply.completeError(
            ResearchException(
              'cpu_worker_failed',
              'The browser Worker failed. Check that its compiled asset is served successfully.',
            ),
          );
        }
      }).toJS;
      if (!cancellationToken.isCancelled) {
        try {
          worker.postMessage(job.jsify());
        } on Object {
          if (!reply.isCompleted) {
            reply.completeError(
              ResearchException(
                'cpu_protocol',
                'Could not send the browser Worker job.',
              ),
            );
          }
        }
      }
      return await reply.future;
    } finally {
      registration.dispose();
      worker.onmessage = null;
      worker.onmessageerror = null;
      worker.onerror = null;
      worker.terminate();
    }
  }
}
