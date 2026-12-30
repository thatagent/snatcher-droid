import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Contract between the web build and the request gateway (`tool/web_server.dart`).
///
/// Browsers block cross-origin requests to sites which don't opt in and never
/// let pages set `User-Agent`, `Referer` or `Cookie`. The gateway performs the
/// request instead, so anything the browser would drop travels in `x-losn-*`
/// headers. Pure Dart: used by the app, by the server and by tests.
abstract final class GatewayProtocol {
  static const String name = 'losn-web-gateway';
  static const int version = 1;

  /// Path of the gateway, relative to the page.
  static const String path = 'proxy';

  static const String urlParam = 'url';

  /// Same content as [headersHeader], for `<img>`/`<video>` which can't send headers.
  static const String headersParam = 'h';

  /// See [sign].
  static const String signatureParam = 's';

  /// Request: headers for the upstream request.
  static const String headersHeader = 'x-losn-headers';

  /// Request: [redirectManual] returns 3xx responses instead of following them.
  static const String redirectHeader = 'x-losn-redirect';
  static const String redirectManual = 'manual';

  /// Response: upstream `Set-Cookie` values.
  static const String setCookieHeader = 'x-losn-set-cookie';

  /// Response: URL of the final response, after redirects.
  static const String finalUrlHeader = 'x-losn-final-url';

  /// Response: the error comes from the gateway, not from upstream.
  static const String errorHeader = 'x-losn-error';

  static String encodeHeaders(Map<String, String> headers) => _encode(headers);

  /// Throws a [FormatException] if [value] isn't an encoded map of strings.
  static Map<String, String> decodeHeaders(String value) {
    final decoded = _decode(value);
    if (decoded is! Map || !decoded.values.every((v) => v is String)) {
      throw const FormatException('Expected a map of strings');
    }
    return decoded.cast<String, String>();
  }

  static String encodeList(List<String> values) => _encode(values);

  static List<String> decodeList(String value) {
    final decoded = _decode(value);
    if (decoded is! List) throw const FormatException('Expected a list');
    return [for (final item in decoded) '$item'];
  }

  /// Proves that the page created a URL, so that it can be requested without its
  /// cookies. Browser extensions often load images again by themselves, and in
  /// Safari their requests look like the ones of another site.
  static String sign(String key, String target, String? encodedHeaders) {
    final digest = Hmac(sha256, utf8.encode(key)).convert(utf8.encode('$target\n${encodedHeaders ?? ''}'));
    return base64Url.encode(digest.bytes.sublist(0, 18));
  }

  /// URL for elements and extensions, see [sign].
  static Uri buildMediaUri(Uri gateway, Uri target, {Map<String, String> headers = const {}, String? key}) {
    final uri = buildUri(gateway, target, headers: headers);
    // Some extensions only look for known file types at the end of the path
    final name = target.pathSegments.lastOrNull ?? '';
    return uri.replace(
      pathSegments: [...uri.pathSegments, if (_mediaName.hasMatch(name)) name],
      queryParameters: {
        ...uri.queryParameters,
        if (key != null) signatureParam: sign(key, '$target', uri.queryParameters[headersParam]),
      },
    );
  }

  static final RegExp _mediaName = RegExp(
    r'^[\w.-]+\.(jpe?g|png|gif|webp|avif|mp4|webm|m4v|mov)$',
    caseSensitive: false,
  );

  /// URL which makes [gateway] request [target].
  static Uri buildUri(Uri gateway, Uri target, {Map<String, String> headers = const {}}) {
    return gateway.replace(
      queryParameters: {
        ...gateway.queryParameters,
        urlParam: '$target',
        if (headers.isNotEmpty) headersParam: encodeHeaders(headers),
      },
    );
  }

  // Header values are limited to latin1 and base64 padding would need escaping
  // in query params.
  static String _encode(Object value) => base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');

  static dynamic _decode(String value) => jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(value))));
}
