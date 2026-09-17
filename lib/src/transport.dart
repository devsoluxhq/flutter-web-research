import 'dart:typed_data';

import 'cancellation.dart';

export 'platform/transport_factory.dart' show createDefaultTransport;

/// One bounded HTTP exchange, including any permitted redirects.
final class TransportRequest {
  TransportRequest({
    required this.url,
    this.method = 'GET',
    Map<String, String> headers = const {},
    List<int>? body,
    this.timeout = const Duration(seconds: 20),
    this.maxBytes = 2 * 1024 * 1024,
    this.maxRedirects = 5,
  }) : headers = Map.unmodifiable(headers),
       body = body == null ? null : List.unmodifiable(body);
  final Uri url;
  final String method;
  final Map<String, String> headers;
  final List<int>? body;
  final Duration timeout;
  final int maxBytes;
  final int maxRedirects;
}

final class TransportResponse {
  TransportResponse({
    required this.url,
    required this.status,
    required Map<String, String> headers,
    required List<int> body,
  }) : headers = Map.unmodifiable(
         headers.map((name, value) => MapEntry(name.toLowerCase(), value)),
       ),
       body = _immutableBytes(body);
  final Uri url;
  final int status;
  final Map<String, String> headers;
  final Uint8List body;
}

/// A transport owns per-request cancellation, streamed byte limits, and security.
abstract interface class ResearchTransport {
  Future<TransportResponse> send(
    TransportRequest request, {
    required CancellationToken cancellationToken,
  });
  Future<void> close();
}

Uint8List _immutableBytes(List<int> bytes) {
  if (bytes is! Uint8List && bytes.any((byte) => byte < 0 || byte > 255)) {
    throw ArgumentError('Transport response contains an invalid byte');
  }
  return Uint8List.fromList(bytes).asUnmodifiableView();
}
