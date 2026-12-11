import 'errors.dart';

Map<String, Object?> wireMap(Object? value, [String label = 'object']) {
  if (value case Map<Object?, Object?> values) {
    final output = <String, Object?>{};
    for (final entry in values.entries) {
      if (entry.key case final String key) {
        output[key] = entry.value;
      } else {
        throw ResearchException(
          'invalid_payload',
          '$label has a non-string key',
        );
      }
    }
    return output;
  }
  throw ResearchException('invalid_payload', 'Expected $label object');
}

List<Object?> wireList(Object? value, [String label = 'list']) {
  if (value case List<Object?> values) return List<Object?>.of(values);
  throw ResearchException('invalid_payload', 'Expected $label list');
}

String wireString(Object? value, [String label = 'string']) {
  if (value case final String text) return text;
  throw ResearchException('invalid_payload', 'Expected $label string');
}

String? wireOptionalString(Object? value, [String label = 'string']) =>
    value == null ? null : wireString(value, label);

/// Largest integer exactly representable on every Dart platform (2^53 - 1).
const _maxSafeInteger = 9007199254740991;

int wireInt(Object? value, [String label = 'integer']) {
  // dart2js treats Infinity and integral values beyond 2^53 as `int`, and
  // dart2wasm's JS dartify yields doubles. Accept only exactly representable
  // integral values in the safe range, identically on every platform.
  if (value case final int number
      when number >= -_maxSafeInteger && number <= _maxSafeInteger) {
    return number;
  }
  if (value case final double number
      when number.isFinite &&
          number >= -_maxSafeInteger &&
          number <= _maxSafeInteger &&
          number == number.truncateToDouble()) {
    return number.toInt();
  }
  throw ResearchException('invalid_payload', 'Expected $label integer');
}

double wireDouble(Object? value, [String label = 'number']) {
  if (value case final num number when number.isFinite) {
    return number.toDouble();
  }
  throw ResearchException('invalid_payload', 'Expected finite $label');
}

bool wireBool(Object? value, [String label = 'boolean']) {
  if (value case final bool flag) return flag;
  throw ResearchException('invalid_payload', 'Expected $label boolean');
}

Uri wireUri(Object? value) {
  final uri = Uri.tryParse(wireString(value, 'URL'));
  if (uri == null || !uri.hasScheme) {
    throw const ResearchException('invalid_payload', 'Expected absolute URL');
  }
  return uri;
}

List<int> wireBytes(Object? value) => [
  for (final item in wireList(value, 'bytes'))
    if (item case final int byte when byte >= 0 && byte <= 255)
      byte
    else
      throw const ResearchException('invalid_payload', 'Invalid byte value'),
];

DateTime? wireDate(Object? value) {
  if (value == null) return null;
  final date = DateTime.tryParse(wireString(value, 'timestamp'));
  if (date == null) {
    throw const ResearchException('invalid_payload', 'Invalid timestamp');
  }
  return date.toUtc();
}
