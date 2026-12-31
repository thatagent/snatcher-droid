import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'package:video_player/video_player.dart';

import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/censor/censor_detector.dart';
import 'package:lolisnatcher/src/censor/censor_layout.dart';
import 'package:lolisnatcher/src/censor/censor_renderer.dart';
import 'package:lolisnatcher/src/censor/censor_service_io.dart';
import 'package:lolisnatcher/src/censor/censor_surface_ui.dart';
import 'package:lolisnatcher/src/censor/censor_timeline.dart';
import 'package:lolisnatcher/src/handlers/settings_handler.dart';

/// Censors the video of a player.
///
/// Pictures of the video are taken while it plays. They are shown on top of it
/// a moment later, when it's known what has to be covered.
class CensoredVideo extends StatefulWidget {
  const CensoredVideo({
    required this.controller,
    required this.url,
    required this.child,
    super.key,
  });

  final VideoPlayerController controller;
  final String url;

  /// Shows the video in the center, as large as possible.
  final Widget child;

  @override
  State<CensoredVideo> createState() => _CensoredVideoState();
}

class _CensoredVideoState extends State<CensoredVideo> with SingleTickerProviderStateMixin {
  /// More wouldn't be visible while something moves.
  static const double _maxSide = 1600;
  static const int _maxFrames = 20;
  static const double _minInterval = 1 / 31;

  /// Videos which don't play can still change, for example after seeking.
  static const Duration _pausedInterval = Duration(milliseconds: 250);
  static const double _pausedDuration = 3;

  final GlobalKey _captureKey = GlobalKey();
  final _Output _output = _Output();
  final CensorTimeline _timeline = CensorTimeline();
  final List<_Frame> _frames = [];
  final Stopwatch _clock = Stopwatch()..start();
  late final Ticker _ticker = createTicker((_) => _onTick());
  Timer? _pausedTimer;
  late final StreamSubscription<CensorConfig> _listener;

  CensorConfig _config = CensorService.config;
  bool _isChecking = false;
  Duration _position = Duration.zero;
  double _changedTime = 0, _capturedTime = double.negativeInfinity;

  /// How long a check takes.
  double _delay = 0.15;
  int _failures = 0;
  int _generation = 0;
  CensorPreviewPixels? _preview;
  List<CensorHit>? _hits;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onVideoChanged);
    _listener = SettingsHandler.instance.censoring.listen((config) {
      if (!mounted) return;
      setState(() => _config = config);
      _restart();
    });
    unawaited(UiCensorSurface.loadNoiseTile());
    _restart();
  }

  double get _time => _clock.elapsedMicroseconds / Duration.microsecondsPerSecond;

  bool get _isCovering => _config.enabled && (_config.videos == CensorVideos.live || _isStrict);
  bool get _isStrict => _config.videos == CensorVideos.strict;

  void _restart() {
    _generation++;
    _timeline.clear();
    for (final frame in _frames) {
      frame.image.dispose();
    }
    _frames.clear();
    _preview = null;
    _hits = null;
    _failures = 0;
    _capturedTime = double.negativeInfinity;
    _output.clear();
    _output
      ..config = _config
      ..seed = CensorRenderer.seedFor(widget.url);
    _onVideoChanged();
  }

  void _onVideoChanged() {
    final video = widget.controller.value;
    final isPlaying = _isCovering && video.isPlaying;
    if (isPlaying != _ticker.isActive) {
      if (isPlaying) {
        unawaited(_ticker.start());
      } else {
        _ticker.stop();
      }
    }

    if (video.position != _position || isPlaying) {
      _position = video.position;
      _changedTime = _time;
    }
    if (!_isCovering || isPlaying) {
      _pausedTimer?.cancel();
      _pausedTimer = null;
    } else {
      _pausedTimer ??= Timer.periodic(_pausedInterval, (_) {
        // Pages next to the current one aren't painted yet
        if (_output.cover != null || !_output.hasFrame || _time - _changedTime < _pausedDuration) _capture();
      });
    }
  }

  @override
  void didUpdateWidget(CensoredVideo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == widget.controller && oldWidget.url == widget.url) return;

    oldWidget.controller.removeListener(_onVideoChanged);
    widget.controller.addListener(_onVideoChanged);
    _restart();
  }

  @override
  void dispose() {
    unawaited(_listener.cancel());
    widget.controller.removeListener(_onVideoChanged);
    _pausedTimer?.cancel();
    _ticker.dispose();
    _generation++;
    for (final frame in _frames) {
      frame.image.dispose();
    }
    _frames.clear();
    _output.dispose();
    super.dispose();
  }

  /// How much later the pictures are shown, so that the next check is already done.
  double get _lag => math.min(1, _delay * 2.2);

  void _onTick() {
    // The last ones have to be enough for the time until they are shown
    final interval = math.max(_minInterval, _lag * 1.1 / _maxFrames);
    if (_time - _capturedTime >= interval - 0.004) {
      final generation = _generation;
      // The video is painted after this
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted && generation == _generation) _capture();
      });
    }
    _show();
  }

  void _capture() {
    final surface = _captureKey.currentContext?.findRenderObject();
    final video = widget.controller.value;
    if (surface is! _RenderCapture || !video.isInitialized) return;

    final area = _videoArea(surface.size, video.aspectRatio);
    if (area.isEmpty) return;

    final longSide = math.max(area.width, area.height);
    final videoSide = math.max(video.size.width, video.size.height);
    final image = surface.capture(area, math.min(_maxSide, videoSide <= 0 ? longSide : videoSide) / longSide);
    if (image == null) return;

    _capturedTime = _time;
    _frames.add(_Frame(_time, image));
    if (_frames.length > _maxFrames) {
      // Keeps the last ones evenly distributed
      _frames.removeAt(_frames.length ~/ 2).image.dispose();
    }
    if (!_isChecking) unawaited(_check(_frames.last));
  }

  Future<void> _check(_Frame frame) async {
    _isChecking = true;
    final generation = _generation;
    final config = _config;
    final image = frame.image.clone();
    try {
      final preview = await CensorService.readPreview(image);
      if (_hits == null || preview.difference(_preview) > 0.6) {
        final findings = await CensorService.instance.check(image, config, isThumbnail: true, priority: 3);
        if (generation != _generation) return;
        _hits = CensorHit.resolve(findings, config);
        _preview = preview;
      }
      if (generation != _generation) return;

      _failures = 0;
      _timeline.add(frame.time, _hits!, preview: preview);
      _delay = _delay * 0.8 + math.min(1, _time - frame.time) * 0.2;
    } catch (e, s) {
      if (generation != _generation) return;
      // A single picture isn't a problem
      if (++_failures == 3) CensorService.logError(e, s);
    } finally {
      image.dispose();
      _isChecking = false;
    }
    if (mounted) _show();
  }

  void _show() {
    if (_frames.isEmpty) return;

    if (_failures >= 3) {
      final style = CensorService.coverStyle(_config);
      return _output.show(_takeUntil(_frames.last.time)!, cover: style);
    }

    // Otherwise only pictures which were checked themselves
    final isSmooth = !_isStrict && widget.controller.value.isPlaying;
    final frame = _takeUntil(
      isSmooth ? math.min(_time - _lag, _timeline.lastTime) : _timeline.lastTime,
      onlyIf: (frame) => isSmooth ? _timeline.at(frame.time, _config) != null : _timeline.isChecked(frame.time),
    );
    if (frame != null) {
      _output.show(frame, hits: _timeline.at(frame.time, _config));
      return _timeline.removeUntil(frame.time);
    }
    // Nothing is known at the beginning
    if (!_output.hasFrame || _output.cover != null) {
      _output.show(
        _Frame(_frames.last.time, _frames.last.image.clone()),
        cover: CensorService.coverStyle(_config) ?? const CensorStyle(effect: CensorEffect.blur, strength: 9),
      );
    }
  }

  /// Removes everything up to the last picture before [time] and returns this one.
  _Frame? _takeUntil(double time, {bool Function(_Frame frame)? onlyIf}) {
    final index = _frames.lastIndexWhere((frame) => frame.time <= time && (onlyIf == null || onlyIf(frame)));
    if (index < 0) return null;

    final result = _frames[index];
    for (final frame in _frames.take(index)) {
      frame.image.dispose();
    }
    _frames.removeRange(0, index + 1);
    return result;
  }

  /// Where the player shows the video.
  static Rect _videoArea(Size size, double aspectRatio) {
    final fitted = applyBoxFit(BoxFit.contain, Size(aspectRatio, 1), size).destination;
    return Alignment.center.inscribe(fitted, Offset.zero & size);
  }

  @override
  Widget build(BuildContext context) {
    final isBlurred = _config.enabled && _config.videos == CensorVideos.blur;
    final isHidden = _config.enabled && _config.videos == CensorVideos.hide;
    // The structure always stays the same, otherwise the player would start again
    return Stack(
      fit: StackFit.passthrough,
      children: [
        ImageFiltered(
          enabled: isBlurred,
          imageFilter: ui.ImageFilter.blur(sigmaX: 40, sigmaY: 40, tileMode: TileMode.decal),
          child: _Capture(key: _captureKey, child: widget.child),
        ),
        if (isHidden || _isCovering)
          Positioned.fill(
            child: IgnorePointer(
              child: ListenableBuilder(
                listenable: widget.controller,
                builder: (context, _) => CustomPaint(
                  painter: _Painter(isHidden ? null : _output, widget.controller.value.aspectRatio),
                  isComplex: true,
                  willChange: true,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// A picture of the video.
class _Frame {
  _Frame(this.time, this.image);

  final double time;
  final ui.Image image;
}

/// What is shown at the moment.
class _Output extends ChangeNotifier {
  _Frame? _frame;

  /// Null if it wasn't checked.
  List<CensorHit>? hits;

  /// For the whole picture if it wasn't checked.
  CensorStyle? cover;
  CensorConfig config = const CensorConfig();
  int seed = 0;
  final CensorOverlaps overlaps = CensorOverlaps();

  bool get hasFrame => _frame != null;
  ui.Image? get image => _frame?.image;

  void show(_Frame frame, {List<CensorHit>? hits, CensorStyle? cover}) {
    _frame?.image.dispose();
    _frame = frame;
    this.hits = hits;
    this.cover = cover;
    notifyListeners();
  }

  void clear() {
    _frame?.image.dispose();
    _frame = null;
    hits = null;
    cover = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _frame?.image.dispose();
    _frame = null;
    super.dispose();
  }
}

class _Painter extends CustomPainter {
  _Painter(this.output, this.aspectRatio) : super(repaint: output);

  /// Null if the video should be hidden.
  final _Output? output;
  final double aspectRatio;

  @override
  void paint(Canvas canvas, Size size) {
    final area = _CensoredVideoState._videoArea(size, aspectRatio);
    final image = output?.image;
    // Covers the video completely, its edges can be between two pixels
    canvas.drawRect(area.inflate(1).intersect(Offset.zero & size), Paint()..color = const Color(0xFF000000));
    if (output == null || image == null || area.isEmpty) return;

    canvas
      ..save()
      ..clipRect(area)
      ..translate(area.left, area.top)
      ..drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        Offset.zero & area.size,
        Paint()..filterQuality = FilterQuality.low,
      );
    final surface = UiCensorSurface(canvas, image, size: area.size, noiseTile: UiCensorSurface.loadedNoiseTile);
    final renderer = CensorRenderer(surface, output!.config, seed: output!.seed, overlaps: output!.overlaps);
    if (output!.cover case final cover?) {
      renderer.drawWhole(cover);
    } else if (output!.hits case final hits?) {
      renderer.draw(hits);
    }
    canvas.restore();
    surface.dispose();
  }

  @override
  bool shouldRepaint(_Painter oldDelegate) => oldDelegate.output != output || oldDelegate.aspectRatio != aspectRatio;
}

class _Capture extends SingleChildRenderObjectWidget {
  const _Capture({required Widget super.child, super.key});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderCapture();
}

class _RenderCapture extends RenderRepaintBoundary {
  /// What is inside of [area] at the moment.
  ui.Image? capture(Rect area, double pixelRatio) {
    final layer = this.layer;
    if (layer is! OffsetLayer || !attached || !hasSize) return null;

    // It wasn't painted yet
    bool isReady = true;
    assert(() {
      isReady = !debugNeedsPaint;
      return true;
    }(), 'always true');
    return isReady ? layer.toImageSync(area, pixelRatio: pixelRatio) : null;
  }
}
