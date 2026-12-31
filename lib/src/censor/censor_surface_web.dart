import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'package:lolisnatcher/src/censor/censor_detector.dart';
import 'package:lolisnatcher/src/censor/censor_path.dart';
import 'package:lolisnatcher/src/censor/censor_renderer.dart';

/// Draws with a canvas of the browser, also in workers.
class WebCensorSurface implements CensorSurface {
  /// [canvas] already has to show the [source], or something behind it does. In
  /// this case, [isOverlay] keeps the canvas transparent where nothing is censored.
  WebCensorSurface(
    this.canvas,
    this.source, {
    required this.sourceWidth,
    required this.sourceHeight,
    this.isOverlay = false,
  }) : width = canvas.width.toDouble(),
       height = canvas.height.toDouble(),
       // Without one, the picture of a canvas can't be read, even if nothing has to be drawn
       _context = contextOf(canvas);

  final web.OffscreenCanvas canvas;
  final web.CanvasImageSource source;
  final int sourceWidth;
  final int sourceHeight;
  final bool isOverlay;

  @override
  final double width;
  @override
  final double height;

  final web.OffscreenCanvasRenderingContext2D _context;

  static web.OffscreenCanvasRenderingContext2D contextOf(web.OffscreenCanvas canvas, {bool isRead = false}) =>
      canvas.getContext(
            '2d',
            web.CanvasRenderingContext2DSettings(willReadFrequently: isRead),
          )!
          as web.OffscreenCanvasRenderingContext2D;

  static String _color(int color, [double opacity = 1]) =>
      'rgba(${color >> 16 & 0xFF},${color >> 8 & 0xFF},${color & 0xFF},'
      '${((color >>> 24) / 255 * opacity).toStringAsFixed(3)})';

  void _trace(CensorPath path) {
    _context.beginPath();
    for (final CensorPath(:x, :y, :segments) in [path, ...path.others]) {
      _context.moveTo(x, y);
      for (final points in segments) {
        if (points.length == 2) {
          _context.lineTo(points[0], points[1]);
        } else {
          _context.bezierCurveTo(points[0], points[1], points[2], points[3], points[4], points[5]);
        }
      }
      _context.closePath();
    }
  }

  CensorRect? _visible(CensorRect area) {
    final result = CensorRect(
      math.max(0, area.left),
      math.max(0, area.top),
      math.min(width, area.right),
      math.min(height, area.bottom),
    );
    return result.width > 0 && result.height > 0 ? result : null;
  }

  @override
  void begin(CensorPath? clip, {List<CensorPath> outside = const []}) {
    _context.save();
    if (clip != null) {
      _trace(clip);
      _context.clip();
    }
    for (final path in outside) {
      _trace(path);
      _context
        ..rect(-width, -height, width * 3, height * 3)
        ..clip('evenodd'.toJS);
    }
  }

  @override
  void end() => _context.restore();

  @override
  void reveal() {
    if (isOverlay) {
      _context.clearRect(0, 0, width, height);
    } else {
      _context.drawImage(source, 0, 0, width, height);
    }
  }

  /// The average colors of an area. Browsers skip pixels when they shrink an
  /// image a lot, so a part of it is done here.
  Uint8ClampedList _shrink(CensorRect area, int columns, int rows, int samples) {
    final small = web.OffscreenCanvas(columns * samples, rows * samples);
    final context = contextOf(small, isRead: true)
      ..imageSmoothingQuality = 'high'
      ..drawImage(
        source,
        area.left / width * sourceWidth,
        area.top / height * sourceHeight,
        area.width / width * sourceWidth,
        area.height / height * sourceHeight,
        0,
        0,
        small.width,
        small.height,
      );
    final pixels = context.getImageData(0, 0, small.width, small.height).data.toDart;
    if (samples == 1) return pixels;

    final result = Uint8ClampedList(columns * rows * 4);
    for (int row = 0, at = 0; row < rows; row++) {
      for (int column = 0; column < columns; column++) {
        for (int channel = 0; channel < 4; channel++) {
          int sum = 0;
          for (int y = 0; y < samples; y++) {
            int index = ((row * samples + y) * columns + column) * samples * 4 + channel;
            for (int x = 0; x < samples; x++, index += 4) {
              sum += pixels[index];
            }
          }
          result[at++] = sum ~/ (samples * samples);
        }
      }
    }
    return result;
  }

  void _drawPixels(Uint8ClampedList pixels, int columns, int rows, CensorRect area, {required bool isSmooth}) {
    final small = web.OffscreenCanvas(columns, rows);
    contextOf(small).putImageData(web.ImageData(pixels.toJS, columns, rows.toJS), 0, 0);
    _context
      ..save()
      ..imageSmoothingEnabled = isSmooth
      ..imageSmoothingQuality = 'high'
      ..drawImage(small, area.left, area.top, area.width, area.height)
      ..restore();
  }

  @override
  void mosaic(CensorRect area, double block) {
    final visible = _visible(area);
    if (visible == null) return;

    final columns = (visible.width / block).ceil(), rows = (visible.height / block).ceil();
    _drawPixels(_shrink(visible, columns, rows, 4), columns, rows, visible, isSmooth: false);
  }

  /// `CanvasRenderingContext2D.filter` isn't available in Safari.
  @override
  void blur(CensorRect area, double radius) {
    final visible = _visible(area);
    if (visible == null) return;

    // A small picture is enough and much faster to blur
    final scale = math.min(1, 4 / radius).toDouble();
    final columns = math.max(2, (visible.width * scale).round()), rows = math.max(2, (visible.height * scale).round());
    var pixels = _shrink(visible, columns, rows, scale < 0.5 ? 2 : 1);
    final distance = math.max(1, (radius * scale * 0.9).round());
    // Three times is close to a gaussian blur
    for (int i = 0; i < 3; i++) {
      pixels = _boxBlur(pixels, columns, rows, distance, 1, columns);
      pixels = _boxBlur(pixels, rows, columns, distance, columns, 1);
    }
    _drawPixels(pixels, columns, rows, visible, isSmooth: true);
  }

  /// [step] is the distance to the next pixel of a line, [lineStep] the one to the next line.
  static Uint8ClampedList _boxBlur(
    Uint8ClampedList pixels,
    int length,
    int lines,
    int distance,
    int step,
    int lineStep,
  ) {
    final result = Uint8ClampedList(pixels.length);
    final count = distance * 2 + 1;
    for (int line = 0; line < lines; line++) {
      for (int channel = 0; channel < 4; channel++) {
        int at(int index) => (line * lineStep + index.clamp(0, length - 1) * step) * 4 + channel;
        int sum = 0;
        for (int i = -distance; i <= distance; i++) {
          sum += pixels[at(i)];
        }
        for (int i = 0; i < length; i++) {
          result[at(i)] = sum ~/ count;
          sum += pixels[at(i + distance + 1)] - pixels[at(i - distance)];
        }
      }
    }
    return result;
  }

  static final web.OffscreenCanvas _noiseTile = () {
    final canvas = web.OffscreenCanvas(CensorNoise.size, CensorNoise.size);
    contextOf(canvas).putImageData(
      web.ImageData(
        Uint8ClampedList.fromList(CensorNoise.tile).toJS,
        CensorNoise.size,
        CensorNoise.size.toJS,
      ),
      0,
      0,
    );
    return canvas;
  }();

  @override
  void noise(CensorRect area, double grain, double opacity, int seed) {
    final visible = _visible(area);
    if (visible == null) return;

    final random = math.Random(seed);
    final size = CensorNoise.size * grain;
    final left = visible.left - random.nextInt(64) * grain, top = visible.top - random.nextInt(64) * grain;
    _context
      ..save()
      ..imageSmoothingEnabled = false
      ..globalAlpha = opacity;
    for (double y = top; y < visible.bottom; y += size) {
      for (double x = left; x < visible.right; x += size) {
        _context.drawImage(_noiseTile, x, y, size, size);
      }
    }
    _context.restore();
  }

  @override
  void fill(CensorPath path, int color, double opacity) {
    _trace(path);
    _context
      ..fillStyle = _color(color, opacity).toJS
      ..fill();
  }

  @override
  void stroke(CensorPath path, int color, double width, {double dash = 0, double glow = 0}) {
    _trace(path);
    _context
      ..save()
      ..lineWidth = width
      ..lineJoin = 'round'
      ..strokeStyle = _color(color).toJS;
    if (dash > 0) _context.setLineDash([dash.toJS, (dash * 0.8).toJS].toJS);
    if (glow > 0) {
      _context
        ..shadowColor = _color(color)
        ..shadowBlur = glow * 2
        // Stronger
        ..stroke();
    }
    _context
      ..stroke()
      ..restore();
  }

  void _setFont(double size) => _context.font =
      '800 ${size.toStringAsFixed(1)}px system-ui, -apple-system, "Segoe UI", Roboto, "Noto Sans", Arial, sans-serif';

  @override
  void text(String text, double x, double y, double size, int color, {int? outlineColor, double angle = 0}) {
    _setFont(size);
    _context
      ..save()
      ..translate(x, y)
      ..rotate(angle)
      ..textAlign = 'center'
      ..textBaseline = 'middle';
    if (outlineColor != null && outlineColor >>> 24 > 0) {
      _context
        ..lineWidth = size * 0.16
        ..lineJoin = 'round'
        ..strokeStyle = _color(outlineColor).toJS
        ..strokeText(text, 0, size * 0.04);
    }
    _context
      ..fillStyle = _color(color).toJS
      ..fillText(text, 0, size * 0.04)
      ..restore();
  }

  @override
  double measureText(String text, double size) {
    _setFont(size);
    return _context.measureText(text).width;
  }
}
