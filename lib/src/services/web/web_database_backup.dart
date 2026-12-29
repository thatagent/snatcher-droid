import 'dart:typed_data';

import 'package:sqflite/sqflite.dart';

import 'package:lolisnatcher/src/services/database_backup_service.dart';

/// Exports and imports the database in browsers, where it isn't a file but a
/// name known to [databaseFactory].
class WebDatabaseBackup {
  const WebDatabaseBackup({this.service = const DatabaseBackupService()});

  final DatabaseBackupService service;

  Future<Uint8List> export(Database database) async {
    late final Uint8List bytes;
    // Keeps other operations queued until everything is read.
    await database.transaction((txn) async {
      await txn.rawQuery('SELECT count(*) FROM sqlite_master');
      bytes = await databaseFactory.readDatabaseBytes(database.path);
    }, exclusive: true);
    return bytes;
  }

  /// Replaces the database at [path]. The live connection must be closed by
  /// [close], which is called once [bytes] are known to be usable.
  Future<void> import(
    Uint8List bytes,
    String path, {
    required Future<void> Function() close,
  }) async {
    if (bytes.length < 100) throw const FormatException('Missing or incomplete database backup');
    final contents = Uint8List.fromList(bytes);
    // Android databases use write-ahead logging, which needs shared memory.
    // These header fields select it, 1 means a regular rollback journal.
    contents[18] = 1;
    contents[19] = 1;

    final staged = '$path.restore';
    try {
      await databaseFactory.writeDatabaseBytes(staged, contents);
      await _validate(staged);
    } finally {
      await databaseFactory.deleteDatabase(staged);
    }

    await close();
    final original = await databaseFactory.databaseExists(path) ? await databaseFactory.readDatabaseBytes(path) : null;
    try {
      await databaseFactory.writeDatabaseBytes(path, contents);
      await _validate(path);
    } catch (_) {
      if (original == null) {
        await databaseFactory.deleteDatabase(path);
      } else {
        await databaseFactory.writeDatabaseBytes(path, original);
      }
      rethrow;
    }
  }

  Future<void> _validate(String path) async {
    final connection = await databaseFactory.openDatabase(path);
    try {
      await service.validateConnection(connection);
    } finally {
      await connection.close();
    }
  }
}
