import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/browser.dart';
import 'package:dio/dio.dart';

import 'package:lolisnatcher/src/services/web/gateway_protocol.dart';

/// Sends requests through [gateway], or straight from the page without one.
class GatewayHttpAdapter implements HttpClientAdapter {
  GatewayHttpAdapter(this.gateway);

  /// Completes when a request was sent for the first time.
  static Future<void> get firstRequest => _firstRequest.future;
  static final _firstRequest = Completer<void>();

  final Uri? gateway;
  final BrowserHttpClientAdapter _browser = BrowserHttpClientAdapter(enableCORSWarning: false);

  /// Browsers refuse to set these.
  static const _forbiddenHeaders = {
    'accept-encoding',
    'connection',
    'content-length',
    'cookie',
    'host',
    'origin',
    'referer',
    'user-agent',
  };

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final hasBody = requestStream != null;
    final headers = <String, String>{
      for (final MapEntry(:key, :value) in options.headers.entries)
        if (value != null) key.toLowerCase(): value is Iterable ? value.join(', ') : '$value',
    }..remove(Headers.contentLengthHeader);
    // It only triggers a CORS preflight or confuses the site.
    if (!hasBody) headers.remove(Headers.contentTypeHeader);

    final gateway = this.gateway;
    final RequestOptions request;
    if (gateway == null) {
      request = options.copyWith(
        headers: {
          for (final MapEntry(:key, :value) in headers.entries)
            if (!_forbiddenHeaders.contains(key)) key: value,
        },
      );
    } else {
      request = options.copyWith(
        baseUrl: '',
        path: '${GatewayProtocol.buildUri(gateway, options.uri)}',
        queryParameters: {},
        headers: {
          GatewayProtocol.headersHeader: GatewayProtocol.encodeHeaders(headers),
          if (!options.followRedirects) GatewayProtocol.redirectHeader: GatewayProtocol.redirectManual,
        },
      );
    }

    // XMLHttpRequest limits the whole request, but callers expect dio's native
    // behaviour: receiveTimeout is the longest wait for more data.
    final stalled = Completer<void>();
    final receiveTimeout = options.receiveTimeout ?? Duration.zero;
    Timer? timer;
    void restartTimer() {
      timer?.cancel();
      if (receiveTimeout > Duration.zero) timer = Timer(receiveTimeout, stalled.complete);
    }

    request
      ..connectTimeout = Duration.zero
      ..receiveTimeout = Duration.zero
      ..sendTimeout = hasBody ? options.sendTimeout : Duration.zero
      ..onSendProgress = hasBody ? options.onSendProgress : null
      ..onReceiveProgress = (received, total) {
        if (stalled.isCompleted) return;
        restartTimer();
        options.onReceiveProgress?.call(received, total);
      };

    try {
      restartTimer();
      final result = _browser.fetch(
        request,
        requestStream,
        Future.any([stalled.future, ?cancelFuture]),
      );
      if (!_firstRequest.isCompleted) _firstRequest.complete();
      final response = await result;
      return gateway == null ? response : await _unwrap(options, response);
    } on DioException {
      if (stalled.isCompleted) {
        throw DioException.receiveTimeout(timeout: receiveTimeout, requestOptions: options);
      }
      rethrow;
    } finally {
      timer?.cancel();
    }
  }

  static Future<ResponseBody> _unwrap(RequestOptions options, ResponseBody response) async {
    final headers = {
      for (final MapEntry(:key, :value) in response.headers.entries) key.toLowerCase(): value,
    };

    if (headers.containsKey(GatewayProtocol.errorHeader)) {
      final message = await utf8.decoder.bind(response.stream).join();
      throw DioException.connectionError(requestOptions: options, reason: message);
    }

    final setCookie = headers.remove(GatewayProtocol.setCookieHeader)?.firstOrNull;
    if (setCookie != null) headers['set-cookie'] = GatewayProtocol.decodeList(setCookie);
    final finalUrl = Uri.tryParse(headers.remove(GatewayProtocol.finalUrlHeader)?.firstOrNull ?? '');
    final redirected = finalUrl != null && finalUrl.hasScheme && finalUrl != options.uri;

    return ResponseBody(
      response.stream,
      response.statusCode,
      headers: headers,
      statusMessage: response.statusMessage,
      isRedirect: redirected,
      redirects: [if (redirected) RedirectRecord(302, options.method, finalUrl)],
    );
  }

  @override
  void close({bool force = false}) => _browser.close(force: force);
}
