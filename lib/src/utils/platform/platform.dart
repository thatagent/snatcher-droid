/// `dart:io`'s `Platform`, usable in browser builds too.
///
/// `dart:io` compiles for the web, but every `Platform` getter throws there.
/// Import this file (together with `import 'dart:io' hide Platform;` if other
/// `dart:io` types are needed) instead of using `Platform` directly.
library;

export 'package:lolisnatcher/src/utils/platform/platform_io.dart'
    if (dart.library.js_interop) 'package:lolisnatcher/src/utils/platform/platform_web.dart';
