import 'package:flutter_test/flutter_test.dart';

import 'package:lolisnatcher/src/services/web/web_cookie_jar.dart';

void main() {
  final site = Uri.parse('https://www.example.com/posts');
  late DateTime now;
  late WebCookieJar jar;

  setUp(() {
    now = DateTime.utc(2026);
    jar = WebCookieJar(now: () => now);
  });

  test('returns cookies of the same site', () {
    jar.save(site, ['a=1; Path=/; HttpOnly', 'b=x=y']);

    expect(jar.cookiesFor(site), 'a=1; b=x=y;');
    expect(jar.namesFor(site), {'a', 'b'});
    expect(jar.cookiesFor(Uri.parse('https://example.com/')), '');
    expect(jar.cookiesFor(Uri.parse('https://other.com/')), '');
  });

  test('replaces cookies with the same name', () {
    jar
      ..save(site, ['a=1'])
      ..save(site, ['a=2']);
    expect(jar.cookiesFor(site), 'a=2;');
  });

  test('respects Domain', () {
    jar.save(site, ['a=1; Domain=.example.com', 'b=2; Domain=other.com', 'c=3; Domain=com']);

    expect(jar.cookiesFor(Uri.parse('https://cdn.example.com/')), 'a=1;');
    expect(jar.cookiesFor(Uri.parse('https://notexample.com/')), '');
    expect(jar.namesFor(site), {'a'});
  });

  test('respects Path and Secure', () {
    jar.save(site, ['a=1; Path=/user', 'b=2; Secure']);

    expect(jar.namesFor(Uri.parse('https://www.example.com/user/1')), {'a', 'b'});
    expect(jar.namesFor(Uri.parse('https://www.example.com/users')), {'b'});
    expect(jar.namesFor(Uri.parse('http://www.example.com/')), isEmpty);
  });

  test('drops expired cookies', () {
    jar.save(site, [
      'a=1; Max-Age=60',
      'b=2; Expires=Thu, 01 Jan 2026 00:02:00 GMT',
      'c=3; Expires=Wed, 31-Dec-25 00:00:00 GMT',
      'd=4',
    ]);
    expect(jar.namesFor(site), {'a', 'b', 'd'});

    now = now.add(const Duration(seconds: 90));
    expect(jar.namesFor(site), {'b', 'd'});

    now = now.add(const Duration(minutes: 1));
    expect(jar.namesFor(site), {'d'});

    jar.save(site, ['d=; Max-Age=0']);
    expect(jar.namesFor(site), isEmpty);
  });

  test('clear only affects the given site', () {
    final other = Uri.parse('https://other.com/');
    jar
      ..save(site, ['a=1'])
      ..save(other, ['a=1'])
      ..clear(site);

    expect(jar.namesFor(site), isEmpty);
    expect(jar.namesFor(other), {'a'});
  });

  test('ignores malformed values', () {
    jar.save(site, ['', 'novalue', '=x', ';']);
    expect(jar.cookiesFor(site), '');
  });
}
