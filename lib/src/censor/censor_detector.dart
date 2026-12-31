/// Finds body parts with small YOLOv8 models. This file only has the parts
/// around the models, running them depends on the platform.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:lolisnatcher/src/censor/censor_config.dart';

class CensorRect {
  const CensorRect(this.left, this.top, this.right, this.bottom);

  final double left;
  final double top;
  final double right;
  final double bottom;

  double get width => right - left;
  double get height => bottom - top;
  double get centerX => (left + right) / 2;
  double get centerY => (top + bottom) / 2;
  double get area => math.max(0, width) * math.max(0, height);

  /// A part of this rectangle. The values are relative to its size.
  CensorRect part(double left, double top, double right, double bottom) => CensorRect(
    this.left + width * left,
    this.top + height * top,
    this.left + width * right,
    this.top + height * bottom,
  );

  CensorRect union(CensorRect other) => CensorRect(
    math.min(left, other.left),
    math.min(top, other.top),
    math.max(right, other.right),
    math.max(bottom, other.bottom),
  );

  double overlap(CensorRect other) =>
      math.max(0, math.min(right, other.right) - math.max(left, other.left)) *
      math.max(0, math.min(bottom, other.bottom) - math.max(top, other.top));

  /// Shared area relative to the area of both.
  double similarity(CensorRect other) {
    final shared = overlap(other);
    return shared <= 0 ? 0 : shared / (area + other.area - shared);
  }

  /// Shared area relative to the smaller one.
  double containment(CensorRect other) {
    final smaller = math.min(area, other.area);
    return smaller <= 0 ? 0 : overlap(other) / smaller;
  }

  CensorRect clamped() => CensorRect(
    left.clamp(0.0, 1.0),
    top.clamp(0.0, 1.0),
    right.clamp(0.0, 1.0),
    bottom.clamp(0.0, 1.0),
  );

  @override
  String toString() => 'CensorRect(${[left, top, right, bottom].map((v) => v.toStringAsFixed(3)).join(', ')})';
}

enum CensorModel {
  /// All parts, but only in photos.
  photos('photos', 18),

  /// Poses of drawn characters, tells apart if they are covered.
  bodies('bodies', 26),

  /// Nipples and genitals in drawings.
  details('details', 3),

  /// Faces in drawings.
  faces('faces', 1);

  const CensorModel(this.file, this.classes);

  final String file;
  final int classes;

  String get asset => 'assets/censor/$file.onnx';

  static Set<CensorModel> neededFor(CensorConfig config) {
    final parts = config.enabledParts;
    bool has(Set<CensorPart> values) => parts.any(values.contains);
    final drawings = config.content != CensorContent.photos;
    return {
      if (parts.any(
        (part) => switch (part.support) {
          CensorSupport.photos => true,
          CensorSupport.drawings => false,
          CensorSupport.everywhere => config.content != CensorContent.drawings && part != CensorPart.head,
        },
      ))
        photos,
      if (parts.contains(CensorPart.head) ||
          drawings &&
              has(const {
                CensorPart.breastsExposed,
                CensorPart.breastsCovered,
                CensorPart.bellyExposed,
                CensorPart.bellyCovered,
                CensorPart.femaleGenitals,
                CensorPart.crotchCovered,
                CensorPart.buttocksExposed,
                CensorPart.buttocksCovered,
              }))
        bodies,
      if (drawings && has(const {CensorPart.nipples, CensorPart.femaleGenitals, CensorPart.maleGenitals})) details,
      if (drawings && has(const {CensorPart.face, CensorPart.eyes, CensorPart.mouth})) faces,
    };
  }

  /// Longer side of the picture this model gets.
  int inputSize(CensorDetail detail, {required bool isThumbnail}) {
    // Poses are large, so they don't need as much as the smaller parts
    if (this == bodies) {
      return isThumbnail ? 256 : (detail == CensorDetail.thorough ? 416 : 320);
    }
    if (isThumbnail) return 320;
    return switch (detail) {
      CensorDetail.fast => 320,
      CensorDetail.balanced => 480,
      CensorDetail.thorough => 640,
    };
  }
}

/// Runs a model once with a part of the image.
class CensorPass {
  CensorPass(this.model, this.area, this.contentWidth, this.contentHeight);

  final CensorModel model;

  /// Relative to the size of the image.
  final CensorRect area;

  /// The area is scaled to this size and drawn into the top left corner.
  final int contentWidth;
  final int contentHeight;

  /// The models need multiples of 32.
  int get inputWidth => (contentWidth + 31) ~/ 32 * 32;
  int get inputHeight => (contentHeight + 31) ~/ 32 * 32;

  static const int paddingColor = 0xFF727272;

  /// Long images would be too small as a whole, so they are checked in several overlapping parts.
  static List<CensorRect> _areas(int width, int height) {
    const maxRatio = 2.2, partRatio = 1.6, overlap = 0.25;
    final isTall = height > width;
    final short = math.min(width, height), long = math.max(width, height);
    if (long <= short * maxRatio) return const [CensorRect(0, 0, 1, 1)];

    final part = math.min(1, short * partRatio / long).toDouble();
    final count = math.min(24, ((1 - part) / (part * (1 - overlap))).ceil() + 1);
    // Extremely long images have fewer but longer parts
    final size = math.max(part, 1 / (count * (1 - overlap)));
    return [
      for (int i = 0; i < count; i++)
        if ((1 - size) * i / (count - 1) case final start)
          if (isTall) CensorRect(0, start, 1, start + size) else CensorRect(start, 0, start + size, 1),
    ];
  }

  static List<CensorPass> plan(CensorConfig config, int width, int height, {required bool isThumbnail}) => [
    for (final area in _areas(width, height))
      for (final model in CensorModel.neededFor(config))
        _create(model, area, width, height, config.detail, isThumbnail),
  ];

  static CensorPass _create(
    CensorModel model,
    CensorRect area,
    int width,
    int height,
    CensorDetail detail,
    bool isThumbnail,
  ) {
    final areaWidth = width * area.width, areaHeight = height * area.height;
    final scale = model.inputSize(detail, isThumbnail: isThumbnail) / math.max(areaWidth, areaHeight);
    return CensorPass(
      model,
      area,
      math.max(1, (areaWidth * scale).round()),
      math.max(1, (areaHeight * scale).round()),
    );
  }

  bool hasSameInput(CensorPass other) =>
      contentWidth == other.contentWidth &&
      contentHeight == other.contentHeight &&
      area.left == other.area.left &&
      area.top == other.area.top;

  /// [rgba] has the size of the input.
  Float32List toTensor(Uint8List rgba) {
    final pixels = inputWidth * inputHeight;
    final tensor = Float32List(pixels * 3);
    for (int i = 0, red = 0, green = pixels, blue = pixels * 2; red < pixels; i += 4) {
      tensor[red++] = rgba[i] / 255;
      tensor[green++] = rgba[i + 1] / 255;
      tensor[blue++] = rgba[i + 2] / 255;
    }
    return tensor;
  }

  /// Reads the output of the model, which has a column for each place where a part could be.
  List<CensorFinding> read(List<double> output) {
    final rows = 4 + model.classes;
    final columns = output.length ~/ rows;
    final found = <CensorFinding>[];
    for (int column = 0; column < columns; column++) {
      double score = CensorFinding.minScore;
      int best = -1;
      for (int i = 0, at = 4 * columns + column; i < model.classes; i++, at += columns) {
        final value = output[at];
        if (value > score) {
          score = value;
          best = i;
        }
      }
      if (best < 0) continue;

      final x = output[column], y = output[columns + column];
      final width = output[2 * columns + column], height = output[3 * columns + column];
      final box = CensorRect(
        area.left + (x - width / 2) / contentWidth * area.width,
        area.top + (y - height / 2) / contentHeight * area.height,
        area.left + (x + width / 2) / contentWidth * area.width,
        area.top + (y + height / 2) / contentHeight * area.height,
      ).clamped();
      if (box.area > 0) found.add(CensorFinding(model, best, score, box));
    }
    found.sort((a, b) => b.score.compareTo(a.score));

    // Most parts are found several times
    final result = <CensorFinding>[];
    for (final finding in found) {
      if (result.every((other) => other.type != finding.type || other.box.similarity(finding.box) < 0.5)) {
        result.add(finding);
      }
    }
    return result;
  }
}

/// Something a model found. Doesn't depend on the settings, so changing them doesn't need another check.
class CensorFinding {
  const CensorFinding(this.model, this.type, this.score, this.box);

  static const double minScore = 0.1;

  final CensorModel model;
  final int type;
  final double score;

  /// Relative to the size of the image.
  final CensorRect box;

  static const int _values = 7;

  static List<double> encode(List<CensorFinding> findings) => [
    for (final CensorFinding(:model, :type, :score, :box) in findings) ...[
      model.index.toDouble(),
      type.toDouble(),
      score,
      box.left,
      box.top,
      box.right,
      box.bottom,
    ],
  ];

  static List<CensorFinding> decode(List<double> values) => [
    for (int i = 0; i + _values <= values.length; i += _values)
      CensorFinding(
        CensorModel.values[values[i].toInt()],
        values[i + 1].toInt(),
        values[i + 2],
        CensorRect(values[i + 3], values[i + 4], values[i + 5], values[i + 6]),
      ),
  ];
}

/// A part which has to be censored.
class CensorHit {
  const CensorHit(this.part, this.box, this.score);

  final CensorPart part;

  /// Relative to the size of the image.
  final CensorRect box;
  final double score;

  static double _threshold(CensorFinding finding, double sensitivity) {
    final base = switch (finding.model) {
      CensorModel.photos => finding.type == 1 || finding.type == 12 ? 0.32 : 0.26,
      CensorModel.bodies => 0.3,
      CensorModel.details => 0.24,
      CensorModel.faces => 0.3,
    };
    // Twice as much with the lowest sensitivity, less than half with the highest
    return math.max(CensorFinding.minScore, base * math.pow(2, 1 - sensitivity * 2.2)).clamp(0.0, 0.9);
  }

  /// Applies the settings to what the models found.
  static List<CensorHit> resolve(List<CensorFinding> findings, CensorConfig config) {
    final enabled = config.enabledParts;
    final boxes = <CensorPart, List<(CensorRect, double)>>{};
    void add(CensorPart part, CensorRect box, double score) => boxes.putIfAbsent(part, () => []).add((box, score));
    // For parts where it isn't known if they are covered
    void addAny(List<CensorPart> parts, CensorRect box, double score) {
      for (final part in parts) {
        if (enabled.contains(part)) return add(part, box, score);
      }
    }

    final relevant = [
      for (final finding in findings)
        if (finding.score >= _threshold(finding, config.sensitivity)) finding,
    ];
    final genitals = [
      for (final finding in relevant)
        if (finding.model == CensorModel.details && finding.type != 0 ||
            finding.model == CensorModel.photos && (finding.type == 4 || finding.type == 14))
          finding.box,
    ];

    for (final CensorFinding(:model, :type, :score, :box) in relevant) {
      switch (model) {
        case CensorModel.photos:
          final part = _photoParts[type];
          if (part == CensorPart.face &&
              (type == 1 && config.faces == CensorFaces.male || type == 12 && config.faces == CensorFaces.female)) {
            continue;
          }
          add(part, box, score);
        case CensorModel.faces:
          add(CensorPart.face, box, score);
        case CensorModel.details:
          add(
            const [CensorPart.nipples, CensorPart.maleGenitals, CensorPart.femaleGenitals][type],
            box,
            score,
          );
        case CensorModel.bodies:
          switch (type) {
            case 0 || >= 16 && <= 21 || 24 || 25: // heads of humans, animals and others
              add(CensorPart.head, box, score);
            case 1 || 3: // from the front, from the side
              add(CensorPart.breastsCovered, box, score);
            case 2 || 4:
              add(CensorPart.breastsExposed, box, score);
            case 7 || 23:
              add(CensorPart.buttocksCovered, box, score);
            case 8:
              add(CensorPart.buttocksExposed, box, score);
            case 5 || 6: // from the navel to the thighs
              addAny(
                type == 5
                    ? const [CensorPart.bellyCovered, CensorPart.bellyExposed]
                    : const [CensorPart.bellyExposed, CensorPart.bellyCovered],
                box.part(0.08, -0.35, 0.92, 0.3).clamped(),
                score,
              );
              if (type == 5) {
                add(CensorPart.crotchCovered, box.part(0.2, 0.3, 0.8, 0.95), score);
              } else if (!genitals.any((other) => other.containment(box) > 0.5)) {
                // The model for details misses some
                add(CensorPart.femaleGenitals, box.part(0.22, 0.35, 0.78, 0.95), score);
              }
            case 9 || 11: // spread legs
              add(CensorPart.crotchCovered, box.part(0.25, 0.25, 0.75, 0.9), score);
            case 10 || 12:
              if (!genitals.any((other) => other.containment(box) > 0.5)) {
                add(CensorPart.femaleGenitals, box.part(0.25, 0.25, 0.75, 0.9), score);
              }
          }
      }
    }

    // The models often agree
    for (final part in boxes.keys) {
      boxes[part] = _merge(boxes[part]!);
    }
    for (final (box, score) in boxes[CensorPart.face] ?? const <(CensorRect, double)>[]) {
      add(CensorPart.eyes, box.part(0, 0.27, 1, 0.67), score);
      add(CensorPart.mouth, box.part(0.18, 0.64, 0.82, 0.97), score);
    }
    for (final (exposed, covered) in _pairs) {
      if (!enabled.contains(exposed)) continue;
      boxes[covered]?.removeWhere(
        (box) => (boxes[exposed] ?? const []).any((other) => other.$1.similarity(box.$1) > 0.4),
      );
    }

    return [
      for (final part in CensorPart.values)
        if (enabled.contains(part))
          for (final (box, score) in boxes[part] ?? const <(CensorRect, double)>[]) CensorHit(part, box, score),
    ];
  }

  static List<(CensorRect, double)> _merge(List<(CensorRect, double)> boxes) {
    final result = <(CensorRect, double)>[];
    for (var (box, score) in boxes) {
      // Another round if the box got larger, it could reach others then
      for (int i = 0; i < result.length; i++) {
        final (other, otherScore) = result[i];
        if (box.similarity(other) < 0.35 && box.containment(other) < 0.7) continue;

        box = box.union(other);
        score = math.max(score, otherScore);
        result.removeAt(i);
        i = -1;
      }
      result.add((box, score));
    }
    return result;
  }

  static const List<(CensorPart, CensorPart)> _pairs = [
    (CensorPart.breastsExposed, CensorPart.breastsCovered),
    (CensorPart.bellyExposed, CensorPart.bellyCovered),
    (CensorPart.armpitsExposed, CensorPart.armpitsCovered),
    (CensorPart.femaleGenitals, CensorPart.crotchCovered),
    (CensorPart.maleGenitals, CensorPart.crotchCovered),
    (CensorPart.buttocksExposed, CensorPart.buttocksCovered),
    (CensorPart.anusExposed, CensorPart.anusCovered),
    (CensorPart.feetExposed, CensorPart.feetCovered),
  ];

  static const List<CensorPart> _photoParts = [
    CensorPart.crotchCovered,
    CensorPart.face,
    CensorPart.buttocksExposed,
    CensorPart.breastsExposed,
    CensorPart.femaleGenitals,
    CensorPart.maleChest,
    CensorPart.anusExposed,
    CensorPart.feetExposed,
    CensorPart.bellyCovered,
    CensorPart.feetCovered,
    CensorPart.armpitsCovered,
    CensorPart.armpitsExposed,
    CensorPart.face,
    CensorPart.bellyExposed,
    CensorPart.maleGenitals,
    CensorPart.anusCovered,
    CensorPart.breastsCovered,
    CensorPart.buttocksCovered,
  ];
}
