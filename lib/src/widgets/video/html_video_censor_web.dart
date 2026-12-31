import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/censor/censor_detector.dart';
import 'package:lolisnatcher/src/censor/censor_layout.dart';
import 'package:lolisnatcher/src/censor/censor_protocol_web.dart';
import 'package:lolisnatcher/src/censor/censor_renderer.dart';
import 'package:lolisnatcher/src/censor/censor_service_web.dart';
import 'package:lolisnatcher/src/censor/censor_surface_web.dart';
import 'package:lolisnatcher/src/censor/censor_timeline.dart';
import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/utils/logger.dart';

/// Censors a `<video>` with a canvas above it.
///
/// Checking a picture takes longer than it's visible. So with
/// [CensorVideos.live], a second video plays ahead to find out what has to be
/// covered, see [_Scout]. The visible one waits if it isn't far enough.
class HtmlVideoCensor {
  HtmlVideoCensor(web.HTMLElement video) : _video = video as web.HTMLVideoElement {
    root.append(_video);
    _listener = SettingsHandler.instance.censoring.listen((_) => update());
    for (final type in const ['seeking', 'seeked', 'loadeddata', 'emptied', 'play', 'pause']) {
      _video.addEventListener(type, _onEvent.toJS);
    }
    update();
  }

  static int _count = 0;

  /// Longer side of the pictures.
  static const int _maxCheckedSize = 640, _maxStrictSize = 960, _maxOverlaySize = 1280;

  final web.HTMLVideoElement _video;
  final web.HTMLDivElement root = web.HTMLDivElement()..style.position = 'relative';
  final int _id = ++_count;
  final CensorTimeline _timeline = CensorTimeline();
  late final StreamSubscription<CensorConfig> _listener;

  web.HTMLCanvasElement? _canvas;
  web.ImageBitmapRenderingContext? _context;
  _Scout? _scout;
  CensorJob? _job;
  Timer? _timer;
  bool _isDisposed = false;

  /// Whether what's visible is censored.
  bool _isReady = false;
  bool _isBlurred = false;
  bool _isFailed = false;
  bool _isFrameRequested = false;
  double _shownTime = -1;

  /// The video has to wait until the next pictures are checked.
  bool _isWaiting = false;
  double _speed = 1;
  bool _isErrorLogged = false;
  final CensorOverlaps _overlaps = CensorOverlaps();

  /// How many seconds have to be checked before it continues.
  double _neededLead = _minLead;
  static const double _minLead = 0.7, _maxLead = 6;

  /// Increased when a running check became useless.
  int _generation = 0;

  static CensorVideos get _mode => CensorService.config.enabled ? CensorService.config.videos : CensorVideos.show;

  static bool get _isChecked => _mode == CensorVideos.live || _mode == CensorVideos.strict;

  /// For the setting which blurs all images.
  // ignore: avoid_setters_without_getters
  set isBlurred(bool value) {
    if (_isBlurred == value) return;

    _isBlurred = value;
    _updateCover();
  }

  // ignore: avoid_setters_without_getters
  set speed(double value) {
    _speed = value;
    if (!_isWaiting) _video.playbackRate = value;
  }

  void _setWaiting({required bool isWaiting}) {
    if (_isWaiting == isWaiting) return;

    _isWaiting = isWaiting;
    // Pausing it would also change the controls
    _video.playbackRate = isWaiting ? 0 : _speed;
  }

  /// Applies the settings.
  void update() {
    if (_isDisposed) return;

    _scout?.dispose();
    _scout = null;
    _timeline.clear();
    _isFailed = false;
    _neededLead = _minLead;
    _setWaiting(isWaiting: false);
    _reset();
    if (!_isChecked) {
      _canvas?.remove();
      _canvas = null;
      _context = null;
      return;
    }

    if (_canvas == null) {
      final canvas = _canvas = web.HTMLCanvasElement();
      canvas.style
        ..position = 'absolute'
        ..inset = '0'
        ..width = '100%'
        ..height = '100%'
        ..objectFit = 'contain'
        ..pointerEvents = 'none';
      _context = canvas.getContext('bitmaprenderer')! as web.ImageBitmapRenderingContext;
      root.append(canvas);
      _updateCover();
    }
    _requestFrame();
  }

  void _reset() {
    _generation++;
    _shownTime = -1;
    _job?.cancel();
    _job = null;
    _setReady(isReady: false);
    _updateCover();
  }

  void _setReady({required bool isReady}) {
    if (_isReady == isReady) return;

    _isReady = isReady;
    _updateCover();
  }

  void _updateCover() {
    final fallback = CensorService.config.fallback;
    final isHidden = _mode == CensorVideos.hide || (_isFailed && !_isReady && fallback == CensorFallback.hide);
    final isWaiting = _isChecked && !_isReady && !(_isFailed && fallback == CensorFallback.show);
    _video.style
      ..filter = isHidden
          ? 'brightness(0)'
          : _isBlurred || isWaiting || _mode == CensorVideos.blur
          ? 'blur(40px)'
          : ''
      // The blur would be larger than the video
      ..clipPath = _mode == CensorVideos.show ? '' : 'inset(0)';
    _canvas?.style
      ?..display = _isReady ? 'block' : 'none'
      ..filter = _isBlurred ? 'blur(40px)' : '';
  }

  void _onEvent(web.Event event) {
    if (!_isChecked || _isDisposed) return;

    switch (event.type) {
      case 'emptied':
        update();
      case 'seeking' when _mode == CensorVideos.strict:
        _reset();
      default:
        _requestFrame();
    }
  }

  void _requestFrame() {
    if (_isDisposed || !_isChecked) return;

    // Frames aren't reported while the video is paused
    _timer?.cancel();
    _timer = Timer(Duration(milliseconds: _isWaiting ? 50 : (_hasFrameCallback ? 120 : 33)), _onFrame);
    if (_hasFrameCallback && !_isFrameRequested) {
      _isFrameRequested = true;
      _video.requestVideoFrameCallback(
        ((JSAny? _, JSObject metadata) {
          _isFrameRequested = false;
          _onFrame(metadata.getProperty<JSNumber?>('mediaTime'.toJS)?.toDartDouble);
        }).toJS,
      );
    }
  }

  late final bool _hasFrameCallback = (_video as JSObject).has('requestVideoFrameCallback');

  void _onFrame([double? time]) {
    if (_isDisposed || !_isChecked) return;

    // Continues with an event
    if (_video.videoWidth == 0 || _video.readyState < 2) return;
    time ??= _video.currentTime;
    if (_mode == CensorVideos.strict) {
      _checkFrame(time);
    } else {
      final scout = _scout ??= _Scout(_video, _checkPicture, _timeline.coveredUntil);
      if (scout.isFailed) _checkFrame(time);
      _updateWaiting(time, scout);
      try {
        _drawOverlay(time);
      } catch (e, s) {
        // The last covers would be at the wrong place
        _shownTime = -1;
        _setReady(isReady: false);
        if (!_isErrorLogged) Logger.Inst().log(e, 'HtmlVideoCensor', '_drawOverlay', LogTypes.exception, s: s);
        _isErrorLogged = true;
      }
    }
    if (!_video.paused || !_isReady) _requestFrame();
  }

  void _updateWaiting(double time, _Scout scout) {
    if (scout.isFailed) return _setWaiting(isWaiting: false);

    final until = _timeline.coveredUntil(time);
    final isLast = _video.duration.isFinite && until >= _video.duration - _Scout.end;
    if (_isWaiting) {
      if (isLast || until - time >= _neededLead) _setWaiting(isWaiting: false);
    } else if (!_video.paused && !isLast && until - time < 0.1) {
      // Waits longer instead of more often
      if (_isReady) _neededLead = math.min(_maxLead, _neededLead * 2);
      _setWaiting(isWaiting: true);
    }
  }

  void _drawOverlay(double time) {
    if (time == _shownTime && _isReady) return;

    final config = CensorService.config;
    final hits = _timeline.at(time, config);
    if (hits == null) return _setReady(isReady: false);

    final (width, height) = _fit(_video, math.min(_maxOverlaySize, _visibleSize));
    final canvas = web.OffscreenCanvas(width, height);
    CensorRenderer(
      WebCensorSurface(
        canvas,
        _video,
        sourceWidth: _video.videoWidth,
        sourceHeight: _video.videoHeight,
        isOverlay: true,
      ),
      config,
      seed: _id,
      overlaps: _overlaps,
    ).draw(hits);
    _show(canvas.transferToImageBitmap(), time);
  }

  int get _visibleSize {
    final size = math.max(root.clientWidth, root.clientHeight);
    return size == 0 ? _maxOverlaySize : (size * math.min(2, web.window.devicePixelRatio)).ceil();
  }

  void _show(web.ImageBitmap picture, double time) {
    _canvas!
      ..width = picture.width
      ..height = picture.height;
    _context!.transferFromImageBitmap(picture);
    _shownTime = time;
    _setReady(isReady: true);
  }

  /// Checks the visible picture, which is over when the result is there.
  void _checkFrame(double time) {
    if (_job != null || (time == _shownTime && _isReady) || _video.seeking) return;

    final isStrict = _mode == CensorVideos.strict;
    final picture = _capture(_video, isStrict ? _maxStrictSize : _maxCheckedSize);
    if (picture == null) return _onFailed();

    final generation = _generation;
    final job = _job = CensorService.instance.censorPicture(
      picture,
      video: _id,
      time: time,
      isUrgent: true,
      size: isStrict ? _fit(_video, _maxStrictSize) : null,
    );
    unawaited(
      job.result.then((result) {
        if (_isDisposed || generation != _generation || job != _job) return;

        _job = null;
        if (result.status != CensorAnswerStatus.censored) return _onFailed();
        if (isStrict) {
          _show(result.picture!, time);
        } else {
          _timeline.add(time, CensorHit.resolve(result.findings!, CensorService.config));
        }
        _requestFrame();
      }),
    );
  }

  /// Used by the [_Scout].
  Future<bool> _checkPicture(web.HTMLVideoElement video, double time) async {
    final generation = _generation;
    final picture = _capture(video, _maxCheckedSize);
    if (picture == null) return false;
    final preview = _readPreview(picture);

    final job = CensorService.instance.censorPicture(
      picture,
      video: _id,
      time: time,
      isUrgent: _timeline.coveredUntil(_video.currentTime) - _video.currentTime < 3,
    );
    final result = await job.result;
    if (_isDisposed || generation != _generation) return true;
    if (result.status != CensorAnswerStatus.censored) {
      _onFailed();
      return false;
    }

    _timeline.add(time, CensorHit.resolve(result.findings!, CensorService.config), preview: preview);
    if (!_isReady || _isWaiting) _requestFrame();
    return true;
  }

  static web.ImageBitmap? _capture(web.HTMLVideoElement video, int maxSize) {
    try {
      final (width, height) = _fit(video, maxSize);
      final canvas = web.OffscreenCanvas(width, height);
      WebCensorSurface.contextOf(canvas).drawImage(video, 0, 0, width, height);
      return canvas.transferToImageBitmap();
    } catch (_) {
      return null;
    }
  }

  static final web.OffscreenCanvasRenderingContext2D _previewContext =
      web.OffscreenCanvas(
            CensorPreviewPixels.size,
            CensorPreviewPixels.size,
          ).getContext('2d', {'willReadFrequently': true}.jsify())!
          as web.OffscreenCanvasRenderingContext2D;

  static CensorPreviewPixels _readPreview(web.ImageBitmap picture) {
    const size = CensorPreviewPixels.size;
    _previewContext.drawImage(picture, 0, 0, size, size);
    return CensorPreviewPixels(
      Uint8List.sublistView(_previewContext.getImageData(0, 0, size, size).data.toDart),
    );
  }

  static (int, int) _fit(web.HTMLVideoElement video, int maxSize) {
    final width = video.videoWidth, height = video.videoHeight;
    final scale = math.min(1, maxSize / math.max(width, height));
    return (math.max(1, (width * scale).round()), math.max(1, (height * scale).round()));
  }

  void _onFailed() {
    _isFailed = true;
    _updateCover();
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 2), _requestFrame);
  }

  void dispose() {
    _isDisposed = true;
    _timer?.cancel();
    _job?.cancel();
    _scout?.dispose();
    unawaited(_listener.cancel());
  }
}

/// An invisible copy of a video which is ahead of it.
class _Scout {
  _Scout(this._main, this._check, this._coveredUntil) {
    _video
      ..muted = true
      ..playsInline = true
      ..preload = 'auto'
      ..crossOrigin = _main.crossOrigin
      ..src = _main.currentSrc
      ..style.cssText =
          'position:absolute;left:0;top:0;width:2px;height:2px;opacity:0.01;pointer-events:none;z-index:-1';
    _main.parentElement!.append(_video);
    _timer = Timer.periodic(const Duration(milliseconds: 40), (_) => _update());
  }

  static const double _maxLead = 30, _maxPausedLead = 3;

  /// How much is unknown at the end of a video.
  static const double end = 0.35;

  final web.HTMLVideoElement _main;
  final Future<bool> Function(web.HTMLVideoElement video, double time) _check;
  final double Function(double time) _coveredUntil;
  final _video = web.HTMLVideoElement();
  late final Timer _timer;

  bool _isDisposed = false;

  /// Whether the main video has to be checked instead.
  bool isFailed = false;

  /// The times which are checked at the moment.
  final Set<double> _running = {};
  static final int _maxRunning = CensorService.maxWorkers + 1;

  /// Average seconds between two results.
  double _interval = 0.3;

  /// Checks fewer pictures if they take longer.
  double get _step => (_interval * 1.4).clamp(0.2, 0.5);

  double? _target;
  int _failures = 0;
  final Stopwatch _sinceProgress = Stopwatch()..start();

  /// Also includes what's checked at the moment.
  double _knownUntil(double time) {
    double result = _coveredUntil(time);
    for (final other in _running.toList()..sort()) {
      if (other >= result && other - result <= CensorTimeline.maxGap) {
        result = math.max(other, _coveredUntil(other));
      }
    }
    return result;
  }

  void _update() {
    if (_isDisposed || isFailed) return;

    if (_running.isNotEmpty) {
      _sinceProgress.reset();
    } else if (_video.error != null || _failures > 5 || _sinceProgress.elapsedMilliseconds > 8000) {
      return _fail();
    }

    final duration = _main.duration.isFinite ? _main.duration : double.infinity;
    final now = _main.currentTime;
    double next = _knownUntil(now);
    // Continues at the beginning if the rest is done
    if (next >= duration - end) next = _knownUntil(0);
    if (next >= duration - end || next - now > (_main.paused ? _maxPausedLead : _maxLead)) {
      _sinceProgress.reset();
      _video.pause();
      return;
    }

    if (_video.readyState < 1) {
      // iOS doesn't load anything without this
      _play();
      return;
    }
    final time = _video.currentTime;
    if (_target == null && (time < next - 0.05 || time > next + CensorTimeline.maxGap)) {
      _target = next;
      _video.currentTime = next;
      return;
    }
    if (_video.seeking || _video.readyState < 2) return;
    // Some servers only send videos from the beginning
    if ((_target ?? time) > time + 1) return _fail();

    if (_target == null && time < next + math.min(_step, duration - end - next + 0.05)) {
      _play();
    } else if (_running.length < _maxRunning) {
      _target = null;
      unawaited(_checkCurrent(time));
      _play();
    } else {
      _video.pause();
    }
  }

  Future<void> _checkCurrent(double time) async {
    if (!_running.add(time)) return;

    final stopwatch = Stopwatch()..start();
    final count = _running.length;
    final isDone = await _check(_video, time);
    _running.remove(time);
    if (_isDisposed) return;

    // The first one also loads the models
    _interval = _interval * 0.7 + math.min(1, stopwatch.elapsedMilliseconds / 1000 / count) * 0.3;
    _failures = isDone ? 0 : _failures + 1;
    _update();
  }

  void _play() {
    if (_isDisposed || !_video.paused) return;

    // Would be too slow to get ahead otherwise
    _video.playbackRate = 3;
    unawaited(
      _video.play().toDart.then(
        (_) {},
        onError: (_) {
          // Interrupted by pausing it
        },
      ),
    );
  }

  void _fail() {
    isFailed = true;
    _stop();
  }

  void _stop() {
    _timer.cancel();
    _video
      ..pause()
      ..removeAttribute('src')
      ..load()
      ..remove();
  }

  void dispose() {
    _isDisposed = true;
    if (!isFailed) _stop();
  }
}
