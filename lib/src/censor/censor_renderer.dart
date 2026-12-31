/// Draws the covers and rings, see [CensorRenderer].
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/censor/censor_detector.dart';
import 'package:lolisnatcher/src/censor/censor_layout.dart';
import 'package:lolisnatcher/src/censor/censor_path.dart';

/// What the renderer needs from a canvas. There is one for Flutter and one for browsers.
///
/// All values are in pixels of the image. Everything between [begin] and [end]
/// only appears inside of a path and outside of others.
abstract class CensorSurface {
  double get width;
  double get height;

  void begin(CensorPath? clip, {List<CensorPath> outside = const []});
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

class CensorRenderer {
  CensorRenderer(this.surface, this.config, {this.seed = 0, this.overlaps});

  final CensorSurface surface;
  final CensorConfig config;

  /// Selects the texts, so that they stay the same for an image.
  final int seed;

  /// The same for all pictures of a video or animation.
  final CensorOverlaps? overlaps;

  /// Where texts are.
  final List<CensorRect> _texts = [];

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

    final areas = CensorLayout.create(hits, config, surface.width, surface.height, overlaps: overlaps)
      // Parts of large images are drawn on their own
      ..removeWhere((area) => !_isVisible(area));

    if (config.reverse) {
      drawWhole(config.background);
      for (final area in areas) {
        surface.begin(area.path);
        surface.reveal();
        surface.end();
      }
    }

    final visible = <(CensorArea, List<CensorArea>)>[];
    for (final (index, area) in areas.indexed) {
      final above = areas.sublist(index + 1);
      if (CensorLayout.isHidden(area, above)) continue;

      visible.add((area, above));
      // The other ones hide what's below them
      final outside = [
        for (final other in above)
          if (other.level.index <= CensorLevel.translucent.index && other.overlaps(area))
            for (final outline in other.outlines) outline.path,
      ];
      if (area.level != CensorLevel.ring) {
        surface.begin(area.path, outside: outside);
        _drawEffect(area.style, area.box, area.size, area.path);
        surface.end();
      }
      if (area.style.border == CensorBorder.none) continue;
      for (final outline in area.outlines) {
        final others = [
          ...outside,
          for (final other in area.outlines)
            if (other != outline) other.path,
        ];
        if (others.isNotEmpty) surface.begin(null, outside: others);
        _drawBorder(area.style, outline);
        if (others.isNotEmpty) surface.end();
      }
    }

    // First the ones which can't be somewhere else
    _texts.clear();
    for (final place in [CensorTextPlace.center, null]) {
      for (final (area, above) in visible) {
        final style = area.textStyle;
        // These words already fill the shape
        if (style.texts.isEmpty || area.style.effect == CensorEffect.words) continue;

        final text = style.texts[(seed + area.textIndex) % style.texts.length];
        if (place != null) {
          if (style.textPlace == place) _drawInside(text, area, above);
        } else if (style.textPlace != CensorTextPlace.center) {
          _drawOutside(text, area, areas);
        }
      }
    }
  }

  bool _isVisible(CensorArea area) {
    final box = area.box;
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

  void _drawBorder(CensorStyle style, CensorOutline outline) {
    final CensorStyle(:border, :borderColor) = style;
    final width = style.borderWidthFor(_shortSide);
    switch (border) {
      case CensorBorder.none:
        break;
      case CensorBorder.solid:
        surface.stroke(outline.path, borderColor, width);
      case CensorBorder.dashed:
        surface.stroke(outline.path, borderColor, width, dash: width * 3);
      case CensorBorder.glow:
        surface.stroke(outline.path, borderColor, width, glow: width * 2.5);
      case CensorBorder.double:
        surface.stroke(outline.path, borderColor, width);
        surface.stroke(outline.inflated(width * 2.2), borderColor, math.max(1, width * 0.6));
    }
  }

  void _drawInside(String text, CensorArea area, List<CensorArea> above) {
    final style = area.textStyle, main = area.main;
    final (width, height) = switch (main.shape) {
      CensorShape.rectangle || CensorShape.rounded => (0.88, 0.7),
      CensorShape.ellipse || CensorShape.circle || CensorShape.hexagon => (0.8, 0.5),
      CensorShape.heart => (0.7, 0.4),
      CensorShape.star => (0.5, 0.35),
    };
    final whole = _innerSpace(area) ?? _centerOf(main.box, width, height);
    final free = _freeSpace(whole, [
      for (final other in above)
        if (other.level != CensorLevel.ring)
          for (final outline in other.outlines) outline.box,
    ]);
    final (lines, fitting) = _wrap(text, free.width, free.height);
    final largest = math.min(_wrap(text, whole.width, whole.height).$2, surface.height * 0.12);
    // Not if there is only a small gap
    if (fitting < largest * 0.35) return;

    final size = math.min(fitting, largest) * style.textScale;
    if (size < 4) return;

    final lineHeight = size * 1.12;
    for (final (index, line) in lines.indexed) {
      _drawLine(line, free.centerX, free.centerY + (index - (lines.length - 1) / 2) * lineHeight, size, style);
    }
    _texts.add(
      CensorRect(
        free.left,
        free.centerY - lines.length * lineHeight / 2,
        free.right,
        free.centerY + lines.length * lineHeight / 2,
      ),
    );
  }

  static CensorRect _centerOf(CensorRect box, double width, double height) =>
      box.part(0.5 - width / 2, 0.5 - height / 2, 0.5 + width / 2, 0.5 + height / 2);

  /// The center of an area which consists of several shapes, if there is enough space.
  static CensorRect? _innerSpace(CensorArea area) {
    if (area.outlines.length == 1) return null;

    for (final width in const [0.88, 0.7, 0.55]) {
      for (final height in const [0.7, 0.45, 0.25]) {
        final space = _centerOf(area.box, width, height);
        final isInside = [
          for (int i = 0; i <= 8; i++)
            for (final y in [space.top, space.centerY, space.bottom]) (space.left + space.width * i / 8, y),
        ].every((point) => area.path.contains(point.$1, point.$2));
        if (isInside) return space;
      }
    }
    return null;
  }

  /// The largest part of an [area] which isn't covered by one of the [boxes].
  static CensorRect _freeSpace(CensorRect area, List<CensorRect> boxes) {
    CensorRect result = area;
    for (final box in boxes) {
      if (result.overlap(box) <= 0) continue;

      final CensorRect(:left, :top, :right, :bottom) = result;
      result = [
        CensorRect(left, top, math.min(right, box.left), bottom),
        CensorRect(math.max(left, box.right), top, right, bottom),
        CensorRect(left, top, right, math.min(bottom, box.top)),
        CensorRect(left, math.max(top, box.bottom), right, bottom),
      ].reduce((a, b) => b.area > a.area && b.width > 0 && b.height > 0 ? b : a);
      if (result.width <= 0 || result.height <= 0) return const CensorRect(0, 0, 0, 0);
    }
    return result;
  }

  /// Above or below the shape, where it isn't on top of something else.
  void _drawOutside(String text, CensorArea area, List<CensorArea> areas) {
    final style = area.textStyle, box = area.box;
    final unit = surface.measureText(text, 100) / 100;
    if (unit <= 0) return;

    final size = math
        .max(6, (box.width / unit).clamp(_shortSide * 0.035, _shortSide * 0.07) * style.textScale)
        .toDouble();
    final gap = size * 0.7 + area.style.borderExtent(_shortSide) * 1.2;
    final half = math.min(unit * size, surface.width) / 2;
    final x = box.centerX.clamp(half, surface.width - half);
    final above = box.top - gap, below = box.bottom + gap;

    final obstacles = [
      ..._texts,
      for (final other in areas)
        if (other != area && other.level != CensorLevel.ring)
          for (final outline in other.outlines) outline.box,
    ];

    // Better than on another cover, but not good either
    final rings = [
      box,
      for (final other in areas)
        if (other != area && other.level == CensorLevel.ring) other.box,
    ];

    double best = 0, bestOverlap = double.infinity;
    for (final preferred in style.textPlace == CensorTextPlace.above ? [above, below] : [below, above]) {
      final y = preferred.clamp(size / 2, math.max(size / 2, surface.height - size / 2)).toDouble();
      final line = CensorRect(x - half, y - size / 2, x + half, y + size / 2);
      final overlap = obstacles.fold<double>(0, (sum, other) => sum + line.overlap(other)) / line.area;
      if (overlap > 0.15) continue;

      // On the other side if there is no space
      final total = overlap + rings.fold<double>(0, (sum, other) => sum + line.overlap(other)) / line.area;
      if (total < bestOverlap) (best, bestOverlap) = (y, total);
    }
    if (bestOverlap.isInfinite) return;

    _texts.add(CensorRect(x - half, best - size / 2, x + half, best + size / 2));
    _drawLine(text, x, best, size, style);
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
