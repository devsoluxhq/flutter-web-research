import '../tiktoken_encoder.dart';

/// Convenient and type-safe way to represent and manipulate BPE special tokens.
///
/// See [TiktokenEncoder.encode] for more details on usage of special tokens.
class SpecialTokensSet {
  const SpecialTokensSet.empty() : _val = const {}, isAll = false;

  const SpecialTokensSet.all() : _val = const {'all'}, isAll = true;

  SpecialTokensSet.custom(Set<String> tokens)
    : _val = Set.unmodifiable(tokens),
      isAll = false;

  final Set<String> _val;

  /// Whether every registered special token is allowed.
  final bool isAll;

  Set<String> get set => _val;
}
