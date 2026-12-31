import 'dart:math' as math;

import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/censor/censor_detector.dart';
import 'package:lolisnatcher/src/censor/censor_path.dart';

/// How much of what's below a cover can still be seen, from the most to the least.
enum CensorLevel {
  /// Only a border and a text.
  ring,

  /// Colors with an opacity.
  translucent,

  /// Shows a changed version of the image.
  altered,
  opaque;

  static CensorLevel of(CensorStyle style) {
    double alpha(double opacity) => (style.color >>> 24) / 255 * opacity;
    return switch (style.effect) {
      CensorEffect.none => ring,
      CensorEffect.solid => alpha(style.opacity) < 0.999 ? translucent : opaque,
      CensorEffect.stripes || CensorEffect.words => alpha(1) < 0.999 ? translucent : opaque,
      CensorEffect.mosaic || CensorEffect.blur => altered,
      CensorEffect.noise => style.opacity < 1 ? altered : opaque,
      CensorEffect.emoji => opaque,
    };
  }
}

/// A shape around one or more parts.
class CensorOutline {
  CensorOutline(this.shape, this.box, this._parts);

  final CensorShape shape;

  /// In pixels.
  final CensorRect box;

  /// The shapes which are covered by this one. Empty if it belongs to a single part.
  final List<CensorOutline> _parts;

  List<CensorOutline> get parts => _parts.isEmpty ? [this] : _parts;

  late final CensorPath path = CensorPath.shape(shape, box);

  bool contains(double x, double y) =>
      x >= box.left &&
      x <= box.right &&
      y >= box.top &&
      y <= box.bottom &&
      (shape == CensorShape.rectangle || path.contains(x, y));

  CensorPath inflated(double distance) => distance == 0
      ? path
      : CensorPath.shape(
          shape,
          CensorRect(box.left - distance, box.top - distance, box.right + distance, box.bottom + distance),
        );
}

/// A cover or ring. Nothing else is drawn where it is, see [CensorLayout].
class CensorArea {
  CensorArea._(this.style, this.textStyle, this.outlines, this.textIndex);

  final CensorStyle style;

  /// Can belong to another part if the one of the [style] has no text.
  final CensorStyle textStyle;

  /// If there are several, they overlap and are shown as one shape.
  final List<CensorOutline> outlines;

  /// Selects one of the texts. Doesn't change between the pictures of a video.
  final int textIndex;

  late final CensorLevel level = CensorLevel.of(style);
  late final CensorPath path = CensorPath.united([for (final outline in outlines) outline.path]);
  late final CensorRect box = outlines.map((outline) => outline.box).reduce((a, b) => a.union(b));

  /// The one with the text.
  late final CensorOutline main = outlines.reduce((a, b) => b.box.area > a.box.area * 1.05 ? b : a);

  /// What the effect is relative to.
  late final double size = outlines.fold(
    0,
    (size, other) => math.max(size, math.min(other.box.width, other.box.height)),
  );

  bool contains(double x, double y) => outlines.any((outline) => outline.contains(x, y));

  bool overlaps(CensorArea other) =>
      box.overlap(other.box) > 0 && outlines.any((a) => other.outlines.any((b) => CensorLayout._isTouching(a, b, 0)));
}

/// Remembers what was merged in the last picture of a video or animation.
/// Otherwise covers which barely touch each other would always change.
class CensorOverlaps {
  Set<String> _last = const {};
  Set<String> _next = {};

  void _begin() {
    _last = _next;
    _next = {};
  }

  bool _check(String key, bool Function(bool wasMerged) check) {
    final result = check(_last.contains(key));
    if (result) _next.add(key);
    return result;
  }
}

/// Decides where covers are, so that none of them is drawn on top of another.
///
/// Overlapping parts which look the same are merged. The other ones keep their
/// styles: the one which hides more is shown where both of them are.
abstract final class CensorLayout {
  /// How much of a common box has to belong to its parts. Otherwise they keep
  /// their shapes, because it would cover too much of the image.
  static const double _minFilled = 0.65;

  /// A common box from the last picture can be filled a bit less.
  static const double _tolerance = 0.08;

  /// From the lowest to the highest one.
  static List<CensorArea> create(
    List<CensorHit> hits,
    CensorConfig config,
    double width,
    double height, {
    CensorOverlaps? overlaps,
  }) {
    overlaps?._begin();
    bool check(String key, bool Function(bool wasMerged) check) => overlaps?._check(key, check) ?? check(false);

    final shortSide = math.min(width, height);
    final entries = [
      for (final hit in hits)
        _Entry(
          hit.part,
          hits.where((other) => other.part == hit.part && other.box.left < hit.box.left).length,
          config.part(hit.part).style,
          _outline(hit.box, config.part(hit.part).style, width, height),
        ),
    ]..sort(_Entry.compare);

    bool isSame(_Entry a, _Entry b) => config.mergeStyles
        ? (a.level == CensorLevel.ring) == (b.level == CensorLevel.ring)
        : a.style.looksLike(b.style);

    // Which of them belong together
    final groups = <_Group>[];
    for (final entry in entries) {
      bool isLinked(_Entry other) =>
          isSame(entry, other) &&
          check('${other.name}-${entry.name}', (wasMerged) {
            // They also belong together if only their borders overlap, or if the space in between is tiny
            final margin = [
              other.style.borderExtent(shortSide),
              entry.style.borderExtent(shortSide),
              shortSide * 0.002,
            ].reduce(math.max);
            final extra = wasMerged ? math.min(entry.size, other.size) * 0.06 : 0;
            return _isTouching(other.outline, entry.outline, margin + extra);
          });

      final linked = [
        for (final group in groups)
          if (group.entries.any(isLinked)) group,
      ];
      groups
        ..removeWhere(linked.contains)
        ..add(
          _Group.joined([
            ...linked,
            _Group([entry], [entry.outline]),
          ]),
        );
    }

    // More than allowed would be visible with a common box
    if (!config.reverse) {
      final waiting = [...groups];
      groups.clear();
      while (waiting.isNotEmpty) {
        final group = waiting.removeLast();
        final isChanged = group.simplify((parts, filled) {
          final names = [
            for (final entry in group.entries)
              if (parts.contains(entry.outline)) entry.name,
          ];
          return check(names.join('+'), (wasMerged) => filled >= _minFilled - (wasMerged ? _tolerance : 0));
        });
        // The common box can be over others
        final others = [
          if (isChanged)
            for (final other in [...groups, ...waiting])
              if (isSame(group.entries.first, other.entries.first) && group.isTouching(other)) other,
        ];
        if (others.isEmpty) {
          groups.add(group);
        } else {
          groups.removeWhere(others.contains);
          waiting
            ..removeWhere(others.contains)
            ..add(_Group.joined([group, ...others]));
        }
      }
    }

    return [
      for (final _Group(:entries, :outlines) in groups)
        CensorArea._(
          entries.first.style,
          entries
              .map((entry) => entry.style)
              .firstWhere((style) => style.texts.isNotEmpty, orElse: () => entries.first.style),
          outlines,
          entries.first.part.index * 7 + entries.first.index,
        ),
    ]..sort(_compare);
  }

  static int _compare(CensorArea a, CensorArea b) {
    if (a.level != b.level) return a.level.index - b.level.index;

    return switch (a.level) {
      // Small ones can be inside of large ones, e.g. eyes and faces
      CensorLevel.ring || CensorLevel.altered => b.box.area.compareTo(a.box.area),
      CensorLevel.translucent => a.style.opacity.compareTo(b.style.opacity),
      CensorLevel.opaque => a.box.area.compareTo(b.box.area),
    };
  }

  static CensorOutline _outline(CensorRect hit, CensorStyle style, double imageWidth, double imageHeight) {
    final cover = style.shape.cover;
    final minSize = math.max(4, math.min(imageWidth, imageHeight) * 0.02).toDouble();
    double width = math.max(minSize, hit.width * imageWidth) * cover * style.width;
    double height = math.max(minSize, hit.height * imageHeight) * cover * style.height;
    if (style.shape == CensorShape.circle) {
      height = width = math.max(width, height / style.height * style.width);
    }
    return CensorOutline(
      style.shape,
      _centered(hit.centerX * imageWidth, hit.centerY * imageHeight, width, height),
      [],
    );
  }

  static CensorRect _centered(double x, double y, double width, double height) =>
      CensorRect(x - width / 2, y - height / 2, x + width / 2, y + height / 2);

  static bool _isTouching(CensorOutline a, CensorOutline b, double margin) {
    final CensorRect(:left, :top, :right, :bottom) = a.box;
    final shared = CensorRect(
      math.max(left, b.box.left) - margin,
      math.max(top, b.box.top) - margin,
      math.min(right, b.box.right) + margin,
      math.min(bottom, b.box.bottom) + margin,
    );
    if (shared.width <= 0 || shared.height <= 0) return false;

    bool isBox(CensorOutline outline) => outline.shape == CensorShape.rectangle || outline.shape == CensorShape.rounded;
    if (isBox(a) && isBox(b)) return true;

    final first = a.inflated(margin), second = b.inflated(margin);
    return _samples(
      shared,
      9,
    ).any((point) => first.contains(point.$1, point.$2) && second.contains(point.$1, point.$2));
  }

  static Iterable<(double, double)> _samples(CensorRect area, int count) sync* {
    for (int row = 0; row < count; row++) {
      for (int column = 0; column < count; column++) {
        yield (area.left + (column + 0.5) / count * area.width, area.top + (row + 0.5) / count * area.height);
      }
    }
  }

  /// The smallest outline around both, and how much of it is filled by them.
  static (CensorOutline, double)? _merge(CensorOutline a, CensorOutline b, CensorShape shape) {
    final parts = [...a.parts, ...b.parts];
    final box = a.box.union(b.box);
    // Finds the clear cases without counting
    final area = parts.fold<double>(0, (sum, part) => sum + part.box.area);
    if (area < box.area * (_minFilled - _tolerance) * 0.78) return null;

    double width = box.width, height = box.height;
    if (shape == CensorShape.circle) width = height = math.max(width, height);

    CensorOutline? result;
    // Corners which aren't covered need a larger one
    for (double scale = 1; result == null && scale < 1.6; scale += 0.06) {
      final outline = CensorOutline(shape, _centered(box.centerX, box.centerY, width * scale, height * scale), parts);
      if (parts.every((part) => _isInside(part, outline))) result = outline;
    }
    if (result == null) return null;

    int all = 0, filled = 0;
    for (final (x, y) in _samples(result.box, 16)) {
      if (!result.contains(x, y)) continue;
      all++;
      if (parts.any((part) => part.contains(x, y))) filled++;
    }
    return (result, all == 0 ? 0 : filled / all);
  }

  /// Ignores the outermost percent, which is only a few pixels.
  static bool _isInside(CensorOutline inner, CensorOutline outer) {
    final CensorRect(:centerX, :centerY) = inner.box;
    return inner.path.points.every(
      (point) => outer.contains(centerX + (point.$1 - centerX) * 0.98, centerY + (point.$2 - centerY) * 0.98),
    );
  }

  /// Whether nothing of it can be seen, because covers [above] hide it.
  static bool isHidden(CensorArea area, List<CensorArea> above) {
    final covers = [
      for (final other in above)
        if (other.level.index > CensorLevel.translucent.index && other.box.overlap(area.box) > 0) other,
    ];
    return covers.isNotEmpty &&
        area.outlines.every(
          (outline) => outline.path.points.every((point) => covers.any((cover) => cover.contains(point.$1, point.$2))),
        );
  }
}

/// A part before it's merged.
class _Entry {
  _Entry(this.part, this.index, this.style, this.outline);

  final CensorPart part;
  final int index;
  final CensorStyle style;
  final CensorOutline outline;

  late final CensorLevel level = CensorLevel.of(style);

  String get name => '${part.index}.$index';

  double get size => math.min(outline.box.width, outline.box.height);

  /// The first one of a group determines its style.
  static int compare(_Entry a, _Entry b) {
    if (a.level != b.level) return b.level.index - a.level.index;

    final isExplicit = CensorPart.explicit.contains(a.part);
    if (isExplicit != CensorPart.explicit.contains(b.part)) return isExplicit ? -1 : 1;

    return a.part != b.part ? a.part.index - b.part.index : a.index - b.index;
  }
}

class _Group {
  _Group(this.entries, this.outlines);

  _Group.joined(List<_Group> groups)
    : entries = [for (final group in groups) ...group.entries]..sort(_Entry.compare),
      outlines = [for (final group in groups) ...group.outlines];

  final List<_Entry> entries;
  final List<CensorOutline> outlines;

  bool isTouching(_Group other) => outlines.any((a) => other.outlines.any((b) => CensorLayout._isTouching(a, b, 0)));

  /// Replaces outlines with common ones if [isAllowed]. Returns whether there were any.
  bool simplify(bool Function(List<CensorOutline> parts, double filled) isAllowed) {
    final shape = entries.first.style.shape;
    final separate = <(CensorOutline, CensorOutline)>{};
    bool mergeNext() {
      for (int i = 0; i < outlines.length; i++) {
        for (int j = i + 1; j < outlines.length; j++) {
          final a = outlines[i], b = outlines[j];
          if (separate.contains((a, b))) continue;

          final merged = CensorLayout._merge(a, b, shape);
          if (merged != null && isAllowed(merged.$1.parts, merged.$2)) {
            outlines
              ..removeAt(j)
              ..[i] = merged.$1;
            return true;
          }
          separate.add((a, b));
        }
      }
      return false;
    }

    bool isChanged = false;
    while (outlines.length > 1 && mergeNext()) {
      isChanged = true;
    }
    return isChanged;
  }
}
