export 'cpu_stub.dart'
    if (dart.library.io) 'cpu_native.dart'
    if (dart.library.js_interop) 'cpu_web.dart';
