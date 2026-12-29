import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:dio/dio.dart';

/// Native stub, see `web_support_web.dart` for documentation.
abstract final class WebSupport {
  static const bool hasGateway = false;

  static Future<void> initialize() => throw _unsupported;

  static HttpClientAdapter createHttpClientAdapter() => throw _unsupported;

  static String mediaUrl(String url, [Map<String, String> headers = const {}]) => url;

  static Future<void> flushFiles() => throw _unsupported;

  static void saveFile(Uint8List bytes, String name, {String mimeType = 'application/octet-stream'}) =>
      throw _unsupported;

  static Future<(String name, Uint8List bytes)?> pickFile({String accept = ''}) => throw _unsupported;

  static int get maxTextureSize => throw _unsupported;

  static Future<(List<Uint8List> slices, Size size)> sliceImage(Uint8List bytes, int sliceHeight) => throw _unsupported;

  static void reload() => throw _unsupported;

  static UnsupportedError get _unsupported => UnsupportedError('WebSupport is only available in browser builds');
}
