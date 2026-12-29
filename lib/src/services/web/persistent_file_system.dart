import 'dart:async';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:file/file.dart';
import 'package:file/memory.dart';

/// Where [PersistentFileSystem] keeps its files between visits.
abstract interface class FileStore {
  Future<Map<String, Uint8List>> readAll();

  Future<void> apply(Map<String, Uint8List> changed, Set<String> deleted);
}

/// In-memory files backing `dart:io` in the browser, where it has none.
///
/// Files under [persistentRoot] are loaded from [store] and written back shortly
/// after they change. Everything else lives until the page is closed.
class PersistentFileSystem {
  PersistentFileSystem({
    required this.store,
    required this.persistentRoot,
    this.debounce = const Duration(milliseconds: 100),
    this.settle = const Duration(seconds: 2),
    this.onError,
  });

  final FileStore store;
  final String persistentRoot;
  final Duration debounce;

  /// [MemoryFileSystem] reports an operation before it happens and doesn't
  /// report data added to an `openWrite()` sink, so a second pass runs after
  /// this delay to pick up what the first one was too early for.
  final Duration settle;

  final void Function(Object error, StackTrace stackTrace)? onError;

  late final MemoryFileSystem fs = MemoryFileSystem(opHandle: _onOperation);
  final Map<String, Uint8List> _stored = {};
  Timer? _debounceTimer;
  Timer? _settleTimer;
  Future<void> _pending = Future.value();
  bool _loaded = false;

  Future<void> load() async {
    fs.directory(persistentRoot).createSync(recursive: true);
    final files = await store.readAll();
    for (final MapEntry(key: path, value: bytes) in files.entries) {
      if (!path.startsWith(persistentRoot)) continue;
      fs.file(path)
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(bytes);
      _stored[path] = bytes;
    }
    _loaded = true;
  }

  void _onOperation(String path, FileSystemOp operation) {
    if (!_loaded || operation == FileSystemOp.read || operation == FileSystemOp.exists) return;
    if (!path.startsWith(persistentRoot)) return;

    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounce, flush);
    _settleTimer?.cancel();
    _settleTimer = Timer(settle, flush);
  }

  /// Writes changed files to [store], after any write already in progress.
  Future<void> flush() {
    return _pending = _pending.then((_) => _flush()).catchError((Object e, StackTrace s) {
      onError?.call(e, s);
    });
  }

  Future<void> _flush() async {
    if (!_loaded) return;
    final root = fs.directory(persistentRoot);
    final current = <String, Uint8List>{
      if (root.existsSync())
        for (final entity in root.listSync(recursive: true))
          if (entity is File) entity.path: entity.readAsBytesSync(),
    };
    final changed = {
      for (final MapEntry(:key, :value) in current.entries)
        if (!_sameBytes(_stored[key], value)) key: value,
    };
    final deleted = _stored.keys.where((path) => !current.containsKey(path)).toSet();
    if (changed.isEmpty && deleted.isEmpty) return;

    await store.apply(changed, deleted);
    _stored
      ..addAll(changed)
      ..removeWhere((path, _) => deleted.contains(path));
  }

  void dispose() {
    _debounceTimer?.cancel();
    _settleTimer?.cancel();
  }

  static bool _sameBytes(Uint8List? a, Uint8List b) {
    if (a == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// Makes `File`, `Directory` and `FileSystemEntity` use [fs].
final class FileSystemOverrides extends io.IOOverrides {
  FileSystemOverrides(this.fs);

  final FileSystem fs;

  @override
  io.File createFile(String path) => fs.file(path);

  @override
  io.Directory createDirectory(String path) => fs.directory(path);

  @override
  io.Link createLink(String path) => fs.link(path);

  @override
  io.Directory getCurrentDirectory() => fs.currentDirectory;

  @override
  io.Directory getSystemTempDirectory() => fs.systemTempDirectory;

  @override
  Future<io.FileStat> stat(String path) => fs.stat(path);

  @override
  io.FileStat statSync(String path) => fs.statSync(path);

  @override
  Future<io.FileSystemEntityType> fseGetType(String path, bool followLinks) => fs.type(path, followLinks: followLinks);

  @override
  io.FileSystemEntityType fseGetTypeSync(String path, bool followLinks) => fs.typeSync(path, followLinks: followLinks);

  @override
  Future<bool> fseIdentical(String path1, String path2) => fs.identical(path1, path2);

  @override
  bool fseIdenticalSync(String path1, String path2) => fs.identicalSync(path1, path2);

  @override
  bool fsWatchIsSupported() => false;
}
