/// Compile from this package using:
/// dart compile js -O2 tool/web_worker.dart -o build/web_research_worker.js
///
/// Serve the output under your app's origin and pass its URI to the builder.
library;

import 'dart:js_interop';

import 'package:web/web.dart' as web;
import 'package:web_research/src/errors.dart';
import 'package:web_research/src/platform/cpu_pool.dart';
import 'package:web_research/src/processing/dispatch.dart';

@JS('self')
external web.DedicatedWorkerGlobalScope get _scope;

void main() {
  var accepted = false;
  _scope.onmessage = ((web.MessageEvent event) {
    if (accepted) return;
    accepted = true;
    Map<String, Object?> envelope;
    try {
      final job = validateCpuMap(event.data.dartify());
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
    _scope.postMessage(envelope.jsify());
    _scope.close();
  }).toJS;
}
