import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:web_research/src/cancellation.dart';
import 'package:web_research/src/config.dart';
import 'package:web_research/src/errors.dart';
import 'package:web_research/src/models.dart';
import 'package:web_research/src/platform/cpu_factory.dart';
import 'package:web_research/src/platform/cpu_pool.dart';

void main() {
  group('bounded CPU scheduling', () {
    test(
      'shares its concurrency cap and starts queued work in order',
      () async {
        final executor = _ControlledExecutor(maxWorkers: 2);
        addTearDown(executor.close);
        final jobs = [
          for (var id = 0; id < 5; id++)
            executor.execute({
              'id': id,
            }, cancellationToken: CancellationToken()),
        ];
        expect(executor.started, [0, 1]);
        expect(executor.peak, 2);
        executor.finish(0);
        await jobs[0];
        expect(executor.started, [0, 1, 2]);
        executor.finish(1);
        await jobs[1];
        executor.finish(2);
        await jobs[2];
        expect(executor.started, [0, 1, 2, 3, 4]);
        executor.finish(3);
        executor.finish(4);
        await Future.wait(jobs);
        expect(executor.peak, 2);
        expect(executor.active, 0);
      },
    );

    test('cancels queued work without ever starting its worker', () async {
      final executor = _ControlledExecutor(maxWorkers: 1);
      addTearDown(executor.close);
      final first = executor.execute({
        'id': 0,
      }, cancellationToken: CancellationToken());
      final token = CancellationToken();
      final queued = executor.execute({'id': 1}, cancellationToken: token);
      final cancelled = expectLater(
        queued,
        throwsA(isA<ResearchCancelledException>()),
      );
      token.cancel();
      await cancelled;
      executor.finish(0);
      await first;
      expect(executor.started, [0]);
      expect(executor.active, 0);
    });

    test(
      'active cancellation releases capacity after worker cleanup',
      () async {
        final executor = _ControlledExecutor(maxWorkers: 1);
        addTearDown(executor.close);
        final token = CancellationToken();
        final first = executor.execute({'id': 0}, cancellationToken: token);
        final second = executor.execute({
          'id': 1,
        }, cancellationToken: CancellationToken());
        final cancelled = expectLater(
          first,
          throwsA(isA<ResearchCancelledException>()),
        );
        token.cancel();
        await cancelled;
        expect(executor.started, [0, 1]);
        expect(executor.peak, 1);
        executor.finish(1);
        await second;
        expect(executor.active, 0);
      },
    );

    test('close cancels active and queued jobs and is idempotent', () async {
      final executor = _ControlledExecutor(maxWorkers: 2);
      final jobs = [
        for (var id = 0; id < 6; id++)
          executor.execute({'id': id}, cancellationToken: CancellationToken()),
      ];
      final checks = [
        for (final job in jobs)
          expectLater(job, throwsA(isA<ResearchCancelledException>())),
      ];
      await executor.close();
      await executor.close();
      await Future.wait(checks);
      expect(executor.started, [0, 1]);
      expect(executor.active, 0);
      await expectLater(
        executor.execute({'id': 7}, cancellationToken: CancellationToken()),
        throwsA(
          isA<ResearchException>().having(
            (error) => error.code,
            'code',
            'engine_closed',
          ),
        ),
      );
    });

    test('bounds pending work instead of growing an unlimited queue', () async {
      final executor = _ControlledExecutor(maxWorkers: 1);
      final jobs = [
        for (var id = 0; id < 65; id++)
          executor.execute({'id': id}, cancellationToken: CancellationToken()),
      ];
      await expectLater(
        executor.execute({'id': 65}, cancellationToken: CancellationToken()),
        throwsA(
          isA<ResearchException>().having(
            (error) => error.code,
            'code',
            'cpu_busy',
          ),
        ),
      );
      final checks = [
        for (final job in jobs)
          expectLater(job, throwsA(isA<ResearchCancelledException>())),
      ];
      await executor.close();
      await Future.wait(checks);
      expect(executor.started, [0]);
    });

    test('an already cancelled token starts no work', () async {
      final executor = _ControlledExecutor(maxWorkers: 1);
      addTearDown(executor.close);
      final token = CancellationToken()..cancel();
      await expectLater(
        executor.execute({'id': 0}, cancellationToken: token),
        throwsA(isA<ResearchCancelledException>()),
      );
      expect(executor.started, isEmpty);
    });
  });

  test(
    'native worker extracts DOM content and returns typed evidence',
    () async {
      final executor = createDefaultCpuExecutor(maxWorkers: 1);
      addTearDown(executor.close);
      final output = await executor.execute({
        'operation': 'extract',
        'body': Uint8List.fromList(
          utf8.encode(
            '<html><head><title>Worker evidence</title></head><body>'
            '<nav>Unwanted navigation</nav><main><h1>Worker evidence</h1>'
            '<p>Background parsing preserves useful evidence.</p></main></body></html>',
          ),
        ),
        'url': 'https://example.com/a',
        'contentType': 'text/html',
        'options': ExtractionOptions().toJson(),
        'fetchedAt': '2026-09-17T00:00:00Z',
      }, cancellationToken: CancellationToken());
      final page = ExtractedPage.fromJson(validateCpuMap(output['page']));
      expect(page.title, 'Worker evidence');
      expect(
        page.markdown,
        contains('Background parsing preserves useful evidence.'),
      );
      expect(page.markdown, isNot(contains('Unwanted navigation')));
      expect(page.url, Uri.parse('https://example.com/a'));
      expect(page.fetchedAt, DateTime.utc(2026, 9, 17));
    },
    testOn: 'vm',
  );

  test(
    'native close waits for spawning isolates and cancels queued jobs',
    () async {
      final executor = createDefaultCpuExecutor(maxWorkers: 2);
      final jobs = [
        for (var index = 0; index < 10; index++)
          executor.execute({
            'operation': 'unknown-test-job',
          }, cancellationToken: CancellationToken()),
      ];
      final checks = [
        for (final job in jobs)
          expectLater(job, throwsA(isA<ResearchCancelledException>())),
      ];
      await executor.close().timeout(const Duration(seconds: 5));
      await Future.wait(checks);
      await executor.close();
    },
    testOn: 'vm',
  );

  group('CPU protocol', () {
    test('accepts typed bytes and validates nested cross-platform values', () {
      final bytes = Uint8List.fromList([0, 1, 255]);
      final value = validateCpuMap({
        'bytes': bytes,
        'nested': [
          null,
          true,
          1,
          0.5,
          {'text': 'evidence'},
        ],
      });
      expect(value['bytes'], bytes);
      expect(value['nested'], [
        null,
        true,
        1,
        0.5,
        {'text': 'evidence'},
      ]);
    });

    test('rejects non-string keys, custom objects and non-finite numbers', () {
      for (final value in <Object?>[
        {1: 'wrong key'},
        {'object': Object()},
        {'number': double.nan},
        {'number': double.infinity},
        ['not a root map'],
      ]) {
        expect(() => validateCpuMap(value), throwsA(isA<ResearchException>()));
      }
    });

    test('rejects cyclic messages before spawning a worker', () {
      final cycle = <String, Object?>{};
      cycle['self'] = cycle;
      expect(() => validateCpuMap(cycle), throwsA(isA<ResearchException>()));
    });

    test('propagates typed worker errors without runtime casting', () {
      expect(
        () => decodeCpuReply({
          'ok': false,
          'code': 'html_depth',
          'message': 'Too deep.',
        }),
        throwsA(
          isA<ResearchException>().having(
            (error) => error.code,
            'code',
            'html_depth',
          ),
        ),
      );
      expect(
        () => decodeCpuReply({'ok': true, 'result': 1}),
        throwsA(isA<ResearchException>()),
      );
      expect(
        () => decodeCpuReply({'ok': 'true'}),
        throwsA(isA<ResearchException>()),
      );
    });
  });

  test(
    'native canceled spawn exits and leaves the executor reusable',
    () async {
      final executor = createDefaultCpuExecutor(maxWorkers: 1);
      addTearDown(executor.close);
      final token = CancellationToken();
      final first = executor.execute({
        'op': 'unknown-test-job',
      }, cancellationToken: token);
      final cancelled = expectLater(
        first,
        throwsA(isA<ResearchCancelledException>()),
      );
      token.cancel();
      await cancelled.timeout(const Duration(seconds: 5));
      await expectLater(
        executor.execute({
          'op': 'unknown-test-job',
        }, cancellationToken: CancellationToken()),
        throwsA(isA<ResearchException>()),
      ).timeout(const Duration(seconds: 5));
      await executor.close();
    },
    testOn: 'vm',
  );
}

final class _ControlledExecutor extends BoundedCpuExecutor {
  _ControlledExecutor({required super.maxWorkers});

  final started = <int>[];
  final _gates = <int, Completer<Map<String, Object?>>>{};
  int active = 0;
  int peak = 0;

  void finish(int id) {
    final gate = _gates[id];
    if (gate == null) throw StateError('Worker $id has not started.');
    gate.complete({'id': id});
  }

  @override
  Future<Map<String, Object?>> runWorker(
    Map<String, Object?> job,
    CancellationToken cancellationToken,
  ) async {
    final id = switch (job['id']) {
      final int value => value,
      _ => throw StateError('Test worker requires an integer ID.'),
    };
    started.add(id);
    active++;
    if (active > peak) peak = active;
    final gate = Completer<Map<String, Object?>>();
    _gates[id] = gate;
    final registration = cancellationToken.onCancel(() {
      if (!gate.isCompleted) gate.completeError(ResearchCancelledException());
    });
    try {
      return await gate.future;
    } finally {
      registration.dispose();
      _gates.remove(id);
      active--;
    }
  }
}
