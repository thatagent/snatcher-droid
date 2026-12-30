import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lolisnatcher/src/services/web/gateway_protocol.dart';

import '../../tool/web_server.dart';

typedef _Response = ({int status, HttpHeaders headers, String body});

void main() {
  late Directory build;
  late HttpServer site;
  late List<HttpRequest> received;
  late WebServer server;
  late HttpClient client;

  setUp(() async {
    build = await Directory.systemTemp.createTemp('web_server_test');
    await File('${build.path}/index.html').writeAsString('<html></html>');
    await File('${build.parent.path}/web_server_test_secret').writeAsString('secret');

    received = [];
    site = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    site.listen((request) async {
      received.add(request);
      final body = await utf8.decoder.bind(request).join();
      final response = request.response;
      switch (request.uri.path) {
        case '/redirect':
          await response.redirect(Uri.parse('/echo?redirected=1'));
        case '/leave':
          await response.redirect(Uri.parse('http://localhost:${site.port}/echo'));
        case '/loop':
          await response.redirect(Uri.parse('/loop'));
        case '/login':
          response.headers.add('set-cookie', ['session=1', 'user=a']);
          await response.redirect(Uri.parse('/'), status: HttpStatus.movedTemporarily);
        case '/cached':
          response.statusCode = HttpStatus.notModified;
          await response.close();
        case '/image.png' || '/captcha.php':
          response.headers.contentType = ContentType('image', 'png');
          await response.close();
        case '/raw':
          final socket = await response.detachSocket(writeHeaders: false);
          socket.write(Uri.decodeComponent(request.uri.query));
          await socket.flush();
          await socket.close();
        case '/headers':
          response.headers
            ..set('content-security-policy', 'x')
            ..set('access-control-allow-origin', '*')
            ..set('clear-site-data', '"*"')
            ..add('set-cookie', 'a=1');
          await response.close();
        default:
          response.write('${request.method} ${request.uri} $body');
          await response.close();
      }
    });
    client = HttpClient()..findProxy = (_) => 'DIRECT';
  });

  tearDown(() async {
    client.close(force: true);
    await server.close();
    await site.close(force: true);
    await build.delete(recursive: true);
    await File('${build.parent.path}/web_server_test_secret').delete();
  });

  Future<void> start({
    String host = '127.0.0.1',
    bool allowPrivate = false,
    Set<String> allowedHosts = const {},
    Set<String> allowedOrigins = const {},
    String? password,
  }) async {
    server = await WebServer.start(
      WebServerConfig(
        host: host,
        port: 0,
        directory: build.path,
        allowPrivate: allowPrivate,
        allowedHosts: allowedHosts,
        allowedOrigins: allowedOrigins,
        password: password,
      ),
    );
  }

  Future<_Response> send(
    String path, {
    String method = 'GET',
    Map<String, String> headers = const {},
    String? body,
  }) async {
    final request = await client.open(method, '127.0.0.1', server.port, path);
    request.followRedirects = false;
    headers.forEach(request.headers.set);
    if (body != null) request.write(body);
    final response = await request.close();
    return (status: response.statusCode, headers: response.headers, body: await utf8.decoder.bind(response).join());
  }

  Future<_Response> proxy(
    String target, {
    String method = 'GET',
    Map<String, String> upstream = const {},
    Map<String, String> headers = const {},
    String? body,
  }) {
    final uri = GatewayProtocol.buildUri(Uri.parse('/proxy'), Uri.parse(target));
    return send(
      '$uri',
      method: method,
      headers: {GatewayProtocol.headersHeader: GatewayProtocol.encodeHeaders(upstream), ...headers},
      body: body,
    );
  }

  String siteUrl(String path) => 'http://127.0.0.1:${site.port}$path';

  group('files', () {
    test('serves the build', () async {
      await start();
      final response = await send('/');
      expect(response.status, 200);
      expect(response.body, '<html></html>');

      final etag = response.headers.value('etag')!;
      expect((await send('/', headers: {'if-none-match': etag})).status, 304);
      expect((await send('/missing.js')).status, 404);
      expect((await send('/', method: 'POST')).status, 405);
    });

    test('uses files which were compressed before', () async {
      final script = File('${build.path}/main.js')..writeAsStringSync('script ' * 100);
      final gzipped = gzip.encode(script.readAsBytesSync());
      File('${script.path}.gz').writeAsBytesSync(gzipped);
      File('${script.path}.br').writeAsStringSync('brotli');
      client.autoUncompress = false;
      await start();

      Future<(HttpHeaders, List<int>)> load(String accepted, [String method = 'GET']) async {
        final request = await client.open(method, '127.0.0.1', server.port, '/main.js');
        request.headers.set('accept-encoding', accepted);
        final response = await request.close();
        expect(response.statusCode, 200);
        expect(response.headers.value('vary'), contains('accept-encoding'));
        return (response.headers, [for (final chunk in await response.toList()) ...chunk]);
      }

      final (brotli, brotliBody) = await load('gzip, deflate, br, zstd');
      expect(brotli.value('content-encoding'), 'br');
      expect(brotli.contentLength, 6);
      expect(brotli.contentType?.mimeType, 'text/javascript');
      expect(utf8.decode(brotliBody), 'brotli');

      final (head, headBody) = await load('br', 'HEAD');
      expect(head.contentLength, 6);
      expect(headBody, isEmpty);

      final (compressed, compressedBody) = await load('gzip');
      expect(compressed.value('content-encoding'), 'gzip');
      expect(compressedBody, gzipped);

      final (plain, plainBody) = await load('identity');
      expect(plain.value('content-encoding'), isNull);
      expect(utf8.decode(plainBody), 'script ' * 100);

      // Another build with the same content
      final etag = plain.value('etag')!;
      script.setLastModifiedSync(DateTime(2020));
      expect((await send('/main.js', headers: {'if-none-match': etag})).status, 304);
      File('${script.path}.gz').writeAsBytesSync(gzip.encode(utf8.encode('changed')));
      expect((await send('/main.js', headers: {'if-none-match': etag, 'accept-encoding': 'br'})).status, 200);
    });

    test('nothing outside of the build is reachable', () async {
      await start();
      for (final path in [
        '/../web_server_test_secret',
        '/..%2fweb_server_test_secret',
        '/%2e%2e/web_server_test_secret',
      ]) {
        final response = await send(path);
        expect(response.status, 404, reason: path);
        expect(response.body, isNot(contains('secret')));
      }
    });

    test('rejects unknown host names', () async {
      await start(allowedHosts: {'app.example.com'});
      expect((await send('/', headers: {'host': 'evil.example'})).status, 421);
      expect((await send('/', headers: {'host': 'app.example.com'})).status, 200);
      expect((await send('/', headers: {'host': 'localhost:1'})).status, 200);
    });
  });

  group('gateway', () {
    test('describes itself without a target', () async {
      await start();
      expect(jsonDecode((await send('/proxy')).body), {
        'name': GatewayProtocol.name,
        'version': GatewayProtocol.version,
        'mediaKey': isA<String>(),
      });
    });

    test('forwards the request', () async {
      await start();
      final response = await proxy(
        siteUrl('/echo?a=b%26c'),
        method: 'POST',
        upstream: {'User-Agent': 'Droid/1', 'Referer': 'https://ref.example/', 'Cookie': 'a=1', 'Host': 'evil'},
        body: 'text',
      );

      expect(response.body, 'POST /echo?a=b%26c text');
      expect(response.headers.value(GatewayProtocol.finalUrlHeader), siteUrl('/echo?a=b%26c'));
      final headers = received.single.headers;
      expect(headers.value('user-agent'), 'Droid/1');
      expect(headers.value('referer'), 'https://ref.example/');
      expect(headers.value('cookie'), 'a=1');
      expect(headers.host, '127.0.0.1');
      expect(headers.value(GatewayProtocol.headersHeader), isNull);
    });

    test('follows redirects', () async {
      await start();
      final response = await proxy(siteUrl('/redirect'));
      expect(response.body, startsWith('GET /echo?redirected=1'));
      expect(response.headers.value(GatewayProtocol.finalUrlHeader), siteUrl('/echo?redirected=1'));

      final manual = await proxy(
        siteUrl('/redirect'),
        headers: {GatewayProtocol.redirectHeader: GatewayProtocol.redirectManual},
      );
      expect(manual.status, 302);
      expect((await proxy(siteUrl('/loop'))).status, 502);
    });

    test('does not send cookies to another origin after a redirect', () async {
      await start();
      await proxy(siteUrl('/leave'), upstream: {'cookie': 'a=1', 'authorization': 'b', 'x-other': 'c'});

      expect(received.first.headers.value('cookie'), 'a=1');
      expect(received.last.uri.path, '/echo');
      expect(received.last.headers.value('cookie'), isNull);
      expect(received.last.headers.value('authorization'), isNull);
      expect(received.last.headers.value('x-other'), 'c');
    });

    test('returns cookies set by a login form', () async {
      await start();
      final response = await proxy(siteUrl('/login'), method: 'POST', body: 'user=a');
      expect(response.status, 302);
      expect(GatewayProtocol.decodeList(response.headers.value(GatewayProtocol.setCookieHeader)!), [
        'session=1',
        'user=a',
      ]);
    });

    test('passes on responses without a body', () async {
      await start();
      expect((await proxy(siteUrl('/cached'))).status, 304);
      final head = await proxy(siteUrl('/echo'), method: 'HEAD');
      expect((head.status, head.body), (200, ''));
    });

    test('passes on unusual responses', () async {
      await start();
      Future<_Response> raw(String head, [String body = '']) =>
          proxy('${siteUrl('/raw')}?${Uri.encodeComponent('HTTP/1.1 ${head.replaceAll('\n', '\r\n')}\r\n\r\n$body')}');

      // Default of nginx's "expires" together with "add_header Cache-Control"
      final repeated = await raw(
        '200 OK\nCache-Control: max-age=60\nCache-Control: public\nExpires: 0\nExpires: 0\nContent-Length: 5',
        'image',
      );
      expect((repeated.status, repeated.body), (200, 'image'));
      expect(repeated.headers['cache-control']!.join(', '), 'max-age=60, public');

      final notModified = await raw('304 Not Modified\nETag: "a"\nContent-Length: 5');
      expect((notModified.status, notModified.body), (304, ''));

      final fileName = await raw(
        '200 OK\nContent-Disposition: inline; filename="\u00e9.jpg"\nContent-Length: 5',
        'image',
      );
      expect((fileName.status, fileName.body), (200, 'image'));
      expect(fileName.headers['content-disposition'], isNull);
    });

    test('only files of posts are kept without asking again', () async {
      await start(allowPrivate: true);
      Future<String?> cacheControl(String path) async => (await proxy(siteUrl(path))).headers.value('cache-control');

      expect(await cacheControl('/image.png?1'), 'private, max-age=86400');
      expect(await cacheControl('/captcha.php'), 'no-cache');
      expect(await cacheControl('/missing.png'), 'no-cache');
      expect(await cacheControl('/echo'), 'no-cache');
    });

    test('responses can not affect the origin of the page', () async {
      await start();
      final headers = (await proxy(siteUrl('/headers'))).headers;
      expect(headers.value('content-security-policy'), startsWith('sandbox'));
      expect(headers.value('x-content-type-options'), 'nosniff');
      for (final name in ['set-cookie', 'clear-site-data', 'access-control-allow-origin']) {
        expect(headers.value(name), isNull, reason: name);
      }
    });

    test('only accepts requests of the page', () async {
      await start(allowedOrigins: {'https://app.example.com'});
      final path = '${GatewayProtocol.buildUri(Uri.parse('/proxy'), Uri.parse(siteUrl('/echo')))}';
      Future<int> status(Map<String, String> headers) async => (await send(path, headers: headers)).status;

      expect(await status({}), 403);
      expect(await status({'sec-fetch-site': 'cross-site', 'sec-fetch-dest': 'image'}), 403);
      expect(await status({'sec-fetch-site': 'same-origin', 'sec-fetch-mode': 'navigate'}), 403);
      expect(await status({'sec-fetch-site': 'same-origin', 'sec-fetch-dest': 'iframe'}), 403);
      expect(await status({'sec-fetch-site': 'none', 'sec-fetch-mode': 'navigate'}), 403);
      expect(received, isEmpty);

      expect(await status({'sec-fetch-site': 'same-origin', 'sec-fetch-dest': 'video'}), 200);
      // Browser extensions
      expect(await status({'sec-fetch-site': 'none', 'sec-fetch-mode': 'cors', 'sec-fetch-dest': 'empty'}), 200);
      expect(await status({'referer': 'http://127.0.0.1:${server.port}/'}), 200);
      final allowed = await send(path, headers: {'origin': 'https://app.example.com', 'sec-fetch-site': 'cross-site'});
      expect(allowed.status, 200);
      expect(allowed.headers.value('access-control-allow-origin'), 'https://app.example.com');
    });

    test('blocks private addresses when others can connect', () async {
      await start(host: '0.0.0.0');
      for (final target in [
        siteUrl('/echo'),
        'http://localhost:${site.port}/',
        'http://[::1]/',
        'http://169.254.169.254/',
      ]) {
        final response = await proxy(target);
        expect(response.status, 403, reason: target);
        expect(response.headers.value(GatewayProtocol.errorHeader), '1');
      }
      expect(received, isEmpty);
      await server.close();

      await start(host: '0.0.0.0', allowPrivate: true);
      expect((await proxy(siteUrl('/echo'))).status, 200);
    });

    test('reports failures', () async {
      await start();
      for (final (target, status) in [('file:///etc/passwd', 400), ('nothing', 400), ('http://127.0.0.1:1/', 502)]) {
        final response = await proxy(target);
        expect(response.status, status, reason: target);
        expect(response.headers.value(GatewayProtocol.errorHeader), '1');
      }
      expect((await proxy(siteUrl('/'), headers: {GatewayProtocol.headersHeader: '%'})).status, 400);
    });
  });

  group('login', () {
    const password = 'correct horse & battery';
    const page = {'accept': 'text/html,*/*'};

    Future<_Response> logIn(String value, {Map<String, String> headers = const {}}) =>
        send('/', method: 'POST', headers: headers, body: 'password=${Uri.encodeQueryComponent(value)}');

    String sessionOf(_Response response) => response.headers.value('set-cookie')!.split(';').first;

    test('nothing is reachable without it', () async {
      await start(password: password);
      final form = await send('/', headers: page);
      expect(form.status, 401);
      expect(form.body, contains('type="password"'));

      expect((await send('/index.html')).body, isNot(contains('<html>')));
      expect((await send('/proxy')).status, 401);
      final response = await proxy(siteUrl('/echo'), headers: {'sec-fetch-site': 'same-origin', ...page});
      expect(response.status, 401);
      expect(response.headers.value(GatewayProtocol.errorHeader), isNotNull);
      expect(received, isEmpty);
    });

    test('the password opens the page and the gateway', () async {
      await start(password: password);
      final login = await logIn(password);
      expect(login.status, 303);
      expect(login.headers.value('location'), './');
      expect(login.headers.value('set-cookie'), allOf(contains('HttpOnly'), isNot(contains('Secure'))));

      // Other cookies of the same host can be anything
      final session = {'cookie': 'a="b c; =; ${sessionOf(login)}'};
      expect((await send('/', headers: {...page, ...session})).body, '<html></html>');
      expect((await proxy(siteUrl('/echo'), headers: session)).status, 200);
      expect(received.single.headers.value('cookie'), isNull);
    });

    test('extensions can load images of the page without it', () async {
      await start(password: password);
      final session = {'cookie': sessionOf(await logIn(password))};
      final key = (jsonDecode((await send('/proxy', headers: session)).body) as Map)['mediaKey'] as String;
      String url({String? key, String path = '/echo?a=b%26c&d=ü'}) =>
          '${GatewayProtocol.buildMediaUri(Uri.parse('/proxy'), Uri.parse(siteUrl(path)), headers: {'Referer': 'https://ref.example/'}, key: key)}';
      // How Safari sends the ones of an extension
      const extension = {
        'origin': 'safari-web-extension://1',
        'sec-fetch-site': 'cross-site',
        'sec-fetch-dest': 'empty',
      };

      final response = await send(url(key: key), headers: extension);
      expect(response.status, 200);
      expect(response.headers.value('access-control-allow-origin'), '*');
      expect(received.single.headers.value('referer'), 'https://ref.example/');
      received.clear();

      final signed = Uri.parse(url(key: key));
      Future<int> status(Object url, {String method = 'GET', Map<String, String> headers = extension}) async =>
          (await send('$url', method: method, headers: headers)).status;
      Uri change(String name, String value) =>
          signed.replace(queryParameters: {...signed.queryParameters, name: value});
      expect(await status(url()), 401);
      expect(await status(url(key: 'other')), 401);
      expect(await status(change(GatewayProtocol.urlParam, siteUrl('/other'))), 401);
      expect(await status(change(GatewayProtocol.headersParam, GatewayProtocol.encodeHeaders({'Cookie': 'a=1'}))), 401);
      expect(await status(signed, method: 'POST'), 401);
      expect(await status(signed, headers: {GatewayProtocol.headersHeader: GatewayProtocol.encodeHeaders({})}), 401);
      expect(await status(signed, headers: {'sec-fetch-mode': 'navigate'}), 403);
      expect(received, isEmpty);
    });

    test('is not limited to known host names', () async {
      await start(password: password);
      final login = await logIn(password, headers: {'host': 'example.com', 'x-forwarded-proto': 'https'});
      expect(login.status, 303);
      expect(login.headers.value('set-cookie'), contains('Secure'));
    });

    test('rejects wrong passwords and slows down guessing', () async {
      await start(password: password);
      final responses = await Future.wait([for (var i = 0; i < 20; i++) logIn('wrong $i')]);
      expect(responses.map((r) => r.status).toSet(), {401, 429});
      expect(responses.where((r) => r.status == 401).length, lessThanOrEqualTo(5));
      expect(responses.every((r) => r.headers.value('set-cookie') == null), isTrue);

      expect((await logIn('')).status, 401);
      expect((await send('/', method: 'POST', body: 'password=%ff%')).status, 401);
      expect((await send('/', method: 'POST', body: 'password=${'a' * 100000}')).status, 401);
      expect((await logIn(password)).status, 303);
    });

    test('rejects forged and outdated sessions', () async {
      await start(password: password);
      final session = sessionOf(await logIn(password));
      final [expires, signature] = session.split('=').last.split('.');
      final past = DateTime.now().millisecondsSinceEpoch - 1000;
      final pastSignature = Hmac(sha256, utf8.encode(password)).convert(utf8.encode('losn_session:$past'));
      for (final value in [
        '',
        '.',
        expires,
        '$expires.',
        '${int.parse(expires) + 1}.$signature',
        '$expires.${signature.replaceRange(0, 1, signature[0] == '0' ? '1' : '0')}',
        '$past.$pastSignature',
      ]) {
        expect((await send('/', headers: {'cookie': 'losn_session=$value'})).status, 401, reason: value);
      }

      await server.close();
      await start(password: 'another password');
      expect((await send('/', headers: {'cookie': session})).status, 401);
      await server.close();
      await start(password: password);
      expect((await send('/', headers: {'cookie': session})).status, 200);
    });
  });

  test('isPrivateAddress', () async {
    await start();
    bool isPrivate(String address) => isPrivateAddress(InternetAddress(address));

    for (final address in [
      '0.0.0.0', '10.1.2.3', '100.64.0.1', '127.0.0.1', '169.254.1.1', '172.16.0.1', '172.31.255.255', '192.168.1.1',
      '224.0.0.1', '255.255.255.255', '::', '::1', 'fe80::1', 'fc00::1', '::ffff:10.0.0.1', '64:ff9b::a00:1', //
      '2002:a00:1::',
    ]) {
      expect(isPrivate(address), isTrue, reason: address);
    }
    for (final address in [
      '1.1.1.1',
      '100.128.0.1',
      '172.32.0.1',
      '192.167.1.1',
      '2606:4700::1111',
      '::ffff:1.1.1.1',
    ]) {
      expect(isPrivate(address), isFalse, reason: address);
    }
  });

  test('WebServerConfig.fromArgs', () async {
    await start();
    final config = WebServerConfig.fromArgs([
      '--host', '0.0.0.0', '--port=9000', '--allowed-host', 'App.example.com', '--allow-private', //
      '--allowed-origin=https://a.example/path',
    ]);
    expect((config.host, config.port, config.allowPrivate), ('0.0.0.0', 9000, true));
    expect(config.allowedHosts, {'app.example.com'});
    expect(config.allowedOrigins, {'https://a.example'});

    for (final args in [
      ['--port'],
      ['--port=x'],
      ['--what'],
      ['--allowed-origin', 'a.example'],
    ]) {
      expect(() => WebServerConfig.fromArgs(args), throwsFormatException, reason: '$args');
    }

    WebServerConfig withPassword(String password, [List<String> args = const []]) =>
        WebServerConfig.fromArgs(args, environment: {'LS_WEB_PASSWORD': password});
    expect(withPassword('').password, isNull);
    expect(withPassword('long enough password').password, 'long enough password');
    expect(() => withPassword('short'), throwsFormatException);
    expect(
      () => withPassword('long enough password', ['--allowed-origin', 'https://a.example']),
      throwsFormatException,
    );
  });
}
