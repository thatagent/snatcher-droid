import 'dart:async';

/// Only one model runs at a time. What has a higher priority doesn't have to
/// wait until everything else is done.
class CensorTurns {
  /// [isLastFirst] is for images which were requested while scrolling.
  CensorTurns({this.isLastFirst = false});

  final bool isLastFirst;
  final List<(int, Completer<void>)> _waiting = [];
  bool _isBusy = false;

  Future<T> run<T>(int priority, Future<T> Function() action) async {
    if (_isBusy) {
      final turn = Completer<void>();
      final index = _waiting.indexWhere((other) => isLastFirst ? other.$1 <= priority : other.$1 < priority);
      _waiting.insert(index < 0 ? _waiting.length : index, (priority, turn));
      await turn.future;
    }
    _isBusy = true;
    try {
      return await action();
    } finally {
      if (_waiting.isEmpty) {
        _isBusy = false;
      } else {
        _waiting.removeAt(0).$2.complete();
      }
    }
  }
}
