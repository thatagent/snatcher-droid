import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/censor/censor_detector.dart';
import 'package:lolisnatcher/src/censor/censor_motion.dart';
import 'package:lolisnatcher/src/censor/censor_renderer.dart';
import 'package:lolisnatcher/src/censor/censor_surface_ui.dart';
import 'package:lolisnatcher/src/censor/censor_timeline.dart';
import 'package:lolisnatcher/src/censor/censor_turns.dart';

const _red = 0xFFFF0000, _blue = 0xFF0000FF, _green = 0xFF00FF00;

CensorConfig _config(CensorStyle style, {CensorPart part = CensorPart.face, bool reverse = false}) =>
    CensorConfig(enabled: true, reverse: reverse).withPart(part, CensorPartConfig(enabled: true, style: style));

CensorHit _hit(double left, double top, double right, double bottom, {CensorPart part = CensorPart.face}) =>
    CensorHit(part, CensorRect(left, top, right, bottom), 0.9);

/// Draws on a 200x100 image, which is green on the left and blue on the right.
Future<int Function(int x, int y)> _draw(CensorConfig config, List<CensorHit> hits, {CensorStyle? whole}) async {
  ui.Image paint(void Function(ui.Canvas canvas) draw) {
    final recorder = ui.PictureRecorder();
    draw(ui.Canvas(recorder));
    return recorder.endRecording().toImageSync(200, 100);
  }

  final source = paint(
    (canvas) => canvas
      ..drawRect(const ui.Rect.fromLTWH(0, 0, 100, 100), ui.Paint()..color = const ui.Color(_green))
      ..drawRect(const ui.Rect.fromLTWH(100, 0, 100, 100), ui.Paint()..color = const ui.Color(_blue)),
  );
  final noise = await UiCensorSurface.loadNoiseTile();
  final result = paint((canvas) {
    canvas.drawImage(source, ui.Offset.zero, ui.Paint());
    final renderer = CensorRenderer(UiCensorSurface(canvas, source, noiseTile: noise), config, seed: 5);
    whole == null ? renderer.draw(hits) : renderer.drawWhole(whole);
  });
  final data = (await result.toByteData())!;
  return (x, y) {
    final rgba = data.getUint32((y * 200 + x) * 4);
    return (rgba >> 8) | ((rgba & 0xFF) << 24);
  };
}

void main() {
  group('settings', () {
    test('are the same after saving', () {
      final config = CensorConfig(
        enabled: true,
        reverse: true,
        thumbnails: false,
        videos: CensorVideos.strict,
        content: CensorContent.drawings,
        detail: CensorDetail.thorough,
        faces: CensorFaces.values.last,
        sensitivity: 0.8,
        fallback: CensorFallback.hide,
        background: const CensorStyle(effect: CensorEffect.noise, strength: 3),
        hideWithoutAllowed: false,
        parts: const {
          CensorPart.femaleGenitals: CensorPartConfig(
            enabled: true,
            style: CensorStyle(
              effect: CensorEffect.solid,
              shape: CensorShape.hexagon,
              color: 0xFF123456,
              texts: ['Denied', 'Nope'],
              border: CensorBorder.glow,
            ),
          ),
        },
        allowed: const {CensorPart.feetExposed: CensorPartConfig(enabled: true)},
      );
      final json = jsonEncode(config.toJson());
      expect(jsonEncode(CensorConfig.fromJson(jsonDecode(json)).toJson()), json);
    });

    test('can be read from unknown or broken values', () {
      for (final json in [
        null,
        'text',
        const <String, dynamic>{},
        const {
          'enabled': 1,
          'videos': 'unknown',
          'sensitivity': double.maxFinite,
          'parts': {'unknown': true, 'face': 'x'},
          'background': {'effect': 5, 'strength': 'x', 'texts': 'x'},
        },
      ]) {
        final config = CensorConfig.fromJson(json);
        expect(config.enabled, isFalse);
        expect(config.videos, CensorVideos.live);
        expect(config.sensitivity, inInclusiveRange(0, 1));
        expect(config.background.effect, CensorConfig.defaultBackground.effect);
      }
    });

    test('only load models which are needed', () {
      const style = CensorStyle();
      expect(CensorModel.neededFor(_config(style).copyWith(parts: const {})), isNotEmpty);
      final faces = CensorConfig(
        enabled: true,
        parts: {
          for (final part in CensorPart.values) part: CensorPartConfig(enabled: part == CensorPart.face),
        },
      );
      expect(CensorModel.neededFor(faces), {CensorModel.photos, CensorModel.faces});
      expect(CensorModel.neededFor(faces.copyWith(content: CensorContent.drawings)), {CensorModel.faces});
      expect(CensorModel.neededFor(faces.copyWith(content: CensorContent.photos)), {CensorModel.photos});
    });
  });

  group('recognition', () {
    test('prepares images of all sizes', () {
      final config = _config(const CensorStyle());
      for (final (width, height) in [(1000, 1000), (1920, 1080), (1000, 20000), (9000, 700), (1, 1), (3, 5000)]) {
        final passes = CensorPass.plan(config, width, height, isThumbnail: false);
        double end = 0;
        for (final pass in passes.where((pass) => pass.model == CensorModel.photos)) {
          expect(pass.inputWidth % 32, 0);
          expect(pass.inputHeight % 32, 0);
          expect(pass.contentWidth, inInclusiveRange(1, pass.inputWidth));
          // Without gaps
          final (start, last) = width > height ? (pass.area.left, pass.area.right) : (pass.area.top, pass.area.bottom);
          expect(start, lessThanOrEqualTo(end));
          end = last;
        }
        expect(end, closeTo(1, 1e-6), reason: '$width x $height');
      }
    });

    test('finds parts in the output of a model', () {
      const area = CensorRect(0, 0.5, 1, 1);
      final pass = CensorPass(CensorModel.faces, area, 320, 160);
      // Three columns with x, y, width, height and the score
      final output = Float32List.fromList([
        ...[160, 162, 40],
        ...[80, 80, 20],
        ...[64, 64, 10],
        ...[32, 32, 10],
        ...[0.9, 0.7, 0.01],
      ]);
      final finding = pass.read(output).single;
      expect(finding.score, closeTo(0.9, 1e-6));
      expect(finding.box.left, closeTo(0.4, 1e-6));
      expect(finding.box.right, closeTo(0.6, 1e-6));
      expect(finding.box.top, closeTo(0.7, 1e-6));
      expect(finding.box.bottom, closeTo(0.8, 1e-6));

      final decoded = CensorFinding.decode(CensorFinding.encode([finding]));
      expect(decoded.single.box.toString(), finding.box.toString());
      expect(decoded.single.model, CensorModel.faces);
    });

    test('depends on the sensitivity and the chosen parts', () {
      const face = CensorFinding(CensorModel.faces, 0, 0.35, CensorRect(0.4, 0.4, 0.6, 0.6));
      final config = _config(const CensorStyle());
      expect(CensorHit.resolve(const [face], config.copyWith(sensitivity: 1)).single.part, CensorPart.face);
      expect(CensorHit.resolve(const [face], config.copyWith(sensitivity: 0)), isEmpty);
      expect(
        CensorHit.resolve(
          const [face],
          config.copyWith(sensitivity: 1).withPart(CensorPart.face, const CensorPartConfig()),
        ),
        isEmpty,
      );
    });
  });

  group('drawing', () {
    final hits = [_hit(0.1, 0.2, 0.4, 0.8)];

    test('covers parts with a color', () async {
      const style = CensorStyle(effect: CensorEffect.solid, shape: CensorShape.rectangle, color: _red);
      final color = await _draw(_config(style), hits);
      expect(color(50, 50), _red);
      expect(color(22, 22), _red);
      expect(color(5, 50), _green);
      expect(color(150, 50), _blue);
    });

    test('uses shapes', () async {
      const style = CensorStyle(effect: CensorEffect.solid, shape: CensorShape.ellipse, color: _red);
      final color = await _draw(_config(style), [_hit(0.25, 0, 0.75, 1)]);
      expect(color(100, 50), _red);
      // Outside of the ellipse, even though it's larger than the part
      expect(color(1, 1), _green);
      expect(color(199, 99), _blue);
    });

    test('mixes colors with mosaic and blur', () async {
      for (final effect in [CensorEffect.mosaic, CensorEffect.blur]) {
        final style = CensorStyle(effect: effect, shape: CensorShape.rectangle, strength: 10);
        final color = await _draw(_config(style), [_hit(0.4, 0.2, 0.6, 0.8)]);
        expect(color(99, 50), isNot(_green), reason: effect.name);
        expect(color(20, 50), _green);
      }
    });

    test('draws rings without censoring', () async {
      const style = CensorStyle(
        effect: CensorEffect.none,
        shape: CensorShape.rectangle,
        border: CensorBorder.solid,
        borderColor: _red,
        borderWidth: 8,
      );
      final color = await _draw(_config(style), hits);
      expect(color(50, 50), _green);
      final row = [for (int x = 0; x < 100; x++) color(x, 50)];
      expect(row, contains(_red));
    });

    test('only shows allowed parts in reverse', () async {
      const style = CensorStyle(effect: CensorEffect.none, shape: CensorShape.rectangle);
      final config = _config(style, reverse: true).copyWith(
        background: const CensorStyle(effect: CensorEffect.solid, color: _red),
      );
      final color = await _draw(config, hits);
      expect(color(50, 50), _green);
      expect(color(5, 5), _red);
      expect(color(150, 50), _red);
      expect(CensorRenderer.isNeeded(config, const []), isTrue);
    });

    test('covers everything if it could not be checked', () async {
      final color = await _draw(const CensorConfig(), const [], whole: const CensorStyle(effect: CensorEffect.solid));
      expect({color(0, 0), color(199, 99), color(100, 50)}, {0xFF000000});
    });

    test('works with all effects, borders and places of texts', () async {
      for (final effect in CensorEffect.values) {
        for (final border in CensorBorder.values) {
          for (final place in CensorTextPlace.values) {
            final style = CensorStyle(
              effect: effect,
              border: border,
              textPlace: place,
              texts: const ['Censored'],
              shape: CensorShape.values[(effect.index + place.index) % CensorShape.values.length],
            );
            // Partly outside
            await _draw(_config(style), [...hits, _hit(-0.2, 0.7, 0.1, 1.4)]);
          }
        }
      }
    });
  });

  group('videos', () {
    final config = _config(const CensorStyle(effect: CensorEffect.solid));

    test('covers move with the parts', () {
      final timeline = CensorTimeline()
        ..add(1, [_hit(0, 0, 0.2, 0.2)])
        ..add(1.4, [_hit(0.1, 0, 0.3, 0.2)]);
      final box = timeline.at(1.2, config)!.single.box;
      expect(box.left, lessThanOrEqualTo(0.05));
      expect(box.right, greaterThanOrEqualTo(0.25));
      expect(timeline.isChecked(1.4), isTrue);
      expect(timeline.isChecked(1.2), isFalse);
      expect(timeline.coveredUntil(1), 1.4);
      expect(timeline.at(3, config), isNull);
    });

    test('fast parts are also covered in between', () {
      CensorPreviewPixels preview(int color) => CensorPreviewPixels(
        Uint8List(CensorPreviewPixels.size * CensorPreviewPixels.size * 4)..fillRange(0, 999, color),
      );
      final timeline = CensorTimeline()
        ..add(0, [_hit(0, 0, 0.2, 0.2)], preview: preview(0))
        ..add(0.4, [_hit(0.4, 0, 0.6, 0.2)], preview: preview(5))
        ..add(0.6, [_hit(0, 0, 0.2, 0.2)], preview: preview(200));
      final hit = timeline.at(0.2, config)!.single;
      expect(hit.box.left, lessThanOrEqualTo(0.2));
      expect(hit.box.right, greaterThanOrEqualTo(0.4));
      // Another scene
      expect(timeline.at(0.5, config), hasLength(2));
    });

    test('new and disappearing parts are always covered', () {
      final timeline = CensorTimeline()
        ..add(0, [_hit(0, 0, 0.2, 0.2)])
        ..add(0.5, [_hit(0.7, 0.7, 0.9, 0.9)]);
      expect(timeline.at(0.02, config), hasLength(2));
      expect(timeline.at(0.48, config), hasLength(2));
    });

    test('parts missed in a single picture stay covered', () {
      final timeline = CensorTimeline()
        ..add(0, [_hit(0, 0, 0.2, 0.2)])
        ..add(0.2, const [])
        ..add(0.4, [_hit(0, 0, 0.2, 0.2)]);
      expect(timeline.at(0.2, config), hasLength(1));
      timeline.removeUntil(0.4);
      expect(timeline.at(0.4, config), hasLength(1));

      final motion = CensorMotion()..update([_hit(0, 0, 0.2, 0.2)], config, 0, 0.1);
      expect(motion.update(const [], config, 0.1, 0.1), hasLength(1));
      expect(motion.update(const [], config, 0.9, 0.1), isEmpty);
    });

    test('are checked before thumbnails', () async {
      final turns = CensorTurns(isLastFirst: true);
      final order = <String>[];
      Future<void> run(String name, int priority) => turns.run(priority, () async {
        await Future<void>.delayed(Duration.zero);
        order.add(name);
      });

      await Future.wait([
        run('running', 0),
        run('thumbnail 1', 0),
        run('thumbnail 2', 0),
        run('image', 1),
        run('video', 2),
        expectLater(turns.run(1, () async => throw StateError('')), throwsStateError),
      ]);
      expect(order, ['running', 'video', 'image', 'thumbnail 2', 'thumbnail 1']);
    });
  });
}
