import '../config.dart';
import '../transport.dart';

ResearchTransport createDefaultTransport(ResearchConfig config) =>
    throw UnsupportedError('No HTTP transport is available on this platform.');
