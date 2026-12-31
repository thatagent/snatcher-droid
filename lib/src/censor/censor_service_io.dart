import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';

import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:path_provider/path_provider.dart';

import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/censor/censor_detector.dart';
import 'package:lolisnatcher/src/censor/censor_layout.dart';
import 'package:lolisnatcher/src/censor/censor_renderer.dart';
import 'package:lolisnatcher/src/censor/censor_surface_ui.dart';
import 'package:lolisnatcher/src/censor/censor_timeline.dart';
import 'package:lolisnatcher/src/censor/censor_turns.dart';
import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/utils/logger.dart';

/// Censors images with the models which are part of the app.
class CensorService {
  CensorService._() {
    SettingsHandler.instance.censoring.listen((_) {
      revision++;
      // They look different now
      PaintingBinding.instance.imageCache.clear();
      if (!config.enabled) _closeSessions();
    });
  }

  static final CensorService instance = CensorService._();

  static CensorConfig get config => SettingsHandler.instance.censoring.value;

  static const Duration _idleTimeout = Duration(minutes: 2);

  /// Changes together with [config].
  int revision = 0;

  final CensorTurns _turns = CensorTurns(isLastFirst: true);
  final Map<CensorModel, Future<OrtSession>> _sessions = {};
  Timer? _idleTimer;

  /// The last one was used last.
  final Map<String, List<CensorFinding>> _findings = {};

  /// [key] identifies the image if it could be checked again. Images with a higher [priority] go first.
  Future<List<CensorFinding>> check(
    ui.Image image,
    CensorConfig config, {
    required bool isThumbnail,
    required int priority,
    String? key,
  }) async {
    final models = [for (final model in CensorModel.neededFor(config)) model.index].join();
    final cacheKey = key == null ? null : '$models|${config.detail.name}|$isThumbnail|$key';
    final cached = _findings.remove(cacheKey);
    if (cached != null) return _findings[cacheKey!] = cached;

    final findings = <CensorFinding>[];
    // Most models need the same picture
    (CensorPass, Float32List)? input;
    for (final pass in CensorPass.plan(config, image.width, image.height, isThumbnail: isThumbnail)) {
      await _turns.run(priority, () async {
        Float32List? tensor = input != null && input!.$1.hasSameInput(pass) ? input!.$2 : null;
        if (tensor == null) {
          tensor = pass.toTensor(await _read(image, pass));
          input = (pass, tensor);
        }
        findings.addAll(pass.read(await _run(pass, tensor)));
      });
    }

    if (cacheKey != null) {
      _findings[cacheKey] = findings;
      if (_findings.length > 3000) _findings.remove(_findings.keys.first);
    }
    return findings;
  }

  static Future<Uint8List> _read(ui.Image image, CensorPass pass) async {
    final CensorRect(:left, :top, :right, :bottom) = pass.area;
    return readPixels(
      pass.inputWidth,
      pass.inputHeight,
      (canvas) => canvas
        ..drawColor(const Color(CensorPass.paddingColor), BlendMode.src)
        ..drawImageRect(
          image,
          Rect.fromLTRB(
            left * image.width,
            top * image.height,
            right * image.width,
            bottom * image.height,
          ),
          Rect.fromLTWH(0, 0, pass.contentWidth.toDouble(), pass.contentHeight.toDouble()),
          Paint()..filterQuality = FilterQuality.medium,
        ),
    );
  }

  /// The pixels of what [draw] draws, as RGBA.
  static Future<Uint8List> readPixels(int width, int height, void Function(Canvas canvas) draw) async {
    final image = await _toImage(width, height, draw);
    try {
      final data = await image.toByteData();
      return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      image.dispose();
    }
  }

  static Future<ui.Image> _toImage(int width, int height, void Function(Canvas canvas) draw) async {
    final recorder = ui.PictureRecorder();
    draw(Canvas(recorder));
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(width, height);
    } finally {
      picture.dispose();
    }
  }

  Future<List<double>> _run(CensorPass pass, Float32List tensor) async {
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleTimeout, _closeSessions);

    final session = await (_sessions[pass.model] ??= _open(pass.model));
    final input = await OrtValue.fromList(tensor, [1, 3, pass.inputHeight, pass.inputWidth]);
    Map<String, OrtValue>? outputs;
    try {
      outputs = await session.run({session.inputNames.first: input});
      final output = await outputs.values.first.asFlattenedList();
      return output is List<double> ? output : Float64List.fromList(output.cast<double>());
    } finally {
      await input.dispose();
      for (final output in outputs?.values ?? const <OrtValue>[]) {
        await output.dispose();
      }
    }
  }

  Future<OrtSession> _open(CensorModel model) async {
    try {
      final data = await rootBundle.load(model.asset);
      // The runtime needs a file. The size changes if an update has another model.
      final directory = await getTemporaryDirectory();
      final file = File('${directory.path}${Platform.pathSeparator}censor_${model.file}_${data.lengthInBytes}.onnx');
      if (!file.existsSync() || file.lengthSync() != data.lengthInBytes) {
        final part = File('${file.path}.part');
        await part.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
        await part.rename(file.path);
      }
      return await OnnxRuntime().createSession(
        file.path,
        options: OrtSessionOptions(intraOpNumThreads: (Platform.numberOfProcessors ~/ 2).clamp(1, 4)),
      );
    } catch (_) {
      // Tried again with the next image
      unawaited(_sessions.remove(model));
      rethrow;
    }
  }

  void _closeSessions() {
    _idleTimer?.cancel();
    final sessions = [..._sessions.values];
    _sessions.clear();
    // Not while one is used
    unawaited(
      _turns.run(0, () async {
        for (final session in sessions) {
          try {
            await (await session).close();
          } catch (_) {
            // It couldn't be opened
          }
        }
      }),
    );
  }

  /// A copy of the [image] with everything censored, or null if there is nothing to censor.
  Future<ui.Image?> draw(
    ui.Image image,
    CensorConfig config,
    List<CensorHit> hits, {
    required int seed,
    CensorOverlaps? overlaps,
  }) async {
    if (!CensorRenderer.isNeeded(config, hits)) return null;

    return _draw(image, (surface) => CensorRenderer(surface, config, seed: seed, overlaps: overlaps).draw(hits));
  }

  /// For an [image] which couldn't be checked. Null if it should be shown as it is.
  Future<ui.Image?> cover(ui.Image image, CensorConfig config, Object error, StackTrace stackTrace) async {
    logError(error, stackTrace);
    final style = coverStyle(config);
    if (style == null) return null;

    return _draw(image, (surface) => CensorRenderer(surface, config).drawWhole(style));
  }

  static void logError(Object error, StackTrace stackTrace) =>
      Logger.Inst().log('Censoring failed: $error', 'CensorService', 'logError', LogTypes.exception, s: stackTrace);

  /// For pictures which couldn't be checked.
  static CensorStyle? coverStyle(CensorConfig config) => switch (config.fallback) {
    CensorFallback.blur => const CensorStyle(effect: CensorEffect.blur, strength: 9),
    CensorFallback.hide => const CensorStyle(effect: CensorEffect.solid),
    CensorFallback.show => null,
  };

  Future<ui.Image> _draw(ui.Image image, void Function(CensorSurface surface) draw) async {
    final noiseTile = await UiCensorSurface.loadNoiseTile();
    UiCensorSurface? surface;
    try {
      return await _toImage(image.width, image.height, (canvas) {
        canvas.drawImage(image, Offset.zero, Paint());
        draw(surface = UiCensorSurface(canvas, image, noiseTile: noiseTile));
      });
    } finally {
      surface?.dispose();
    }
  }

  static Future<CensorPreviewPixels> readPreview(ui.Image image) async {
    const size = CensorPreviewPixels.size;
    return CensorPreviewPixels(
      await readPixels(
        size,
        size,
        (canvas) => canvas.drawImageRect(
          image,
          Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
          Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()),
          Paint()..filterQuality = FilterQuality.medium,
        ),
      ),
    );
  }
}
