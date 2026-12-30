import 'package:flutter/foundation.dart';

import 'package:lolisnatcher/src/data/settings/settings_enum.dart';
import 'package:lolisnatcher/src/utils/extensions.dart';
import 'package:lolisnatcher/src/utils/platform/platform.dart';

enum MpvVideoOutput with SettingsEnum<MpvVideoOutput> {
  gpu,
  gpuNext,
  libmpv,
  mediacodecEmbed,
  sdl,
  ;

  // For JSON serialization - returns ORIGINAL string values for backwards compatibility
  // New format (uncomment after grace period): gpu => 'gpu', gpuNext => 'gpuNext', etc.
  @override
  String toJson() {
    switch (this) {
      case MpvVideoOutput.gpu:
        return 'gpu';
      case MpvVideoOutput.gpuNext:
        return 'gpu-next';
      case MpvVideoOutput.libmpv:
        return 'libmpv';
      case MpvVideoOutput.mediacodecEmbed:
        return 'mediacodec_embed';
      case MpvVideoOutput.sdl:
        return 'sdl';
    }
  }

  static MpvVideoOutput fromString(String name) {
    // settings restored from another platform's backup can have any value
    if (_isIOS) return defaultValue;

    switch (name) {
      case 'gpu':
        return MpvVideoOutput.gpu;
      case 'gpu-next':
      case 'gpuNext':
        return MpvVideoOutput.gpuNext;
      case 'libmpv':
        return MpvVideoOutput.libmpv;
      case 'mediacodec_embed':
      case 'mediacodecEmbed':
        return MpvVideoOutput.mediacodecEmbed;
      case 'sdl':
        return MpvVideoOutput.sdl;
    }
    return defaultValue;
  }

  static MpvVideoOutput get defaultValue {
    return (PlatformExt.isDesktop || _isIOS) ? MpvVideoOutput.libmpv : MpvVideoOutput.gpu;
  }

  static bool get _isIOS => !kIsWeb && Platform.isIOS;

  /// Videos never start on iOS with the other ones
  static List<MpvVideoOutput> get allowedValues => _isIOS ? [MpvVideoOutput.libmpv] : MpvVideoOutput.values;

  bool get isGpu => this == MpvVideoOutput.gpu;
  bool get isGpuNext => this == MpvVideoOutput.gpuNext;
  bool get isLibmpv => this == MpvVideoOutput.libmpv;
  bool get isMediacodecEmbed => this == MpvVideoOutput.mediacodecEmbed;
  bool get isSdl => this == MpvVideoOutput.sdl;

  @override
  String get locName {
    return toJson();
  }
}
