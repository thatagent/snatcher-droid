import 'dart:math' as math;

import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/censor/censor_detector.dart';

/// Points of lines and curves. A line has one, a curve has three.
class CensorPath {
  CensorPath(this.x, this.y, this.segments, [this.others = const []]);

  /// Everything that's in at least one of the [paths].
  factory CensorPath.united(List<CensorPath> paths) {
    final first = paths.first;
    return paths.length == 1 ? first : CensorPath(first.x, first.y, first.segments, paths.sublist(1));
  }

  /// [box] is the area which has to be covered. All shapes are drawn clockwise,
  /// otherwise there would be holes where united ones overlap.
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
          [x(0.56), y(0.08), x(0.69), y(0), x(0.78), y(0)],
          [x(0.92), y(0), x(1), y(0.14), x(1), y(0.29)],
          [x(1), y(0.56), x(0.72), y(0.78), x(0.5), y(1)],
          [x(0.28), y(0.78), x(0), y(0.56), x(0), y(0.29)],
          [x(0), y(0.14), x(0.08), y(0), x(0.22), y(0)],
          [x(0.31), y(0), x(0.44), y(0.08), x(0.5), y(0.27)],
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

  /// See [CensorPath.united].
  final List<CensorPath> others;

  /// Without the [others].
  late final List<(double, double)> points = () {
    const steps = 6;
    final result = [(x, y)];
    for (final segment in segments) {
      if (segment.length == 2) {
        result.add((segment[0], segment[1]));
        continue;
      }
      final (startX, startY) = result.last;
      for (int i = 1; i <= steps; i++) {
        final t = i / steps, u = 1 - t;
        final a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t;
        result.add((
          a * startX + b * segment[0] + c * segment[2] + d * segment[4],
          a * startY + b * segment[1] + c * segment[3] + d * segment[5],
        ));
      }
    }
    return result;
  }();

  bool contains(double x, double y) {
    bool isInside = false;
    var (lastX, lastY) = points.last;
    for (final (nextX, nextY) in points) {
      if ((nextY > y) != (lastY > y) && x < (lastX - nextX) * (y - nextY) / (lastY - nextY) + nextX) {
        isInside = !isInside;
      }
      (lastX, lastY) = (nextX, nextY);
    }
    return isInside || others.any((other) => other.contains(x, y));
  }
}
