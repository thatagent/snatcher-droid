import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'package:flutter_avif/flutter_avif.dart';

import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/censor/censor_detector.dart';
import 'package:lolisnatcher/src/censor/censor_layout.dart';
import 'package:lolisnatcher/src/censor/censor_motion.dart';
import 'package:lolisnatcher/src/censor/censor_renderer.dart';
import 'package:lolisnatcher/src/censor/censor_service_io.dart';
import 'package:lolisnatcher/src/censor/censor_timeline.dart';
import 'package:lolisnatcher/src/widgets/image/custom_network_image.dart';

/// Censors the images of another provider before they are shown.
@immutable
class CensoredImage extends ImageProvider<CensoredImageKey> {
  CensoredImage._(this.provider, this.url, {this.isThumbnail = false, this.isInGrid = false, this.slice})
    : config = CensorService.config,
      revision = CensorService.instance.revision;

  /// [url] identifies the image. [isInGrid] is for thumbnails which aren't shown instead of an opened image.
  static ImageProvider wrap(
    ImageProvider provider, {
    required String url,
    required bool isThumbnail,
    required bool isInGrid,
  }) => isEnabled(isInGrid: isInGrid)
      ? CensoredImage._(provider, url, isThumbnail: isThumbnail, isInGrid: isInGrid)
      : provider;

  static ImageProvider unwrap(ImageProvider provider) => provider is CensoredImage ? provider.provider : provider;

  static bool isEnabled({required bool isInGrid}) =>
      CensorService.config.enabled && (CensorService.config.thumbnails || !isInGrid);

  /// Large images are shown in several [slices] below each other. They are
  /// checked as a whole, because parts can be in two of them.
  static Future<List<ImageProvider>> wrapSlices(
    List<ImageProvider> slices, {
    required String url,
    required ui.ImageDescriptor descriptor,
    required int sliceHeight,
  }) async {
    if (!isEnabled(isInGrid: false)) return slices;

    final config = CensorService.config;
    List<CensorFinding>? findings;
    try {
      // The whole image could be too large for the graphics card
      final width = math.min(descriptor.width, math.min(640, 16000 * descriptor.width ~/ descriptor.height));
      final codec = await descriptor.instantiateCodec(targetWidth: math.max(1, width));
      final image = (await codec.getNextFrame()).image;
      codec.dispose();
      try {
        findings = await CensorService.instance.check(
          image,
          config,
          isThumbnail: false,
          priority: 1,
          key: url,
        );
      } finally {
        image.dispose();
      }
    } catch (_) {
      // Every slice is checked on its own instead
    }
    return [
      for (final (index, slice) in slices.indexed)
        CensoredImage._(
          slice,
          url,
          slice: findings == null
              ? null
              : CensoredSlice(
                  findings,
                  index * sliceHeight / descriptor.height,
                  math.min(1, (index + 1) * sliceHeight / descriptor.height),
                ),
        ),
    ];
  }

  final ImageProvider provider;
  final String url;
  final CensorConfig config;

  /// Of the [config]. The image has to be loaded again when it changes.
  final int revision;
  final bool isThumbnail;
  final bool isInGrid;
  final CensoredSlice? slice;

  @override
  Future<CensoredImageKey> obtainKey(ImageConfiguration configuration) =>
      provider.obtainKey(configuration).then((key) => CensoredImageKey(key, revision, isThumbnail));

  @override
  ImageStreamCompleter loadImage(CensoredImageKey key, ImageDecoderCallback decode) {
    final provider = this.provider;
    final ImageStreamCompleter completer;
    if (provider is CustomNetworkAvifImage) {
      completer = provider.loadImage(
        key.key as CustomNetworkAvifImage,
        decode,
        wrapCodec: (codec) => _AvifCodec(codec, _Censor(this, codec.frameCount)),
      );
    } else {
      completer = provider.loadImage(key.key, (buffer, {getTargetSize}) async {
        final codec = await decode(buffer, getTargetSize: getTargetSize);
        return _Codec(codec, _Censor(this, codec.frameCount));
      });
    }
    // Otherwise it couldn't be loaded again
    completer.addEphemeralErrorListener((_, _) {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
    });
    return completer;
  }

  @override
  bool operator ==(Object other) =>
      other is CensoredImage &&
      other.provider == provider &&
      other.url == url &&
      other.revision == revision &&
      other.isThumbnail == isThumbnail &&
      other.slice == slice;

  @override
  int get hashCode => Object.hash(provider, url, revision, isThumbnail, slice);
}

@immutable
class CensoredImageKey {
  const CensoredImageKey(this.key, this.revision, this.isThumbnail);

  final Object key;
  final int revision;
  final bool isThumbnail;

  @override
  bool operator ==(Object other) =>
      other is CensoredImageKey && other.key == key && other.revision == revision && other.isThumbnail == isThumbnail;

  @override
  int get hashCode => Object.hash(key, revision, isThumbnail);
}

/// A part of an image from [top] to [bottom], relative to its height.
class CensoredSlice {
  const CensoredSlice(this.findings, this.top, this.bottom);

  /// In the whole image.
  final List<CensorFinding> findings;
  final double top;
  final double bottom;

  List<CensorHit> resolve(CensorConfig config) => [
    for (final CensorHit(:part, :box, :score) in CensorHit.resolve(findings, config))
      CensorHit(
        part,
        CensorRect(
          box.left,
          (box.top - top) / (bottom - top),
          box.right,
          (box.bottom - top) / (bottom - top),
        ),
        score,
      ),
  ];
}

/// Censors the pictures of an image or animation.
class _Censor {
  _Censor(this._source, this._count);

  /// The time between two checks.
  static const double _interval = 0.1;

  final CensoredImage _source;
  final int _count;
  late final int _seed = CensorRenderer.seedFor(_source.url);

  int _index = 0;

  /// Of the pictures which were already shown.
  late final List<List<CensorHit>?> _hits = List.filled(_count, null);
  final CensorMotion _motion = CensorMotion();
  final CensorOverlaps _overlaps = CensorOverlaps();
  CensorPreviewPixels? _preview;
  List<CensorHit> _lastHits = const [];
  double _time = 0, _checkedTime = double.negativeInfinity;

  /// Previews of opened images are checked before the images.
  int get _priority => _source.isInGrid ? 0 : (_source.isThumbnail ? 2 : 1);

  /// Returns another image if something has to be censored.
  Future<ui.Image> apply(ui.Image image, Duration duration) async {
    final service = CensorService.instance;
    final index = _index;
    _index = (_index + 1) % math.max(1, _count);
    ui.Image? result;
    try {
      final hits = _hits[index] ??= _count > 1 ? await _findInAnimation(image) : await _find(image);
      _time += duration.inMilliseconds / 1000;
      result = await service.draw(image, _source.config, hits, seed: _seed, overlaps: _overlaps);
    } catch (e, s) {
      result = await service.cover(image, _source.config, e, s);
    }
    if (result == null) return image;

    image.dispose();
    return result;
  }

  Future<List<CensorHit>> _find(ui.Image image) async {
    final slice = _source.slice;
    if (slice != null) return slice.resolve(_source.config);

    return CensorHit.resolve(
      await CensorService.instance.check(
        image,
        _source.config,
        isThumbnail: _source.isThumbnail,
        priority: _priority,
        key: _source.url,
      ),
      _source.config,
    );
  }

  Future<List<CensorHit>> _findInAnimation(ui.Image image) async {
    final config = _source.config;
    final preview = await CensorService.readPreview(image);
    final difference = preview.difference(_preview);
    // Another scene doesn't wait
    if (difference > 25 || (difference > 1.2 && _time - _checkedTime >= _interval)) {
      final findings = await CensorService.instance.check(image, config, isThumbnail: true, priority: _priority);
      _lastHits = _motion.update(CensorHit.resolve(findings, config), config, _time, _interval);
      _preview = preview;
      _checkedTime = _time;
    }
    return _lastHits;
  }
}

class _Codec implements ui.Codec {
  _Codec(this._codec, this._censor);

  final ui.Codec _codec;
  final _Censor _censor;

  @override
  int get frameCount => _codec.frameCount;

  @override
  int get repetitionCount => _codec.repetitionCount;

  @override
  Future<ui.FrameInfo> getNextFrame() async {
    final frame = await _codec.getNextFrame();
    return _Frame(frame.duration, await _censor.apply(frame.image, frame.duration));
  }

  @override
  void dispose() => _codec.dispose();
}

class _Frame implements ui.FrameInfo {
  _Frame(this.duration, this.image);

  @override
  final Duration duration;

  @override
  final ui.Image image;
}

class _AvifCodec implements AvifCodec {
  _AvifCodec(this._codec, this._censor);

  final AvifCodec _codec;
  final _Censor _censor;

  @override
  int get frameCount => _codec.frameCount;

  @override
  int get durationMs => _codec.durationMs;

  @override
  Future<void> ready() => _codec.ready();

  @override
  Future<AvifFrameInfo> getNextFrame() async {
    final frame = await _codec.getNextFrame();
    return AvifFrameInfo(duration: frame.duration, image: await _censor.apply(frame.image, frame.duration));
  }

  @override
  void dispose() => _codec.dispose();
}
