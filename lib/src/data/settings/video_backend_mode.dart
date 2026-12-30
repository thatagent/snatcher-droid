import 'package:flutter/foundation.dart';

import 'package:lolisnatcher/gen/strings.g.dart';
import 'package:lolisnatcher/src/data/settings/settings_enum.dart';
import 'package:lolisnatcher/src/utils/extensions.dart';
import 'package:lolisnatcher/src/utils/platform/platform.dart';

enum VideoBackendMode with SettingsEnum<VideoBackendMode> {
  normal,
  mpv, // mediakit
  mdk, // fvp
  ;

  @override
  String toJson() {
    return name;
  }

  static VideoBackendMode fromString(String name) {
    // settings restored from another platform's backup can have any value
    if (kIsWeb) return VideoBackendMode.normal;

    switch (name) {
      case 'Normal':
      case 'normal':
        return VideoBackendMode.normal;
      case 'mpv':
        return VideoBackendMode.mpv;
      case 'mdk':
        return VideoBackendMode.mdk;
      default:
        return defaultValue;
    }
  }

  static VideoBackendMode get defaultValue {
    // The player of iOS doesn't support webm
    if (!kIsWeb && (PlatformExt.isDesktop || Platform.isIOS)) {
      return VideoBackendMode.mpv;
    }

    return VideoBackendMode.normal;
  }

  static List<VideoBackendMode> get allowedValues {
    // other players are native libraries
    if (kIsWeb) return [VideoBackendMode.normal];

    if (PlatformExt.isDesktop) {
      return [
        VideoBackendMode.mpv,
        VideoBackendMode.mdk,
      ];
    }

    return [...VideoBackendMode.values];
  }

  bool get isDefault => this == defaultValue;
  bool get isNormal => this == VideoBackendMode.normal;
  bool get isMpv => this == VideoBackendMode.mpv;
  bool get isMdk => this == VideoBackendMode.mdk;

  @override
  String get locName {
    switch (this) {
      case VideoBackendMode.normal:
        return loc.settings.video.videoBackendModeValues.normal;
      case VideoBackendMode.mpv:
        return loc.settings.video.videoBackendModeValues.mpv;
      case VideoBackendMode.mdk:
        return loc.settings.video.videoBackendModeValues.mdk;
    }
  }
}
