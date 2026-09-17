import 'dart:io';
import 'dart:isolate';

/// Copies the package's matching, compiled CPU worker into this Web app.
Future<void> main() async {
  final libraryUri = await Isolate.resolvePackageUri(
    Uri.parse('package:web_research/web_research.dart'),
  );
  if (libraryUri == null) {
    throw StateError('Run flutter pub get before copying the worker.');
  }
  final source = File.fromUri(
    libraryUri.resolve('../web/web_research_worker.js'),
  );
  final destination = File.fromUri(
    Platform.script.resolve('../web/web_research_worker.js'),
  );
  await destination.parent.create(recursive: true);
  await source.copy(destination.path);
  stdout.writeln('Copied the matching web_research CPU worker.');
}
