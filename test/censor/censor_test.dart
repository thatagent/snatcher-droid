import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/censor/censor_detector.dart';
import 'package:lolisnatcher/src/censor/censor_layout.dart';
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
        mergeStyles: true,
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

  group('overlapping parts', () {
    const box = CensorStyle(effect: CensorEffect.solid, shape: CensorShape.rectangle, color: _red);
    const parts = [CensorPart.face, CensorPart.breastsCovered, CensorPart.crotchCovered];
    CensorConfig config(List<CensorStyle> styles, {bool reverse = false}) => CensorConfig(reverse: reverse).withParts({
      for (final (index, part) in parts.indexed)
        part: CensorPartConfig(enabled: true, style: styles[index % styles.length]),
    });
    List<CensorArea> create(CensorConfig config, List<CensorHit> hits, [CensorOverlaps? overlaps]) =>
        CensorLayout.create(hits, config, 1000, 1000, overlaps: overlaps);

    test('share a box if they look the same', () {
      final hits = [_hit(0.1, 0.1, 0.4, 0.4), _hit(0.35, 0.1, 0.7, 0.4, part: CensorPart.breastsCovered)];
      // Sizes and texts don't matter
      final area = create(
        config([
          box,
          box.copyWith(width: 1.1, texts: ['No']),
        ]),
        hits,
      ).single;
      expect(area.outlines, hasLength(1));
      expect(area.box.left, lessThan(100));
      expect(area.box.right, greaterThan(700));
      expect(area.textStyle.texts, ['No']);

      expect(create(config([box]), [hits.first, _hit(0.6, 0.6, 0.9, 0.9)]), hasLength(2));
      expect(create(config([box, box.copyWith(color: _blue)]), hits), hasLength(2));
      expect(create(config([box, box.copyWith(color: _blue)]).copyWith(mergeStyles: true), hits), hasLength(1));
    });

    test('keep their shapes if a common box would cover too much', () async {
      final hits = [_hit(0.1, 0.1, 0.4, 0.4), _hit(0.38, 0.38, 0.7, 0.7)];
      expect(create(config([box]), hits).single.outlines, hasLength(2));

      // Only one border around both
      final color = await _draw(
        config([box.copyWith(color: _green, border: CensorBorder.solid, borderColor: _red, borderWidth: 16)]),
        [_hit(0.55, 0.1, 0.75, 0.55), _hit(0.7, 0.45, 0.9, 0.9)],
      );
      expect(color(145, 50), _green);
      expect(color(110, 80), _blue);
      expect([for (int x = 142; x < 148; x++) color(x, 50)], everyElement(_green));
    });

    test('never show more than before', () async {
      final random = math.Random(3);
      for (int i = 0; i < 40; i++) {
        final styles = [
          for (int j = 0; j < 3; j++)
            CensorStyle(
              effect: CensorEffect.solid,
              color: i.isEven ? _red : 0xFF000000 + j,
              shape: CensorShape.values[(i.isEven ? i : random.nextInt(7)) % 7],
            ),
        ];
        final hits = [
          for (int j = 0; j < 2 + i % 5; j++)
            if ((random.nextDouble() * 0.8, random.nextDouble() * 0.8) case (final x, final y))
              _hit(
                x,
                y,
                x + 0.05 + random.nextDouble() * 0.3,
                y + 0.05 + random.nextDouble() * 0.3,
                part: parts[random.nextInt(3)],
              ),
        ];
        final settings = config(styles).copyWith(mergeStyles: i % 4 == 1);
        final color = await _draw(settings, hits);
        // Each of them on its own
        for (final hit in hits) {
          final path = CensorLayout.create([hit], settings, 200, 100).single.path;
          for (int y = 0; y < 100; y += 3) {
            for (int x = 0; x < 200; x += 3) {
              if (!path.contains(x + 0.5, y + 0.5)) continue;
              // The outermost pixels are mixed
              if (![(-2, 0), (2, 0), (0, -2), (0, 2)].every((d) => path.contains(x + 0.5 + d.$1, y + 0.5 + d.$2))) {
                continue;
              }
              expect(color(x, y), isNot(anyOf(_green, _blue)), reason: '$i: $hit at $x, $y');
            }
          }
        }

        // Nothing is drawn on top of a cover which looks the same
        final areas = create(settings, hits);
        for (final a in areas) {
          for (final b in areas) {
            if (a != b && a.style.looksLike(b.style)) expect(a.overlaps(b), isFalse, reason: '$i');
          }
        }
      }
    });

    test('do not show more than allowed in reverse', () {
      const ring = CensorStyle(effect: CensorEffect.none, shape: CensorShape.ellipse);
      final hits = [_hit(0.1, 0.1, 0.4, 0.4), _hit(0.35, 0.1, 0.7, 0.4)];
      expect(create(config([ring], reverse: true), hits).single.outlines, hasLength(2));
      expect(create(config([ring]), hits).single.outlines, hasLength(1));
    });

    test('are only covered by one of them with different styles', () async {
      // The opaque one hides more, even though it's larger
      const mosaic = CensorStyle(shape: CensorShape.rectangle);
      final order = create(config([mosaic, box]), [
        _hit(0.3, 0.1, 0.5, 0.4),
        _hit(0.1, 0.3, 0.8, 0.7, part: CensorPart.breastsCovered),
      ]);
      expect([for (final area in order) area.level], [CensorLevel.altered, CensorLevel.opaque]);

      // Colors aren't mixed, and the border of the lower one isn't visible
      final color = await _draw(
        config([
          box.copyWith(opacity: 0.5, border: CensorBorder.solid, borderColor: _green, borderWidth: 16),
          box.copyWith(opacity: 0.8, color: 0xFFFFFFFF),
        ]),
        [_hit(0.55, 0.2, 0.75, 0.8), _hit(0.7, 0.2, 0.9, 0.8, part: CensorPart.breastsCovered)],
      );
      expect({for (int x = 142; x < 175; x++) color(x, 50)}, hasLength(1));
    });

    test('do not switch between pictures of a video', () {
      final overlaps = CensorOverlaps();
      final style = config([box]);
      int count(double gap) => create(
        style,
        [_hit(0.1, 0.1, 0.3, 0.3), _hit(0.31 + gap, 0.1, 0.51 + gap, 0.3)],
        overlaps,
      ).length;

      expect(count(0.004), 2);
      expect(count(-0.01), 1);
      expect(count(0.004), 1);
      expect(count(0.1), 2);
      expect(count(0.004), 2);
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
