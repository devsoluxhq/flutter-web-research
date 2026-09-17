import 'dart:async';
import 'dart:io';

import 'package:web_research/web_research.dart';

Future<void> main() async {
  final engine = ResearchEngine.builder().build();
  final operation = engine.startResearchUrls('Dart cancellation', [
    Uri.parse('https://dart.dev/language/isolates'),
  ]);
  final cancellation = Timer(
    const Duration(milliseconds: 100),
    () => operation.cancel('The example cancelled its active operation'),
  );
  try {
    final report = await operation.result;
    stdout.writeln(report.context.text);
  } on ResearchCancelledException {
    stdout.writeln('Research cancelled and owned resources released.');
  } on ResearchException catch (error) {
    stderr.writeln('${error.code}: ${error.message}');
    exitCode = 1;
  } finally {
    cancellation.cancel();
    await engine.close();
  }
}
