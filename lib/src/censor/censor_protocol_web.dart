import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Sent to the worker.
extension type CensorTask._(JSObject _) implements JSObject {
  external factory CensorTask({
    required int id,

    /// `image`, `picture` to only check a picture of a video, or `video` to also draw it.
    /// `cancel` stops the task with this [id].
    required String type,

    /// See `CensorConfig.toJson`.
    required String config,
    required int seed,

    /// Whether models may use the graphics card.
    required bool useGpu,

    /// Of the tasks which are done at the same time.
    required int priority,
    String? url,
    bool isThumbnail,

    /// Whether only the first picture of animations is needed.
    bool isStill,

    /// From another check of the same image, see `CensorFinding.encode`.
    JSFloat64Array? findings,

    /// A picture of a video. The worker closes it.
    web.ImageBitmap? picture,

    /// Of the picture with everything censored, for `video`.
    int width,
    int height,

    /// Of the picture in seconds.
    double time,

    /// Distinguishes videos.
    int video,
  });

  external int get id;
  external String get type;
  external String get config;
  external int get seed;
  external bool get useGpu;
  external int get priority;
  external String? get url;
  external bool? get isThumbnail;
  external bool? get isStill;
  external JSFloat64Array? get findings;
  external web.ImageBitmap? get picture;
  external int? get width;
  external int? get height;
  external double? get time;
  external int? get video;
}

/// The answer of the worker.
extension type CensorAnswer._(JSObject _) implements JSObject {
  external factory CensorAnswer({
    required int id,

    /// See `CensorAnswerStatus`.
    required String status,
    String? error,
    web.Blob? file,
    JSFloat64Array? findings,
    web.ImageBitmap? picture,
  });

  external int get id;
  external String get status;
  external String? get error;
  external web.Blob? get file;
  external JSFloat64Array? get findings;
  external web.ImageBitmap? get picture;
}

abstract final class CensorAnswerStatus {
  /// There is nothing to censor.
  static const unchanged = 'unchanged';
  static const censored = 'censored';

  /// The image couldn't be loaded.
  static const missing = 'missing';

  /// The image couldn't be checked, `CensorConfig.fallback` has to be used.
  static const failed = 'failed';
}
