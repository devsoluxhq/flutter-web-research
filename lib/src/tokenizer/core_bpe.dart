import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'common/byte_array.dart';
import 'common/utils.dart' as util;
import 'error/tiktoken_error.dart';

/// BPE tokeniser
///
/// Read more on [Wikipedia](https://en.wikipedia.org/wiki/Byte_pair_encoding)
class CoreBPE {
  const CoreBPE._internal({
    required this.encoder,
    required this.specialTokensEncoder,
    required this.decoder,
    required this.specialTokensDecoder,
    required this.regex,
    required this.sortedTokenBytes,
  });

  final HashMap<ByteArray, int> encoder;
  final HashMap<String, int> specialTokensEncoder;

  final HashMap<int, ByteArray> decoder;
  final HashMap<int, ByteArray> specialTokensDecoder;
  final RegExp regex;
  final List<ByteArray> sortedTokenBytes;

  factory CoreBPE.create(
    Map<ByteArray, int> encoder,
    Map<String, int> specialTokensEncoder,
    String pattern,
  ) {
    final regex = RegExp(pattern, unicode: true);

    final decoder = HashMap.of(encoder.map((k, v) => MapEntry(v, k.clone())));
    assert(encoder.length == decoder.length);

    final specialTokensDecoder = HashMap.of(
      specialTokensEncoder.map(
        (k, v) => MapEntry(v, ByteArray.fromList(utf8.encode(k))),
      ),
    );

    final sortedTokenBytes = encoder.keys.toList();

    sortedTokenBytes.sort((a, b) => a.length.compareTo(b.length));

    return CoreBPE._internal(
      encoder: HashMap.from(encoder),
      specialTokensEncoder: HashMap.from(specialTokensEncoder),
      decoder: decoder,
      specialTokensDecoder: specialTokensDecoder,
      regex: regex,
      sortedTokenBytes: sortListOfUint8List(
        sortedTokenBytes,
      ) /*  sortedTokenBytes */,
    );
  }

  int encodeSingleToken(ByteArray bytes) {
    final token = encoder[bytes];
    if (token != null) return token;
    String? text;
    try {
      text = bytes.asString();
    } on FormatException {
      // Arbitrary bytes need not be UTF-8; they cannot match a special string.
    }
    final specialToken = specialTokensEncoder[text];
    if (specialToken != null) return specialToken;

    throw TiktokenError("Error encoding single token: ${bytes.bytes}");
  }

  Uint32List encodeOrdinaryNative(String text) {
    final tokens = <int>[];

    var covered = 0;
    for (final match in regex.allMatches(text)) {
      _requireContiguousMatch(match, covered);
      covered = match.end;
      final piece = ByteArray.fromString(
        text.substring(match.start, match.end),
      );
      final token = encoder[piece];
      if (token != null) {
        tokens.add(token);
        continue;
      }
      tokens.addAll(util.bytePairEncode(piece, encoder));
    }
    if (covered != text.length) {
      throw TiktokenError('The token pattern does not cover all input.');
    }

    return Uint32List.fromList(tokens);
  }

  (Uint32List, int) encodeNative(String text, Set<String> allowedSpecial) {
    final tokens = <int>[];
    // Scan only registered, allowed markers. Filtering after a regex match can
    // skip an allowed marker that overlaps an earlier unallowed marker.
    final allowedMarkers =
        specialTokensEncoder.keys.where(allowedSpecial.contains).toList()
          ..sort((a, b) => b.length.compareTo(a.length));
    final allowedRegex = allowedMarkers.isEmpty
        ? null
        : RegExp(allowedMarkers.map(RegExp.escape).join('|'), unicode: true);

    var start = 0;
    var lastPieceTokenLen = 0;

    while (true) {
      // Match against the original string so all offsets remain absolute.
      // Version 1.2.1 mixed substring-relative offsets after an unallowed
      // special marker, which could skip text or repeatedly scan that marker.
      final nextSpecial = allowedRegex?.allMatches(text, start).firstOrNull;
      final end = nextSpecial?.start ?? text.length;
      final ordinaryText = text.substring(start, end);
      var covered = 0;
      for (final match in regex.allMatches(ordinaryText)) {
        _requireContiguousMatch(match, covered);
        covered = match.end;
        final piece = ByteArray.fromString(
          ordinaryText.substring(match.start, match.end),
        );
        final token = encoder[piece];
        if (token != null) {
          lastPieceTokenLen = 1;
          tokens.add(token);
        } else {
          final encoded = util.bytePairEncode(piece, encoder);
          lastPieceTokenLen = encoded.length;
          tokens.addAll(encoded);
        }
      }
      if (covered != ordinaryText.length) {
        throw TiktokenError('The token pattern does not cover all input.');
      }
      if (nextSpecial == null) break;
      final special = text.substring(nextSpecial.start, nextSpecial.end);
      final token = specialTokensEncoder[special];
      if (token == null) {
        throw TiktokenError('Unknown special token: $special');
      }
      tokens.add(token);
      start = nextSpecial.end;
      lastPieceTokenLen = 0;
    }

    return (Uint32List.fromList(tokens), lastPieceTokenLen);
  }

  (List<int>, Set<List<int>>) encodeUnstableNative(
    String text,
    Set<String> allowedSpecial,
  ) {
    final result = encodeNative(text, allowedSpecial);
    var tokens = [...result.$1];
    var lastPieceTokenLen = result.$2;

    if (lastPieceTokenLen == 0) return (tokens, {});

    var increasedLastPieceTokenLen = _increaseLastPieceTokenLen(
      tokens,
      lastPieceTokenLen,
    );
    tokens = [...increasedLastPieceTokenLen.$1];
    lastPieceTokenLen = increasedLastPieceTokenLen.$2;

    final unstableBytes = decodeNative(
      tokens.sublist(tokens.length - lastPieceTokenLen),
    );

    tokens.removeRange(tokens.length - lastPieceTokenLen, tokens.length);

    final completions = HashSet<List<int>>(
      equals: util.listEquals,
      hashCode: Object.hashAll,
    );

    if (unstableBytes.isEmpty) return (tokens, completions);

    var point = sortedTokenBytes.partitionPoint((p0) => p0 < unstableBytes);
    while (point < sortedTokenBytes.length &&
        sortedTokenBytes[point].startsWith(unstableBytes)) {
      completions.add([encoder[sortedTokenBytes[point]]!]);
      point++;
    }

    for (int i = 1; i < unstableBytes.length; i++) {
      final prefix = unstableBytes.sublist(0, i);
      final suffix = unstableBytes.sublist(i);

      point = sortedTokenBytes.partitionPoint((p0) => p0 < suffix);

      while (point < sortedTokenBytes.length &&
          sortedTokenBytes[point].startsWith(suffix)) {
        var possibility = [...prefix.bytes, ...sortedTokenBytes[point].bytes];
        late List<int> encoded;
        try {
          encoded = encodeOrdinaryNative(utf8.decode(possibility));
        } catch (_) {
          encoded = util.bytePairEncode(
            ByteArray.fromList(possibility),
            encoder,
          );
        }
        List<int> seq = [];
        int seqLen = 0;
        for (int token in encoded) {
          seq.add(token);
          seqLen += decoder[token]!.length;
          if (seqLen >= unstableBytes.length) {
            break;
          }
        }

        completions.add(seq);
        point++;
      }
    }

    if (unstableBytes.length > 1) {
      final last = decodeLastUtf8(unstableBytes.bytes);

      if (unstableBytes.length - last.$2 > 0 && isWhitespace(last.$1)) {
        final reencoded = util.bytePairEncode(
          unstableBytes.sublist(0, unstableBytes.length - last.$2),
          encoder,
        );
        reencoded.addAll(
          util.bytePairEncode(
            unstableBytes.sublist(unstableBytes.length - last.$2),
            encoder,
          ),
        );
        completions.add(reencoded);
      }
    }

    return (tokens, completions);
  }

  ByteArray decodeNative(List<int> tokens) {
    List<int> ret = [];
    for (var token in tokens) {
      final tokenBytes = decoder[token] ?? specialTokensDecoder[token];
      if (tokenBytes == null) {
        throw TiktokenError("Couldn't decode unknown token '$token'");
      }
      ret.addAll(tokenBytes.bytes);
    }

    return ByteArray.fromList(ret);
  }

  ByteArray decodeSingleTokenBytes(int token) {
    if (decoder.containsKey(token)) {
      return decoder[token]!;
    } else if (specialTokensDecoder.containsKey(token)) {
      return specialTokensDecoder[token]!;
    } else {
      throw TiktokenError(
        "Couldn't decode single token bytes for token '$token'",
      );
    }
  }

  (List<int>, int) _increaseLastPieceTokenLen(
    List<int> tokens,
    int lastPieceTokenLen,
  ) {
    bool tokenIsAllSpace(int token) {
      return decoder[token]?.reversed.bytes.every((b) {
            return [32, 10, 9].contains(b);
          }) ??
          false;
    }

    if (lastPieceTokenLen > 0 &&
        tokenIsAllSpace(tokens[tokens.length - lastPieceTokenLen])) {
      while (lastPieceTokenLen < tokens.length &&
          tokenIsAllSpace(tokens[tokens.length - lastPieceTokenLen - 1])) {
        lastPieceTokenLen += 1;
      }
    }
    assert(lastPieceTokenLen <= tokens.length);

    return (tokens, lastPieceTokenLen);
  }

  List<Uint8List> tokenByteValues() {
    return sortedTokenBytes.map((e) => e.clone().bytes).toList();
  }
}

const _whitespaces = {
  ' ',
  '\n',
  '\t',
  '\r',
  '\f',
  '\v',
  '\u00a0',
  '\u1680',
  '\u2000',
  '\u200a',
  '\u2028',
  '\u2029',
  '\u202f',
  '\u205f',
  '\u3000',
  '\ufeff',
};

bool isWhitespace(String? c) => c != null && _whitespaces.contains(c);

/// UTF-8 decode a single Unicode scalar value from the end of a slice.
(String?, int) decodeLastUtf8(List<int> slice) {
  if (slice.isEmpty) return (null, 0);

  int i = slice.length - 1;
  while (i >= 0 && (slice[i] & 0xC0) == 0x80) {
    i--;
  }

  if (i < 0) return (null, slice.length);

  int b = slice[i];
  int n = slice.length - i;

  if ((b & 0x80) == 0) {
    // ASCII character.
    return (String.fromCharCode(b), n);
  } else if ((b & 0xE0) == 0xC0 && n >= 2) {
    // 2-byte sequence.
    int c = ((b & 0x1F) << 6) | (slice[i + 1] & 0x3F);

    return (String.fromCharCode(c), n);
  } else if ((b & 0xF0) == 0xE0 && n >= 3) {
    // 3-byte sequence.
    int c =
        ((b & 0x0F) << 12) |
        ((slice[i + 1] & 0x3F) << 6) |
        (slice[i + 2] & 0x3F);
    if (c >= 0x0800 && c <= 0xD7FF || c >= 0xE000 && c <= 0xFFFF) {
      return (String.fromCharCode(c), n);
    }
  } else if ((b & 0xF8) == 0xF0 && n >= 4) {
    // 4-byte sequence.
    int c =
        ((b & 0x07) << 18) |
        ((slice[i + 1] & 0x3F) << 12) |
        ((slice[i + 2] & 0x3F) << 6) |
        (slice[i + 3] & 0x3F);
    if (c >= 0x10000 && c <= 0x10FFFF) {
      return (String.fromCharCode(c), n);
    }
  }

  // Invalid sequence.
  return (null, slice.length - i);
}

void _requireContiguousMatch(Match match, int covered) {
  if (match.start != covered || match.end <= match.start) {
    throw TiktokenError(
      'The token pattern must cover every input character without empty matches.',
    );
  }
}
