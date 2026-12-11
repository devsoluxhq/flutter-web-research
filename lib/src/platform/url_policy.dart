import '../errors.dart';

/// Validates a public HTTP(S) destination before any request is started.
///
/// Native transports additionally validate DNS answers at socket creation.
/// A browser cannot perform that second check; browser networking is therefore
/// an explicit, weaker policy selected by the host application.
void validatePublicUri(Uri uri, {bool allowPrivateNetworks = false}) {
  if ((uri.scheme != 'http' && uri.scheme != 'https') ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.toString().length > 8192 ||
      uri.userInfo.isNotEmpty ||
      uri.authority.contains('@') ||
      !_validPort(uri)) {
    throw const ResearchException(
      'network_policy',
      'Only absolute HTTP(S) URLs without credentials are permitted.',
    );
  }
  var host = uri.host.toLowerCase();
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  if (host.contains('%') || host.contains('\\')) {
    throw const ResearchException(
      'network_policy',
      'Scoped or ambiguously encoded network addresses are rejected.',
    );
  }
  if (host.endsWith('.')) host = host.substring(0, host.length - 1);
  final bytes = _literalAddress(host);
  if (bytes != null) {
    if (!allowPrivateNetworks && !isPublicAddressBytes(bytes)) {
      throw const ResearchException(
        'network_policy',
        'Private, loopback, or special-use IP address rejected.',
      );
    }
    return;
  }
  // WHATWG browsers accept shortened, integer, octal, and hexadecimal IPv4
  // spellings. Reject ambiguous numeric hosts instead of interpreting them
  // differently from the native resolver.
  final lastLabel = host.split('.').last;
  if (lastLabel.isEmpty ||
      int.tryParse(lastLabel) != null ||
      lastLabel.startsWith('0x') ||
      host.contains(':')) {
    throw const ResearchException(
      'network_policy',
      'Ambiguous numeric network address rejected.',
    );
  }
  if (!allowPrivateNetworks &&
      (host == 'localhost' ||
          host.endsWith('.localhost') ||
          host.endsWith('.local') ||
          host.endsWith('.internal') ||
          host.endsWith('.home') ||
          host.endsWith('.onion') ||
          !host.contains('.'))) {
    throw const ResearchException(
      'network_policy',
      'Local and special-use host names are rejected.',
    );
  }
}

/// Whether the effective port is 1–65535. The port getter throws for numbers
/// beyond the integer range instead of returning them.
bool _validPort(Uri uri) {
  try {
    return uri.port >= 1 && uri.port <= 65535;
  } on FormatException {
    return false;
  }
}

List<int>? _literalAddress(String host) {
  if (host.contains(':')) {
    try {
      return Uri.parseIPv6Address(host);
    } on FormatException {
      return null;
    }
  }
  final components = host.split('.');
  if (components.length != 4) return null;
  final result = <int>[];
  for (final component in components) {
    if (component.isEmpty ||
        (component.length > 1 && component.startsWith('0')) ||
        component.codeUnits.any((unit) => unit < 48 || unit > 57)) {
      return null;
    }
    final value = int.tryParse(component);
    if (value == null || value > 255) return null;
    result.add(value);
  }
  return result;
}

/// Whether the raw 4-byte or 16-byte address is permitted by the public policy.
///
/// This intentionally uses a conservative subset of global IPv6 unicast:
/// transition/tunneling, documentation, protocol-assignment and reserved ranges
/// are excluded, even where a special-purpose exception is globally reachable.
bool isPublicAddressBytes(List<int> bytes) {
  if (bytes.any((value) => value < 0 || value > 255)) return false;
  if (bytes.length == 4) {
    final a = bytes[0];
    final b = bytes[1];
    final c = bytes[2];
    if (a == 0 || a == 10 || a == 127 || a >= 224) return false;
    if (a == 100 && b >= 64 && b <= 127) return false;
    if (a == 169 && b == 254) return false;
    if (a == 172 && b >= 16 && b <= 31) return false;
    if (a == 192 && b == 168) return false;
    if (a == 192 && b == 0 && (c == 0 || c == 2)) return false;
    if (a == 192 && b == 88 && c == 99) return false;
    if (a == 198 && (b == 18 || b == 19)) return false;
    if (a == 198 && b == 51 && c == 100) return false;
    if (a == 203 && b == 0 && c == 113) return false;
    return true;
  }
  if (bytes.length != 16) return false;
  final mapped =
      bytes.take(10).every((byte) => byte == 0) &&
      bytes[10] == 255 &&
      bytes[11] == 255;
  if (mapped) return isPublicAddressBytes(bytes.sublist(12));
  if ((bytes[0] & 0xe0) != 0x20) return false; // 2000::/3 only.
  if (bytes[0] == 0x20 && bytes[1] == 0x01) {
    if (bytes[2] <= 1) return false; // 2001::/23 special-purpose.
    if (bytes[2] == 0x0d && bytes[3] == 0xb8) return false;
  }
  if (bytes[0] == 0x20 && bytes[1] == 0x02) return false; // 6to4.
  if (bytes[0] == 0x3f && bytes[1] == 0xff && bytes[2] < 0x10) {
    return false; // 3fff::/20 documentation.
  }
  return true;
}
