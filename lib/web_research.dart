/// Pure Dart asynchronous web research for native and browser applications.
///
/// Engine ownership is explicit. CPU processing always runs in owned isolates or
/// an explicitly configured browser Worker. See README.md for Web deployment.
library;

export 'src/cancellation.dart';
export 'src/config.dart';
export 'src/cpu.dart' show CpuExecutor;
export 'src/engine.dart';
export 'src/errors.dart';
export 'src/models.dart';
export 'src/providers.dart';
export 'src/providers/bing.dart';
export 'src/providers/html.dart';
export 'src/providers/serper.dart';
export 'src/transport.dart'
    show ResearchTransport, TransportRequest, TransportResponse;

const String webResearchIdentifier = 'com.devsolux.web-research';
const String webResearchVersion = '0.1.0';
