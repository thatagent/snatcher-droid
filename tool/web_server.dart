import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:lolisnatcher/src/services/web/gateway_protocol.dart';
import 'package:path/path.dart' as p;

const _usage =
    '''
Serves the web build together with the gateway it uses to reach boorus.

Usage: dart run tool/web_server.dart [options]

  --host <address>          Address to listen on (default: 127.0.0.1)
  --port <number>           Port to listen on (default: 8080)
  --dir <path>              Web build to serve (default: build/web)
  --allowed-host <name>     Host name used to open the page, if it's not
                            localhost or an IP address. Repeatable.
  --allowed-origin <url>    Origin allowed to use the gateway if the page is
                            hosted elsewhere. Repeatable.
  --allow-private           Let the gateway reach private network addresses.
                            Always on when listening on a loopback address.
  --help                    Show this help

Environment variables:
  LS_WEB_PASSWORD           Ask for this password before serving anything.
                            Needs at least ${LoginGate.minPasswordLength} characters.
''';

Future<void> main(List<String> args) async {
  final WebServerConfig config;
  try {
    if (args.contains('--help') || args.contains('-h')) {
      stdout.write(_usage);
      return;
    }
    config = WebServerConfig.fromArgs(args, environment: Platform.environment);
  } on FormatException catch (e) {
    stderr
      ..writeln(e.message)
      ..write(_usage);
    exitCode = 64;
    return;
  }

  if (!File(p.join(config.directory, 'index.html')).existsSync()) {
    stderr.writeln('No web build in "${config.directory}". Run "flutter build web --no-web-resources-cdn" first.');
    exitCode = 66;
    return;
  }

  final WebServer server;
  try {
    server = await WebServer.start(config);
  } on SocketException catch (e) {
    stderr.writeln('Failed to listen on ${config.host}:${config.port}: ${e.osError?.message ?? e.message}');
    exitCode = 69;
    return;
  }

  final isAny = server.address == InternetAddress.anyIPv4 || server.address == InternetAddress.anyIPv6;
  final host = switch (server.address) {
    _ when isAny => 'localhost',
    InternetAddress(type: InternetAddressType.IPv6, :final address) => '[$address]',
    InternetAddress(:final address) => address,
  };
  stdout.writeln('LoliSnatcher is available at http://$host:${server.port}/');
  if (isAny) stdout.writeln('Other devices can use the IP address of this computer instead of localhost.');
  if (!server.address.isLoopback && config.password == null) {
    stdout.writeln(
      'Warning: everyone who can reach this address can send requests to the internet through this computer. '
      'Set LS_WEB_PASSWORD before exposing it outside of a trusted network.',
    );
  }

  final signal = Completer<void>();
  for (final source in [ProcessSignal.sigint, if (!Platform.isWindows) ProcessSignal.sigterm]) {
    source.watch().listen((_) {
      if (!signal.isCompleted) signal.complete();
    });
  }
  await signal.future;
  await server.close();
  exit(0);
}

class WebServerConfig {
  const WebServerConfig({
    this.host = '127.0.0.1',
    this.port = 8080,
    this.directory = 'build/web',
    this.allowedHosts = const {},
    this.allowedOrigins = const {},
    this.allowPrivate = false,
    this.password,
  });

  factory WebServerConfig.fromArgs(List<String> args, {Map<String, String> environment = const {}}) {
    var host = '127.0.0.1';
    var port = 8080;
    var directory = 'build/web';
    var allowPrivate = false;
    final allowedHosts = <String>{};
    final allowedOrigins = <String>{};

    for (var i = 0; i < args.length; i++) {
      final separator = args[i].indexOf('=');
      final name = separator < 0 ? args[i] : args[i].substring(0, separator);

      String value() {
        final value = separator >= 0 ? args[i].substring(separator + 1) : (i + 1 < args.length ? args[++i] : '');
        if (value.isEmpty) throw FormatException('Missing value for $name');
        return value;
      }

      switch (name) {
        case '--host':
          host = value();
        case '--port':
          final parsed = int.tryParse(value());
          if (parsed == null || parsed < 0 || parsed > 65535) throw const FormatException('Invalid port');
          port = parsed;
        case '--dir':
          directory = value();
        case '--allowed-host':
          allowedHosts.add(value().toLowerCase());
        case '--allowed-origin':
          final origin = Uri.tryParse(value());
          if (origin == null || !(origin.isScheme('http') || origin.isScheme('https')) || origin.host.isEmpty) {
            throw const FormatException('Invalid origin, expected something like https://example.com');
          }
          allowedOrigins.add(origin.origin);
        case '--allow-private':
          allowPrivate = true;
        default:
          throw FormatException('Unknown option: ${args[i]}');
      }
    }

    // Not an option, because other users of the computer can see those.
    final password = environment['LS_WEB_PASSWORD'] ?? '';
    if (password.isNotEmpty) {
      if (password.length < LoginGate.minPasswordLength) {
        throw const FormatException('LS_WEB_PASSWORD needs at least ${LoginGate.minPasswordLength} characters');
      }
      if (allowedOrigins.isNotEmpty) {
        // The session cookie isn't sent by pages of another origin.
        throw const FormatException('--allowed-origin does not work together with LS_WEB_PASSWORD');
      }
    }
    return WebServerConfig(
      host: host,
      port: port,
      directory: directory,
      allowedHosts: allowedHosts,
      allowedOrigins: allowedOrigins,
      allowPrivate: allowPrivate,
      password: password.isEmpty ? null : password,
    );
  }

  final String host;
  final int port;
  final String directory;
  final Set<String> allowedHosts;
  final Set<String> allowedOrigins;
  final bool allowPrivate;
  final String? password;
}

class WebServer {
  WebServer._(this._config, this._server) {
    final allowPrivate = _config.allowPrivate || _server.address.isLoopback;
    _gateway = Gateway(allowPrivate: allowPrivate);
    _login = switch (_config.password) {
      null => null,
      final password => LoginGate(password),
    };
    _server
      ..autoCompress = true
      ..defaultResponseHeaders.clear()
      ..serverHeader = null;
    _subscription = _server.listen((request) => unawaited(_handle(request)));
  }

  static Future<WebServer> start(WebServerConfig config) async {
    return WebServer._(config, await HttpServer.bind(config.host, config.port));
  }

  final WebServerConfig _config;
  final HttpServer _server;
  late final Gateway _gateway;
  late final _mediaKeys = MediaKeys(_config.password);
  late final LoginGate? _login;
  late final StreamSubscription<HttpRequest> _subscription;

  InternetAddress get address => _server.address;
  int get port => _server.port;

  Future<void> close() async {
    await _subscription.cancel();
    await _server.close(force: true);
    _gateway.close();
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      final login = _login;
      if (login == null && !_isAllowedHost(request.headers.host)) {
        // Otherwise any site could point its domain here and act as this page.
        // It wouldn't have the session cookie, so a password is enough as well.
        return await _sendError(
          response,
          HttpStatus.misdirectedRequest,
          'Unknown host "${request.headers.host}". Start the server with --allowed-host to allow it.',
        );
      }
      const gatewayPath = '/${GatewayProtocol.path}';
      final isGateway = request.uri.path == gatewayPath || request.uri.path.startsWith('$gatewayPath/');
      final isSigned = isGateway && _mediaKeys.isSigned(request);
      if (login != null && !isSigned) {
        if (!isGateway && request.method == 'POST') return await login.submit(request);
        if (!login.isLoggedIn(request)) {
          final isPage = !isGateway && (request.headers.value('accept')?.contains('text/html') ?? false);
          if (isPage) return await login.showForm(response);
          return await _sendError(response, HttpStatus.unauthorized, 'Reload the page to log in again');
        }
      }
      if (isGateway) {
        await _handleGateway(request, isSigned: isSigned);
      } else {
        await _serveFile(request);
      }
    } on GatewayException catch (e) {
      await _sendError(response, e.status, e.message);
    } catch (e, s) {
      // Expected when the browser cancels a download.
      if (e is! SocketException && e is! HttpException) stderr.writeln('Request failed: $e\n$s');
      // Does nothing if a part of the response was already sent.
      await _sendError(response, HttpStatus.badGateway, 'Request failed: ${_describe(e)}');
    }
  }

  bool _isAllowedHost(String? host) {
    if (host == null) return false;
    return host == 'localhost' ||
        InternetAddress.tryParse(host.replaceAll(RegExp(r'^\[|\]$'), '')) != null ||
        _config.allowedHosts.contains(host.toLowerCase());
  }

  Future<void> _handleGateway(HttpRequest request, {required bool isSigned}) async {
    final response = request.response;
    final origin = request.headers.value('origin');
    if (origin != null && _config.allowedOrigins.contains(origin)) {
      response.headers
        ..set(HttpHeaders.accessControlAllowOriginHeader, origin)
        ..set(HttpHeaders.accessControlExposeHeadersHeader, '*')
        ..add(HttpHeaders.varyHeader, 'origin');
      if (request.method == 'OPTIONS') {
        response
          ..statusCode = HttpStatus.noContent
          ..headers.set(HttpHeaders.accessControlAllowMethodsHeader, Gateway.methods.join(', '))
          ..headers.set(
            HttpHeaders.accessControlAllowHeadersHeader,
            '${GatewayProtocol.headersHeader}, ${GatewayProtocol.redirectHeader}, content-type, range',
          )
          ..headers.set(HttpHeaders.accessControlMaxAgeHeader, '86400');
        return response.close();
      }
    } else if (isSigned) {
      // Whoever has the URL can load the image anyway
      response.headers.set(HttpHeaders.accessControlAllowOriginHeader, '*');
    }

    final target = request.uri.queryParameters[GatewayProtocol.urlParam];
    if (target == null) {
      response.headers
        ..contentType = ContentType.json
        ..set(HttpHeaders.cacheControlHeader, 'no-store');
      response.write(
        jsonEncode({'name': GatewayProtocol.name, 'version': GatewayProtocol.version, 'mediaKey': _mediaKeys.current}),
      );
      return response.close();
    }

    // Upstream content must never run or be displayed as a page of this origin.
    final isNavigation = request.headers.value('sec-fetch-mode') == 'navigate';
    if (isNavigation || !isSigned && !_isFromApp(request)) {
      throw const GatewayException(HttpStatus.forbidden, 'Only the web app can use the gateway');
    }
    await _gateway.forward(request, target);
  }

  /// Keeps other sites open in the same browser from using the gateway.
  bool _isFromApp(HttpRequest request) {
    final headers = request.headers;
    final origin = headers.value('origin');
    if (origin != null && _config.allowedOrigins.contains(origin)) return true;

    const destinations = {'', 'empty', 'image', 'video', 'audio'};
    if (!destinations.contains(headers.value('sec-fetch-dest') ?? '')) return false;

    final site = headers.value('sec-fetch-site');
    // 'none' can't come from a site. Besides navigations, which are handled above,
    // browsers send it for extensions which may access this one.
    if (site == 'same-origin' || site == 'none') return true;

    final referer = Uri.tryParse(headers.value('referer') ?? '');
    if (referer != null && referer.hasScheme && _config.allowedOrigins.contains(referer.origin)) return true;
    if (site != null) return false;

    // Browsers omit Sec-Fetch-* outside of https and localhost. Other sites
    // can't send custom headers here without passing a CORS check first.
    if (headers.value(GatewayProtocol.headersHeader) != null) return true;
    return referer != null && referer.hasAuthority && referer.authority == headers.value('host');
  }

  static const _contentTypes = {
    '.bin': 'application/octet-stream',
    '.css': 'text/css; charset=utf-8',
    '.gif': 'image/gif',
    '.html': 'text/html; charset=utf-8',
    '.ico': 'image/x-icon',
    '.jpg': 'image/jpeg',
    '.js': 'text/javascript; charset=utf-8',
    '.json': 'application/json; charset=utf-8',
    '.mjs': 'text/javascript; charset=utf-8',
    '.otf': 'font/otf',
    '.png': 'image/png',
    '.svg': 'image/svg+xml',
    '.ttf': 'font/ttf',
    '.wasm': 'application/wasm',
    '.webp': 'image/webp',
    '.woff': 'font/woff',
    '.woff2': 'font/woff2',
  };

  Future<void> _serveFile(HttpRequest request) async {
    final response = request.response;
    if (request.method != 'GET' && request.method != 'HEAD') {
      response.headers.set(HttpHeaders.allowHeader, 'GET, HEAD');
      return _sendError(response, HttpStatus.methodNotAllowed, 'Method not allowed');
    }

    final root = p.canonicalize(_config.directory);
    final List<String> segments;
    try {
      segments = request.uri.pathSegments.where((s) => s.isNotEmpty).toList();
    } on FormatException {
      return _sendError(response, HttpStatus.badRequest, 'Invalid path');
    }
    final file = File(p.canonicalize(p.joinAll([root, if (segments.isEmpty) 'index.html' else ...segments])));
    final stat = file.statSync();
    if (!p.isWithin(root, file.path) || stat.type != FileSystemEntityType.file) {
      return _sendError(response, HttpStatus.notFound, 'Not found');
    }

    // File names don't change between builds, so browsers have to revalidate.
    final etag =
        _checksum(File('${file.path}.gz')) ??
        '"${stat.modified.millisecondsSinceEpoch.toRadixString(16)}-${stat.size.toRadixString(16)}"';
    response.headers
      ..set(HttpHeaders.etagHeader, 'W/$etag')
      ..set(HttpHeaders.varyHeader, HttpHeaders.acceptEncodingHeader)
      ..set(HttpHeaders.cacheControlHeader, 'no-cache')
      ..set('x-content-type-options', 'nosniff')
      ..set('x-frame-options', 'SAMEORIGIN')
      ..set('referrer-policy', 'same-origin');
    if (request.headers.value(HttpHeaders.ifNoneMatchHeader)?.contains(etag) ?? false) {
      response.statusCode = HttpStatus.notModified;
      return response.close();
    }

    final contentType = _contentTypes[p.extension(file.path).toLowerCase()] ?? 'application/octet-stream';
    response.headers.set(HttpHeaders.contentTypeHeader, contentType);

    // Compressed when the image was built, which is smaller and faster than doing it for each request.
    final accepted = {
      for (final value in request.headers[HttpHeaders.acceptEncodingHeader] ?? const <String>[])
        for (final encoding in value.split(',')) encoding.trim().toLowerCase(),
    };
    for (final (encoding, extension) in const [('br', '.br'), ('gzip', '.gz')]) {
      if (!accepted.contains(encoding)) continue;

      final compressed = File('${file.path}$extension');
      final length = compressed.existsSync() ? compressed.lengthSync() : 0;
      if (length == 0) continue;

      response
        ..headers.set(HttpHeaders.contentEncodingHeader, encoding)
        ..contentLength = length;
      if (request.method != 'HEAD') await response.addStream(compressed.openRead());
      return response.close();
    }

    if (request.method == 'HEAD') {
      response.contentLength = stat.size;
      return response.close();
    }
    await response.addStream(file.openRead());
    await response.close();
  }

  /// The checksum and size of the content, which are at the end of [compressed].
  /// Unlike the date of a file, they stay the same if a new build didn't change it.
  static String? _checksum(File compressed) {
    if (!compressed.existsSync()) return null;

    final file = compressed.openSync();
    try {
      final length = file.lengthSync();
      if (length < 18) return null;

      file.setPositionSync(length - 8);
      return '"${file.readSync(8).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join()}"';
    } finally {
      file.closeSync();
    }
  }

  static Future<void> _sendError(HttpResponse response, int status, String message) async {
    try {
      response
        ..statusCode = status
        ..reasonPhrase = ''
        ..contentLength = -1
        ..headers.removeAll(HttpHeaders.contentEncodingHeader)
        ..headers.contentType = ContentType.text
        ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
        ..headers.set(GatewayProtocol.errorHeader, '1')
        ..write(message);
    } catch (_) {
      // Headers were already sent or the browser is gone.
    }
    try {
      await response.close();
    } catch (_) {}
  }
}

/// Without the URL, which HttpException.toString() contains.
String _describe(Object error) => switch (error) {
  SocketException(:final message, :final osError) => osError?.message ?? message,
  HandshakeException(:final message, :final osError) => osError?.message ?? message,
  HttpException(:final message) => message,
  FormatException(:final message) => message,
  _ => '${error.runtimeType}',
};

/// Lets the page create URLs of images which work without a login, see
/// [GatewayProtocol.sign]. They stop working after one to two weeks.
class MediaKeys {
  MediaKeys(String? password) : _signer = Hmac(sha256, utf8.encode(password ?? _randomSecret()));

  static const _period = Duration(days: 7);

  final Hmac _signer;

  static String _randomSecret() {
    final random = Random.secure();
    return base64Url.encode([for (var i = 0; i < 32; i++) random.nextInt(256)]);
  }

  String _key(int periodsAgo) {
    final period = DateTime.now().millisecondsSinceEpoch ~/ _period.inMilliseconds - periodsAgo;
    return '${_signer.convert(utf8.encode('media:$period'))}';
  }

  String get current => _key(0);

  bool isSigned(HttpRequest request) {
    if (request.method != 'GET' && request.method != 'HEAD') return false;
    // Not part of the signature
    if (request.headers.value(GatewayProtocol.headersHeader) != null) return false;

    final params = request.uri.queryParameters;
    final target = params[GatewayProtocol.urlParam], signature = params[GatewayProtocol.signatureParam];
    if (target == null || signature == null) return false;

    // Comparing the hashes takes the same time wherever they start to differ.
    final hash = sha256.convert(utf8.encode(signature));
    return [0, 1].any((periodsAgo) {
      final expected = GatewayProtocol.sign(_key(periodsAgo), target, params[GatewayProtocol.headersParam]);
      return sha256.convert(utf8.encode(expected)) == hash;
    });
  }
}

/// Asks for a password once and remembers it with a signed cookie, which stays
/// valid when the server restarts and stops being so when the password changes.
class LoginGate {
  LoginGate(String password) : _password = _hash(password), _signer = Hmac(sha256, utf8.encode(password));

  static const minPasswordLength = 12;
  static const _cookie = 'losn_session';
  static const _lifetime = Duration(days: 90);
  static const _maxBody = 4096;

  /// Together with [_failureDelay] it limits how fast passwords can be guessed.
  static const _maxPendingFailures = 5;
  static const _failureDelay = Duration(seconds: 1);

  final Digest _password;
  final Hmac _signer;
  var _pendingFailures = 0;

  static Digest _hash(String value) => sha256.convert(utf8.encode(value));

  Digest _sign(int expires) => _signer.convert(utf8.encode('$_cookie:$expires'));

  bool isLoggedIn(HttpRequest request) {
    // HttpRequest.cookies throws if any other cookie of this host is malformed.
    final cookies = (request.headers[HttpHeaders.cookieHeader] ?? const []).expand((v) => v.split(';'));
    for (final cookie in cookies) {
      final [name, ...rest] = cookie.trim().split('=');
      if (name != _cookie || rest.length != 1) continue;
      final [expiry, ...signature] = rest.single.split('.');
      final expires = int.tryParse(expiry);
      if (expires == null || signature.length != 1) continue;
      // Comparing the hashes takes the same time wherever they start to differ.
      if (_hash(signature.single) == _hash('${_sign(expires)}') && expires > DateTime.now().millisecondsSinceEpoch) {
        return true;
      }
    }
    return false;
  }

  Future<void> submit(HttpRequest request) async {
    final response = request.response;
    if (_pendingFailures >= _maxPendingFailures) {
      return showForm(response, status: HttpStatus.tooManyRequests, error: 'Too many attempts, try again later');
    }
    if (_hash(await _readPassword(request)) != _password) {
      _pendingFailures++;
      await Future<void>.delayed(_failureDelay);
      _pendingFailures--;
      return showForm(response, error: 'Wrong password');
    }

    final expires = DateTime.now().add(_lifetime).millisecondsSinceEpoch;
    final isSecure = request.headers.value('x-forwarded-proto') == 'https';
    response
      ..statusCode = HttpStatus.seeOther
      ..headers.set(HttpHeaders.locationHeader, './')
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
      ..headers.set(
        HttpHeaders.setCookieHeader,
        '$_cookie=$expires.${_sign(expires)}; Path=/; Max-Age=${_lifetime.inSeconds}; '
        'HttpOnly; SameSite=Lax${isSecure ? '; Secure' : ''}',
      );
    await response.close();
  }

  static Future<String> _readPassword(HttpRequest request) async {
    final body = <int>[];
    await for (final chunk in request) {
      body.addAll(chunk);
      if (body.length > _maxBody) return '';
    }
    try {
      return Uri.parse('?${utf8.decode(body)}').queryParameters['password'] ?? '';
    } on FormatException {
      return '';
    }
  }

  Future<void> showForm(HttpResponse response, {int status = HttpStatus.unauthorized, String error = ''}) async {
    response
      ..statusCode = status
      ..headers.contentType = ContentType.html
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
      ..headers.set(
        'content-security-policy',
        "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'",
      )
      ..write('''
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>LoliSnatcher</title>
<style>
  body { margin: 0; min-height: 100vh; display: grid; place-items: center; background: #1a1112; color: #f0dedf; font: 16px system-ui, sans-serif; }
  form { display: grid; gap: 12px; width: min(300px, 85vw); }
  h1 { margin: 0; font-size: 22px; }
  input, button { font: inherit; padding: 12px; border-radius: 8px; border: 1px solid #847374; background: #271d1e; color: inherit; }
  button { background: #723342; border-color: #723342; cursor: pointer; }
  p { margin: 0; min-height: 1.3em; color: #ffb4ab; }
</style>
</head>
<body>
<form method="post">
  <h1>LoliSnatcher</h1>
  <input type="password" name="password" aria-label="Password" placeholder="Password" autocomplete="current-password" required autofocus>
  <button>Log in</button>
  <p role="alert">$error</p>
</form>
</body>
</html>
''');
    await response.close();
  }
}

class GatewayException implements Exception {
  const GatewayException(this.status, this.message);

  final int status;
  final String message;

  @override
  String toString() => message;
}

/// Performs requests on behalf of the page.
class Gateway {
  Gateway({required this.allowPrivate}) {
    _client = HttpClient()
      ..autoUncompress = false
      ..connectionTimeout = const Duration(seconds: 30)
      ..idleTimeout = const Duration(seconds: 15)
      ..findProxy = HttpClient.findProxyFromEnvironment
      ..connectionFactory = _connect;
  }

  static const methods = ['GET', 'HEAD', 'POST', 'PUT', 'PATCH', 'DELETE'];
  static const _maxRedirects = 10;

  final bool allowPrivate;
  late final HttpClient _client;

  static const _blockedRequestHeaders = {
    'connection',
    'content-length',
    'expect',
    'host',
    'keep-alive',
    'proxy-authorization',
    'proxy-connection',
    'te',
    'trailer',
    'transfer-encoding',
    'upgrade',
  };

  /// Sent by the browser for the page's request, but meant for the site. Its
  /// User-Agent isn't one of them: native builds send the default one of HttpClient
  /// when the app doesn't set it, and some sites only block browser ones.
  static const _copiedRequestHeaders = [
    'accept-encoding',
    'if-modified-since',
    'if-none-match',
    'if-range',
    'range',
  ];

  /// Anything else could change how the browser treats this origin.
  static const _copiedResponseHeaders = {
    'accept-ranges',
    'age',
    'cache-control',
    'content-disposition',
    'content-encoding',
    'content-language',
    'content-range',
    'content-type',
    'date',
    'etag',
    'expires',
    'last-modified',
    'retry-after',
    'server',
  };

  void close() => _client.close(force: true);

  Future<void> forward(HttpRequest request, String target) async {
    if (!methods.contains(request.method)) {
      throw const GatewayException(HttpStatus.methodNotAllowed, 'Method not allowed');
    }

    final headers = _requestHeaders(request);
    final manualRedirect = request.headers.value(GatewayProtocol.redirectHeader) == GatewayProtocol.redirectManual;
    var uri = _parseTarget(target);
    var method = request.method;

    for (var redirects = 0; ; redirects++) {
      final hasBody = method != 'GET' && method != 'HEAD';
      final upstream = await _send(method, uri, headers, hasBody ? request : null);
      // Not value(), which throws if a site sends the same header twice.
      final location = upstream.headers[HttpHeaders.locationHeader]?.first;
      // Same rules as HttpClient, which native builds use: with a body only 303
      // is followed, so that the app can see cookies set by a login form.
      final isRedirect =
          upstream.statusCode == HttpStatus.seeOther ||
          !hasBody && const {301, 302, 307, 308}.contains(upstream.statusCode);
      if (!isRedirect || location == null || manualRedirect) {
        return _respond(request.response, upstream, uri);
      }

      unawaited(upstream.drain<void>().catchError((_) {}));
      if (redirects == _maxRedirects) {
        throw const GatewayException(HttpStatus.badGateway, 'Too many redirects');
      }

      final next = _parseTarget('${uri.resolve(location)}');
      if (next.origin != uri.origin) {
        headers
          ..remove(HttpHeaders.cookieHeader)
          ..remove(HttpHeaders.authorizationHeader);
      }
      if (hasBody) {
        method = 'GET';
        headers.remove(HttpHeaders.contentTypeHeader);
      }
      uri = next;
    }
  }

  Map<String, String> _requestHeaders(HttpRequest request) {
    final encoded =
        request.headers.value(GatewayProtocol.headersHeader) ??
        request.uri.queryParameters[GatewayProtocol.headersParam];
    final headers = <String, String>{
      for (final name in _copiedRequestHeaders) name: ?request.headers.value(name),
    };
    if (encoded != null) {
      try {
        for (final MapEntry(:key, :value) in GatewayProtocol.decodeHeaders(encoded).entries) {
          final name = key.toLowerCase();
          if (!_blockedRequestHeaders.contains(name) && value.isNotEmpty) headers[name] = value;
        }
      } on FormatException {
        throw const GatewayException(HttpStatus.badRequest, 'Invalid headers');
      }
    }
    return headers;
  }

  static final _mediaFile = RegExp(r'\.(avif|gif|jpe?g|jxl|m4v|mov|mp4|png|webm|webp)$', caseSensitive: false);

  /// Files of posts never change. Other images, like captchas, can.
  static bool _isMediaFile(HttpClientResponse upstream, Uri uri) {
    final type = upstream.headers.contentType?.primaryType;
    return (upstream.statusCode == HttpStatus.ok || upstream.statusCode == HttpStatus.partialContent) &&
        (type == 'image' || type == 'video') &&
        _mediaFile.hasMatch(uri.path);
  }

  static Uri _parseTarget(String target) {
    final uri = Uri.tryParse(target);
    if (uri == null || uri.host.isEmpty || !(uri.isScheme('http') || uri.isScheme('https'))) {
      throw const GatewayException(HttpStatus.badRequest, 'Invalid URL');
    }
    return uri;
  }

  Future<HttpClientResponse> _send(String method, Uri uri, Map<String, String> headers, HttpRequest? body) async {
    try {
      final request = await _client.openUrl(method, uri);
      request.followRedirects = false;
      headers.forEach(request.headers.set);
      if (body != null) {
        request.contentLength = body.contentLength;
        await request.addStream(body);
      }
      return await request.close();
    } on GatewayException {
      rethrow;
    } catch (e) {
      throw GatewayException(HttpStatus.badGateway, 'Failed to reach ${uri.host}: ${_describe(e)}');
    }
  }

  Future<void> _respond(HttpResponse response, HttpClientResponse upstream, Uri uri) async {
    response
      ..statusCode = upstream.statusCode
      ..reasonPhrase = upstream.reasonPhrase
      // The length of a 304 is the one of the file, but it has no body.
      ..contentLength = upstream.statusCode == HttpStatus.notModified ? -1 : upstream.contentLength;
    upstream.headers.forEach((name, values) {
      if (!_copiedResponseHeaders.contains(name)) return;
      try {
        response.headers.set(name, values);
      } on FormatException {
        // Sites can send characters which aren't allowed here, i.e. in file names.
        response.headers.removeAll(name);
      }
    });
    final cookies = upstream.headers[HttpHeaders.setCookieHeader];
    if (cookies != null) response.headers.set(GatewayProtocol.setCookieHeader, GatewayProtocol.encodeList(cookies));
    if (upstream.headers[HttpHeaders.cacheControlHeader] == null &&
        upstream.headers[HttpHeaders.expiresHeader] == null) {
      // Without it browsers guess how long to keep the response.
      response.headers.set(
        HttpHeaders.cacheControlHeader,
        _isMediaFile(upstream, uri) ? 'private, max-age=86400' : 'no-cache',
      );
    }
    response.headers
      ..set(GatewayProtocol.finalUrlHeader, '$uri')
      ..add(
        HttpHeaders.varyHeader,
        '${GatewayProtocol.headersHeader}, ${GatewayProtocol.redirectHeader}, accept-encoding',
      )
      ..set('content-security-policy', "sandbox; default-src 'none'")
      ..set('cross-origin-resource-policy', 'cross-origin')
      ..set('x-content-type-options', 'nosniff');
    await response.addStream(upstream);
    await response.close();
  }

  /// Resolves the host here, so the address which was checked is the one used.
  Future<ConnectionTask<Socket>> _connect(Uri uri, String? proxyHost, int? proxyPort) async {
    if (proxyHost != null && proxyPort != null) {
      // The proxy resolves the name, so this can only refuse what's known here.
      await _resolve(uri.host, ignoreFailure: true);
      return Socket.startConnect(proxyHost, proxyPort);
    }

    final task = await Socket.startConnect(await _resolve(uri.host) ?? uri.host, uri.port);
    if (!uri.isScheme('https')) return task;
    return ConnectionTask.fromSocket(
      task.socket.then((socket) => SecureSocket.secure(socket, host: uri.host)),
      task.cancel,
    );
  }

  /// Null if any address is allowed or the name is unknown here.
  Future<InternetAddress?> _resolve(String host, {bool ignoreFailure = false}) async {
    if (allowPrivate) return null;
    final List<InternetAddress> addresses;
    try {
      final literal = InternetAddress.tryParse(host);
      addresses = literal != null ? [literal] : await InternetAddress.lookup(host);
    } on SocketException {
      if (ignoreFailure) return null;
      rethrow;
    }
    if (addresses.any(isPrivateAddress)) {
      throw const GatewayException(
        HttpStatus.forbidden,
        'Private network addresses are blocked. Start the server with --allow-private to allow them.',
      );
    }
    // Not every network has working IPv6.
    return addresses.firstWhere((a) => a.type == InternetAddressType.IPv4, orElse: () => addresses.first);
  }
}

/// Whether [address] isn't reachable from the public internet.
bool isPrivateAddress(InternetAddress address) {
  var bytes = address.rawAddress;
  if (bytes.length == 16) {
    final isMapped = bytes.take(10).every((b) => b == 0) && bytes[10] == 0xff && bytes[11] == 0xff;
    final isNat64 = bytes[0] == 0 && bytes[1] == 0x64 && bytes[2] == 0xff && bytes[3] == 0x9b;
    if (isMapped || isNat64) {
      bytes = bytes.sublist(12);
    } else {
      // Only 2000::/3 is assigned for global use. 2002::/16 (6to4) and
      // 2001::/32 (Teredo) embed IPv4 addresses.
      final isTunnel = bytes[0] == 0x20 && (bytes[1] == 0x02 || bytes[1] == 0x01 && bytes[2] == 0 && bytes[3] == 0);
      return bytes[0] & 0xe0 != 0x20 || isTunnel;
    }
  }
  return switch ((bytes[0], bytes[1], bytes[2])) {
    (0 || 10 || 127, _, _) => true,
    (100, >= 64 && <= 127, _) => true,
    (169, 254, _) => true,
    (172, >= 16 && <= 31, _) => true,
    (192, 168, _) => true,
    (192, 0, 0) => true,
    (198, 18 || 19, _) => true,
    (>= 224, _, _) => true,
    _ => false,
  };
}
