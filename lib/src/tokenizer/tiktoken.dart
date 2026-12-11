import '../config.dart' show TokenEncoding;
import 'core_bpe_constructor.dart';
import 'tiktoken_encoder.dart';

export 'common/special_tokens_set.dart';
export 'tiktoken_encoder.dart';

/// Cached Tiktoken byte-pair encoders for the bundled vocabularies.
///
/// Example:
///
/// ```dart
/// final encoder = Tiktoken.getEncoder(TokenEncoding.o200kBase);
/// final tokens = encoder.encodeOrdinary('hello world');
/// assert(encoder.decode(tokens) == 'hello world');
/// ```
///
/// Encoders are built lazily, once per Dart isolate, and contain only data.
abstract final class Tiktoken {
  static final _cache = <TokenEncoding, TiktokenEncoder>{};

  /// Returns the encoder for [encoding], building it on first use.
  static TiktokenEncoder getEncoder(TokenEncoding encoding) =>
      _cache[encoding] ??= _build(switch (encoding) {
        TokenEncoding.cl100kBase => CoreBPEConstructor.cl100kBase(),
        TokenEncoding.o200kBase => CoreBPEConstructor.o200kBase(),
      });

  static TiktokenEncoder _build(CoreBPEConstructor constructor) =>
      TiktokenEncoder(
        name: constructor.name,
        patternStr: constructor.patternStr,
        mergeableRanks: constructor.mergeableRanks,
        explicitNVocab: constructor.explicitNVocab,
        specialTokens: constructor.specialTokens,
      );
}
