import 'dart:math' as math;

import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/censor/censor_detector.dart';

/// What was found at different times of a video.
class CensorTimeline {
  /// The largest time between two checks where the parts in between are known.
  static const double maxGap = 0.7;

  /// Used at the beginning and the end, where there is only one check.
  static const double _edge = 0.3;

  final List<_Sample> _samples = [];

  void clear() => _samples.clear();

  int _indexAfter(double time) {
    int start = 0, end = _samples.length;
    while (start < end) {
      final middle = (start + end) >> 1;
      if (_samples[middle].time <= time) {
        start = middle + 1;
      } else {
        end = middle;
      }
    }
    return start;
  }

  void add(double time, List<CensorHit> hits) {
    final index = _indexAfter(time);
    if (index > 0 && time - _samples[index - 1].time < 0.005) {
      _samples[index - 1] = _Sample(time, hits);
    } else {
      _samples.insert(index, _Sample(time, hits));
    }
    // They were completed with their neighbors
    for (int i = math.max(0, index - 2); i < math.min(_samples.length, index + 3); i++) {
      _samples[i].completed = null;
    }
  }

  /// The end of the checked time around [time], or [time] if it isn't checked.
  double coveredUntil(double time) {
    int index = _indexAfter(time);
    if (index == 0) {
      if (_samples.isEmpty || _samples.first.time - time > _edge) return time;
    } else if (index == _samples.length || _samples[index].time - _samples[index - 1].time > maxGap) {
      return math.max(time, math.min(time + _edge, _samples[index - 1].time));
    }
    while (index + 1 < _samples.length && _samples[index + 1].time - _samples[index].time <= maxGap) {
      index++;
    }
    return _samples[index].time;
  }

  /// Null if it isn't known.
  List<CensorHit>? at(double time, CensorConfig config) {
    final index = _indexAfter(time);
    final before = index > 0 ? _samples[index - 1] : null;
    final after = index < _samples.length ? _samples[index] : null;
    if (before == null || after == null || after.time - before.time > maxGap) {
      if (before != null && time - before.time <= _edge) return _completed(index - 1);
      if (after != null && after.time - time <= _edge) return _completed(index);
      return null;
    }

    final position = (time - before.time) / (after.time - before.time);
    final rest = [..._completed(index)];
    final result = <CensorHit>[];
    for (final hit in _completed(index - 1)) {
      final match = CensorMatch.find(hit, rest);
      if (match == null) {
        // Disappears in between, but it's not known when
        if (position < 0.75) result.add(hit);
        continue;
      }
      rest.remove(match);
      result.add(
        CensorHit(
          hit.part,
          _between(
            hit.box,
            match.box,
            position,
            // Rings and allowed parts should fit as good as possible, covers have to be large enough
            isExact: config.reverse || config.part(hit.part).style.effect == CensorEffect.none,
          ),
          math.max(hit.score, match.score),
        ),
      );
    }
    if (position > 0.25) result.addAll(rest);
    return result;
  }

  static CensorRect _between(CensorRect a, CensorRect b, double position, {required bool isExact}) {
    // Movements aren't always even
    final extra = isExact ? 0 : 0.8 * position * (1 - position);
    double value(double from, double to, {required bool isStart}) {
      final result = from + (to - from) * position;
      return isStart ? result - (to - from).abs() * extra : result + (to - from).abs() * extra;
    }

    return CensorRect(
      value(a.left, b.left, isStart: true),
      value(a.top, b.top, isStart: true),
      value(a.right, b.right, isStart: false),
      value(a.bottom, b.bottom, isStart: false),
    );
  }

  /// The models can miss a part in single pictures. It's added if it's there right before and after.
  List<CensorHit> _completed(int index) {
    final sample = _samples[index];
    return sample.completed ??= () {
      if (index == 0 || index == _samples.length - 1) return sample.hits;

      final before = _samples[index - 1], after = _samples[index + 1];
      if (after.time - before.time > maxGap * 1.5) return sample.hits;

      return [
        ...sample.hits,
        for (final hit in before.hits)
          if (CensorMatch.find(hit, sample.hits) == null)
            if (CensorMatch.find(hit, after.hits) case final next?)
              CensorHit(hit.part, hit.box.union(next.box), math.min(hit.score, next.score)),
      ];
    }();
  }
}

class _Sample {
  _Sample(this.time, this.hits);

  final double time;
  final List<CensorHit> hits;
  List<CensorHit>? completed;
}

/// Finds the same part in another picture.
abstract final class CensorMatch {
  static CensorHit? find(CensorHit hit, List<CensorHit> others) {
    CensorHit? result;
    double best = 0.05;
    for (final other in others) {
      if (other.part != hit.part) continue;
      final value = hit.box.similarity(other.box) + 0.3 * _closeness(hit.box, other.box);
      if (value > best) {
        best = value;
        result = other;
      }
    }
    return result;
  }

  static double _closeness(CensorRect a, CensorRect b) {
    final distance = math.max(
      (a.centerX - b.centerX).abs() / math.max(1e-6, math.max(a.width, b.width)),
      (a.centerY - b.centerY).abs() / math.max(1e-6, math.max(a.height, b.height)),
    );
    return math.max(0, 1 - distance);
  }
}
