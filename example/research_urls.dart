import 'dart:io';

import 'package:web_research/web_research.dart';

Future<void> main(List<String> arguments) async {
  final urls = arguments.isEmpty
      ? [Uri.parse('https://dart.dev/language/isolates')]
      : arguments.map(Uri.parse).toList(growable: false);
  final engine = ResearchEngine.builder().build();
  try {
    final report = await engine.researchUrls('Dart isolates concurrency', urls);
    stdout.writeln(report.context.text);
    for (final failure in report.failures) {
      stderr.writeln('${failure.stage}: ${failure.url} — ${failure.message}');
    }
    stdout.writeln(
      'Context: ${report.context.chars} characters; '
      '${report.context.selectedUrls.length} sources.',
    );
  } on ResearchException catch (error) {
    stderr.writeln('${error.code}: ${error.message}');
    exitCode = 1;
  } finally {
    await engine.close();
  }
}
