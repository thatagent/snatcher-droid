import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'package:lolisnatcher/src/services/web/persistent_file_system.dart';

/// Keeps files in an IndexedDB object store, keyed by path.
class IndexedDbFileStore implements FileStore {
  IndexedDbFileStore._(this._db);

  static const _dbName = 'lolisnatcher-files';
  static const _storeName = 'files';

  final web.IDBDatabase _db;

  static Future<IndexedDbFileStore> open() async {
    final request = web.window.indexedDB.open(_dbName, 1);
    request.onupgradeneeded = (web.Event _) {
      (request.result! as web.IDBDatabase).createObjectStore(_storeName);
    }.toJS;
    return IndexedDbFileStore._((await _result(request))! as web.IDBDatabase);
  }

  @override
  Future<Map<String, Uint8List>> readAll() async {
    final store = _db.transaction(_storeName.toJS, 'readonly').objectStore(_storeName);
    // Both requests are made before waiting, so they see the same transaction.
    final keysRequest = store.getAllKeys();
    final valuesRequest = store.getAll();
    final keys = ((await _result(keysRequest))! as JSArray<JSString>).toDart;
    final values = ((await _result(valuesRequest))! as JSArray<JSUint8Array>).toDart;
    return {
      for (var i = 0; i < keys.length; i++) keys[i].toDart: values[i].toDart,
    };
  }

  @override
  Future<void> apply(Map<String, Uint8List> changed, Set<String> deleted) {
    final transaction = _db.transaction(_storeName.toJS, 'readwrite');
    final store = transaction.objectStore(_storeName);
    for (final MapEntry(key: path, value: bytes) in changed.entries) {
      store.put(bytes.toJS, path.toJS);
    }
    for (final path in deleted) {
      store.delete(path.toJS);
    }

    final completer = Completer<void>();
    void fail(web.Event _) {
      if (!completer.isCompleted) {
        completer.completeError(Exception('Failed to save files: ${transaction.error?.message}'));
      }
    }

    transaction
      ..oncomplete = ((web.Event _) => completer.complete()).toJS
      ..onerror = fail.toJS
      ..onabort = fail.toJS;
    return completer.future;
  }

  static Future<JSAny?> _result(web.IDBRequest request) {
    final completer = Completer<JSAny?>();
    request
      ..onsuccess = ((web.Event _) => completer.complete(request.result)).toJS
      ..onerror = ((web.Event _) {
        completer.completeError(Exception('IndexedDB request failed: ${request.error?.message}'));
      }).toJS;
    return completer.future;
  }
}
