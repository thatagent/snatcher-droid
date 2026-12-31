import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/rendering.dart' show Matrix4;

import 'package:lolisnatcher/src/censor/censor_detector.dart';
import 'package:lolisnatcher/src/censor/censor_path.dart';
import 'package:lolisnatcher/src/censor/censor_renderer.dart';

/// Draws with a Flutter canvas.
class UiCensorSurface implements CensorSurface {
  /// [canvas] already has to show the [source], or something behind it does. In
  /// this case, [isOverlay] keeps the canvas transparent where nothing is censored.
  UiCensorSurface(this.canvas, this.source, {ui.Size? size, this.noiseTile, this.isOverlay = false})
    : width = size?.width ?? source.width.toDouble(),
      height = size?.height ?? source.height.toDouble();

  static ui.Image? loadedNoiseTile;
  static Future<ui.Image>? _noiseTile;

  /// See [CensorNoise.tile].
  static Future<ui.Image> loadNoiseTile() => _noiseTile ??= () async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(CensorNoise.tile);
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: CensorNoise.size,
      height: CensorNoise.size,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final codec = await descriptor.instantiateCodec();
    final image = (await codec.getNextFrame()).image;
    codec.dispose();
    descriptor.dispose();
    buffer.dispose();
    return loadedNoiseTile = image;
  }();

  final ui.Canvas canvas;

  /// Can have another resolution than the canvas.
  final ui.Image source;

  /// See [loadNoiseTile].
  final ui.Image? noiseTile;
  final bool isOverlay;

  @override
  final double width;
  @override
  final double height;

  final List<ui.Image> _temporary = [];

  /// Has to be called after the picture was drawn.
  void dispose() {
    for (final image in _temporary) {
      image.dispose();
    }
  }

  static ui.Path _path(CensorPath path) {
    final result = ui.Path();
    for (final CensorPath(:x, :y, :segments) in [path, ...path.others]) {
      result.moveTo(x, y);
      for (final points in segments) {
        if (points.length == 2) {
          result.lineTo(points[0], points[1]);
        } else {
          result.cubicTo(points[0], points[1], points[2], points[3], points[4], points[5]);
        }
      }
      result.close();
    }
    return result;
  }

  /// The part of [source] which is behind [area].
  ui.Rect _source(ui.Rect area) => ui.Rect.fromLTRB(
    area.left / width * source.width,
    area.top / height * source.height,
    area.right / width * source.width,
    area.bottom / height * source.height,
  );

  ui.Rect _visible(CensorRect area) =>
      ui.Rect.fromLTRB(area.left, area.top, area.right, area.bottom).intersect(ui.Rect.fromLTWH(0, 0, width, height));

  @override
  void begin(CensorPath? clip, {List<CensorPath> outside = const []}) {
    canvas.save();
    if (clip != null) canvas.clipPath(_path(clip));
    for (final path in outside) {
      canvas.clipPath(
        _path(path)
          ..fillType = ui.PathFillType.evenOdd
          ..addRect(ui.Rect.fromLTRB(-width, -height, width * 2, height * 2)),
      );
    }
  }

  @override
  void end() => canvas.restore();

  @override
  void reveal() {
    final area = ui.Rect.fromLTWH(0, 0, width, height);
    if (isOverlay) {
      canvas.drawRect(area, ui.Paint()..blendMode = ui.BlendMode.clear);
    } else {
      canvas.drawImageRect(source, _source(area), area, ui.Paint()..filterQuality = ui.FilterQuality.medium);
    }
  }

  ui.Image _shrink(ui.Rect area, int columns, int rows) {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImageRect(
      source,
      _source(area),
      ui.Rect.fromLTWH(0, 0, columns.toDouble(), rows.toDouble()),
      // Uses the average of the pixels
      ui.Paint()..filterQuality = ui.FilterQuality.medium,
    );
    final picture = recorder.endRecording();
    final image = picture.toImageSync(columns, rows);
    picture.dispose();
    _temporary.add(image);
    return image;
  }

  @override
  void mosaic(CensorRect area, double block) {
    final visible = _visible(area);
    if (visible.isEmpty) return;

    final columns = (visible.width / block).ceil(), rows = (visible.height / block).ceil();
    final small = _shrink(visible, columns, rows);
    canvas.drawImageRect(
      small,
      ui.Rect.fromLTWH(0, 0, columns.toDouble(), rows.toDouble()),
      visible,
      ui.Paint()
        ..filterQuality = ui.FilterQuality.none
        ..isAntiAlias = false,
    );
  }

  @override
  void blur(CensorRect area, double radius) {
    final visible = _visible(area);
    if (visible.isEmpty) return;

    // A small picture is enough and much faster to blur
    final scale = math.min(1, 6 / radius).toDouble();
    final columns = math.max(1, (visible.width * scale).round()), rows = math.max(1, (visible.height * scale).round());
    final small = _shrink(visible, columns, rows);
    canvas
      ..save()
      ..clipRect(visible)
      ..drawImageRect(
        small,
        ui.Rect.fromLTWH(0, 0, columns.toDouble(), rows.toDouble()),
        visible,
        ui.Paint()
          ..filterQuality = ui.FilterQuality.low
          ..imageFilter = ui.ImageFilter.blur(sigmaX: radius, sigmaY: radius, tileMode: ui.TileMode.clamp),
      )
      ..restore();
  }

  @override
  void noise(CensorRect area, double grain, double opacity, int seed) {
    final visible = _visible(area);
    final tile = noiseTile;
    if (visible.isEmpty) return;
    if (tile == null) {
      canvas.drawRect(visible, ui.Paint()..color = const ui.Color(0xFF808080));
      return;
    }
    final random = math.Random(seed);
    canvas.drawRect(
      visible,
      ui.Paint()
        ..color = ui.Color.fromRGBO(0, 0, 0, opacity)
        ..shader = ui.ImageShader(
          tile,
          ui.TileMode.repeated,
          ui.TileMode.repeated,
          (Matrix4.translationValues(
            random.nextInt(64) * grain,
            random.nextInt(64) * grain,
            0,
          )..scaleByDouble(grain, grain, 1, 1)).storage,
          filterQuality: ui.FilterQuality.none,
        ),
    );
  }

  static ui.Color _color(int color, [double opacity = 1]) {
    final result = ui.Color(color);
    return opacity == 1 ? result : result.withValues(alpha: result.a * opacity);
  }

  @override
  void fill(CensorPath path, int color, double opacity) =>
      canvas.drawPath(_path(path), ui.Paint()..color = _color(color, opacity));

  @override
  void stroke(CensorPath path, int color, double width, {double dash = 0, double glow = 0}) {
    ui.Path line = _path(path);
    if (dash > 0) {
      final whole = line;
      line = ui.Path();
      for (final metric in whole.computeMetrics()) {
        // Without a gap that's shorter than the others
        final count = math.max(1, (metric.length / (dash * 1.8)).round());
        final step = metric.length / count;
        for (int i = 0; i < count; i++) {
          line.addPath(metric.extractPath(i * step, i * step + step * dash / (dash * 1.8)), ui.Offset.zero);
        }
      }
    }
    final paint = ui.Paint()
      ..style = ui.PaintingStyle.stroke
      ..strokeJoin = ui.StrokeJoin.round
      ..strokeWidth = width
      ..color = _color(color);
    if (glow > 0) {
      canvas.drawPath(
        line,
        ui.Paint()
          ..style = ui.PaintingStyle.stroke
          ..strokeWidth = width + glow
          ..color = _color(color, 0.9)
          ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, glow),
      );
    }
    canvas.drawPath(line, paint);
  }

  static TextPainter _layout(String text, double size, ui.Paint? foreground, int color) => TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontSize: size,
        height: 1,
        fontWeight: FontWeight.w800,
        color: foreground == null ? _color(color) : null,
        foreground: foreground,
      ),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();

  @override
  void text(String text, double x, double y, double size, int color, {int? outlineColor, double angle = 0}) {
    canvas
      ..save()
      ..translate(x, y);
    if (angle != 0) canvas.rotate(angle);
    if (outlineColor != null && _color(outlineColor).a > 0) {
      _paintText(
        _layout(
          text,
          size,
          ui.Paint()
            ..style = ui.PaintingStyle.stroke
            ..strokeJoin = ui.StrokeJoin.round
            ..strokeWidth = size * 0.16
            ..color = _color(outlineColor),
          color,
        ),
      );
    }
    _paintText(_layout(text, size, null, color));
    canvas.restore();
  }

  void _paintText(TextPainter painter) {
    painter
      ..paint(canvas, ui.Offset(-painter.width / 2, -painter.height / 2))
      ..dispose();
  }

  @override
  double measureText(String text, double size) {
    final painter = _layout(text, size, null, 0xFF000000);
    final width = painter.width;
    painter.dispose();
    return width;
  }
}
