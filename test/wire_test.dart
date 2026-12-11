import 'package:test/test.dart';
import 'package:web_research/src/wire.dart';
import 'package:web_research/web_research.dart';

void main() {
  test('model counts accept integral JavaScript numbers from Dart Wasm', () {
    final context = ResearchContext.fromJson({
      'text': 'hello',
      'selectedUrls': <Object?>[],
      'chars': 5.0,
      'tokens': 1.0,
      'truncated': false,
      'omittedBlocks': 0.0,
      'omittedSources': 0.0,
    });
    expect(context.chars, 5);
    expect(context.tokens, 1);
    final hit = SearchHit.fromJson({
      'url': 'https://example.com',
      'title': 'Title',
      'snippet': 'Evidence',
      'provider': 'fixture',
      'rank': 1.0,
      'score': 0.5,
      'sources': <Object?>[],
    });
    expect(hit.rank, 1);
  });

  test(
    'integer wire conversion never truncates fractions or unsafe doubles',
    () {
      for (final input in <Object?>[
        1.5,
        double.nan,
        double.infinity,
        double.negativeInfinity,
        9007199254740992.0,
        9007199254740992,
        -9007199254740992,
        true,
        '1',
        null,
      ]) {
        expect(() => wireInt(input), throwsA(isA<ResearchException>()));
      }
      expect(wireInt(9007199254740991.0), 9007199254740991);
      expect(wireInt(-12.0), -12);
      expect(wireInt(-9007199254740991), -9007199254740991);
    },
  );

  test('integer wire conversion rejects the 64-bit minimum', () {
    // `abs()` of this value overflows to itself on the VM.
    expect(
      () => wireInt(int.parse('-9223372036854775808')),
      throwsA(isA<ResearchException>()),
    );
  }, testOn: 'vm');
}
