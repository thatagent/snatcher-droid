/// Draws the covers and rings, see [CensorRenderer].
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/censor/censor_detector.dart';

/// What the renderer needs from a canvas. There is one for Flutter and one for browsers.
///
/// All values are in pixels of the image. Everything between [begin] and [end]
/// only appears inside of a path.
abstract class CensorSurface {
  double get width;
  double get height;

  void begin(CensorPath clip);
  void end();

  /// Shows what was there before anything was drawn.
  void reveal();

  /// Shows the image in blocks. Doesn't use what was already drawn, like [blur].
  void mosaic(CensorRect area, double block);
  void blur(CensorRect area, double radius);

  /// Repeats [CensorNoise.tile] with [grain] pixels for each of its pixels.
  void noise(CensorRect area, double grain, double opacity, int seed);

  void fill(CensorPath path, int color, double opacity);
  void stroke(CensorPath path, int color, double width, {double dash = 0, double glow = 0});

  /// Draws a line of bold text around the given center.
  void text(String text, double x, double y, double size, int color, {int? outlineColor, double angle = 0});
  double measureText(String text, double size);
}

abstract final class CensorNoise {
  static const int size = 128;

  /// Gray pixels as RGBA.
  static final Uint8List tile = () {
    final random = math.Random(7);
    final pixels = Uint8List(size * size * 4);
    for (int i = 0; i < pixels.length; i += 4) {
      pixels[i] = pixels[i + 1] = pixels[i + 2] = random.nextInt(256);
      pixels[i + 3] = 255;
    }
    return pixels;
  }();
}

/// Points of lines and curves. A line has one, a curve has three.
class CensorPath {
  CensorPath(this.x, this.y, this.segments);

  /// [box] is the area which has to be covered.
  factory CensorPath.shape(CensorShape shape, CensorRect box) {
    final CensorRect(:left, :top, :right, :bottom, :centerX, :centerY, :width, :height) = box;
    switch (shape) {
      case CensorShape.rectangle:
        return CensorPath.polygon([(left, top), (right, top), (right, bottom), (left, bottom)]);
      case CensorShape.rounded:
        return CensorPath._rounded(box, math.min(width, height) * 0.2, math.min(width, height) * 0.2);
      case CensorShape.ellipse || CensorShape.circle:
        return CensorPath._rounded(box, width / 2, height / 2);
      case CensorShape.hexagon:
        return CensorPath.polygon([
          (left, centerY),
          (left + width / 4, top),
          (right - width / 4, top),
          (right, centerY),
          (right - width / 4, bottom),
          (left + width / 4, bottom),
        ]);
      case CensorShape.star:
        return CensorPath.polygon([
          for (int i = 0; i < 10; i++)
            if ((i.isEven ? 0.5 : 0.25, i * math.pi / 5 - math.pi / 2) case (final radius, final angle))
              (centerX + math.cos(angle) * radius * width, centerY + math.sin(angle) * radius * height),
        ]);
      case CensorShape.heart:
        double x(double value) => left + width * value;
        double y(double value) => top + height * value;
        return CensorPath(x(0.5), y(0.27), [
          [x(0.44), y(0.08), x(0.31), y(0), x(0.22), y(0)],
          [x(0.08), y(0), x(0), y(0.14), x(0), y(0.29)],
          [x(0), y(0.56), x(0.28), y(0.78), x(0.5), y(1)],
          [x(0.72), y(0.78), x(1), y(0.56), x(1), y(0.29)],
          [x(1), y(0.14), x(0.92), y(0), x(0.78), y(0)],
          [x(0.69), y(0), x(0.56), y(0.08), x(0.5), y(0.27)],
        ]);
    }
  }

  factory CensorPath.polygon(List<(double, double)> points) => CensorPath(points.first.$1, points.first.$2, [
    for (final (x, y) in points.skip(1)) [x, y],
  ]);

  factory CensorPath._rounded(CensorRect box, double radiusX, double radiusY) {
    final CensorRect(:left, :top, :right, :bottom) = box;
    // Distance of the control points, so that curves look like circles
    final x = radiusX * 0.4477, y = radiusY * 0.4477;
    return CensorPath(left + radiusX, top, [
      [right - radiusX, top],
      [right - x, top, right, top + y, right, top + radiusY],
      [right, bottom - radiusY],
      [right, bottom - y, right - x, bottom, right - radiusX, bottom],
      [left + radiusX, bottom],
      [left + x, bottom, left, bottom - y, left, bottom - radiusY],
      [left, top + radiusY],
      [left, top + y, left + x, top, left + radiusX, top],
    ]);
  }

  final double x;
  final double y;
  final List<List<double>> segments;
}

class _Region {
  _Region(this.hit, this.style, this.box, this.index);

  final CensorHit hit;
  final CensorStyle style;

  /// Of the shape, in pixels.
  final CensorRect box;
  final int index;

  late final CensorPath path = CensorPath.shape(style.shape, box);
}

class CensorRenderer {
  CensorRenderer(this.surface, this.config, {this.seed = 0});

  final CensorSurface surface;
  final CensorConfig config;

  /// Selects the texts, so that they stay the same for an image.
  final int seed;

  /// Whether [draw] would change anything.
  static bool isNeeded(CensorConfig config, List<CensorHit> hits) =>
      hits.isNotEmpty || (config.reverse && config.hideWithoutAllowed);

  /// The same for all sizes of an image. Their file names usually contain its hash.
  static int seedFor(String url) {
    final name = RegExp('[0-9a-f]{16,}').firstMatch(url)?[0] ?? url;
    int hash = 0;
    for (final unit in name.codeUnits) {
      hash = (hash * 31 + unit) & 0xFFFFFF;
    }
    return hash;
  }

  double get _shortSide => math.min(surface.width, surface.height);

  void draw(List<CensorHit> hits) {
    if (!isNeeded(config, hits)) return;

    final regions =
        [
            for (final hit in hits)
              // Doesn't change between the pictures of a video, so that the texts stay the same
              _region(hit, hits.where((other) => other.part == hit.part && other.box.left < hit.box.left).length),
          ]
          // Parts of large images are drawn on their own
          ..removeWhere((region) => !_isVisible(region))
          ..sort((a, b) => b.box.area.compareTo(a.box.area));

    if (config.reverse) {
      drawWhole(config.background);
      for (final region in regions) {
        surface.begin(region.path);
        surface.reveal();
        surface.end();
      }
    }
    for (final region in regions) {
      if (region.style.effect == CensorEffect.none) continue;
      surface.begin(region.path);
      _drawEffect(region.style, region.box, math.min(region.box.width, region.box.height), region.path);
      surface.end();
    }
    for (final region in regions) {
      _drawBorder(region);
    }
    for (final region in regions) {
      _drawText(region);
    }
  }

  bool _isVisible(_Region region) {
    final box = region.box;
    // The border and the text can be outside of it
    final margin = _shortSide * 0.15;
    return box.right + margin > 0 &&
        box.bottom + margin > 0 &&
        box.left - margin < surface.width &&
        box.top - margin < surface.height;
  }

  /// Covers everything. Only uses the effect of the style.
  void drawWhole(CensorStyle style) {
    final box = CensorRect(0, 0, surface.width, surface.height);
    final path = CensorPath.shape(CensorShape.rectangle, box);
    surface.begin(path);
    _drawEffect(style, box, _shortSide / 2.5, path);
    surface.end();
  }

  _Region _region(CensorHit hit, int index) {
    final style = config.part(hit.part).style;
    final cover = style.shape.cover;
    final minSize = math.max(4, _shortSide * 0.02).toDouble();
    double width = math.max(minSize, hit.box.width * surface.width) * cover * style.width;
    double height = math.max(minSize, hit.box.height * surface.height) * cover * style.height;
    if (style.shape == CensorShape.circle) {
      height = width = math.max(width, height / style.height * style.width);
    }
    final x = hit.box.centerX * surface.width, y = hit.box.centerY * surface.height;
    return _Region(
      hit,
      style,
      CensorRect(x - width / 2, y - height / 2, x + width / 2, y + height / 2),
      index,
    );
  }

  /// [size] is what the effect is relative to.
  void _drawEffect(CensorStyle style, CensorRect box, double size, CensorPath path) {
    final strength = (style.strength - 1) / 9;
    // Between two values, with the same factor for each step
    double scaled(double first, double last) => first * math.pow(last / first, strength);
    void drawMosaic(double blocks) => surface.mosaic(box, math.max(2, size / blocks));

    switch (style.effect) {
      case CensorEffect.none:
        break;
      case CensorEffect.solid:
        surface.fill(path, style.color, style.opacity);
      case CensorEffect.mosaic:
        drawMosaic(scaled(16, 2.5));
        if (style.tint > 0) surface.fill(path, style.color, style.tint);
      case CensorEffect.blur:
        surface.blur(box, math.max(1, size * scaled(0.05, 0.45)));
        if (style.tint > 0) surface.fill(path, style.color, style.tint);
      case CensorEffect.noise:
        if (style.opacity < 1) drawMosaic(8);
        surface.noise(box, math.max(1, size / scaled(90, 10)), style.opacity, seed);
        if (style.tint > 0) surface.fill(path, style.color, style.tint);
      case CensorEffect.stripes:
        surface.fill(path, style.color, 1);
        _drawStripes(box, math.max(2, size * scaled(0.05, 0.5)), style.accentColor);
      case CensorEffect.emoji:
        // Emojis have gaps
        if (style.opacity < 1) drawMosaic(4);
        if (style.opacity > 0) surface.fill(path, style.color, style.opacity);
        _drawEmojis(box, size, strength, style.emoji);
      case CensorEffect.words:
        surface.fill(path, style.color, 1);
        _drawWords(box, math.max(4, size * scaled(0.08, 0.4)), style);
    }
  }

  void _drawStripes(CensorRect box, double width, int color) {
    final height = box.height;
    for (double x = box.left - height; x < box.right; x += width * 2) {
      surface.fill(
        CensorPath.polygon([
          (x + height, box.top),
          (x + height + width, box.top),
          (x + width, box.bottom),
          (x, box.bottom),
        ]),
        color,
        1,
      );
    }
  }

  void _drawEmojis(CensorRect box, double size, double strength, String emoji) {
    if (strength > 0.95) {
      surface.text(emoji, box.centerX, box.centerY, math.max(box.width, box.height) * 0.8, 0xFFFFFFFF);
      return;
    }
    final emojiSize = math.max(6, size * (0.2 + 0.6 * strength)).toDouble();
    final step = emojiSize * 1.25;
    final columns = (box.width / step).ceil() + 1, rows = (box.height / step).ceil() + 1;
    for (int row = 0; row < rows; row++) {
      for (int column = 0; column < columns; column++) {
        surface.text(
          emoji,
          box.centerX + (column - (columns - 1) / 2 + (row.isOdd ? 0.25 : -0.25)) * step,
          box.centerY + (row - (rows - 1) / 2) * step,
          emojiSize,
          0xFFFFFFFF,
        );
      }
    }
  }

  void _drawWords(CensorRect box, double size, CensorStyle style) {
    final words = style.texts.isEmpty ? const ['CENSORED'] : style.texts;
    final step = size * 1.2;
    final rows = (box.height / step).ceil() + 1;
    for (int row = 0; row < rows; row++) {
      final word = words[(seed + row) % words.length];
      final width = surface.measureText('$word  ', size);
      if (width <= 0) continue;
      final y = box.centerY + (row - (rows - 1) / 2) * step;
      for (double x = box.left - (row * 0.37 % 1) * width; x < box.right; x += width) {
        surface.text(word, x + width / 2, y, size, style.accentColor);
      }
    }
  }

  void _drawBorder(_Region region) {
    final CensorStyle(:border, :borderColor, :borderWidth, :shape) = region.style;
    final width = math.max(1, borderWidth * _shortSide / 500).toDouble();
    switch (border) {
      case CensorBorder.none:
        break;
      case CensorBorder.solid:
        surface.stroke(region.path, borderColor, width);
      case CensorBorder.dashed:
        surface.stroke(region.path, borderColor, width, dash: width * 3);
      case CensorBorder.glow:
        surface.stroke(region.path, borderColor, width, glow: width * 2.5);
      case CensorBorder.double:
        surface.stroke(region.path, borderColor, width);
        final distance = width * 2.2, box = region.box;
        surface.stroke(
          CensorPath.shape(
            shape,
            CensorRect(box.left - distance, box.top - distance, box.right + distance, box.bottom + distance),
          ),
          borderColor,
          math.max(1, width * 0.6),
        );
    }
  }

  void _drawText(_Region region) {
    final _Region(:style, :box) = region;
    // These words already fill the shape
    if (style.texts.isEmpty || style.effect == CensorEffect.words) return;

    final text = style.texts[(seed + region.hit.part.index * 7 + region.index) % style.texts.length];
    if (style.textPlace == CensorTextPlace.center) {
      final (width, height) = switch (style.shape) {
        CensorShape.rectangle || CensorShape.rounded => (0.88, 0.7),
        CensorShape.ellipse || CensorShape.circle || CensorShape.hexagon => (0.8, 0.5),
        CensorShape.heart => (0.7, 0.4),
        CensorShape.star => (0.5, 0.35),
      };
      final (lines, fitting) = _wrap(text, box.width * width, box.height * height);
      final size = math.min(fitting, surface.height * 0.12) * style.textScale;
      if (size < 4) return;
      for (final (index, line) in lines.indexed) {
        _drawLine(line, box.centerX, box.centerY + (index - (lines.length - 1) / 2) * size * 1.12, size, style);
      }
      return;
    }

    final unit = surface.measureText(text, 100) / 100;
    if (unit <= 0) return;
    final size = math
        .max(6, (box.width / unit).clamp(_shortSide * 0.035, _shortSide * 0.07) * style.textScale)
        .toDouble();
    final gap = size * 0.7 + (style.border == CensorBorder.none ? 0 : style.borderWidth * _shortSide / 500 * 2);
    final above = box.top - gap, below = box.bottom + gap;
    double y = style.textPlace == CensorTextPlace.above ? above : below;
    // On the other side if there is no space
    if (y < size / 2) y = below;
    if (y > surface.height - size / 2) y = above;
    final half = unit * size / 2;
    _drawLine(
      text,
      half * 2 >= surface.width ? surface.width / 2 : box.centerX.clamp(half, surface.width - half),
      y.clamp(size / 2, math.max(size / 2, surface.height - size / 2)),
      size,
      style,
    );
  }

  void _drawLine(String text, double x, double y, double size, CensorStyle style) => surface.text(
    text,
    x,
    y,
    size,
    style.textColor,
    outlineColor: style.textOutlineColor,
  );

  /// Finds the lines which allow the largest text, together with its size.
  (List<String>, double) _wrap(String text, double width, double height) {
    final words = text.split(RegExp(r'\s+'));
    (List<String>, double) best = (const [], 0);
    for (int count = 1; count <= math.min(4, words.length); count++) {
      final lines = <String>[];
      final target = text.length / count;
      String line = '';
      for (final word in words) {
        if (line.isNotEmpty && lines.length < count - 1 && line.length + word.length / 2 > target) {
          lines.add(line);
          line = word;
        } else {
          line = line.isEmpty ? word : '$line $word';
        }
      }
      lines.add(line);
      final longest = lines.fold<double>(1, (max, line) => math.max(max, surface.measureText(line, 100))) / 100;
      final size = math.min(width / longest, height / (lines.length * 1.12));
      if (size > best.$2) best = (lines, size);
    }
    return best;
  }
}
