import 'package:flutter/material.dart';

import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart' deferred as google_fonts;
// The list of all fonts is more than half of the code of the web version, so it's
// only loaded when it's needed. This part of the package works without it.
// ignore_for_file: implementation_imports
import 'package:google_fonts/src/google_fonts_base.dart';
import 'package:google_fonts/src/google_fonts_descriptor.dart';
import 'package:google_fonts/src/google_fonts_variant.dart';

import 'package:lolisnatcher/src/utils/logger.dart';

/// Fonts of Google Fonts.
abstract final class Fonts {
  static const String system = 'System';

  static final RxBool _isLoaded = false.obs;
  static Future<void>? _loading;

  /// Rebuilds an [Obx] when it changes.
  static bool get isLoaded => _isLoaded.value;

  /// Has to be done before [style] returns anything.
  static Future<void> load() => _loading ??= _load();

  static Future<void> _load() async {
    try {
      await google_fonts.loadLibrary();
      _isLoaded.value = true;
    } catch (e, s) {
      // Try again next time, i.e. after the connection was lost
      _loading = null;
      Logger.Inst().log(e.toString(), 'Fonts', 'load', LogTypes.exception, s: s);
    }
  }

  /// Null if it doesn't exist or [load] wasn't called.
  static TextStyle? style(String name) {
    if (name == system || !_isLoaded.value) return null;

    try {
      return google_fonts.GoogleFonts.getFont(name);
    } catch (_) {
      return null;
    }
  }

  /// `GoogleFonts.notoSans()`, available without [load].
  static String? get notoSans => _notoSans.fontFamily;

  static final TextStyle _notoSans = googleFontsTextStyle(
    fontFamily: 'NotoSans',
    fonts: {
      const GoogleFontsVariant(fontWeight: FontWeight.w400, fontStyle: FontStyle.normal): GoogleFontsFile(
        '61ea1e781b9d7b10db9b4a6aa2d855cf2215c316c7cb700aeb067a0440d031e0',
        556300,
      ),
    },
  );
}
