import 'dart:js_interop';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'package:web/web.dart' as web;

import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/censor/censor_protocol_web.dart';
import 'package:lolisnatcher/src/censor/censor_service_web.dart';

/// Censors small images like avatars. The other ones are elements, see `HtmlImage`.
@immutable
class CensoredImage extends ImageProvider<CensoredImage> {
  CensoredImage._(this.url) : config = CensorService.config;

  static ImageProvider wrap(
    ImageProvider provider, {
    required String url,
    required bool isThumbnail,
    required bool isInGrid,
  }) => isEnabled(isInGrid: isInGrid) ? CensoredImage._(url) : provider;

  static ImageProvider unwrap(ImageProvider provider) => provider;

  static bool isEnabled({required bool isInGrid}) =>
      CensorService.config.enabled && (CensorService.config.thumbnails || !isInGrid);

  /// Browsers don't need them.
  static Future<List<ImageProvider>> wrapSlices(
    List<ImageProvider> slices, {
    required String url,
    required ui.ImageDescriptor descriptor,
    required int sliceHeight,
  }) async => slices;

  final String url;

  /// The image has to be loaded again when it changes.
  final CensorConfig config;

  @override
  Future<CensoredImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(CensoredImage key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: _load(decode), scale: 1, debugLabel: url);

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final job = CensorService.instance.censorImage(url, isThumbnail: true, isInGrid: true);
    try {
      final result = await job.result;
      if (result.status == CensorAnswerStatus.missing ||
          (result.status == CensorAnswerStatus.failed && config.fallback != CensorFallback.show)) {
        throw NetworkImageLoadException(statusCode: 0, uri: Uri.parse(url));
      }

      final response = await web.window.fetch((result.file?.url ?? url).toJS).toDart;
      final bytes = (await response.arrayBuffer().toDart).toDart.asUint8List();
      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    } finally {
      job.cancel();
    }
  }

  @override
  bool operator ==(Object other) => other is CensoredImage && other.url == url && identical(other.config, config);

  @override
  int get hashCode => Object.hash(url, identityHashCode(config));
}
