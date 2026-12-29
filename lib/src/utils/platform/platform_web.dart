/// Browser counterpart of `dart:io`'s `Platform`.
///
/// Every `isX` getter is false, even in a browser running on that system: they
/// guard native code (method channels, directories, plugins) which doesn't
/// exist on the web. Use `PlatformExt` to choose a layout.
abstract final class Platform {
  static const bool isAndroid = false;
  static const bool isIOS = false;
  static const bool isLinux = false;
  static const bool isMacOS = false;
  static const bool isWindows = false;
  static const bool isFuchsia = false;

  static const String operatingSystem = 'web';
  static const String operatingSystemVersion = '';
  static const String pathSeparator = '/';
  static const Map<String, String> environment = {};
}
