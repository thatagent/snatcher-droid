import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show databaseFactoryFfiNoIsolate;

import 'package:lolisnatcher/src/services/web/web_database_backup.dart';

void main() {
  const backup = WebDatabaseBackup();
  late Directory directory;
  late String path;

  setUp(() async {
    databaseFactory = databaseFactoryFfiNoIsolate;
    directory = await Directory.systemTemp.createTemp('web_database_backup');
    path = '${directory.path}/store.db';
  });

  tearDown(() => directory.delete(recursive: true));

  Future<Database> createDatabase(String path, String tag) async {
    final db = await databaseFactory.openDatabase(path);
    await db.execute(
      'CREATE TABLE BooruItem(id INTEGER PRIMARY KEY, thumbnailURL TEXT, sampleURL TEXT, fileURL TEXT, '
      'postURL TEXT, mediaType TEXT, isSnatched INTEGER, isFavourite INTEGER)',
    );
    await db.execute('CREATE TABLE Tag(id INTEGER PRIMARY KEY, name TEXT)');
    await db.execute('CREATE TABLE ImageTag(tagID INTEGER, booruItemID INTEGER)');
    await db.insert('Tag', {'name': tag});
    return db;
  }

  Future<String> readTag(String path) async {
    final db = await databaseFactory.openDatabase(path);
    try {
      return (await db.query('Tag')).single['name']! as String;
    } finally {
      await db.close();
    }
  }

  Future<Uint8List> createBackup(String tag, {bool wal = false}) async {
    final db = await createDatabase('${directory.path}/backup.db', tag);
    if (wal) {
      await db.rawQuery('PRAGMA journal_mode=WAL');
      await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    }
    final bytes = await backup.export(db);
    await db.close();
    return bytes;
  }

  test('restores an exported database', () async {
    final live = await createDatabase(path, 'old');
    await backup.import(await createBackup('new'), path, close: live.close);

    expect(await readTag(path), 'new');
  });

  test('restores a database without an existing one', () async {
    await backup.import(await createBackup('new'), path, close: () async {});
    expect(await readTag(path), 'new');
  });

  test('turns off write-ahead logging', () async {
    final bytes = await createBackup('new', wal: true);
    expect(bytes.sublist(18, 20), [2, 2]);

    await backup.import(bytes, path, close: () async {});
    expect((await File(path).readAsBytes()).sublist(18, 20), [1, 1]);
    expect(await readTag(path), 'new');
  });

  test('keeps the current database if the backup is unusable', () async {
    final live = await createDatabase(path, 'old');
    final empty = await databaseFactory.openDatabase('${directory.path}/empty.db');
    await empty.execute('CREATE TABLE Other(id INTEGER)');
    final otherSchema = await databaseFactory.readDatabaseBytes(empty.path);
    await empty.close();
    final corrupt = (await createBackup('new'))..fillRange(4096, 8192, 0xff);

    for (final bytes in [Uint8List(0), Uint8List(5000), otherSchema, corrupt]) {
      await expectLater(
        backup.import(bytes, path, close: () async => fail('closed before validation')),
        throwsA(anything),
      );
    }
    expect((await live.query('Tag')).single['name'], 'old');
    await live.close();
    expect(File('$path.restore').existsSync(), isFalse);
  });
}
