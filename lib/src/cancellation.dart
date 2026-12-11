import 'dart:async';

import 'errors.dart';

/// An explicitly owned cancellation signal. Ignoring a Future does not cancel it.
final class CancellationToken {
  final Completer<void> _cancelled = Completer<void>();
  final Map<int, void Function()> _listeners = {};
  int _nextId = 0;
  String _reason = 'Research cancelled';

  bool get isCancelled => _cancelled.isCompleted;
  Future<void> get whenCancelled => _cancelled.future;
  String get reason => _reason;

  void throwIfCancelled() {
    if (isCancelled) throw ResearchCancelledException(_reason);
  }

  /// Synchronously signals every registered callback once.
  void cancel([String reason = 'Research cancelled']) {
    if (isCancelled) return;
    _reason = reason;
    _cancelled.complete();
    // Take callbacks one at a time so a registration disposed by an earlier
    // callback is never invoked.
    while (_listeners.isNotEmpty) {
      final callback = _listeners.remove(_listeners.keys.first)!;
      try {
        callback();
      } on Object catch (error, stack) {
        Zone.current.handleUncaughtError(error, stack);
      }
    }
  }

  /// Registers a short synchronous cleanup callback. Dispose after completion.
  CancellationRegistration onCancel(void Function() listener) {
    if (isCancelled) {
      listener();
      return CancellationRegistration._(() {});
    }
    final id = _nextId++;
    _listeners[id] = listener;
    return CancellationRegistration._(() => _listeners.remove(id));
  }
}

/// Releases a cancellation callback without cancelling the associated operation.
final class CancellationRegistration {
  CancellationRegistration._(this._remove);
  void Function()? _remove;
  void dispose() {
    _remove?.call();
    _remove = null;
  }
}

/// A Future plus explicit cancellation for UI ownership and disposal.
final class ResearchOperation<T> {
  ResearchOperation(this.result, this.cancellationToken);
  final Future<T> result;
  final CancellationToken cancellationToken;
  void cancel([String reason = 'Research cancelled']) =>
      cancellationToken.cancel(reason);
}
