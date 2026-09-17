import '../cpu.dart';
import '../errors.dart';

CpuExecutor createDefaultCpuExecutor({
  required int maxWorkers,
  Uri? webWorkerUri,
}) => throw ResearchException(
  'unsupported_platform',
  'This platform has neither Dart isolates nor browser Web Workers.',
);
