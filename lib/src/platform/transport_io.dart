import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../cancellation.dart';
import '../config.dart';
import '../errors.dart';
import '../transport.dart';
import 'transport_socket.dart';
import 'url_policy.dart';

ResearchTransport createDefaultTransport(ResearchConfig config) =>
    NativeResearchTransport(config);

/// One reusable, directly connected client, owned by one research engine.
///
/// DNS is inspected inside the client's socket factory. The chosen checked IP
/// address is passed to RawSocket.startConnect. HTTPS then explicitly upgrades
/// that connection using RawSecureSocket.secure with the original hostname for
/// certificate verification and SNI. No second hostname resolution is performed.
final class NativeResearchTransport implements ResearchTransport {
  NativeResearchTransport(
    this.config, {
    Future<List<InternetAddress>> Function(String)? lookup,
    SecurityContext? securityContext,
  }) : _lookup = lookup ?? InternetAddress.lookup,
       _securityContext = securityContext {
    _client = HttpClient()
      ..autoUncompress = true
      ..connectionTimeout = const Duration(seconds: 10)
      ..idleTimeout = const Duration(seconds: 15)
      ..userAgent = config.userAgent
      ..findProxy = ((_) => 'DIRECT')
      ..connectionFactory = _connect;
  }

  final ResearchConfig config;
  final Future<List<InternetAddress>> Function(String) _lookup;
  final SecurityContext? _securityContext;
  late final HttpClient _client;
  final Set<_RequestOperation> _active = {};
  bool _closed = false;
  static final Object _operationZoneKey = Object();

  Future<ConnectionTask<Socket>> _connect(
    Uri uri,
    String? proxyHost,
    int? proxyPort,
  ) {
    final operationValue = Zone.current[_operationZoneKey];
    ConnectionTask<RawSocket>? activeTask;
    RawSocket? activeRaw;
    Socket? activeSocket;
    var factoryCancelled = false;
    Future<Socket> connectChecked() async {
      if (proxyHost != null || proxyPort != null) {
        throw const ResearchException(
          'network_policy',
          'Proxies cannot bypass the built-in destination policy.',
        );
      }
      if (operationValue is! _RequestOperation) {
        throw const ResearchException(
          'network_policy',
          'Socket creation requires an active request cancellation scope.',
        );
      }
      final operation = operationValue;
      operation.throwIfStopped();
      if (factoryCancelled) throw const ResearchCancelledException();
      validatePublicUri(uri, allowPrivateNetworks: config.allowPrivateNetworks);
      var host = uri.host;
      if (host.startsWith('[') && host.endsWith(']')) {
        host = host.substring(1, host.length - 1);
      }
      final literal = InternetAddress.tryParse(host);
      final addresses = literal == null
          ? await _lookup(host)
          : <InternetAddress>[literal];
      // OS DNS calls are not cancellable. A cancelled lookup can complete, but
      // this check guarantees it cannot then create a socket.
      operation.throwIfStopped();
      if (factoryCancelled) throw const ResearchCancelledException();
      if (addresses.isEmpty ||
          (!config.allowPrivateNetworks &&
              addresses.any(
                (address) => !isPublicAddressBytes(address.rawAddress),
              ))) {
        throw const ResearchException(
          'network_policy',
          'DNS returned an empty or non-public address set.',
        );
      }
      Object? lastError;
      for (final address in addresses) {
        operation.throwIfStopped();
        if (factoryCancelled) throw const ResearchCancelledException();
        try {
          final task = await RawSocket.startConnect(address, uri.port);
          activeTask = task;
          operation.connections.add(task);
          if (factoryCancelled || operation.isStopped) task.cancel();
          final raw = await task.socket;
          activeRaw = raw;
          operation.connections.remove(task);
          if (factoryCancelled || operation.isStopped) {
            unawaited(raw.close());
            operation.throwIfStopped();
            throw const ResearchCancelledException();
          }
          operation.rawSockets.add(raw);
          RawSocket connectedRaw = raw;
          try {
            if (uri.scheme == 'https') {
              connectedRaw = await RawSecureSocket.secure(
                raw,
                host: host,
                context: _securityContext,
                supportedProtocols: ['http/1.1'],
              );
            }
          } on Object {
            unawaited(raw.close());
            rethrow;
          }
          if (factoryCancelled || operation.isStopped) {
            unawaited(connectedRaw.close());
            operation.throwIfStopped();
            throw const ResearchCancelledException();
          }
          final connected = wrapTransportSocket(connectedRaw);
          activeSocket = connected;
          operation.sockets.add(connected);
          return connected;
        } on SocketException catch (error) {
          lastError = error;
          final task = activeTask;
          if (task != null) operation.connections.remove(task);
        }
      }
      throw lastError ??
          const ResearchException('network_error', 'No address was reachable.');
    }

    // Return the task without awaiting DNS. This makes HttpClient's
    // connection accounting and connect deadline include resolver failures.
    final socketFuture = connectChecked();
    // A failing resolved DNS answer can settle before HttpClient receives the
    // task. Observe it now without replacing the original future's result.
    unawaited(
      socketFuture.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
    return Future.value(
      ConnectionTask.fromSocket(socketFuture, () {
        factoryCancelled = true;
        activeTask?.cancel();
        final raw = activeRaw;
        if (raw != null) unawaited(raw.close());
        activeSocket?.destroy();
      }),
    );
  }

  @override
  Future<TransportResponse> send(
    TransportRequest request, {
    required CancellationToken cancellationToken,
  }) async {
    cancellationToken.throwIfCancelled();
    if (_closed) {
      throw const ResearchException('transport_closed', 'Transport is closed.');
    }
    _validateRequest(request);
    final output = Completer<TransportResponse>();
    final operation = _RequestOperation((error, stackTrace) {
      if (!output.isCompleted) output.completeError(error, stackTrace);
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
      runZoned(
            () => _perform(request, operation),
            zoneValues: {_operationZoneKey: operation},
          )
          .then<void>(
            (response) {
              if (!output.isCompleted) output.complete(response);
            },
            onError: (Object error, StackTrace stackTrace) {
              if (output.isCompleted) return;
              final safeError = switch (error) {
                ResearchException() || TimeoutException() => error,
                _ => ResearchException(
                  'network_error',
                  'HTTP request failed for ${request.url.host}.',
                ),
              };
              output.completeError(safeError, stackTrace);
            },
          )
          .whenComplete(() {
            _active.remove(operation);
            operation.release();
          }),
    );
    try {
      return await output.future;
    } finally {
      timer.cancel();
      cancellation.dispose();
    }
  }

  Future<TransportResponse> _perform(
    TransportRequest input,
    _RequestOperation operation,
  ) async {
    var uri = input.url.removeFragment();
    var method = input.method.toUpperCase();
    var body = input.body;
    var headers = Map<String, String>.of(input.headers);
    final maxBytes = input.maxBytes < 2 * 1024 * 1024
        ? input.maxBytes
        : 2 * 1024 * 1024;
    for (var redirectCount = 0; ; redirectCount++) {
      operation.throwIfStopped();
      validatePublicUri(uri, allowPrivateNetworks: config.allowPrivateNetworks);
      final request = await _client.openUrl(method, uri);
      operation.request = request;
      // HttpClient now owns this connection and may return it to its shared
      // pool once the response is framed. Request.abort / body cancellation
      // must own cleanup from here; a stale raw-socket handle could otherwise
      // destroy a different request that has already reused the connection.
      operation.connections.clear();
      operation.sockets.clear();
      operation.rawSockets.clear();
      if (operation.isStopped) {
        request.abort();
        operation.throwIfStopped();
      }
      request.followRedirects = false;
      for (final entry in headers.entries) {
        request.headers.set(entry.key, entry.value);
      }
      if (body != null) {
        request.contentLength = body.length;
        request.add(body);
      }
      final response = await request.close();
      if (operation.isStopped) {
        await _discard(response, operation);
      }
      operation.throwIfStopped();
      final responseHeaders = <String, String>{};
      response.headers.forEach((name, values) {
        responseHeaders[name.toLowerCase()] = values.join(', ');
      });
      if (_redirectStatuses.contains(response.statusCode)) {
        await _discard(response, operation);
        if (redirectCount >= input.maxRedirects) {
          throw const ResearchException(
            'redirect_limit',
            'HTTP redirect limit exceeded.',
          );
        }
        final location = response.headers.value(HttpHeaders.locationHeader);
        if (location == null || location.isEmpty) {
          throw const ResearchException(
            'invalid_redirect',
            'HTTP redirect has no valid Location header.',
          );
        }
        final next = uri.resolve(location).removeFragment();
        validatePublicUri(
          next,
          allowPrivateNetworks: config.allowPrivateNetworks,
        );
        if (uri.scheme == 'https' && next.scheme != 'https') {
          throw const ResearchException(
            'network_policy',
            'HTTPS redirects cannot downgrade to HTTP.',
          );
        }
        if (next.origin != uri.origin) {
          // Custom API-key headers are secrets too; an allow-list is safer
          // than trying to enumerate every possible credential header.
          headers = Map.fromEntries(
            headers.entries.where(
              (entry) => _redirectSafeHeaders.contains(entry.key.toLowerCase()),
            ),
          );
          if (body != null &&
              (response.statusCode == 307 || response.statusCode == 308)) {
            throw const ResearchException(
              'network_policy',
              'Request bodies cannot be redirected to another origin.',
            );
          }
        }
        if (response.statusCode == 303 && method != 'HEAD' ||
            (response.statusCode == 301 || response.statusCode == 302) &&
                method == 'POST') {
          method = 'GET';
          body = null;
          headers.removeWhere(
            (name, _) => name.toLowerCase().startsWith('content-'),
          );
        }
        uri = next;
        operation.request = null;
        operation.sockets.clear();
        operation.rawSockets.clear();
        continue;
      }
      if (response.contentLength > maxBytes) {
        await _discard(response, operation);
        throw const ResearchException(
          'body_limit',
          'HTTP response exceeded its byte limit.',
        );
      }
      final bytes = await _readLimited(response, operation, maxBytes);
      operation.throwIfStopped();
      return TransportResponse(
        url: uri,
        status: response.statusCode,
        headers: responseHeaders,
        body: bytes,
      );
    }
  }

  Future<void> _discard(
    HttpClientResponse response,
    _RequestOperation operation,
  ) async {
    final subscription = response.listen((_) {});
    operation.subscription = subscription;
    await subscription.cancel();
    operation.subscription = null;
  }

  Future<Uint8List> _readLimited(
    HttpClientResponse response,
    _RequestOperation operation,
    int maxBytes,
  ) {
    final output = Completer<Uint8List>();
    final bytes = BytesBuilder(copy: false);
    final subscription = response.listen(
      (chunk) {
        if (output.isCompleted) return;
        if (chunk.length > maxBytes - bytes.length) {
          final error = const ResearchException(
            'body_limit',
            'Decoded HTTP response exceeded its byte limit.',
          );
          operation.stop(error);
          if (!output.isCompleted) output.completeError(error);
          return;
        }
        bytes.add(chunk);
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!output.isCompleted) output.completeError(error, stackTrace);
      },
      onDone: () {
        if (!output.isCompleted) output.complete(bytes.takeBytes());
      },
      cancelOnError: true,
    );
    operation.subscription = subscription;
    // A cancelled StreamSubscription does not deliver onDone. Complete the
    // body reader explicitly so the cancelled operation can release its state.
    operation.onBodyAbort = (error, stackTrace) {
      if (!output.isCompleted) output.completeError(error, stackTrace);
    };
    if (operation.isStopped) operation.notifyBodyAbort();
    return output.future.whenComplete(() async {
      await subscription.cancel();
      operation.subscription = null;
      operation.onBodyAbort = null;
    });
  }

  void _validateRequest(TransportRequest request) {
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
    for (final header in request.headers.keys) {
      if (_controlledHeaders.contains(header.toLowerCase())) {
        throw const ResearchException(
          'network_policy',
          'Host, framing, and proxy headers are managed by the transport.',
        );
      }
    }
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
    _client.close(force: true);
  }
}

const _redirectStatuses = {301, 302, 303, 307, 308};
const _redirectSafeHeaders = {'accept', 'accept-language', 'user-agent'};
const _controlledHeaders = {
  'host',
  'connection',
  'content-length',
  'transfer-encoding',
  'proxy-authorization',
  'proxy-connection',
};

final class _RequestOperation {
  _RequestOperation(this.onAbort);

  final void Function(Object, StackTrace) onAbort;
  final Set<ConnectionTask<RawSocket>> connections = {};
  final Set<RawSocket> rawSockets = {};
  final Set<Socket> sockets = {};
  HttpClientRequest? request;
  StreamSubscription<List<int>>? subscription;
  void Function(Object, StackTrace)? onBodyAbort;
  Object? _stopReason;
  StackTrace? _stopStack;

  bool get isStopped => _stopReason != null;

  void throwIfStopped() {
    final reason = _stopReason;
    if (reason != null) Error.throwWithStackTrace(reason, _stopStack!);
  }

  void stop(Object reason) {
    if (isStopped) return;
    _stopReason = reason;
    _stopStack = StackTrace.current;
    for (final connection in connections) {
      connection.cancel();
    }
    request?.abort(reason, _stopStack);
    final bodySubscription = subscription;
    if (bodySubscription != null) {
      unawaited(bodySubscription.cancel().catchError((Object _) {}));
    }
    for (final socket in sockets) {
      socket.destroy();
    }
    for (final raw in rawSockets) {
      unawaited(raw.close());
    }
    notifyBodyAbort();
    onAbort(reason, _stopStack!);
  }

  void notifyBodyAbort() {
    final reason = _stopReason;
    if (reason != null) onBodyAbort?.call(reason, _stopStack!);
  }

  void release() {
    request = null;
    subscription = null;
    onBodyAbort = null;
    connections.clear();
    sockets.clear();
    rawSockets.clear();
  }
}
