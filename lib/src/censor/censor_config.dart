/// What to censor and how it looks.
///
/// This file and the others in this folder without a suffix like `_io` or `_ui`
/// don't use Flutter, because browser builds also run them in a worker.
library;

import 'dart:math' as math;

T _byName<T extends Enum>(List<T> values, Object? name, T fallback) {
  for (final value in values) {
    if (value.name == name) return value;
  }
  return fallback;
}

double _number(Object? value, double fallback, double min, double max) =>
    value is num && value.isFinite ? value.toDouble().clamp(min, max) : fallback;

int _color(Object? value, int fallback) => value is int ? value & 0xFFFFFFFF : fallback;

enum CensorGroup { head, upperBody, lowerBody, feet }

/// How well a part can be recognized depends on what the models were trained with.
enum CensorSupport { everywhere, photos, drawings }

enum CensorPart {
  face(CensorGroup.head),
  eyes(CensorGroup.head),
  mouth(CensorGroup.head),

  /// With hair, ears and hats.
  head(CensorGroup.head),
  breastsExposed(CensorGroup.upperBody),
  nipples(CensorGroup.upperBody, CensorSupport.drawings),
  breastsCovered(CensorGroup.upperBody),
  maleChest(CensorGroup.upperBody, CensorSupport.photos),
  bellyExposed(CensorGroup.upperBody),
  bellyCovered(CensorGroup.upperBody),
  armpitsExposed(CensorGroup.upperBody, CensorSupport.photos),
  armpitsCovered(CensorGroup.upperBody, CensorSupport.photos),
  femaleGenitals(CensorGroup.lowerBody),
  maleGenitals(CensorGroup.lowerBody),
  crotchCovered(CensorGroup.lowerBody),
  buttocksExposed(CensorGroup.lowerBody),
  buttocksCovered(CensorGroup.lowerBody),
  anusExposed(CensorGroup.lowerBody, CensorSupport.photos),
  anusCovered(CensorGroup.lowerBody, CensorSupport.photos),
  feetExposed(CensorGroup.feet, CensorSupport.photos),
  feetCovered(CensorGroup.feet, CensorSupport.photos);

  const CensorPart(this.group, [this.support = CensorSupport.everywhere]);

  final CensorGroup group;
  final CensorSupport support;

  static const Set<CensorPart> explicit = {
    breastsExposed,
    nipples,
    femaleGenitals,
    maleGenitals,
    buttocksExposed,
    anusExposed,
  };

  static const Set<CensorPart> clothed = {
    breastsCovered,
    crotchCovered,
    buttocksCovered,
    anusCovered,
  };
}

enum CensorEffect {
  /// Only the border and the text are drawn. Used for focus rings, and to show
  /// a part in [CensorConfig.reverse].
  none,
  solid,
  mosaic,
  blur,
  noise,
  stripes,
  emoji,
  words;

  /// Whether [CensorStyle.strength] changes anything.
  bool get hasStrength => this != none && this != solid;

  /// Whether [CensorStyle.color] fills the shape. Mosaic and blur are tinted instead.
  bool get isOpaque => switch (this) {
    solid || stripes || emoji || words => true,
    none || mosaic || blur || noise => false,
  };
}

enum CensorShape {
  rectangle(1.05),
  rounded(1.08),
  ellipse(1.22),
  circle(1.12),
  hexagon(1.25),
  heart(1.6),
  star(1.95);

  const CensorShape(this.cover);

  /// How much larger the shape has to be to cover what's in the box.
  final double cover;
}

enum CensorBorder { none, solid, dashed, double, glow }

enum CensorTextPlace { center, above, below }

class CensorStyle {
  const CensorStyle({
    this.effect = CensorEffect.mosaic,
    this.shape = CensorShape.rounded,
    this.width = 1,
    this.height = 1,
    this.strength = 6,
    this.color = 0xFF000000,
    this.accentColor = 0xFFFFD600,
    this.opacity = 1,
    this.tint = 0,
    this.emoji = '🍑',
    this.border = CensorBorder.none,
    this.borderColor = 0xFFFF4081,
    this.borderWidth = 4,
    this.texts = const [],
    this.textColor = 0xFFFFFFFF,
    this.textOutlineColor = 0xFF000000,
    this.textScale = 1,
    this.textPlace = CensorTextPlace.center,
  });

  factory CensorStyle.fromJson(Object? json, [CensorStyle fallback = const CensorStyle()]) {
    if (json is! Map) return fallback;

    final texts = json['texts'];
    final emoji = json['emoji'];
    return CensorStyle(
      effect: _byName(CensorEffect.values, json['effect'], fallback.effect),
      shape: _byName(CensorShape.values, json['shape'], fallback.shape),
      width: _number(json['width'], fallback.width, minSize, maxSize),
      height: _number(json['height'], fallback.height, minSize, maxSize),
      strength: _number(json['strength'], fallback.strength, minStrength, maxStrength),
      color: _color(json['color'], fallback.color),
      accentColor: _color(json['accentColor'], fallback.accentColor),
      opacity: _number(json['opacity'], fallback.opacity, 0, 1),
      tint: _number(json['tint'], fallback.tint, 0, 1),
      emoji: emoji is String && emoji.isNotEmpty ? emoji : fallback.emoji,
      border: _byName(CensorBorder.values, json['border'], fallback.border),
      borderColor: _color(json['borderColor'], fallback.borderColor),
      borderWidth: _number(json['borderWidth'], fallback.borderWidth, 1, maxBorderWidth),
      texts: texts is List
          ? [
              for (final text in texts)
                if (text is String && text.trim().isNotEmpty) text.trim(),
            ]
          : fallback.texts,
      textColor: _color(json['textColor'], fallback.textColor),
      textOutlineColor: _color(json['textOutlineColor'], fallback.textOutlineColor),
      textScale: _number(json['textScale'], fallback.textScale, minTextScale, maxTextScale),
      textPlace: _byName(CensorTextPlace.values, json['textPlace'], fallback.textPlace),
    );
  }

  static const double minSize = 0.4;
  static const double maxSize = 3;
  static const double minStrength = 1;
  static const double maxStrength = 10;
  static const double maxBorderWidth = 16;
  static const double minTextScale = 0.4;
  static const double maxTextScale = 2.5;

  final CensorEffect effect;
  final CensorShape shape;

  /// Relative to the size of the recognized part.
  final double width;
  final double height;

  final double strength;
  final int color;

  /// Second color of the stripes and the color of the words.
  final int accentColor;

  /// Of [color] in effects which fill the shape, and of the noise.
  final double opacity;

  /// How much of [color] is mixed into mosaic and blur.
  final double tint;

  final String emoji;

  final CensorBorder border;
  final int borderColor;
  final double borderWidth;

  /// One of them is shown for each part.
  final List<String> texts;
  final int textColor;
  final int textOutlineColor;
  final double textScale;
  final CensorTextPlace textPlace;

  bool get isVisible => effect != CensorEffect.none || border != CensorBorder.none || texts.isNotEmpty;

  /// Whether two parts can share a cover. Their sizes and texts don't matter.
  bool looksLike(CensorStyle other) {
    if (identical(this, other)) return true;

    final hasColor = effect.isOpaque || (effect != CensorEffect.none && tint > 0);
    final hasOpacity = effect == CensorEffect.solid || effect == CensorEffect.noise || effect == CensorEffect.emoji;
    return effect == other.effect &&
        shape == other.shape &&
        (!effect.hasStrength || strength == other.strength) &&
        (!hasColor || color == other.color) &&
        (!hasOpacity || opacity == other.opacity) &&
        (effect.isOpaque || effect == CensorEffect.none || tint == other.tint) &&
        (effect != CensorEffect.stripes && effect != CensorEffect.words || accentColor == other.accentColor) &&
        (effect != CensorEffect.emoji || emoji == other.emoji) &&
        border == other.border &&
        (border == CensorBorder.none || borderColor == other.borderColor && borderWidth == other.borderWidth);
  }

  /// In pixels. [shortSide] is the one of the image.
  double borderWidthFor(double shortSide) => math.max(1, borderWidth * shortSide / 500);

  /// How far the border is outside of the shape.
  double borderExtent(double shortSide) =>
      borderWidthFor(shortSide) *
      switch (border) {
        CensorBorder.none => 0,
        CensorBorder.solid || CensorBorder.dashed => 0.5,
        CensorBorder.glow => 1.5,
        CensorBorder.double => 2.5,
      };

  CensorStyle copyWith({
    CensorEffect? effect,
    CensorShape? shape,
    double? width,
    double? height,
    double? strength,
    int? color,
    int? accentColor,
    double? opacity,
    double? tint,
    String? emoji,
    CensorBorder? border,
    int? borderColor,
    double? borderWidth,
    List<String>? texts,
    int? textColor,
    int? textOutlineColor,
    double? textScale,
    CensorTextPlace? textPlace,
  }) => CensorStyle(
    effect: effect ?? this.effect,
    shape: shape ?? this.shape,
    width: width ?? this.width,
    height: height ?? this.height,
    strength: strength ?? this.strength,
    color: color ?? this.color,
    accentColor: accentColor ?? this.accentColor,
    opacity: opacity ?? this.opacity,
    tint: tint ?? this.tint,
    emoji: emoji ?? this.emoji,
    border: border ?? this.border,
    borderColor: borderColor ?? this.borderColor,
    borderWidth: borderWidth ?? this.borderWidth,
    texts: texts ?? this.texts,
    textColor: textColor ?? this.textColor,
    textOutlineColor: textOutlineColor ?? this.textOutlineColor,
    textScale: textScale ?? this.textScale,
    textPlace: textPlace ?? this.textPlace,
  );

  Map<String, dynamic> toJson() => {
    'effect': effect.name,
    'shape': shape.name,
    'width': width,
    'height': height,
    'strength': strength,
    'color': color,
    'accentColor': accentColor,
    'opacity': opacity,
    'tint': tint,
    'emoji': emoji,
    'border': border.name,
    'borderColor': borderColor,
    'borderWidth': borderWidth,
    'texts': texts,
    'textColor': textColor,
    'textOutlineColor': textOutlineColor,
    'textScale': textScale,
    'textPlace': textPlace.name,
  };
}

class CensorPartConfig {
  const CensorPartConfig({this.enabled = false, this.style = const CensorStyle()});

  factory CensorPartConfig.fromJson(Object? json, CensorPartConfig fallback) {
    if (json is! Map) return fallback;

    final enabled = json['enabled'];
    return CensorPartConfig(
      enabled: enabled is bool ? enabled : fallback.enabled,
      style: CensorStyle.fromJson(json['style'], fallback.style),
    );
  }

  final bool enabled;
  final CensorStyle style;

  CensorPartConfig copyWith({bool? enabled, CensorStyle? style}) =>
      CensorPartConfig(enabled: enabled ?? this.enabled, style: style ?? this.style);

  Map<String, dynamic> toJson() => {'enabled': enabled, 'style': style.toJson()};
}

/// Photos and drawings need different models. Boorus have both.
enum CensorContent { all, drawings, photos }

enum CensorDetail { fast, balanced, thorough }

/// Only photos tell them apart.
enum CensorFaces { all, female, male }

enum CensorVideos {
  /// The covers follow the picture with a short delay.
  live,

  /// Only shows pictures which were checked, so there are fewer of them.
  strict,

  /// Blurred as a whole.
  blur,

  /// Covered as a whole.
  hide,

  /// Not censored.
  show,
}

/// What happens to images which can't be checked.
enum CensorFallback { blur, hide, show }

class CensorConfig {
  const CensorConfig({
    this.enabled = false,
    this.reverse = false,
    this.thumbnails = true,
    this.videos = CensorVideos.live,
    this.content = CensorContent.all,
    this.detail = CensorDetail.balanced,
    this.faces = CensorFaces.all,
    this.sensitivity = 0.5,
    this.fallback = CensorFallback.blur,
    this.background = defaultBackground,
    this.hideWithoutAllowed = true,
    this.mergeStyles = false,
    this.parts = const {},
    this.allowed = const {},
  });

  factory CensorConfig.fromJson(Object? json) {
    if (json is! Map) return const CensorConfig();

    bool flag(String key, bool fallback) => json[key] is bool ? json[key] as bool : fallback;
    Map<CensorPart, CensorPartConfig> parts(String key, bool reverse) {
      final values = json[key];
      return {
        if (values is Map)
          for (final part in CensorPart.values)
            if (values[part.name] is Map)
              part: CensorPartConfig.fromJson(values[part.name], defaultPart(part, reverse: reverse)),
      };
    }

    const defaults = CensorConfig();
    return CensorConfig(
      enabled: flag('enabled', defaults.enabled),
      reverse: flag('reverse', defaults.reverse),
      thumbnails: flag('thumbnails', defaults.thumbnails),
      videos: _byName(CensorVideos.values, json['videos'], defaults.videos),
      content: _byName(CensorContent.values, json['content'], defaults.content),
      detail: _byName(CensorDetail.values, json['detail'], defaults.detail),
      faces: _byName(CensorFaces.values, json['faces'], defaults.faces),
      sensitivity: _number(json['sensitivity'], defaults.sensitivity, 0, 1),
      fallback: _byName(CensorFallback.values, json['fallback'], defaults.fallback),
      background: CensorStyle.fromJson(json['background'], defaultBackground),
      hideWithoutAllowed: flag('hideWithoutAllowed', defaults.hideWithoutAllowed),
      mergeStyles: flag('mergeStyles', defaults.mergeStyles),
      parts: parts('parts', false),
      allowed: parts('allowed', true),
    );
  }

  static const CensorStyle defaultBackground = CensorStyle(effect: CensorEffect.blur, strength: 8);

  static const CensorStyle _defaultAllowed = CensorStyle(effect: CensorEffect.none, shape: CensorShape.ellipse);

  static CensorPartConfig defaultPart(CensorPart part, {required bool reverse}) => reverse
      ? CensorPartConfig(
          enabled: part == CensorPart.face,
          style: _defaultAllowed,
        )
      : CensorPartConfig(
          enabled: CensorPart.explicit.contains(part),
          style: part == CensorPart.eyes
              ? const CensorStyle(effect: CensorEffect.solid, shape: CensorShape.rectangle)
              : const CensorStyle(),
        );

  final bool enabled;

  /// Censors everything except [allowed] instead of only [parts].
  final bool reverse;

  /// Otherwise only opened images are censored.
  final bool thumbnails;

  final CensorVideos videos;
  final CensorContent content;
  final CensorDetail detail;
  final CensorFaces faces;

  /// From 0 (only what's certain) to 1 (everything it could be).
  final double sensitivity;

  final CensorFallback fallback;

  /// The style of everything which isn't [allowed]. Has no shape, border or text.
  final CensorStyle background;

  /// Whether [reverse] also covers images without anything that's [allowed].
  final bool hideWithoutAllowed;

  /// Whether overlapping parts are also merged if their styles are different.
  final bool mergeStyles;

  /// Only contain what was changed, use [part] instead.
  final Map<CensorPart, CensorPartConfig> parts;
  final Map<CensorPart, CensorPartConfig> allowed;

  CensorPartConfig part(CensorPart part) => (reverse ? allowed : parts)[part] ?? defaultPart(part, reverse: reverse);

  Set<CensorPart> get enabledParts => {
    for (final value in CensorPart.values)
      if (part(value).enabled && (reverse || part(value).style.isVisible)) value,
  };

  CensorConfig withPart(CensorPart part, CensorPartConfig config) => withParts({part: config});

  CensorConfig withParts(Map<CensorPart, CensorPartConfig> configs) =>
      reverse ? copyWith(allowed: {...allowed, ...configs}) : copyWith(parts: {...parts, ...configs});

  CensorConfig copyWith({
    bool? enabled,
    bool? reverse,
    bool? thumbnails,
    CensorVideos? videos,
    CensorContent? content,
    CensorDetail? detail,
    CensorFaces? faces,
    double? sensitivity,
    CensorFallback? fallback,
    CensorStyle? background,
    bool? hideWithoutAllowed,
    bool? mergeStyles,
    Map<CensorPart, CensorPartConfig>? parts,
    Map<CensorPart, CensorPartConfig>? allowed,
  }) => CensorConfig(
    enabled: enabled ?? this.enabled,
    reverse: reverse ?? this.reverse,
    thumbnails: thumbnails ?? this.thumbnails,
    videos: videos ?? this.videos,
    content: content ?? this.content,
    detail: detail ?? this.detail,
    faces: faces ?? this.faces,
    sensitivity: sensitivity ?? this.sensitivity,
    fallback: fallback ?? this.fallback,
    background: background ?? this.background,
    hideWithoutAllowed: hideWithoutAllowed ?? this.hideWithoutAllowed,
    mergeStyles: mergeStyles ?? this.mergeStyles,
    parts: parts ?? this.parts,
    allowed: allowed ?? this.allowed,
  );

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'reverse': reverse,
    'thumbnails': thumbnails,
    'videos': videos.name,
    'content': content.name,
    'detail': detail.name,
    'faces': faces.name,
    'sensitivity': sensitivity,
    'fallback': fallback.name,
    'background': background.toJson(),
    'hideWithoutAllowed': hideWithoutAllowed,
    'mergeStyles': mergeStyles,
    'parts': {for (final entry in parts.entries) entry.key.name: entry.value.toJson()},
    'allowed': {for (final entry in allowed.entries) entry.key.name: entry.value.toJson()},
  };
}

/// Styles to start with.
enum CensorPreset {
  bars(CensorStyle(effect: CensorEffect.solid, shape: CensorShape.rectangle)),
  mosaic(CensorStyle()),
  blur(CensorStyle(effect: CensorEffect.blur, shape: CensorShape.ellipse, strength: 7)),
  denied(
    CensorStyle(
      effect: CensorEffect.solid,
      color: 0xFFFF4FA3,
      border: CensorBorder.solid,
      borderColor: 0xFFFFFFFF,
      borderWidth: 3,
      texts: ['DENIED', 'NOT FOR YOU', 'NOPE'],
    ),
  ),
  ring(
    CensorStyle(
      effect: CensorEffect.none,
      shape: CensorShape.circle,
      width: 1.15,
      height: 1.15,
      border: CensorBorder.solid,
    ),
  ),
  noise(CensorStyle(effect: CensorEffect.noise, shape: CensorShape.rectangle)),
  tape(
    CensorStyle(
      effect: CensorEffect.stripes,
      shape: CensorShape.rectangle,
      strength: 5,
      texts: ['CENSORED'],
    ),
  ),
  stickers(CensorStyle(effect: CensorEffect.emoji, shape: CensorShape.circle, opacity: 0, emoji: '❤️', strength: 9)),
  hearts(CensorStyle(effect: CensorEffect.solid, shape: CensorShape.heart, color: 0xFFFF4081));

  const CensorPreset(this.style);

  final CensorStyle style;
}
