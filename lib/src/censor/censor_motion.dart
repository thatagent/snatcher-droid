import 'dart:math' as math;

import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/censor/censor_detector.dart';
import 'package:lolisnatcher/src/censor/censor_timeline.dart';

/// Keeps the covers on parts which move. Only some pictures of videos and
/// animations are checked, so the covers also have to fit until the next one.
/// Use [CensorTimeline] if the next one is already known.
class CensorMotion {
  static const double _keepSeconds = 0.45;

  final List<_Track> _tracks = [];
  double _time = double.negativeInfinity;

  void reset() {
    _tracks.clear();
    _time = double.negativeInfinity;
  }

  /// [time] of the checked picture and how long the result is used, in seconds.
  List<CensorHit> update(List<CensorHit> hits, CensorConfig config, double time, double duration) {
    final passed = time - _time;
    // Skipped or started again
    if (passed < 0 || passed > 1) _tracks.clear();
    _time = time;

    final previous = [..._tracks];
    _tracks.clear();
    for (final hit in hits) {
      final found = CensorMatch.find(hit, [for (final track in previous) track.hit]);
      final match = found == null ? null : previous.firstWhere((track) => identical(track.hit, found));
      if (match == null) {
        _tracks.add(_Track(hit, time, const CensorRect(0, 0, 0, 0)));
        continue;
      }

      previous.remove(match);
      final old = match.hit.box, speed = match.speed;
      double change(double from, double to, double before) {
        final value = passed > 0 ? (to - from) / math.max(passed, 0.02) : 0.0;
        return (value * 0.7 + before * 0.3).clamp(-1.5, 1.5);
      }

      _tracks.add(
        _Track(
          hit,
          time,
          CensorRect(
            change(old.left, hit.box.left, speed.left),
            change(old.top, hit.box.top, speed.top),
            change(old.right, hit.box.right, speed.right),
            change(old.bottom, hit.box.bottom, speed.bottom),
          ),
        ),
      );
    }
    // The models can miss a part in single pictures
    _tracks.addAll(previous.where((track) => time - track.time <= _keepSeconds));

    return [
      for (final track in _tracks)
        CensorHit(
          track.hit.part,
          track.at(
            math.min(duration, 0.5),
            // Rings and allowed parts should fit as good as possible, covers have to be large enough
            isExact: config.reverse || config.part(track.hit.part).style.effect == CensorEffect.none,
          ),
          track.hit.score,
        ),
    ];
  }
}

class _Track {
  _Track(this.hit, this.time, this.speed);

  final CensorHit hit;

  /// When it was seen the last time.
  final double time;

  /// Of each side.
  final CensorRect speed;

  CensorRect at(double seconds, {required bool isExact}) {
    final box = hit.box;
    final factor = isExact ? seconds / 2 : seconds;
    final next = CensorRect(
      box.left + speed.left * factor,
      box.top + speed.top * factor,
      box.right + speed.right * factor,
      box.bottom + speed.bottom * factor,
    );
    if (next.width <= 0 || next.height <= 0) return box;
    return isExact ? next : box.union(next);
  }
}
