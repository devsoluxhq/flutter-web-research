import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Adapts Dart's raw socket to the Stream/IOSink interface HttpClient expects.
/// Owning the raw TCP socket lets the request abort even during a TLS handshake.
Socket wrapTransportSocket(RawSocket raw) => switch (raw) {
  RawSecureSocket() => _SecureTransportSocket(raw),
  _ => _TransportSocket(raw),
};

class _TransportSocket extends Stream<Uint8List> implements Socket {
  _TransportSocket(this._raw) {
    _raw.readEventsEnabled = false;
    _raw.writeEventsEnabled = false;
    _incoming = StreamController<Uint8List>(
      sync: true,
      onListen: _resumeReading,
      onPause: _pauseReading,
      onResume: _resumeReading,
      onCancel: destroy,
    );
    _sink = IOSink(_SocketWriter(this));
    // A remote close can fail the sink before HttpClient obtains its `done`
    // future. Observe it now while preserving the original failing future.
    unawaited(
      _sink.done.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
    _events = _raw.listen(
      _onEvent,
      onError: (Object error, StackTrace stack) {
        if (!_incoming.isClosed) _incoming.addError(error, stack);
        _writeError = error;
        destroy();
      },
      onDone: destroy,
    );
  }

  final RawSocket _raw;
  late final StreamController<Uint8List> _incoming;
  late final IOSink _sink;
  StreamSubscription<RawSocketEvent>? _events;
  Completer<void>? _writable;
  Object? _writeError;
  bool _destroyed = false;

  void _resumeReading() {
    if (!_destroyed) _raw.readEventsEnabled = true;
  }

  void _pauseReading() {
    if (!_destroyed) _raw.readEventsEnabled = false;
  }

  void _onEvent(RawSocketEvent event) {
    if (_destroyed) return;
    switch (event) {
      case RawSocketEvent.read:
        while (!_incoming.isPaused && !_destroyed) {
          final bytes = _raw.read(64 * 1024);
          if (bytes == null || bytes.isEmpty) break;
          _incoming.add(bytes);
        }
      case RawSocketEvent.write:
        final writable = _writable;
        _writable = null;
        if (writable != null && !writable.isCompleted) writable.complete();
      case RawSocketEvent.readClosed:
        if (!_incoming.isClosed) unawaited(_incoming.close());
      case RawSocketEvent.closed:
        destroy();
    }
  }

  Future<void> _write(List<int> bytes) async {
    var offset = 0;
    while (offset < bytes.length) {
      if (_destroyed) {
        throw _writeError ?? const SocketException('Socket closed.');
      }
      final written = _raw.write(bytes, offset);
      offset += written;
      if (offset < bytes.length) {
        final writable = Completer<void>();
        _writable = writable;
        _raw.writeEventsEnabled = true;
        await writable.future;
      }
    }
  }

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _incoming.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  void destroy() {
    if (_destroyed) return;
    _destroyed = true;
    final writable = _writable;
    _writable = null;
    if (writable != null && !writable.isCompleted) {
      writable.completeError(
        _writeError ?? const SocketException('Socket closed.'),
      );
    }
    unawaited(_raw.close());
    unawaited(_events?.cancel());
    _events = null;
    if (!_incoming.isClosed) unawaited(_incoming.close());
    unawaited(
      _sink.close().then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }

  @override
  Encoding get encoding => _sink.encoding;
  @override
  set encoding(Encoding value) => _sink.encoding = value;
  @override
  void add(List<int> data) => _sink.add(data);
  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      throw UnsupportedError('A socket cannot send Dart error objects.');
  @override
  Future<void> addStream(Stream<List<int>> stream) => _sink.addStream(stream);
  @override
  void write(Object? object) => _sink.write(object);
  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) =>
      _sink.writeAll(objects, separator);
  @override
  void writeln([Object? object = '']) => _sink.writeln(object);
  @override
  void writeCharCode(int charCode) => _sink.writeCharCode(charCode);
  @override
  Future<void> flush() => _sink.flush();
  @override
  Future<Socket> close() async {
    await _sink.close();
    return this;
  }

  @override
  Future<Socket> get done => _sink.done.then((_) => this);
  @override
  InternetAddress get address => _raw.address;
  @override
  InternetAddress get remoteAddress => _raw.remoteAddress;
  @override
  int get port => _raw.port;
  @override
  int get remotePort => _raw.remotePort;
  @override
  bool setOption(SocketOption option, bool enabled) =>
      _raw.setOption(option, enabled);
  @override
  Uint8List getRawOption(RawSocketOption option) => _raw.getRawOption(option);
  @override
  void setRawOption(RawSocketOption option) => _raw.setRawOption(option);
}

final class _SocketWriter implements StreamConsumer<List<int>> {
  _SocketWriter(this.socket);
  final _TransportSocket socket;

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final bytes in stream) {
      await socket._write(bytes);
    }
  }

  @override
  Future<void> close() async {
    if (!socket._destroyed) socket._raw.shutdown(SocketDirection.send);
  }
}

final class _SecureTransportSocket extends _TransportSocket
    implements SecureSocket {
  _SecureTransportSocket(this.secure) : super(secure);
  final RawSecureSocket secure;
  @override
  X509Certificate? get peerCertificate => secure.peerCertificate;
  @override
  String? get selectedProtocol => secure.selectedProtocol;

  // The SDK's deprecated Socket renegotiation method is specified as a no-op.
  @override
  void renegotiate({
    bool useSessionCache = true,
    bool requestClientCertificate = false,
    bool requireClientCertificate = false,
  }) {}
}
