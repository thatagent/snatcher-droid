import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:lolisnatcher/src/services/web/persistent_file_system.dart';

void main() {
  late _FakeStore store;
  late PersistentFileSystem files;

  PersistentFileSystem create() => PersistentFileSystem(
    store: store,
    persistentRoot: '/app/config/',
    debounce: const Duration(milliseconds: 5),
    settle: const Duration(milliseconds: 60),
    onError: (e, _) => store.errors.add(e),
  );

  Future<T> run<T>(Future<T> Function() body) => IOOverrides.runWithIOOverrides(body, FileSystemOverrides(files.fs));

  setUp(() async {
    store = _FakeStore();
    files = create();
    await files.load();
  });

  tearDown(() => files.dispose());

  test('files outlive the page', () async {
    await run(() async {
      await File('/app/config/settings.json').writeAsString('{"a":1}');
      await Directory('/app/config/boorus').create();
      await File('/app/config/boorus/Test.json').writeAsString('{}');
    });
    await files.flush();

    files = create();
    await files.load();
    await run(() async {
      expect(await File('/app/config/settings.json').readAsString(), '{"a":1}');
      expect((await Directory('/app/config/boorus').list().toList()).single.path, '/app/config/boorus/Test.json');
    });
  });

  test('changes are saved without an explicit flush', () async {
    await run(() async {
      final sink = File('/app/config/sink.txt').openWrite()..write('written later');
      await sink.close();
    });
    await Future<void>.delayed(const Duration(milliseconds: 150));

    expect(store.text('/app/config/sink.txt'), 'written later');
  });

  test('deleted and renamed files are removed from the store', () async {
    await run(() async {
      await File('/app/config/a').writeAsString('a');
      await File('/app/config/b').writeAsString('b');
      await files.flush();
      await File('/app/config/a').delete();
      await File('/app/config/b').rename('/app/config/c');
    });
    await files.flush();

    expect(store.files.keys, ['/app/config/c']);
  });

  test('only changed files are written', () async {
    await run(() async {
      await File('/app/config/a').writeAsString('a');
      await File('/app/config/b').writeAsString('b');
      await files.flush();
      store.writes.clear();
      await File('/app/config/a').writeAsString('a');
      await File('/app/config/b').writeAsString('B');
    });
    await files.flush();

    expect(store.writes, ['/app/config/b']);
  });

  test('files outside of the root are not saved', () async {
    await run(() async {
      await Directory('/app/cache').create(recursive: true);
      await File('/app/cache/image').writeAsString('x');
    });
    await files.flush();

    expect(store.files, isEmpty);
  });

  test('a failed write is reported and retried', () async {
    await run(() => File('/app/config/a').writeAsString('a'));
    store.fail = true;
    await files.flush();
    expect(store.errors, hasLength(1));

    store.fail = false;
    await files.flush();
    expect(store.text('/app/config/a'), 'a');
  });
}

class _FakeStore implements FileStore {
  final Map<String, Uint8List> files = {};
  final List<String> writes = [];
  final List<Object> errors = [];
  bool fail = false;

  String text(String path) => utf8.decode(files[path]!);

  @override
  Future<Map<String, Uint8List>> readAll() async => {...files};

  @override
  Future<void> apply(Map<String, Uint8List> changed, Set<String> deleted) async {
    if (fail) throw const FileSystemException('Quota exceeded');
    writes.addAll(changed.keys);
    files
      ..addAll(changed)
      ..removeWhere((path, _) => deleted.contains(path));
  }
}
