/// Cookies set by boorus during this visit.
///
/// Page scripts can't read or send other sites' cookies, so the web build keeps
/// its own jar and sends them through the gateway. Never written to storage.
class WebCookieJar {
  WebCookieJar({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  final List<_StoredCookie> _cookies = [];

  void save(Uri uri, List<String> setCookieHeaders) {
    for (final header in setCookieHeaders) {
      final cookie = _StoredCookie.tryParse(uri, header, _now());
      if (cookie == null) continue;
      _cookies.removeWhere((c) => c.name == cookie.name && c.domain == cookie.domain && c.path == cookie.path);
      if (!cookie.isExpired(_now())) _cookies.add(cookie);
    }
  }

  /// Value for the `Cookie` header, empty if there are none for [uri]. Ends with
  /// a semicolon, so other cookies can be appended after a space.
  String cookiesFor(Uri uri) => _matching(uri).map((c) => '${c.name}=${c.value};').join(' ');

  Set<String> namesFor(Uri uri) => _matching(uri).map((c) => c.name).toSet();

  void clear(Uri uri) => _cookies.removeWhere((c) => c.matches(uri));

  Iterable<_StoredCookie> _matching(Uri uri) {
    final now = _now();
    _cookies.removeWhere((c) => c.isExpired(now));
    return _cookies.where((c) => c.matches(uri));
  }
}

class _StoredCookie {
  const _StoredCookie({
    required this.name,
    required this.value,
    required this.domain,
    required this.hostOnly,
    required this.path,
    required this.secure,
    required this.expires,
  });

  final String name;
  final String value;
  final String domain;
  final bool hostOnly;
  final String path;
  final bool secure;
  final DateTime? expires;

  static _StoredCookie? tryParse(Uri uri, String header, DateTime now) {
    final parts = header.split(';');
    final separator = parts.first.indexOf('=');
    if (separator < 1 || uri.host.isEmpty) return null;

    final attributes = <String, String>{};
    for (final part in parts.skip(1)) {
      final index = part.indexOf('=');
      final key = (index < 0 ? part : part.substring(0, index)).trim().toLowerCase();
      attributes[key] = index < 0 ? '' : part.substring(index + 1).trim();
    }

    var domain = (attributes['domain'] ?? '').toLowerCase();
    if (domain.startsWith('.')) domain = domain.substring(1);
    final host = uri.host.toLowerCase();
    // A site may only set cookies for itself and its parent domains.
    if (domain.isNotEmpty && (!domain.contains('.') || !_isSameOrSubdomain(host, domain))) return null;

    final maxAge = int.tryParse(attributes['max-age'] ?? '');
    final path = attributes['path'] ?? '';
    return _StoredCookie(
      name: parts.first.substring(0, separator).trim(),
      value: parts.first.substring(separator + 1).trim(),
      domain: domain.isEmpty ? host : domain,
      hostOnly: domain.isEmpty,
      path: path.startsWith('/') ? path : '/',
      secure: attributes.containsKey('secure'),
      expires: maxAge != null ? now.add(Duration(seconds: maxAge)) : _parseDate(attributes['expires'] ?? ''),
    );
  }

  bool isExpired(DateTime now) => expires != null && !expires!.isAfter(now);

  bool matches(Uri uri) {
    final host = uri.host.toLowerCase();
    if (hostOnly ? host != domain : !_isSameOrSubdomain(host, domain)) return false;
    if (secure && uri.scheme != 'https') return false;
    final requestPath = uri.path.isEmpty ? '/' : uri.path;
    return requestPath == path || requestPath.startsWith(path.endsWith('/') ? path : '$path/');
  }

  static bool _isSameOrSubdomain(String host, String domain) => host == domain || host.endsWith('.$domain');

  static const _months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];

  /// `Wed, 21 Oct 2026 07:28:00 GMT`, also with dashes. `HttpDate` is
  /// unavailable on the web.
  static DateTime? _parseDate(String value) {
    final match = RegExp(r'(\d{1,2})[ -]([A-Za-z]{3})[ -](\d{2,4}) (\d{1,2}):(\d{2}):(\d{2})').firstMatch(value);
    if (match == null) return null;
    final month = _months.indexOf(match[2]!.toLowerCase()) + 1;
    if (month == 0) return null;
    var year = int.parse(match[3]!);
    if (year < 70) {
      year += 2000;
    } else if (year < 100) {
      year += 1900;
    }
    return DateTime.utc(
      year,
      month,
      int.parse(match[1]!),
      int.parse(match[4]!),
      int.parse(match[5]!),
      int.parse(match[6]!),
    );
  }
}
