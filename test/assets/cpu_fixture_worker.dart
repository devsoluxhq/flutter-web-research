// Test-only worker: tokenizer conformance and an observable, running CPU loop.
// None of these extra operations is part of the production dispatcher.
import 'dart:js_interop';

import 'package:web_research/tokenizer.dart';
import 'package:web/web.dart' as web;
import 'package:web_research/src/errors.dart';
import 'package:web_research/src/platform/cpu_pool.dart';
import 'package:web_research/src/wire.dart';

@JS('self')
external web.DedicatedWorkerGlobalScope get _scope;

void main() {
  _scope.onmessage = ((web.MessageEvent event) {
    Map<String, Object?> envelope;
    try {
      final job = validateCpuMap(event.data.dartify());
      final result = switch (job['operation']) {
        'tokenize' => _tokenize(job),
        'integration_regressions' => _integrationRegressions(),
        'spin' => _spin(job),
        'echo' => <String, Object?>{'alive': true},
        _ => throw const ResearchException(
          'invalid_operation',
          'Test operation is unknown.',
        ),
      };
      envelope = {'ok': true, 'result': result};
    } on ResearchException catch (error) {
      envelope = {'ok': false, 'code': error.code, 'message': error.message};
    } on Object catch (error) {
      envelope = {
        'ok': false,
        'code': 'test_worker',
        'message': error.toString(),
      };
    }
    _scope.postMessage(envelope.jsify());
    _scope.close();
  }).toJS;
}

Map<String, Object?> _tokenize(Map<String, Object?> job) {
  final encoding = switch (job['encoding']) {
    'cl100kBase' => TiktokenEncodingType.cl100k_base,
    'o200kBase' => TiktokenEncodingType.o200k_base,
    _ => throw const ResearchException(
      'invalid_encoding',
      'Unknown test encoding.',
    ),
  };
  final tokenizer = Tiktoken.getEncoder(encoding);
  final text = wireString(job['text']);
  final ids = tokenizer.encodeOrdinary(text);
  return {'ids': ids, 'count': ids.length};
}

Map<String, Object?> _integrationRegressions() {
  final checks = <String, Object?>{};
  const repeated = '<|endoftext|><|endoftext|>A<|endoftext|>B';
  const multilingual = 'Grüße 👩🏽‍💻 مرحبا 你好 नमस्ते e\u0301\r\n';
  for (final encoding in TiktokenEncodingType.values) {
    final encoder = Tiktoken.getEncoder(encoding);
    final ignored = encoder.encode(
      repeated,
      disallowedSpecial: const SpecialTokensSet.empty(),
    );
    checks['${encoding.name}.repeatedMarkers'] = _sameTokens(
      ignored,
      encoder.encodeOrdinary(repeated),
    );
    checks['${encoding.name}.unicodeRoundTrip'] =
        encoder.decode(encoder.encodeOrdinary(multilingual)) == multilingual;
    checks['${encoding.name}.unpairedSurrogate'] = _sameTokens(
      encoder.encodeOrdinary('\uD83D'),
      encoder.encodeOrdinary('\uFFFD'),
    );
    var rejectedByDefault = false;
    try {
      encoder.encode('<|endoftext|>');
    } on TiktokenError {
      rejectedByDefault = true;
    }
    checks['${encoding.name}.specialRejectedByDefault'] = rejectedByDefault;
    final allowed = encoder.encode(
      repeated,
      allowedSpecial: const SpecialTokensSet.all(),
    );
    final specialId = encoder.specialTokens['<|endoftext|>'];
    checks['${encoding.name}.explicitSpecialMarkers'] =
        allowed.where((id) => id == specialId).length == 3 &&
        encoder.decode(allowed) == repeated;
    final helloToken = encoder.encodeOrdinary('hello').single;
    final returnedBytes = encoder.decodeSingleTokenBytes(helloToken);
    returnedBytes[0] = 0;
    checks['${encoding.name}.defensiveTokenBytes'] =
        encoder.decode([helloToken]) == 'hello';
    var immutableRanks = false;
    try {
      encoder.mergeableRanks.clear();
    } on UnsupportedError {
      immutableRanks = true;
    }
    checks['${encoding.name}.immutableRanks'] = immutableRanks;
  }

  final cl = Tiktoken.getEncoder(TiktokenEncodingType.cl100k_base);
  const skipped = '<|endoftext|>A<|fim_prefix|>B<|endoftext|>C<|fim_prefix|>D';
  final mixed = cl.encode(
    skipped,
    allowedSpecial: SpecialTokensSet.custom({'<|fim_prefix|>'}),
    disallowedSpecial: const SpecialTokensSet.empty(),
  );
  checks['skippedSpecialOffsets'] =
      mixed.where((id) => id == 100258).length == 2 &&
      !mixed.contains(100257) &&
      cl.decode(mixed) == skipped;

  final custom = TiktokenEncoder(
    name: 'browser_custom_specials',
    patternStr: r'[\s\S]+',
    mergeableRanks: _alphabet(),
    specialTokens: {'all': 256, 'other': 257},
  );
  final customTokens = custom.encode(
    'all other',
    allowedSpecial: SpecialTokensSet.custom({'all'}),
    disallowedSpecial: const SpecialTokensSet.empty(),
  );
  checks['customAllIsNotSentinel'] =
      customTokens.first == 256 &&
      !customTokens.contains(257) &&
      custom.decode(customTokens) == 'all other';

  final overlapping = TiktokenEncoder(
    name: 'browser_overlapping_specials',
    patternStr: r'[\s\S]+',
    mergeableRanks: _alphabet(),
    specialTokens: {'a': 256, 'ab': 257},
  );
  checks['overlappingAllowedSpecial'] = _sameTokens(
    overlapping.encode(
      'ab',
      allowedSpecial: SpecialTokensSet.custom({'ab'}),
      disallowedSpecial: const SpecialTokensSet.empty(),
    ),
    [257],
  );

  final unsigned = TiktokenEncoder(
    name: 'browser_unsigned_rank',
    patternStr: r'[\s\S]+',
    mergeableRanks: {
      ..._alphabet(),
      ByteArray.fromList([97, 98]): 0xfffffffe,
    },
    specialTokens: const {},
  );
  checks['unsignedTokenRank'] = _sameTokens(unsigned.encodeOrdinary('ab'), [
    0xfffffffe,
  ]);
  return {'checks': checks};
}

Map<ByteArray, int> _alphabet() => {
  for (var byte = 0; byte < 256; byte++) ByteArray.fromList([byte]): byte,
};

bool _sameTokens(List<int> first, List<int> second) {
  if (first.length != second.length) return false;
  for (var index = 0; index < first.length; index++) {
    if (first[index] != second[index]) return false;
  }
  return true;
}

Never _spin(Map<String, Object?> job) {
  final progress = web.BroadcastChannel(wireString(job['channel']));
  progress.postMessage('started'.toJS);
  // The parent waits for this start signal before it requests termination.
  while (true) {}
}
