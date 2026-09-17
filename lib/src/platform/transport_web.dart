import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../cancellation.dart';
import '../config.dart';
import '../errors.dart';
import '../transport.dart';
import 'url_policy.dart';

ResearchTransport createDefaultTransport(ResearchConfig config) =>
    BrowserResearchTransport(config);

/// Browser Fetch implementation with streaming caps and AbortController.
///
/// Browser DNS and socket creation are opaque to Dart. Calls fail closed unless
/// the application explicitly accepts browser-managed destination enforcement.
/// Every redirect is rejected, so there can be no unvalidated redirect hop.
final class BrowserResearchTransport implements ResearchTransport {
  BrowserResearchTransport(this.config);

  final ResearchConfig config;
  final Set<_BrowserOperation> _active = {};
  bool _closed = false;

  @override
  Future<TransportResponse> send(
    TransportRequest request, {
    required CancellationToken cancellationToken,
  }) async {
    cancellationToken.throwIfCancelled();
    if (_closed) {
      throw const ResearchException('transport_closed', 'Transport is closed.');
    }
    if (!config.allowBrowserManagedNetwork) {
      throw const ResearchException(
        'browser_network_policy',
        'Browsers cannot inspect DNS or pin socket addresses. Set '
            'allowBrowserManagedNetwork explicitly for CORS-permitted URLs, '
            'or supply an application-controlled transport.',
      );
    }
    validatePublicUri(
      request.url,
      allowPrivateNetworks: config.allowPrivateNetworks,
    );
    if (request.maxBytes < 1 ||
        request.timeout <= Duration.zero ||
        request.maxRedirects < 0 ||
        request.maxRedirects > 5) {
      throw const ResearchException(
        'invalid_request',
        'HTTP byte/deadline limits must be positive and redirects within 0–5.',
      );
    }
    final result = Completer<TransportResponse>();
    final operation = _BrowserOperation((error) {
      if (!result.isCompleted) result.completeError(error, StackTrace.current);
    });
    _active.add(operation);
    final cancellation = cancellationToken.onCancel(() {
      operation.stop(const ResearchCancelledException());
    });
    final timeout = request.timeout > const Duration(seconds: 20)
        ? const Duration(seconds: 20)
        : request.timeout;
    final timer = Timer(timeout, () {
      operation.stop(
        TimeoutException('HTTP request deadline exceeded.', timeout),
      );
    });
    unawaited(
      _perform(request, operation)
          .then<void>(
            (response) {
              if (!result.isCompleted) result.complete(response);
            },
            onError: (Object error, StackTrace stackTrace) {
              operation.controller.abort();
              if (result.isCompleted) return;
              final safeError = switch (error) {
                ResearchException() || TimeoutException() => error,
                _ => const ResearchException(
                  'network_error',
                  'Browser Fetch failed. Check CORS, redirect restrictions, and '
                      'browser network policy.',
                ),
              };
              result.completeError(safeError, stackTrace);
            },
          )
          .whenComplete(() => _active.remove(operation)),
    );
    try {
      return await result.future;
    } finally {
      timer.cancel();
      cancellation.dispose();
    }
  }

  Future<TransportResponse> _perform(
    TransportRequest input,
    _BrowserOperation operation,
  ) async {
    operation.throwIfStopped();
    final headers = web.Headers();
    for (final entry in input.headers.entries) {
      final name = entry.key.toLowerCase();
      if (_controlledHeaders.contains(name)) {
        throw const ResearchException(
          'network_policy',
          'Host, framing, and proxy headers are managed by the transport.',
        );
      }
      // The browser owns User-Agent and Accept-Encoding. It may reject other
      // forbidden request headers according to Fetch's standard header rules.
      if (name != 'user-agent' && name != 'accept-encoding') {
        headers.set(entry.key, entry.value);
      }
    }
    final body = input.body;
    final response = await web.window
        .fetch(
          input.url.removeFragment().toString().toJS,
          web.RequestInit(
            method: input.method,
            headers: headers,
            body: body == null ? null : Uint8List.fromList(body).toJS,
            signal: operation.controller.signal,
            credentials: 'omit',
            redirect: 'error',
            mode: 'cors',
            cache: 'no-store',
            referrerPolicy: 'no-referrer',
          ),
        )
        .toDart;
    operation.throwIfStopped();
    final url = response.url.isEmpty
        ? input.url.removeFragment()
        : Uri.parse(response.url).removeFragment();
    validatePublicUri(url, allowPrivateNetworks: config.allowPrivateNetworks);
    if (response.redirected || response.type == 'opaqueredirect') {
      throw const ResearchException(
        'network_policy',
        'Browser redirects are disabled by the destination policy.',
      );
    }
    final responseHeaders = <String, String>{};
    _IterableHeaders(response.headers).forEach(
      (String value, String name) {
        responseHeaders[name.toLowerCase()] = value;
      }.toJS,
    );
    final maxBytes = input.maxBytes < 2 * 1024 * 1024
        ? input.maxBytes
        : 2 * 1024 * 1024;
    final declaredLength = int.tryParse(
      responseHeaders['content-length'] ?? '',
    );
    if (declaredLength != null && declaredLength > maxBytes) {
      throw const ResearchException(
        'body_limit',
        'HTTP response exceeded its byte limit.',
      );
    }
    final bytes = BytesBuilder(copy: false);
    final responseBody = response.body;
    if (responseBody != null) {
      final reader = web.ReadableStreamDefaultReader(responseBody);
      try {
        while (true) {
          operation.throwIfStopped();
          // Fetch response bodies are byte streams by specification. This
          // typed WebIDL view avoids dynamic Dart casts at the JS boundary.
          final chunk = _ByteReadResult(await reader.read().toDart);
          operation.throwIfStopped();
          if (chunk.done) break;
          final value = chunk.value;
          if (value == null) continue;
          final data = value.toDart;
          if (data.length > maxBytes - bytes.length) {
            operation.controller.abort();
            throw const ResearchException(
              'body_limit',
              'Decoded HTTP response exceeded its byte limit.',
            );
          }
          bytes.add(data);
        }
      } finally {
        reader.releaseLock();
      }
    }
    return TransportResponse(
      url: url,
      status: response.status,
      headers: responseHeaders,
      body: bytes.takeBytes(),
    );
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final operation in _active.toList()) {
      operation.stop(
        const ResearchException(
          'transport_closed',
          'Transport closed during an active request.',
        ),
      );
    }
  }
}

const _controlledHeaders = {
  'host',
  'connection',
  'content-length',
  'transfer-encoding',
  'proxy-authorization',
  'proxy-connection',
};

final class _BrowserOperation {
  _BrowserOperation(this.onAbort);

  final web.AbortController controller = web.AbortController();
  final void Function(Object) onAbort;
  Object? _stopReason;

  void stop(Object reason) {
    if (_stopReason != null) return;
    _stopReason = reason;
    controller.abort();
    onAbort(reason);
  }

  void throwIfStopped() {
    final reason = _stopReason;
    if (reason != null) throw reason;
  }
}

@JS()
extension type _ByteReadResult(JSObject _) implements JSObject {
  external bool get done;
  external JSUint8Array? get value;
}

@JS()
extension type _IterableHeaders(JSObject _) implements JSObject {
  external void forEach(JSFunction callback);
}
