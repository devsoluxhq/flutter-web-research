import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:web_research/tokenizer.dart';

Map<ByteArray, int> _alphabet() => {
  for (var byte = 0; byte < 256; byte++) ByteArray.fromList([byte]): byte,
};

TiktokenEncoder _custom({
  Map<ByteArray, int>? ranks,
  Map<String, int> specialTokens = const {},
  String pattern = r'[\s\S]+',
  int? explicitNVocab,
}) => TiktokenEncoder(
  name: 'test_byte_alphabet',
  patternStr: pattern,
  mergeableRanks: ranks ?? _alphabet(),
  specialTokens: specialTokens,
  explicitNVocab: explicitNVocab,
);

void main() {
  group('integrated tokenizer API', () {
    test(
      'each encoding builds one cached encoder with its vocabulary name',
      () {
        expect(
          Tiktoken.getEncoder(TokenEncoding.cl100kBase).name,
          'cl100k_base',
        );
        expect(Tiktoken.getEncoder(TokenEncoding.o200kBase).name, 'o200k_base');
        for (final encoding in TokenEncoding.values) {
          expect(
            Tiktoken.getEncoder(encoding),
            same(Tiktoken.getEncoder(encoding)),
          );
        }
      },
    );

    test('unknown token IDs produce a deliberate tokenizer error', () {
      final encoder = Tiktoken.getEncoder(TokenEncoding.cl100kBase);
      for (final token in [-1, 100256, 100261, 0x100000000]) {
        expect(() => encoder.decode([token]), throwsA(isA<TiktokenError>()));
        expect(
          () => encoder.decodeSingleTokenBytes(token),
          throwsA(isA<TiktokenError>()),
        );
      }
      expect(() => encoder.encodeSingleToken([256]), throwsArgumentError);
      expect(() => encoder.encodeSingleToken([-1]), throwsArgumentError);
    });

    test('single-token byte output cannot mutate a cached vocabulary', () {
      final encoder = Tiktoken.getEncoder(TokenEncoding.cl100kBase);
      final bytes = encoder.decodeSingleTokenBytes(15339);
      bytes[0] = 0;
      expect(encoder.decode([15339]), 'hello');
      expect(encoder.encodeOrdinary('hello'), [15339]);
      expect(() => encoder.mergeableRanks.clear(), throwsUnsupportedError);
      expect(
        () => encoder.mergeableRanks.keys.first.bytes[0] = 0,
        throwsUnsupportedError,
      );
      expect(() => encoder.specialTokensSet.clear(), throwsUnsupportedError);
      expect(() => encoder.specialTokens.clear(), throwsUnsupportedError);
    });

    test('UTF-8 lossiness is explicit and preserves byte-level decoding', () {
      final encoder = Tiktoken.getEncoder(TokenEncoding.cl100kBase);
      final token = encoder.encodeSingleToken([0xff]);
      expect(encoder.decodeBytes([token]), [0xff]);
      expect(encoder.decode([token]), '\uFFFD');
      expect(
        () => encoder.decode([token], allowMalformed: false),
        throwsFormatException,
      );
    });

    test('Unicode text and unpaired surrogates have defined behavior', () {
      const text = 'Grüße 👩🏽‍💻 مرحبا 你好 नमस्ते e\u0301\r\n';
      for (final encoding in TokenEncoding.values) {
        final encoder = Tiktoken.getEncoder(encoding);
        expect(encoder.decode(encoder.encodeOrdinary(text)), text);
        expect(
          encoder.encodeOrdinary('\uD83D'),
          encoder.encodeOrdinary('\uFFFD'),
        );
      }
    });

    test('encoders return typed token lists', () {
      final encoder = Tiktoken.getEncoder(TokenEncoding.o200kBase);
      final Uint32List tokens = encoder.encode('hello world');
      expect(tokens, [24912, 2375]);
      expect(encoder.decode(tokens), 'hello world');
    });

    test('pieces longer than 64 bytes keep the reference merge order', () {
      // One 102-byte regex piece; vectors produced by the reference algorithm.
      const word =
          'Pneumonoultramicroscopicsilicovolcanoconiosis'
          'antidisestablishmentarianismfloccinaucinihilipilification';
      expect(
        Tiktoken.getEncoder(TokenEncoding.cl100kBase).encodeOrdinary(word),
        [
          47, 818, 372, 263, 11206, 99040, 2823, 2445, 454, 1233, 321, 292, //
          869, 337, 69377, 444, 91260, 519, 85342, 34500, 479, 8997, 2191, //
          90906, 641, 2259, 1791, 6729, 76423, 575, 321, 2461,
        ],
      );
      expect(
        Tiktoken.getEncoder(TokenEncoding.o200kBase).encodeOrdinary(word),
        [
          47, 611, 394, 263, 9826, 371, 26169, 2199, 47750, 1541, 112176, //
          47186, 6929, 29452, 2453, 56111, 129901, 376, 160388, 21203, 2367, //
          1836, 16533, 258, 11816, 2363, 38241, 488, 311, 3166,
        ],
      );
    });

    test('a long single-script run is not quadratic in its length', () {
      final text = '的' * 30000;
      for (final encoding in TokenEncoding.values) {
        final encoder = Tiktoken.getEncoder(encoding);
        final stopwatch = Stopwatch()..start();
        final tokens = encoder.encodeOrdinary(text);
        expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
        expect(encoder.decode(tokens), text);
      }
    });
  });

  group('special token scanning regressions', () {
    test('repeated ordinary markers terminate and match encodeOrdinary', () {
      const text = '<|endoftext|><|endoftext|>A<|endoftext|>B';
      for (final encoding in TokenEncoding.values) {
        final encoder = Tiktoken.getEncoder(encoding);
        expect(
          encoder.encode(
            text,
            disallowedSpecial: const SpecialTokensSet.empty(),
          ),
          encoder.encodeOrdinary(text),
        );
      }
    });

    test('allowed markers after skipped markers use absolute offsets', () {
      final encoder = Tiktoken.getEncoder(TokenEncoding.cl100kBase);
      const text =
          '<|endoftext|>A<|fim_prefix|>B<|endoftext|>'
          'C<|fim_prefix|>D';
      final tokens = encoder.encode(
        text,
        allowedSpecial: SpecialTokensSet.custom({'<|fim_prefix|>'}),
        disallowedSpecial: const SpecialTokensSet.empty(),
      );
      expect(tokens.where((token) => token == 100258).length, 2);
      expect(tokens, isNot(contains(100257)));
      expect(encoder.decode(tokens), text);
    });

    test('special tokens are rejected by default and accepted explicitly', () {
      for (final encoding in TokenEncoding.values) {
        final encoder = Tiktoken.getEncoder(encoding);
        expect(
          () => encoder.encode('<|endoftext|>'),
          throwsA(isA<TiktokenError>()),
        );
        expect(
          encoder.encode(
            '<|endoftext|><|endoftext|>',
            allowedSpecial: const SpecialTokensSet.all(),
          ),
          [encoder.eotToken, encoder.eotToken],
        );
      }
    });

    test('a custom token named all is distinct from the all sentinel', () {
      final tokens = {'all'};
      final selected = SpecialTokensSet.custom(tokens);
      tokens.add('later');
      expect(selected.isAll, isFalse);
      expect(selected.set, {'all'});
      expect(() => selected.set.add('mutated'), throwsUnsupportedError);
      expect(const SpecialTokensSet.all().isAll, isTrue);
      expect(const SpecialTokensSet.empty().isAll, isFalse);
    });

    test('overlapping specials scan only registered allowed markers', () {
      final encoder = _custom(specialTokens: {'a': 256, 'ab': 257});
      final allowed = SpecialTokensSet.custom({'ab', 'unregistered'});
      const disallowed = SpecialTokensSet.empty();
      expect(
        encoder.encode(
          'abab unregistered',
          allowedSpecial: allowed,
          disallowedSpecial: disallowed,
        ),
        [257, 257, ...utf8.encode(' unregistered')],
      );
      final (stable, completions) = encoder.encodeWithUnstable(
        'ab',
        allowedSpecial: allowed,
        disallowedSpecial: disallowed,
      );
      expect(stable, [257]);
      expect(completions, isEmpty);
    });

    test('overlapping allowed markers prefer the longest match', () {
      for (final specials in [
        {'a': 256, 'ab': 257},
        {'ab': 257, 'a': 256},
      ]) {
        final encoder = _custom(specialTokens: specials);
        final tokens = encoder.encode(
          'ababxaba',
          allowedSpecial: const SpecialTokensSet.all(),
        );
        expect(tokens, [257, 257, 120, 257, 256]);
        expect(encoder.decode(tokens), 'ababxaba');
      }
    });

    test('overlapping disallowed markers still fail before scanning', () {
      final encoder = _custom(specialTokens: {'a': 256, 'ab': 257});
      final allowed = SpecialTokensSet.custom({'ab'});
      expect(
        () => encoder.encode('ab', allowedSpecial: allowed),
        throwsA(isA<TiktokenError>()),
      );
      expect(
        () => encoder.encode(
          'ab',
          allowedSpecial: allowed,
          disallowedSpecial: SpecialTokensSet.custom({'a'}),
        ),
        throwsA(isA<TiktokenError>()),
      );
      expect(
        encoder.encode(
          'ab',
          allowedSpecial: allowed,
          disallowedSpecial: const SpecialTokensSet.empty(),
        ),
        [257],
      );
    });

    test('unstable completions preserve the original byte prefix', () {
      final encoder = Tiktoken.getEncoder(TokenEncoding.cl100kBase);
      const text = 'hello fanta';
      final (stable, completions) = encoder.encodeWithUnstable(text);
      final expected = utf8.encode(text);
      expect(completions, isNotEmpty);
      for (final completion in completions) {
        final decoded = encoder.decodeBytes([...stable, ...completion]);
        expect(decoded.take(expected.length), expected);
      }
    });
  });

  group('caller-supplied vocabulary validation', () {
    test('empty special token maps work without empty-match loops', () {
      final encoder = _custom();
      expect(encoder.encode('abc'), [97, 98, 99]);
      expect(encoder.decode([97, 98, 99]), 'abc');
      expect(encoder.encode(''), isEmpty);
    });

    test('vocabulary snapshots cannot be changed by their caller', () {
      final ranks = _alphabet();
      final key = ranks.keys.first;
      final specials = {'<test>': 256};
      final encoder = _custom(ranks: ranks, specialTokens: specials);
      key.bytes[0] = 9;
      ranks.clear();
      specials.clear();
      expect(encoder.encodeOrdinary('\u0000'), [0]);
      expect(
        encoder.encode('<test>', allowedSpecial: const SpecialTokensSet.all()),
        [256],
      );
    });

    test('invalid vocabularies are rejected before processing', () {
      expect(() => _custom(ranks: {}), throwsArgumentError);
      expect(() => _custom(specialTokens: {'': 256}), throwsArgumentError);
      expect(() => _custom(specialTokens: {'x': 0}), throwsArgumentError);
      expect(() => _custom(specialTokens: {'x': -1}), throwsArgumentError);
      expect(
        () => _custom(specialTokens: {'x': 0x100000000}),
        throwsArgumentError,
      );
      expect(() => _custom(explicitNVocab: 255), throwsArgumentError);
      expect(_custom(explicitNVocab: 256).maxTokenValue, 255);
    });

    test('custom split patterns cannot silently discard input', () {
      final lettersOnly = _custom(pattern: r'[a-z]+');
      expect(
        () => lettersOnly.encodeOrdinary('a1b'),
        throwsA(isA<TiktokenError>()),
      );
      expect(() => lettersOnly.encode('a1b'), throwsA(isA<TiktokenError>()));
      expect(
        () => _custom(pattern: r'').encode('abc'),
        throwsA(isA<TiktokenError>()),
      );
    });

    test('high unsigned token IDs retain BPE merge priority', () {
      final ranks = _alphabet()..[ByteArray.fromString('aa')] = 0x80000000;
      final encoder = _custom(ranks: ranks);
      expect(encoder.encodeOrdinary('aaa'), [0x80000000, 97]);
      expect(encoder.decode([0x80000000, 97]), 'aaa');
    });
  });
}
