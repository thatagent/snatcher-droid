/// Censors images in the background of browser builds. Compiled on its own by
/// `tool/build_censor_worker.sh`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:web/web.dart' as web;

import 'package:lolisnatcher/src/censor/censor_animation.dart';
import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/censor/censor_detector.dart';
import 'package:lolisnatcher/src/censor/censor_motion.dart';
import 'package:lolisnatcher/src/censor/censor_protocol_web.dart';
import 'package:lolisnatcher/src/censor/censor_renderer.dart';
import 'package:lolisnatcher/src/censor/censor_surface_web.dart';

@JS('self')
external web.DedicatedWorkerGlobalScope get _scope;

@JS('importScripts')
external void _importScripts(String url);

@JS('ort')
external _Ort get _ort;

extension type _Ort._(JSObject _) implements JSObject {
  external _OrtEnvironment get env;
  @JS('InferenceSession')
  external _OrtSessions get sessions;
}

extension type _OrtEnvironment._(JSObject _) implements JSObject {
  external JSObject get wasm;
  external String logLevel;
}

extension type _OrtSessions._(JSObject _) implements JSObject {
  external JSPromise<_OrtSession> create(JSUint8Array model, JSObject options);
}

extension type _OrtSession._(JSObject _) implements JSObject {
  external JSArray<JSString> get inputNames;
  external JSArray<JSString> get outputNames;
  external JSPromise<JSObject> run(JSObject inputs);
}

@JS('ort.Tensor')
extension type _OrtTensor._(JSObject _) implements JSObject {
  external factory _OrtTensor(String type, JSFloat32Array data, JSArray<JSNumber> dimensions);
  external JSPromise<JSFloat32Array> getData();
  external void dispose();
}

@JS('ImageDecoder')
extension type _ImageDecoder._(JSObject _) implements JSObject {
  external factory _ImageDecoder(JSObject options);
  external JSObject get tracks;
  external JSPromise<JSObject> decode(JSObject options);
  external void close();
}

/// Only one model runs at a time. Tasks with a higher priority don't have to
/// wait until a long animation is done.
abstract final class _Turns {
  static final List<(int, Completer<void>)> _waiting = [];
  static bool _isBusy = false;

  static Future<T> run<T>(CensorTask task, Future<T> Function() action) async {
    // A model blocks everything, this receives the messages sent in the meantime
    await Future<void>.delayed(Duration.zero);
    _checkCancelled(task);
    if (_isBusy) {
      final turn = Completer<void>();
      final index = _waiting.indexWhere((other) => other.$1 < task.priority);
      _waiting.insert(index < 0 ? _waiting.length : index, (task.priority, turn));
      await turn.future;
    }
    _isBusy = true;
    try {
      _checkCancelled(task);
      return await action();
    } finally {
      if (_waiting.isEmpty) {
        _isBusy = false;
      } else {
        _waiting.removeAt(0).$2.complete();
      }
    }
  }
}

final Set<int> _running = {};

void _checkCancelled(CensorTask task) {
  if (!_running.contains(task.id)) throw const _Cancelled();
}

class _Cancelled implements Exception {
  const _Cancelled();
}

abstract final class _Models {
  static bool? _isGpuUsed;
  static final Map<CensorModel, Future<_OrtSession>> _sessions = {};
  static final Map<CensorModel, Future<JSUint8Array>> _files = {};

  /// Next to the worker's folder.
  static String _url(CensorModel model) => '../assets/${model.asset}';

  static Future<void> _loadRuntime({required bool useGpu}) async {
    if (_isGpuUsed != null) return;

    bool hasGpu = false;
    if (useGpu) {
      try {
        final gpu = _scope.navigator.getProperty<JSObject?>('gpu'.toJS);
        final adapter = await gpu?.callMethod<JSPromise<JSObject?>>('requestAdapter'.toJS).toDart;
        final info = adapter?.getProperty<JSObject?>('info'.toJS);
        hasGpu =
            adapter != null &&
            info?.getProperty<JSBoolean?>('isFallbackAdapter'.toJS)?.toDart != true &&
            adapter.getProperty<JSBoolean?>('isFallbackAdapter'.toJS)?.toDart != true;
      } catch (_) {
        // Not available for workers in all browsers
      }
    }
    _isGpuUsed = hasGpu;
    try {
      _limitMemory();
      _importScripts(hasGpu ? 'ort.webgpu.min.js' : 'ort.wasm.min.js');
    } catch (_) {
      _isGpuUsed = null;
      rethrow;
    }
    _ort.env
      ..logLevel = 'error'
      // More need headers which would block images of other sites
      ..wasm['numThreads'] = 1.toJS
      ..wasm['wasmPaths'] = Uri.parse(_scope.location.href).resolve('.').toString().toJS;
  }

  /// The runtime reserves 4 GB, which phones don't always allow. It needs about 100 MB.
  static void _limitMemory() {
    if (_isMemoryLimited) return;

    _isMemoryLimited = true;
    final webAssembly = (_scope as JSObject).getProperty<JSObject>('WebAssembly'.toJS);
    final original = webAssembly.getProperty<JSFunction>('Memory'.toJS);
    webAssembly['Memory'] = ((JSObject options) {
      final maximum = options.getProperty<JSNumber?>('maximum'.toJS)?.toDartInt ?? 0;
      if (maximum > _maxMemoryPages) options['maximum'] = _maxMemoryPages.toJS;
      return original.callAsConstructor<JSObject>(options);
    }).toJS;
  }

  static bool _isMemoryLimited = false;
  static const int _maxMemoryPages = 1024 * 1024 * 1024 ~/ 65536;

  static Future<JSUint8Array> _download(CensorModel model) async {
    final response = await _scope.fetch(_url(model).toJS).toDart;
    if (!response.ok) throw Exception('Model ${model.file}: ${response.status}');
    return JSUint8Array(await response.arrayBuffer().toDart);
  }

  static Future<_OrtSession> _create(CensorModel model, JSUint8Array bytes) async {
    if (_isGpuUsed!) {
      try {
        final session = await _open(bytes, 'webgpu');
        // Some drivers calculate something else
        final cpu = await _open(bytes, 'wasm');
        final input = Float32List.fromList([for (int i = 0; i < 3 * 64 * 64; i++) (i * 37 % 101) / 100]);
        final expected = await _run(cpu, input, 64, 64), actual = await _run(session, input, 64, 64);
        double difference = 0;
        for (int i = 0; i < expected.length; i++) {
          difference = math.max(difference, (expected[i] - actual[i]).abs());
        }
        if (expected.length == actual.length && difference < 2) return session;
        _log('The graphics card is not reliable: $difference');
      } catch (e) {
        _log('The graphics card can not be used: $e');
      }
    }
    return _open(bytes, 'wasm');
  }

  static Future<_OrtSession> _open(JSUint8Array bytes, String provider) => _ort.sessions
      .create(
        bytes,
        {
              'executionProviders': [provider],
              'graphOptimizationLevel': 'all',
            }.jsify()!
            as JSObject,
      )
      .toDart;

  static Future<Float32List> _run(_OrtSession session, Float32List input, int width, int height) async {
    final tensor = _OrtTensor('float32', input.toJS, [1.toJS, 3.toJS, height.toJS, width.toJS].toJS);
    final result = await session.run(JSObject()..setProperty(session.inputNames.toDart.first, tensor)).toDart;
    final output = result.getProperty<_OrtTensor>(session.outputNames.toDart.first);
    // Belongs to the runtime until it's copied
    final data = Float32List.fromList((await output.getData().toDart).toDart);
    output.dispose();
    tensor.dispose();
    return data;
  }

  static Future<List<CensorFinding>> check(
    web.CanvasImageSource image,
    int width,
    int height,
    CensorConfig config,
    CensorTask task, {
    required bool isThumbnail,
  }) async {
    final passes = CensorPass.plan(config, width, height, isThumbnail: isThumbnail);
    if (passes.isEmpty) return const [];

    final missing = {
      for (final pass in passes)
        if (!_sessions.containsKey(pass.model)) pass.model,
    }.toList();
    if (missing.isNotEmpty) {
      final files = await Future.wait([for (final model in missing) _once(_files, model, () => _download(model))]);
      await _Turns.run(task, () async {
        await _loadRuntime(useGpu: task.useGpu);
        for (final (index, model) in missing.indexed) {
          await _once(_sessions, model, () => _create(model, files[index]));
          // The runtime has its own copy
          unawaited(_files.remove(model));
        }
      });
    }

    final findings = <CensorFinding>[];
    for (final pass in passes) {
      findings.addAll(await _Turns.run(task, () => _checkPass(pass, image, width, height)));
    }
    return findings;
  }

  /// Tries it again the next time if it failed.
  static Future<T> _once<K, T>(Map<K, Future<T>> values, K key, Future<T> Function() create) =>
      values.putIfAbsent(key, () {
        final value = create();
        value.then(
          (_) {},
          onError: (_) {
            values.remove(key);
          },
        );
        return value;
      });

  static Future<List<CensorFinding>> _checkPass(
    CensorPass pass,
    web.CanvasImageSource image,
    int width,
    int height,
  ) async {
    final canvas = web.OffscreenCanvas(pass.inputWidth, pass.inputHeight);
    final context = WebCensorSurface.contextOf(canvas, isRead: true)
      ..fillStyle = '#727272'.toJS
      ..fillRect(0, 0, canvas.width, canvas.height)
      ..imageSmoothingQuality = 'high'
      ..drawImage(
        image,
        pass.area.left * width,
        pass.area.top * height,
        pass.area.width * width,
        pass.area.height * height,
        0,
        0,
        pass.contentWidth,
        pass.contentHeight,
      );
    final pixels = context.getImageData(0, 0, canvas.width, canvas.height).data.toDart;
    final output = await _run(
      (await _sessions[pass.model])!,
      pass.toTensor(pixels.buffer.asUint8List(pixels.offsetInBytes, pixels.length)),
      pass.inputWidth,
      pass.inputHeight,
    );
    return pass.read(output);
  }
}

void _log(String message) => web.console.warn('Censoring: $message'.toJS);

class _Result {
  const _Result(this.status, {this.file, this.findings, this.error});

  final String status;
  final web.Blob? file;
  final List<CensorFinding>? findings;
  final Object? error;
}

abstract final class _Images {
  /// Browsers limit the size of a canvas.
  static const int _maxPixels = 16 * 1000 * 1000;
  static const int _maxAnimationPixels = 700 * 1000;

  static Future<_Result> censor(CensorTask task, CensorConfig config) async {
    final web.Blob file;
    final Uint8List bytes;
    try {
      final response = await _scope.fetch(task.url!.toJS, web.RequestInit(credentials: 'same-origin')).toDart;
      if (!response.ok) return _Result(CensorAnswerStatus.missing, error: response.status);
      file = await response.blob().toDart;
      bytes = (await file.arrayBuffer().toDart).toDart.asUint8List();
    } catch (e) {
      // Also if a site doesn't allow others to read its images
      return _Result(CensorAnswerStatus.failed, error: e);
    }

    try {
      if (task.isStill != true && CensorAnimation.isAnimated(bytes)) {
        final frames = await _Frames.open(bytes, file.type);
        if (frames != null) {
          try {
            return await _censorAnimation(frames, task, config);
          } finally {
            frames.close();
          }
        }
      }
      final image = await _scope.createImageBitmap(file).toDart;
      try {
        return await _censorStill(image, bytes, task, config);
      } finally {
        image.close();
      }
    } catch (e) {
      return _Result(CensorAnswerStatus.failed, error: e);
    }
  }

  static web.OffscreenCanvas _copy(web.CanvasImageSource image, int width, int height, int maxPixels) {
    final scale = math.min(1, math.sqrt(maxPixels / (width * height)));
    final canvas = web.OffscreenCanvas(math.max(1, (width * scale).floor()), math.max(1, (height * scale).floor()));
    WebCensorSurface.contextOf(canvas)
      ..imageSmoothingQuality = 'high'
      ..drawImage(image, 0, 0, canvas.width, canvas.height);
    return canvas;
  }

  static Future<_Result> _censorStill(
    web.ImageBitmap image,
    Uint8List bytes,
    CensorTask task,
    CensorConfig config,
  ) async {
    final width = image.width, height = image.height;
    List<CensorFinding>? findings;
    CensorStyle? cover;
    Object? error;
    try {
      findings = task.findings == null
          ? await _Models.check(
              image,
              width,
              height,
              config,
              task,
              isThumbnail: task.isThumbnail ?? false,
            )
          : CensorFinding.decode(task.findings!.toDart);
    } on _Cancelled {
      rethrow;
    } catch (e) {
      if (config.fallback == CensorFallback.show) rethrow;
      error = e;
      cover = _coverFor(config.fallback);
    }

    final hits = findings == null ? const <CensorHit>[] : CensorHit.resolve(findings, config);
    if (cover == null && !CensorRenderer.isNeeded(config, hits)) {
      return _Result(CensorAnswerStatus.unchanged, findings: findings);
    }

    final canvas = _copy(image, width, height, _maxPixels);
    final surface = WebCensorSurface(canvas, image, sourceWidth: width, sourceHeight: height);
    final renderer = CensorRenderer(surface, config, seed: task.seed);
    if (cover == null) {
      renderer.draw(hits);
    } else {
      renderer.drawWhole(cover);
    }
    final result = await canvas.convertToBlob(_hasTransparency(image) ? _lossless : _lossy).toDart;
    return _Result(CensorAnswerStatus.censored, file: result, findings: findings, error: error);
  }

  static CensorStyle _coverFor(CensorFallback fallback) =>
      CensorStyle(effect: fallback == CensorFallback.hide ? CensorEffect.solid : CensorEffect.blur, strength: 9);

  static final _lossy = web.ImageEncodeOptions(type: 'image/jpeg', quality: 0.93);

  /// Safari uses PNG instead.
  static final _lossless = web.ImageEncodeOptions(type: 'image/webp', quality: 0.95);
  static final _animated = web.ImageEncodeOptions(type: 'image/webp', quality: 0.85);

  static bool _hasTransparency(web.CanvasImageSource image) {
    final canvas = web.OffscreenCanvas(48, 48);
    final pixels = (WebCensorSurface.contextOf(
      canvas,
      isRead: true,
    )..drawImage(image, 0, 0, 48, 48)).getImageData(0, 0, 48, 48).data.toDart;
    for (int i = 3; i < pixels.length; i += 4) {
      if (pixels[i] < 250) return true;
    }
    return false;
  }

  /// A small picture to notice changes.
  static Uint8ClampedList _preview(web.OffscreenCanvas canvas) {
    final small = web.OffscreenCanvas(24, 24);
    return (WebCensorSurface.contextOf(
      small,
      isRead: true,
    )..drawImage(canvas, 0, 0, 24, 24)).getImageData(0, 0, 24, 24).data.toDart;
  }

  static double _difference(Uint8ClampedList a, Uint8ClampedList b) {
    int sum = 0;
    for (int i = 0; i < a.length; i++) {
      sum += (a[i] - b[i]).abs();
    }
    return sum / a.length;
  }

  static Future<_Result> _censorAnimation(_Frames frames, CensorTask task, CensorConfig config) async {
    // Checks more pictures the faster they change, but not all of them
    const maxChecks = 40, minInterval = 0.1;
    final interval = math.max(minInterval, frames.count * 0.1 / maxChecks);
    final motion = CensorMotion();
    final result = <CensorFrame>[];
    List<CensorHit> hits = const [];
    List<CensorFinding> findings = const [];
    Uint8ClampedList? checked;
    double time = 0, checkedTime = double.negativeInfinity;
    bool isChanged = false;
    int width = 0, height = 0;

    for (int i = 0; i < frames.count; i++) {
      _checkCancelled(task);
      final (picture, milliseconds) = await frames.read(i);
      final canvas = _copy(picture.image, picture.width, picture.height, _maxAnimationPixels);
      picture.close();
      width = canvas.width;
      height = canvas.height;

      final preview = _preview(canvas);
      final difference = checked == null ? double.infinity : _difference(checked, preview);
      // Another scene doesn't wait
      if (difference > 25 || (difference > 1.2 && time - checkedTime >= interval)) {
        findings = await _Models.check(canvas, width, height, config, task, isThumbnail: true);
        hits = motion.update(CensorHit.resolve(findings, config), config, time, interval);
        checked = preview;
        checkedTime = time;
      }
      final copy = web.OffscreenCanvas(width, height);
      WebCensorSurface.contextOf(copy).drawImage(canvas, 0, 0);
      if (CensorRenderer.isNeeded(config, hits)) {
        isChanged = true;
        CensorRenderer(
          WebCensorSurface(copy, canvas, sourceWidth: width, sourceHeight: height),
          config,
          seed: task.seed,
        ).draw(hits);
      }
      final blob = await copy.convertToBlob(_animated).toDart;
      result.add(CensorFrame((await blob.arrayBuffer().toDart).toDart.asUint8List(), milliseconds));
      time += milliseconds / 1000;
    }
    if (!isChanged) return const _Result(CensorAnswerStatus.unchanged);

    final bytes = CensorAnimation.create(result, width, height);
    return _Result(
      CensorAnswerStatus.censored,
      file: web.Blob(
        [bytes.toJS].toJS,
        web.BlobPropertyBag(type: CensorAnimation.isWebp(bytes) ? 'image/webp' : 'image/png'),
      ),
    );
  }
}

class _Picture {
  _Picture(this.image, this.width, this.height, this.close);

  final web.CanvasImageSource image;
  final int width;
  final int height;
  final void Function() close;
}

/// Reads the pictures of animated files.
abstract class _Frames {
  int get count;

  Future<(_Picture, int milliseconds)> read(int index);
  void close();

  /// Null if there is only one picture.
  static Future<_Frames?> open(Uint8List bytes, String type) async {
    final format = CensorAnimation.isGif(bytes)
        ? 'image/gif'
        : CensorAnimation.isWebp(bytes)
        ? 'image/webp'
        : CensorAnimation.isPng(bytes)
        ? 'image/png'
        : 'image/avif';
    if (_scope.has('ImageDecoder')) {
      _ImageDecoder? decoder;
      try {
        decoder = _ImageDecoder(
          JSObject()
            ..['data'] = bytes.toJS
            ..['type'] = format.toJS
            ..['preferAnimation'] = true.toJS,
        );
        await decoder.tracks.getProperty<JSPromise>('ready'.toJS).toDart;
        // The number of frames isn't known before all of them were found
        await (decoder as JSObject).getProperty<JSPromise>('completed'.toJS).toDart;
        final track = decoder.tracks.getProperty<JSObject?>('selectedTrack'.toJS);
        final count = track?.getProperty<JSNumber>('frameCount'.toJS).toDartInt ?? 1;
        if (count > 1) return _DecoderFrames(decoder, count);
        decoder.close();
        return null;
      } catch (_) {
        decoder?.close();
      }
    }

    // Safari
    final image = switch (format) {
      'image/gif' => img.GifDecoder().decode(bytes),
      'image/webp' => img.WebPDecoder().decode(bytes),
      'image/png' => img.PngDecoder().decode(bytes),
      _ => throw Exception('$format is not supported'),
    };
    if (image == null) throw Exception('Unknown format');
    return image.numFrames > 1 ? _DartFrames(image) : null;
  }
}

class _DecoderFrames implements _Frames {
  _DecoderFrames(this._decoder, this.count);

  final _ImageDecoder _decoder;

  @override
  final int count;

  @override
  Future<(_Picture, int)> read(int index) async {
    final result = await _decoder.decode(JSObject()..['frameIndex'] = index.toJS).toDart;
    final frame = result.getProperty<web.VideoFrame>('image'.toJS);
    final milliseconds = (frame.duration ?? 100000) ~/ 1000;
    return (
      // ignore: unnecessary_lambdas
      _Picture(frame, frame.displayWidth, frame.displayHeight, () => frame.close()),
      // Browsers do this as well
      milliseconds <= 10 ? 100 : milliseconds,
    );
  }

  @override
  void close() => _decoder.close();
}

class _DartFrames implements _Frames {
  _DartFrames(this._image);

  final img.Image _image;

  @override
  int get count => _image.numFrames;

  @override
  Future<(_Picture, int)> read(int index) async {
    final frame = _image.frames[index];
    final pixels = frame.convert(numChannels: 4).getBytes(order: img.ChannelOrder.rgba);
    final canvas = web.OffscreenCanvas(frame.width, frame.height);
    WebCensorSurface.contextOf(canvas).putImageData(
      web.ImageData(
        Uint8ClampedList.sublistView(pixels).toJS,
        frame.width,
        frame.height.toJS,
      ),
      0,
      0,
    );
    final milliseconds = frame.frameDuration;
    return (_Picture(canvas, frame.width, frame.height, () {}), milliseconds <= 10 ? 100 : milliseconds);
  }

  @override
  void close() {}
}

abstract final class _Videos {
  static final Map<int, CensorMotion> _motions = {};

  static Future<(List<CensorFinding>, web.ImageBitmap?)> censor(CensorTask task, CensorConfig config) async {
    final picture = task.picture!;
    try {
      final width = picture.width, height = picture.height;
      final findings = await _Models.check(
        picture,
        width,
        height,
        config,
        task,
        isThumbnail: config.detail != CensorDetail.thorough,
      );
      if (task.type == 'picture') return (findings, null);

      if (_motions.length > 8) _motions.clear();
      final motion = _motions.putIfAbsent(task.video!, CensorMotion.new);
      final hits = motion.update(CensorHit.resolve(findings, config), config, task.time!, 0);
      final canvas = web.OffscreenCanvas(task.width!, task.height!);
      WebCensorSurface.contextOf(canvas).drawImage(picture, 0, 0, canvas.width, canvas.height);
      CensorRenderer(
        WebCensorSurface(canvas, picture, sourceWidth: width, sourceHeight: height),
        config,
        seed: task.seed,
      ).draw(hits);
      return (findings, canvas.transferToImageBitmap());
    } finally {
      picture.close();
    }
  }
}

JSFloat64Array? _encode(List<CensorFinding>? findings) =>
    findings == null ? null : Float64List.fromList(CensorFinding.encode(findings)).toJS;

(String, CensorConfig)? _config;

Future<void> _onTask(CensorTask task) async {
  if (task.type == 'cancel') {
    _running.remove(task.id);
    return;
  }

  _running.add(task.id);
  try {
    await _answer(task);
  } finally {
    _running.remove(task.id);
  }
}

Future<void> _answer(CensorTask task) async {
  if (_config?.$1 != task.config) _config = (task.config, CensorConfig.fromJson(jsonDecode(task.config)));
  final config = _config!.$2;

  if (task.type != 'image') {
    web.ImageBitmap? picture;
    List<CensorFinding>? findings;
    Object? error;
    try {
      (findings, picture) = await _Videos.censor(task, config);
    } catch (e) {
      error = e;
    }
    _scope.postMessage(
      CensorAnswer(
        id: task.id,
        status: findings == null ? CensorAnswerStatus.failed : CensorAnswerStatus.censored,
        error: error?.toString(),
        findings: _encode(findings),
        picture: picture,
      ),
      [?picture].toJS,
    );
    return;
  }

  final result = await _Images.censor(task, config);
  _scope.postMessage(
    CensorAnswer(
      id: task.id,
      status: result.status,
      error: result.error?.toString(),
      file: result.file,
      findings: _encode(result.findings),
    ),
  );
}

void main() {
  _scope.onmessage = ((web.MessageEvent event) => unawaited(_onTask(event.data! as CensorTask))).toJS;
}
