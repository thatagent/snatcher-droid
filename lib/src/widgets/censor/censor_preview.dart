import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/censor/censor_detector.dart';
import 'package:lolisnatcher/src/censor/censor_renderer.dart';
import 'package:lolisnatcher/src/censor/censor_surface_ui.dart';

/// Shows how [config] censors a wooden figure.
class CensorPreview extends StatelessWidget {
  const CensorPreview({
    required this.config,
    this.part,
    this.isWhole = true,
    this.padding = 0.6,
    super.key,
  });

  /// Width divided by height of the scene.
  static final double aspectRatio = _Figure.size.aspectRatio;

  final CensorConfig config;

  /// Only shows this one.
  final CensorPart? part;

  /// Whether the preview isn't enlarged to the [part].
  final bool isWhole;

  /// Visible space around the enlarged [part], relative to its size.
  final double padding;

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: UiCensorSurface.loadNoiseTile(),
    initialData: UiCensorSurface.loadedNoiseTile,
    builder: (_, noiseTile) => RepaintBoundary(
      child: ClipRect(
        child: CustomPaint(
          size: Size.infinite,
          painter: _PreviewPainter(config, part, isWhole, padding, noiseTile.data),
        ),
      ),
    ),
  );
}

class _PreviewPainter extends CustomPainter {
  const _PreviewPainter(this.config, this.part, this.isWhole, this.padding, this.noiseTile);

  final CensorConfig config;
  final CensorPart? part;
  final bool isWhole;
  final double padding;
  final ui.Image? noiseTile;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final scene = Offset.zero & _Figure.size;
    final hits = _Figure.hits(config, part);
    Rect area = scene;
    if (!isWhole) {
      Rect? box;
      for (final hit in hits) {
        final CensorRect(:left, :top, :right, :bottom) = hit.box;
        final other = Rect.fromLTRB(
          left * scene.width,
          top * scene.height,
          right * scene.width,
          bottom * scene.height,
        );
        box = box?.expandToInclude(other) ?? other;
      }
      if (box != null) area = box.inflate(math.max(box.longestSide * padding, 40));
    }
    // Shows more of the scene if the proportions are different
    final scale = isWhole
        ? math.max(size.width / area.width, size.height / area.height)
        : math.min(size.width / area.width, size.height / area.height);
    final visible = Size(size.width / scale, size.height / scale);
    if (visible.width > scene.width || visible.height > scene.height) {
      area = Rect.fromCenter(center: area.center, width: visible.width, height: visible.height);
    } else {
      area = Rect.fromLTWH(
        (area.center.dx - visible.width / 2).clamp(0, scene.width - visible.width),
        (area.center.dy - visible.height / 2).clamp(0, scene.height - visible.height),
        visible.width,
        visible.height,
      );
    }

    canvas
      ..save()
      ..scale(scale)
      ..translate(-area.left, -area.top);
    paintImage(canvas: canvas, rect: scene, image: _Figure.image, filterQuality: FilterQuality.medium);
    final surface = UiCensorSurface(canvas, _Figure.image, size: _Figure.size, noiseTile: noiseTile);
    CensorRenderer(surface, config).draw(hits);
    surface.dispose();
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PreviewPainter old) =>
      old.config != config ||
      old.part != part ||
      old.isWhole != isWhole ||
      old.padding != padding ||
      old.noiseTile != noiseTile;
}

/// An artist's mannequin from the front and from the back.
abstract final class _Figure {
  static const Size size = Size(1500, 900);
  static const double _front = 510, _back = 990;

  static final ui.Image image = () {
    final recorder = ui.PictureRecorder();
    _draw(Canvas(recorder));
    final picture = recorder.endRecording();
    final image = picture.toImageSync(size.width.toInt(), size.height.toInt());
    picture.dispose();
    return image;
  }();

  static List<Rect> _boxes(CensorPart part, {required bool isEnlarged}) {
    Rect at(double x, double y, double width, double height) =>
        Rect.fromCenter(center: Offset(x, y), width: width, height: height);

    return switch (part) {
      CensorPart.face => [at(_front, 145, 92, 112)],
      CensorPart.eyes => [at(_front, 131, 88, 34)],
      CensorPart.mouth => [at(_front, 176, 44, 24)],
      CensorPart.head => [at(_front, 130, 128, 160), if (!isEnlarged) at(_back, 130, 128, 160)],
      CensorPart.breastsExposed ||
      CensorPart.breastsCovered => [at(_front - 40, 322, 74, 76), at(_front + 40, 322, 74, 76)],
      CensorPart.nipples => [at(_front - 40, 330, 24, 24), at(_front + 40, 330, 24, 24)],
      CensorPart.maleChest => [at(_front, 310, 164, 110)],
      CensorPart.bellyExposed || CensorPart.bellyCovered => [at(_front, 430, 104, 104)],
      CensorPart.armpitsExposed ||
      CensorPart.armpitsCovered => [at(_front - 88, 296, 36, 48), at(_front + 88, 296, 36, 48)],
      CensorPart.femaleGenitals || CensorPart.maleGenitals => [at(_front, 556, 62, 62)],
      CensorPart.crotchCovered => [at(_front, 540, 96, 84)],
      CensorPart.buttocksExposed || CensorPart.buttocksCovered => [at(_back, 530, 146, 104)],
      CensorPart.anusExposed || CensorPart.anusCovered => [at(_back, 552, 30, 30)],
      CensorPart.feetExposed || CensorPart.feetCovered => [at(_front - 44, 842, 62, 56), at(_front + 44, 842, 62, 56)],
    };
  }

  static List<CensorHit> hits(CensorConfig config, CensorPart? only) => [
    for (final part in only == null ? config.enabledParts : {only})
      // They are at the same place
      if (only != null || !_isReplaced(part, config.enabledParts))
        for (final Rect(:left, :top, :right, :bottom) in _boxes(part, isEnlarged: only != null))
          CensorHit(
            part,
            CensorRect(left / size.width, top / size.height, right / size.width, bottom / size.height),
            1,
          ),
  ];

  static bool _isReplaced(CensorPart part, Set<CensorPart> enabled) => switch (part) {
    CensorPart.breastsCovered => enabled.contains(CensorPart.breastsExposed),
    CensorPart.bellyCovered => enabled.contains(CensorPart.bellyExposed),
    CensorPart.armpitsCovered => enabled.contains(CensorPart.armpitsExposed),
    CensorPart.maleGenitals => enabled.contains(CensorPart.femaleGenitals),
    CensorPart.crotchCovered =>
      enabled.contains(CensorPart.femaleGenitals) || enabled.contains(CensorPart.maleGenitals),
    CensorPart.buttocksCovered => enabled.contains(CensorPart.buttocksExposed),
    CensorPart.anusCovered => enabled.contains(CensorPart.anusExposed),
    CensorPart.feetCovered => enabled.contains(CensorPart.feetExposed),
    _ => false,
  };

  static void _draw(Canvas canvas) {
    final scene = Offset.zero & size;
    canvas
      ..clipRect(scene)
      ..drawRect(
        scene,
        Paint()
          ..shader = ui.Gradient.linear(
            Offset.zero,
            scene.bottomRight,
            const [
              Color(0xFF3E6C8F),
              Color(0xFF7FA8A3),
              Color(0xFFE3B77A),
            ],
            const [0, 0.55, 1],
          ),
      );
    // Something which is noticeable when it's censored
    final line = Paint()
      ..color = const Color(0x24FFFFFF)
      ..strokeWidth = 6;
    for (double x = -size.height; x < size.width; x += 60) {
      canvas.drawLine(Offset(x, size.height), Offset(x + size.height, 0), line);
    }
    canvas
      ..drawCircle(const Offset(1330, 170), 90, Paint()..color = const Color(0xFFFFE3A3))
      ..drawOval(
        Rect.fromCenter(center: const Offset(750, 868), width: 1000, height: 50),
        Paint()..color = const Color(0x40000000),
      );
    _drawBody(canvas, _front, isFront: true);
    _drawBody(canvas, _back, isFront: false);
  }

  static const Color _light = Color(0xFFEBC797), _dark = Color(0xFFB98250), _outline = Color(0xFF7A4E2A);

  static void _drawBody(Canvas canvas, double x, {required bool isFront}) {
    void shape(Path path, [void Function(Rect bounds)? drawPattern]) {
      final bounds = path.getBounds();
      canvas
        ..drawPath(
          path,
          Paint()
            ..shader = ui.Gradient.linear(
              bounds.centerLeft,
              bounds.centerRight,
              const [
                _dark,
                _light,
                _light,
                _dark,
              ],
              const [0, 0.3, 0.65, 1],
            ),
        )
        ..save()
        ..clipPath(path);
      drawPattern?.call(bounds);
      canvas
        ..restore()
        ..drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3
            ..color = _outline,
        );
    }

    /// Is [start] wide at the beginning and [end] at the end.
    void limb(Offset from, Offset to, double start, double end) {
      final direction = (to - from) / (to - from).distance;
      final side = Offset(-direction.dy, direction.dx);
      shape(
        Path()
          ..moveTo(from.dx + side.dx * start / 2, from.dy + side.dy * start / 2)
          ..arcToPoint(from - side * (start / 2), radius: Radius.circular(start / 2))
          ..lineTo(to.dx - side.dx * end / 2, to.dy - side.dy * end / 2)
          ..arcToPoint(to + side * (end / 2), radius: Radius.circular(end / 2))
          ..close(),
      );
    }

    // It's clothed to have something with a pattern
    void drawShirt(Rect bounds) {
      canvas.drawRect(bounds, Paint()..color = const Color(0xFFF4F1E8));
      for (double y = 246; y < bounds.bottom; y += 24) {
        canvas.drawRect(Rect.fromLTWH(bounds.left, y, bounds.width, 11), Paint()..color = const Color(0xFF2F4B7C));
      }
    }

    void drawShorts(Rect bounds) {
      canvas.drawRect(bounds, Paint()..color = const Color(0xFFD1495B));
      for (int row = 0; row < 7; row++) {
        for (int column = -4; column < 5; column++) {
          canvas.drawCircle(
            Offset(x + (column + (row.isOdd ? 0.5 : 0)) * 24, 490 + row * 19),
            6,
            Paint()..color = const Color(0xFFFFE8D6),
          );
        }
      }
    }

    void joint(Offset center, double radius) => shape(Path()..addOval(Rect.fromCircle(center: center, radius: radius)));

    Path torso(double top, double bottom, double topWidth, double bottomWidth, double radius) => Path()
      ..moveTo(x - topWidth / 2 + radius, top)
      ..lineTo(x + topWidth / 2 - radius, top)
      ..quadraticBezierTo(x + topWidth / 2, top, x + topWidth / 2, top + radius)
      ..lineTo(x + bottomWidth / 2, bottom - radius)
      ..quadraticBezierTo(x + bottomWidth / 2, bottom, x + bottomWidth / 2 - radius, bottom)
      ..lineTo(x - bottomWidth / 2 + radius, bottom)
      ..quadraticBezierTo(x - bottomWidth / 2, bottom, x - bottomWidth / 2, bottom - radius)
      ..lineTo(x - topWidth / 2, top + radius)
      ..quadraticBezierTo(x - topWidth / 2, top, x - topWidth / 2 + radius, top)
      ..close();

    for (final side in const [-1.0, 1.0]) {
      // Legs
      limb(Offset(x + side * 42, 590), Offset(x + side * 44, 688), 66, 48);
      limb(Offset(x + side * 44, 722), Offset(x + side * 44, 806), 46, 32);
      joint(Offset(x + side * 44, 704), 23);
      shape(
        Path()..addRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(center: Offset(x + side * 46, 845), width: 48, height: 44),
            const Radius.circular(16),
          ),
        ),
      );
      joint(Offset(x + side * 44, 818), 15);
      // Arms
      limb(Offset(x + side * 112, 272), Offset(x + side * 140, 374), 42, 32);
      limb(Offset(x + side * 144, 400), Offset(x + side * 156, 498), 32, 24);
      joint(Offset(x + side * 142, 388), 17);
      joint(Offset(x + side * 106, 262), 24);
      shape(
        Path()..addOval(Rect.fromCenter(center: Offset(x + side * 160, 536), width: 32, height: 54)),
      );
      joint(Offset(x + side * 157, 508), 12);
    }
    limb(Offset(x, 205), Offset(x, 240), 34, 38);
    joint(Offset(x, 480), 40);
    shape(torso(372, 470, 128, 108, 26), drawShirt);
    shape(torso(238, 384, 192, 140, 36), drawShirt);
    shape(torso(478, 588, 136, 158, 34), drawShorts);
    shape(Path()..addOval(Rect.fromCenter(center: Offset(x, 134), width: 108, height: 142)));

    final details = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 4
      ..color = _outline;
    if (isFront) {
      for (final side in const [-1.0, 1.0]) {
        canvas.drawOval(
          Rect.fromCenter(center: Offset(x + side * 21, 132), width: 13, height: 17),
          Paint()..color = _outline,
        );
        canvas.drawLine(Offset(x + side * 13, 113), Offset(x + side * 30, 112), details);
      }
      canvas
        ..drawLine(Offset(x, 140), Offset(x - 4, 156), details)
        ..drawArc(Rect.fromCenter(center: Offset(x, 170), width: 32, height: 20), 0.4, math.pi - 0.8, false, details);
    }
  }
}
