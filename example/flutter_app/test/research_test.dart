import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web_research/web_research.dart';
import 'package:web_research_flutter_compatibility/fixture.dart';

void main() {
  for (final encoding in TokenEncoding.values) {
    test('real background research respects ${encoding.name} budget', () async {
      final transport = FixtureTransport();
      final engine = createFixtureEngine(
        encoding: encoding,
        transport: transport,
      );
      try {
        final report = await runFixture(engine);
        expect(report.sources, hasLength(1));
        expect(report.failures, isEmpty);
        expect(report.context.text, contains('Flutter background research'));
        expect(report.context.text, isNot(contains('cookie banner')));
        expect(report.context.text, contains('京都'));
        expect(report.context.tokens, inInclusiveRange(1, 256));
        expect(report.context.chars, lessThanOrEqualTo(4000));
      } finally {
        await engine.close();
      }
      expect(transport.closed, isTrue);
    });
  }

  test('explicit cancellation is preserved in a Flutter runtime', () async {
    final engine = createFixtureEngine();
    final token = CancellationToken()..cancel('Widget was disposed');
    try {
      await expectLater(
        engine.researchUrls('Flutter background research', [
          Uri.parse('https://example.com/evidence'),
        ], cancellationToken: token),
        throwsA(isA<ResearchCancelledException>()),
      );
    } finally {
      await engine.close();
    }
  });

  testWidgets('report produced by an isolate renders in a Flutter widget', (
    tester,
  ) async {
    ResearchReport? report;
    await tester.runAsync(() async {
      final engine = createFixtureEngine();
      try {
        report = await runFixture(engine);
      } finally {
        await engine.close();
      }
    });
    final context = report?.context.text;
    expect(context, isNotNull);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: Text(context ?? 'Missing report'))),
    );
    expect(find.textContaining('Flutter background research'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
