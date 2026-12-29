/// Browser replacements for what native builds get from the OS.
///
/// Call these only behind `kIsWeb`: the native variant exists so shared code
/// compiles, and throws. The exception is `mediaUrl`, which returns its argument.
library;

export 'package:lolisnatcher/src/services/web/web_support_io.dart'
    if (dart.library.js_interop) 'package:lolisnatcher/src/services/web/web_support_web.dart';
