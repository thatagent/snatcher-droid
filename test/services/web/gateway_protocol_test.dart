import 'package:flutter_test/flutter_test.dart';

import 'package:lolisnatcher/src/services/web/gateway_protocol.dart';

void main() {
  test('headers survive a round trip', () {
    const headers = {'user-agent': 'Droid/1.0', 'cookie': 'a=1; b=ü', 'referer': 'https://example.com/?a=b&c'};
    final encoded = GatewayProtocol.encodeHeaders(headers);

    expect(encoded, matches(RegExp(r'^[A-Za-z0-9_-]+$')), reason: 'has to be usable in headers and query params');
    expect(GatewayProtocol.decodeHeaders(encoded), headers);
  });

  test('lists survive a round trip', () {
    const values = ['a=1; Expires=Wed, 21 Oct 2026 07:28:00 GMT', 'b=2'];
    expect(GatewayProtocol.decodeList(GatewayProtocol.encodeList(values)), values);
  });

  test('malformed headers throw a FormatException', () {
    for (final value in [
      '%%%',
      'AAAA',
      GatewayProtocol.encodeList(['a']),
      'eyJhIjoxfQ' /* {"a":1} */,
    ]) {
      expect(() => GatewayProtocol.decodeHeaders(value), throwsFormatException, reason: value);
    }
  });

  test('buildUri keeps the target intact', () {
    final target = Uri.parse('https://example.com/posts.json?tags=a+b%26c&page=2');
    final uri = GatewayProtocol.buildUri(Uri.parse('http://localhost:8080/app/proxy'), target, headers: {'a': 'b'});

    expect(uri.path, '/app/proxy');
    expect(uri.queryParameters[GatewayProtocol.urlParam], '$target');
    expect(GatewayProtocol.decodeHeaders(uri.queryParameters[GatewayProtocol.headersParam]!), {'a': 'b'});
  });

  test('buildMediaUri ends with the name of the file', () {
    final gateway = Uri.parse('http://localhost:8080/app/proxy');
    Uri build(String target) => GatewayProtocol.buildMediaUri(gateway, Uri.parse(target), key: 'key');

    final uri = build('https://example.com/images/1/ab_c.jpeg?123');
    expect(uri.path, '/app/proxy/ab_c.jpeg');
    expect(uri.queryParameters[GatewayProtocol.urlParam], 'https://example.com/images/1/ab_c.jpeg?123');
    expect(uri.queryParameters[GatewayProtocol.signatureParam], isNotEmpty);
    for (final target in [
      'https://example.com/',
      'https://example.com/view.php?a.jpg',
      'https://example.com/a%2Fb.jpg',
    ]) {
      expect(build(target).path, '/app/proxy', reason: target);
    }
  });
}
