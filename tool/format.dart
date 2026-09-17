/// Format maintained source while preserving the recorded upstream data files.
library;

import 'dart:io';

Future<void> main(List<String> arguments) async {
  if (arguments.any((argument) => argument != '--check')) {
    stderr.writeln('Usage: dart run tool/format.dart [--check]');
    exitCode = 64;
    return;
  }

  final paths = <String>[];
  for (final root in ['lib', 'test', 'tool', 'example']) {
    await for (final entity in Directory(
      root,
    ).list(recursive: true, followLinks: false)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll('\\', '/');
      if (path.startsWith('lib/src/tokenizer/ranks/') ||
          path
              .split('/')
              .any((part) => part == '.dart_tool' || part == 'build')) {
        continue;
      }
      paths.add(entity.path);
    }
  }
  paths.sort();
  final result = await Process.run(Platform.resolvedExecutable, [
    'format',
    if (arguments.contains('--check')) ...[
      '--output=none',
      '--set-exit-if-changed',
    ],
    ...paths,
  ]);
  stdout.write(result.stdout);
  stderr.write(result.stderr);
  exitCode = result.exitCode;
}
