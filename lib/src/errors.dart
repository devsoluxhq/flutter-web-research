/// A typed failure with a stable machine-readable category and safe message.
class ResearchException implements Exception {
  const ResearchException(this.code, this.message);
  final String code;
  final String message;
  @override
  String toString() => 'ResearchException($code): $message';
}

/// Explicit cancellation of an operation or disposal of its owning engine.
final class ResearchCancelledException extends ResearchException {
  const ResearchCancelledException([String message = 'Research cancelled'])
    : super('cancelled', message);
}
