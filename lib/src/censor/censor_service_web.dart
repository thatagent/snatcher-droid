import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:flutter/foundation.dart';

import 'package:web/web.dart' as web;

import 'package:lolisnatcher/src/censor/censor_config.dart';
import 'package:lolisnatcher/src/censor/censor_detector.dart';
import 'package:lolisnatcher/src/censor/censor_protocol_web.dart';
import 'package:lolisnatcher/src/censor/censor_renderer.dart';
import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/utils/logger.dart';

/// Censors images with workers, see `censor_worker.dart`.
class CensorService {
  CensorService._() {
    SettingsHandler.instance.censoring.listen((_) => _onConfigChanged());
  }

  static final CensorService instance = CensorService._();

  static CensorConfig get config => SettingsHandler.instance.censoring.value;

  static const Duration _idleTimeout = Duration(minutes: 2);

  static final bool _isPhone =
      defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.android;

  /// Each needs memory for the models. Phones close pages which use too much.
  static final int maxWorkers = _isPhone
      ? (defaultTargetPlatform == TargetPlatform.iOS ? 1 : 2)
      : (web.window.navigator.hardwareConcurrency ~/ 3).clamp(1, 4);

  static final int _maxCachedBytes = (_isPhone ? 48 : 160) * 1024 * 1024;

  final List<_Worker> _workers = [];
  final List<CensorJob> _queue = [];

  /// The last one was used last.
  final Map<String, CensoredFile> _files = {};
  final Map<String, JSFloat64Array> _findings = {};
  Timer? _idleTimer;
  int _lastId = 0;
  CensorConfig? _encodedConfig;
  String _encoded = '';

  String get _configJson {
    final config = CensorService.config;
    if (!identical(_encodedConfig, config)) {
      _encodedConfig = config;
      _encoded = jsonEncode(config.toJson());
    }
    return _encoded;
  }

  void _onConfigChanged() {
    for (final file in _files.values) {
      file.release();
    }
    _files.clear();
    if (!config.enabled) {
      for (final worker in [..._workers]) {
        if (worker.jobs.isEmpty) _remove(worker);
      }
    }
  }

  /// Images which are opened go first, their previews even before them. Then
  /// the thumbnails which were requested last.
  CensorJob censorImage(
    String url, {
    required bool isThumbnail,
    required bool isInGrid,
    bool isStill = false,
  }) {
    final config = CensorService.config;
    final variant = '${isThumbnail ? 't' : 'f'}${isStill ? 's' : ''}|$url';
    final models = [for (final model in CensorModel.neededFor(config)) model.index].join();
    final findingsKey = '$models|${config.detail.name}|$variant';

    final cached = _files.remove(variant);
    if (cached != null) {
      _files[variant] = cached;
      return CensorJob._done(CensorResult._(CensorAnswerStatus.censored, file: cached.._users += 1));
    }

    return _add(
      CensorJob._(
        CensorTask(
          id: ++_lastId,
          type: 'image',
          priority: isInGrid ? 0 : (isThumbnail ? 2 : 1),
          config: _configJson,
          seed: CensorRenderer.seedFor(url),
          useGpu: !_isPhone,
          url: Uri.base.resolve(url).toString(),
          isThumbnail: isThumbnail,
          isStill: isStill,
          findings: _findings[findingsKey],
        ),
        onResult: (result) {
          final findings = result._answer?.findings;
          if (findings != null) {
            _findings.remove(findingsKey);
            _findings[findingsKey] = findings;
            if (_findings.length > 3000) _findings.remove(_findings.keys.first);
          }
          final file = result.file;
          // The settings can be different now
          if (file != null && identical(config, CensorService.config) && !_files.containsKey(variant)) {
            _files[variant] = file.._users += 1;
            _limitCache();
          }
        },
      ),
    );
  }

  /// Finds what's on a [picture] of a video. The worker closes it. Also draws it if [size] is given.
  CensorJob censorPicture(
    web.ImageBitmap picture, {
    required int video,
    required double time,
    required bool isUrgent,
    (int, int)? size,
  }) => _add(
    CensorJob._(
      CensorTask(
        id: ++_lastId,
        type: size == null ? 'picture' : 'video',
        priority: isUrgent ? 3 : 0,
        config: _configJson,
        seed: video,
        useGpu: !_isPhone,
        picture: picture,
        width: size?.$1 ?? 0,
        height: size?.$2 ?? 0,
        time: time,
        video: video,
      ),
      picture: picture,
    ),
  );

  void _limitCache() {
    int size = _files.values.fold(0, (sum, file) => sum + file._size);
    while (size > _maxCachedBytes && _files.length > 1) {
      final file = _files.remove(_files.keys.first)!;
      size -= file._size;
      file.release();
    }
  }

  CensorJob _add(CensorJob job) {
    _queue.add(job);
    _next();
    return job;
  }

  void _next() {
    _idleTimer?.cancel();
    _queue.removeWhere((job) => job._isCancelled);
    while (_startNext()) {}
    if (_workers.every((worker) => worker.jobs.isEmpty)) {
      _idleTimer = Timer(_idleTimeout, () => [..._workers].forEach(_remove));
    }
  }

  bool _startNext() {
    if (_queue.isEmpty) return false;

    CensorJob? job;
    for (final other in _queue) {
      final priority = other._task!.priority;
      if (job == null || priority > job._task!.priority || (priority == 0 && job._task.priority == 0)) job = other;
    }
    _Worker? worker;
    for (final other in _workers) {
      if (other.canStart(job!) && (worker == null || other.jobs.length < worker.jobs.length)) worker = other;
    }
    if ((worker == null || worker.jobs.isNotEmpty) && _workers.length < maxWorkers) {
      _workers.add(worker = _Worker(_onAnswer, _onWorkerError));
    }
    if (worker == null) return false;

    _queue.remove(job);
    worker.start(job!);
    return true;
  }

  void _remove(_Worker worker) {
    _workers.remove(worker);
    worker.worker.terminate();
  }

  void _onAnswer(_Worker worker, CensorAnswer answer) {
    final job = worker.jobs.remove(answer.id);
    if (job == null) return;

    job._worker = null;
    final error = answer.error;
    if (error != null && answer.status == CensorAnswerStatus.failed && !job._isCancelled) _log(error);
    final file = answer.file;
    final result = CensorResult._(
      answer.status,
      file: file == null ? null : CensoredFile._(web.URL.createObjectURL(file), file.size),
      answer: answer,
    );
    job._onResult?.call(result);
    job._completer.complete(result);
    if (job._isCancelled) result.dispose();
    _next();
  }

  void _onWorkerError(_Worker worker, String message) {
    _log(message);
    _remove(worker);
    for (final job in worker.jobs.values) {
      job._completer.complete(const CensorResult._(CensorAnswerStatus.failed));
    }
    // The files are missing in builds without them, more workers wouldn't help
    if (!worker.isWorking) {
      for (final job in [..._queue]) {
        job._completer.complete(const CensorResult._(CensorAnswerStatus.failed));
      }
      _queue.clear();
    }
    _next();
  }

  void _log(String message) =>
      Logger.Inst().log('Censoring failed: $message', 'CensorService', 'censor', LogTypes.exception);
}

class _Worker {
  _Worker(void Function(_Worker, CensorAnswer) onAnswer, void Function(_Worker, String) onError) {
    worker
      ..onmessage = ((web.MessageEvent event) {
        isWorking = true;
        onAnswer(this, event.data! as CensorAnswer);
      }).toJS
      ..onerror = ((web.Event event) {
        event.preventDefault();
        onError(this, event.isA<web.ErrorEvent>() ? (event as web.ErrorEvent).message : 'The worker did not start');
      }).toJS;
  }

  final web.Worker worker = web.Worker('censor/worker.js'.toJS);
  final Map<int, CensorJob> jobs = {};

  /// Whether it answered before.
  bool isWorking = false;

  /// Images are downloaded while others are checked. Pictures of videos never wait for them.
  bool canStart(CensorJob job) => job._picture != null
      ? jobs.values.where((job) => job._picture != null).length < 2
      : jobs.values.where((job) => job._picture == null).length < (job._task!.priority > 1 ? 6 : 3);

  void start(CensorJob job) {
    jobs[job._task!.id] = job;
    job._worker = this;
    worker.postMessage(job._task, [?job._picture].toJS);
  }
}

class CensorJob {
  CensorJob._(this._task, {this._picture, this._onResult});

  CensorJob._done(CensorResult result) : _task = null, _picture = null, _onResult = null {
    _completer.complete(result);
  }

  final CensorTask? _task;
  final web.ImageBitmap? _picture;
  final void Function(CensorResult)? _onResult;
  final Completer<CensorResult> _completer = Completer();
  _Worker? _worker;
  bool _isCancelled = false;

  /// Can be used until [cancel] is called. Never completes with an error.
  Future<CensorResult> get result => _completer.future;

  /// Has to be called when the result isn't needed anymore.
  void cancel() {
    if (_isCancelled) return;

    _isCancelled = true;
    if (_completer.isCompleted) {
      unawaited(result.then((result) => result.dispose()));
    } else {
      _worker?.worker.postMessage(
        CensorTask(id: _task!.id, type: 'cancel', config: '', seed: 0, useGpu: false, priority: 0),
      );
    }
  }
}

class CensorResult {
  const CensorResult._(this.status, {this.file, this._answer});

  /// See [CensorAnswerStatus].
  final String status;
  final CensoredFile? file;
  final CensorAnswer? _answer;

  web.ImageBitmap? get picture => _answer?.picture;

  List<CensorFinding>? get findings {
    final values = _answer?.findings;
    return values == null ? null : CensorFinding.decode(values.toDart);
  }

  void dispose() {
    file?.release();
    picture?.close();
  }
}

/// A censored image which only exists in this page.
class CensoredFile {
  CensoredFile._(this.url, this._size);

  final String url;
  final int _size;
  int _users = 1;

  void release() {
    _users--;
    if (_users == 0) web.URL.revokeObjectURL(url);
  }
}
