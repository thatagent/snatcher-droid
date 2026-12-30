import 'dart:async';
import 'dart:convert';
import 'dart:io' show IOOverrides;
import 'dart:js_interop';
import 'dart:math';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';

import 'package:dio/dio.dart';
import 'package:sqflite/sqflite.dart' show databaseFactory;
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';
import 'package:web/web.dart' as web;

import 'package:lolisnatcher/src/handlers/service_handler.dart';
import 'package:lolisnatcher/src/services/web/gateway_http_adapter.dart';
import 'package:lolisnatcher/src/services/web/gateway_protocol.dart';
import 'package:lolisnatcher/src/services/web/indexed_db_file_store.dart';
import 'package:lolisnatcher/src/services/web/persistent_file_system.dart';

abstract final class WebSupport {
  /// Overrides the gateway next to the page, for sites hosted elsewhere.
  static const _gatewayOverride = String.fromEnvironment('LS_WEB_PROXY');

  static Uri? _gateway;
  static PersistentFileSystem? _files;

  /// Whether requests can reach sites which don't allow cross-origin access.
  static bool get hasGateway => _gateway != null;

  /// Has to complete before anything touches files, the database or network.
  static Future<void> initialize() async {
    databaseFactory = databaseFactoryFfiWeb;
    final gateway = _findGateway();
    await _initializeFiles();
    _gateway = await gateway;
  }

  static Future<void> _initializeFiles() async {
    void report(Object error, StackTrace stackTrace) {
      debugPrint('Browser storage error, changes may be lost: $error\n$stackTrace');
    }

    PersistentFileSystem files;
    try {
      files = _createFiles(await IndexedDbFileStore.open(), report);
      await files.load();
    } catch (e, s) {
      // Storage can be blocked, e.g. in private windows. Stay usable without it.
      report(e, s);
      files = _createFiles(_NoStore(), report);
      await files.load();
    }
    _files = files;
    IOOverrides.global = FileSystemOverrides(files.fs);

    // The page may be discarded at any point after it's hidden.
    void onHidden(web.Event _) => unawaited(files.flush());
    web.document.addEventListener('visibilitychange', onHidden.toJS);
    web.window.addEventListener('pagehide', onHidden.toJS);

    // Ask not to evict favourites and settings when the disk is almost full.
    // `storage` is missing outside of secure contexts.
    if (web.window.isSecureContext) {
      unawaited(web.window.navigator.storage.persist().toDart.then((_) {}, onError: (_) {}));
    }
  }

  static PersistentFileSystem _createFiles(FileStore store, void Function(Object, StackTrace) onError) {
    return PersistentFileSystem(
      store: store,
      persistentRoot: ServiceHandler.webConfigDir,
      onError: onError,
    );
  }

  static Future<Uri?> _findGateway() async {
    final uri = Uri.parse(web.document.baseURI).resolve(
      _gatewayOverride.isEmpty ? GatewayProtocol.path : _gatewayOverride,
    );
    try {
      final response = await web.window
          .fetch('$uri'.toJS, web.RequestInit(cache: 'no-store', credentials: 'same-origin'))
          .toDart
          .timeout(const Duration(seconds: 10));
      final info = jsonDecode((await response.text().toDart).toDart);
      if (info is Map && info['name'] == GatewayProtocol.name && info['version'] == GatewayProtocol.version) {
        return uri;
      }
    } catch (_) {
      // Static hosts answer with a 404 page or with index.html.
    }
    return null;
  }

  static HttpClientAdapter createHttpClientAdapter() => GatewayHttpAdapter(_gateway);

  /// URL to give to elements which load media by themselves, like `<video>`.
  static String mediaUrl(String url, [Map<String, String> headers = const {}]) {
    final gateway = _gateway;
    final uri = Uri.tryParse(url);
    if (gateway == null || uri == null || !uri.isScheme('http') && !uri.isScheme('https')) return url;
    return '${GatewayProtocol.buildUri(gateway, uri, headers: headers)}';
  }

  /// Saves pending file changes. Call before [reload].
  static Future<void> flushFiles() async => _files?.flush();

  /// Hands [bytes] to the browser as a download.
  static void saveFile(Uint8List bytes, String name, {String mimeType = 'application/octet-stream'}) {
    final url = web.URL.createObjectURL(
      web.Blob([bytes.toJS].toJS, web.BlobPropertyBag(type: mimeType)),
    );
    final anchor = web.HTMLAnchorElement()
      ..href = url
      ..download = name
      ..style.display = 'none';
    web.document.body!.append(anchor);
    anchor
      ..click()
      ..remove();
    // Revoking right away cancels the download in some browsers.
    Timer(const Duration(minutes: 1), () => web.URL.revokeObjectURL(url));
  }

  /// Returns null if the user cancels.
  static Future<(String name, Uint8List bytes)?> pickFile({String accept = ''}) async {
    final input = web.HTMLInputElement()
      ..type = 'file'
      ..accept = accept
      ..style.display = 'none';
    final done = Completer<web.File?>();
    void finish(web.Event _) {
      if (!done.isCompleted) done.complete(input.files?.item(0));
    }

    input
      ..addEventListener('change', finish.toJS)
      ..addEventListener('cancel', finish.toJS);
    // Safari ignores inputs which aren't in the document.
    web.document.body!.append(input);
    try {
      input.click();
      final file = await done.future;
      if (file == null) return null;
      return (file.name, (await file.arrayBuffer().toDart).toDart.asUint8List());
    } finally {
      input.remove();
    }
  }

  /// Images with a larger side can't be drawn.
  static final int maxTextureSize = _findMaxTextureSize();

  static int _findMaxTextureSize() {
    const fallback = 4096;
    try {
      final canvas = web.OffscreenCanvas(1, 1);
      final context = canvas.getContext('webgl2') ?? canvas.getContext('webgl');
      if (context == null) return fallback;

      final gl = context as web.WebGLRenderingContext;
      final size = (gl.getParameter(web.WebGLRenderingContext.MAX_TEXTURE_SIZE)! as JSNumber).toDartInt;
      return size;
    } catch (_) {
      return fallback;
    }
  }

  /// Cuts the image into parts of its full width, from top to bottom. Also returns
  /// the size of the whole image.
  static Future<(List<Uint8List> slices, Size size)> sliceImage(Uint8List bytes, int sliceHeight) async {
    final bitmap = await web.window.createImageBitmap(web.Blob([bytes.toJS].toJS)).toDart;
    try {
      final slices = <Uint8List>[];
      for (var top = 0; top < bitmap.height; top += sliceHeight) {
        final canvas = web.OffscreenCanvas(bitmap.width, min(sliceHeight, bitmap.height - top));
        (canvas.getContext('2d')! as web.OffscreenCanvasRenderingContext2D).drawImage(bitmap, 0, -top);
        final blob = await canvas.convertToBlob(web.ImageEncodeOptions(type: 'image/jpeg', quality: 0.95)).toDart;
        slices.add((await blob.arrayBuffer().toDart).toDart.asUint8List());
      }
      return (slices, Size(bitmap.width.toDouble(), bitmap.height.toDouble()));
    } finally {
      bitmap.close();
    }
  }

  static void reload() => web.window.location.reload();
}

class _NoStore implements FileStore {
  @override
  Future<Map<String, Uint8List>> readAll() async => {};

  @override
  Future<void> apply(Map<String, Uint8List> changed, Set<String> deleted) async {}
}
