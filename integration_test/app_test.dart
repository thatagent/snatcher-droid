import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fvp/fvp.dart' as fvp;
import 'package:path_provider/path_provider.dart';
import 'package:preload_page_view/preload_page_view.dart';

import 'package:lolisnatcher/main.dart' as app;
import 'package:lolisnatcher/src/data/booru_item.dart';
import 'package:lolisnatcher/src/data/settings/video_backend_mode.dart';
import 'package:lolisnatcher/src/handlers/navigation_handler.dart';
import 'package:lolisnatcher/src/handlers/search_handler.dart';
import 'package:lolisnatcher/src/handlers/service_handler.dart';
import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/handlers/snatch_handler.dart';
import 'package:lolisnatcher/src/handlers/viewer_handler.dart';
import 'package:lolisnatcher/src/pages/about_page.dart';
import 'package:lolisnatcher/src/pages/settings/backup_restore_page.dart';
import 'package:lolisnatcher/src/pages/settings/booru_page.dart';
import 'package:lolisnatcher/src/pages/settings/database_page.dart';
import 'package:lolisnatcher/src/pages/settings/gallery_page.dart';
import 'package:lolisnatcher/src/pages/settings/language_page.dart';
import 'package:lolisnatcher/src/pages/settings/network_page.dart';
import 'package:lolisnatcher/src/pages/settings/performance_page.dart';
import 'package:lolisnatcher/src/pages/settings/privacy_page.dart';
import 'package:lolisnatcher/src/pages/settings/save_cache_page.dart';
import 'package:lolisnatcher/src/pages/settings/tags_filters_page.dart';
import 'package:lolisnatcher/src/pages/settings/theme_page.dart';
import 'package:lolisnatcher/src/pages/settings/user_interface_page.dart';
import 'package:lolisnatcher/src/pages/settings/video_page.dart';
import 'package:lolisnatcher/src/services/database_backup_service.dart';
import 'package:lolisnatcher/src/utils/extensions.dart';
import 'package:lolisnatcher/src/widgets/image/image_viewer.dart';
import 'package:lolisnatcher/src/widgets/thumbnail/thumbnail.dart';
import 'package:lolisnatcher/src/widgets/video/media_kit_video_player.dart';
import 'package:lolisnatcher/src/widgets/video/video_viewer.dart';

import 'media.dart';

/// Runs the app on a device or simulator with a local site, see
/// `.github/workflows/build-ios.yml`. `integration_test` isn't used because its
/// plugin would become a part of the app.
///
/// With `--dart-define=LS_TEST_DIR=...` the output is also written to `test.log`
/// in this directory of the computer, where a line `SCREENSHOT name` asks for
/// the file `name.png`.
const _dir = String.fromEnvironment('LS_TEST_DIR');

void main() {
  final log = _dir.isEmpty ? null : File('$_dir/test.log');
  runZoned(
    _defineTests,
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) {
        log?.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
        parent.print(zone, line);
      },
    ),
  );
}

class _DeviceBinding extends LiveTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;

  @override
  bool get registerTestTextInput => false;

  /// Otherwise errors in callbacks of the app would end the test.
  void drawFramesInCurrentZone() {
    platformDispatcher
      ..onBeginFrame = null
      ..onDrawFrame = null;
    ensureFrameCallbacksRegistered();
  }

  // Otherwise the app has a size of 800x600
  @override
  ViewConfiguration createViewConfigurationFor(RenderView renderView) {
    final view = renderView.flutterView;
    return TestViewConfiguration.fromView(size: view.physicalSize / view.devicePixelRatio, view: view);
  }
}

const _files = ['image.png', 'video.mp4', 'video.webm', 'tall.png'];

Future<HttpServer> _startSite() async {
  final site = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final base = 'http://127.0.0.1:${site.port}';
  site.listen((request) async {
    final response = request.response;
    if (request.uri.path == '/index.php') {
      final isPosts = request.uri.queryParameters['s'] == 'post';
      final isFirstPage = (request.uri.queryParameters['pid'] ?? '0') == '0';
      final posts = [
        if (isPosts && isFirstPage)
          for (int i = 0; i < 16; i++)
            {
              'id': i + 1,
              'md5': '$i'.padLeft(32, '0'),
              'rating': 's',
              'score': 0,
              'tags': 'tag_$i test',
              'file_url': '$base/$i/${_files[i % _files.length]}',
              'sample_url': '$base/$i/preview.png',
              'preview_url': '$base/$i/preview.png',
              'width': 1000,
              'height': i % 4 == 3 ? 20000 : 1000,
              'source': '',
              'created_at': 'Wed Dec 30 07:33:32 +0100 2026',
              'has_notes': false,
              'has_comments': false,
            }.entries.map((e) => ' ${e.key}="${e.value}"').join(),
      ];
      response
        ..headers.contentType = ContentType('text', 'xml', charset: 'utf-8')
        ..write(
          '<?xml version="1.0" encoding="UTF-8"?><posts count="16" offset="0">${posts.map((p) => '<post$p/>').join()}</posts>',
        );
      return response.close();
    }

    final (type, bytes) = switch (request.uri.pathSegments.last) {
      'preview.png' || 'image.png' => ('image/png', previewPng),
      'tall.png' => ('image/png', tallPng),
      'video.mp4' => ('video/mp4', videoMp4),
      'video.webm' => ('video/webm', videoWebm),
      _ => ('text/plain', Uint8List(0)),
    };
    if (bytes.isEmpty) response.statusCode = HttpStatus.notFound;
    response.headers
      ..set(HttpHeaders.contentTypeHeader, type)
      ..set(HttpHeaders.acceptRangesHeader, 'bytes');
    final range = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(request.headers.value(HttpHeaders.rangeHeader) ?? '');
    List<int> body = bytes;
    if (range != null && int.parse(range[1]!) < bytes.length) {
      final start = int.parse(range[1]!);
      final last = range[2]!.isEmpty ? bytes.length - 1 : int.parse(range[2]!).clamp(start, bytes.length - 1);
      body = bytes.sublist(start, last + 1);
      response
        ..statusCode = HttpStatus.partialContent
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$last/${bytes.length}');
    }
    response.contentLength = body.length;
    if (request.method != 'HEAD') response.add(body);
    await response.close();
  });
  return site;
}

extension on WidgetTester {
  /// Unlike `pumpAndSettle` this doesn't wait for animations, which can be endless.
  Future<void> waitFor(String what, bool Function() condition, {int seconds = 60, Object? Function()? state}) async {
    final watch = Stopwatch()..start();
    while (!condition()) {
      if (watch.elapsed.inSeconds >= seconds) {
        fail('Timeout: $what, ${state?.call()}');
      }
      await pump(const Duration(milliseconds: 100));
    }
    log('OK ${watch.elapsedMilliseconds} ms: $what');
  }

  // ignore: avoid_print
  void log(String text) => print(text);

  Future<void> screenshot(String name) async {
    await pump(const Duration(seconds: 1));
    log('SCREENSHOT $name');
    if (_dir.isEmpty) return;

    final watch = Stopwatch()..start();
    while (!File('$_dir/$name.png').existsSync() && watch.elapsed.inSeconds < 60) {
      await pump(const Duration(milliseconds: 200));
    }
  }

  Rect get screen => Offset.zero & (view.physicalSize / view.devicePixelRatio);

  /// Finders which skip what's offstage don't work with some of the app's lists, and [tap] uses these.
  Future<void> tapOn(Finder finder) {
    final box = finder.evaluate().single.renderObject! as RenderBox;
    return tapAt(box.localToGlobal(box.size.center(Offset.zero)));
  }

  int shownImages(Finder parent) => widgetList<RawImage>(
    find.descendant(of: parent, matching: find.byType(RawImage, skipOffstage: false), skipOffstage: false),
  ).where((i) => i.image != null).length;
}

void _defineTests() {
  final binding = _DeviceBinding();

  testWidgets('app', (tester) async {
    final site = await _startSite();
    final support = await getApplicationSupportDirectory();
    final config = Directory(await ServiceHandler.getConfigDir());
    if (Platform.isIOS) expect(config.path, startsWith(support.path));
    final boorus = await Directory('${config.path}boorus').create(recursive: true);
    await File('${boorus.path}/Local.json').writeAsString(
      jsonEncode({
        'name': 'Local',
        'type': 'Gelbooru',
        'faviconURL': 'http://127.0.0.1:${site.port}/preview.png',
        'baseURL': 'http://127.0.0.1:${site.port}',
        'defTags': '',
      }),
    );

    // Errors of the app are only printed, because it also has to work after them. They are
    // normal without a connection, for example.
    final onError = FlutterError.onError;
    final errorBuilder = ErrorWidget.builder;
    runZonedGuarded(
      () {
        binding.drawFramesInCurrentZone();
        app.main();
      },
      (e, s) => tester.log('APP ERROR $e\n$s'),
    );
    FlutterError.onError = (details) {
      tester.log('APP ERROR ${details.exceptionAsString()}\n${details.stack}');
      if (details.library == 'Flutter test framework') onError?.call(details);
    };

    await tester.waitFor(
      'thumbnails',
      () => tester.shownImages(find.byType(Thumbnail, skipOffstage: false)) >= 6,
      seconds: 600,
    );
    final tab = SearchHandler.instance.currentTab;
    final items = tab.booruHandler.filteredFetched.value;
    expect(items, hasLength(16));

    // What's new in this version
    final close = find.byIcon(Icons.close, skipOffstage: false);
    for (int i = 0; i < 150 && close.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    if (close.evaluate().isNotEmpty) {
      await tester.pump(const Duration(seconds: 1));
      await tester.tapOn(close);
    }
    await tester.screenshot('1-grid');

    // The rest is tested even when a part of it doesn't work
    final failed = <String>[];
    Future<void> part(String name, Future<void> Function() test) async {
      try {
        await test();
      } catch (e, s) {
        failed.add(name);
        tester.log('FAILED $name: $e\n$s');
        await tester.screenshot('failed-${failed.length}');
      }
    }

    // Viewer
    BooruItem? current() => ViewerHandler.instance.current.value;
    ImageViewerState image() => tester.state(
      find.byWidgetPredicate((w) => w is ImageViewer && w.booruItem == current(), skipOffstage: false).first,
    );
    VideoPlayerControllerValue? video() {
      final viewers = find.byWidgetPredicate((w) => w is VideoViewer && w.booruItem == current(), skipOffstage: false);
      if (viewers.evaluate().isEmpty) return null;

      final value = tester.state<VideoViewerState>(viewers.first).videoController.value?.value;
      return value == null ? null : (position: value.position, size: value.size, error: value.errorDescription);
    }

    Future<void> open(int index) async {
      final thumbnail = find.byWidgetPredicate((w) => w is Thumbnail && w.item == items[index], skipOffstage: false);
      await Scrollable.ensureVisible(thumbnail.evaluate().first, alignment: 0.5);
      await tester.pump(const Duration(seconds: 1));
      await tester.tapOn(thumbnail.first);
      await tester.waitFor('item $index in viewer', () => current() == items[index]);
    }

    Future<void> next(int index) async {
      await tester.flingFrom(tester.screen.center, const Offset(-300, 0), 1500);
      await tester.waitFor('item $index', () => current() == items[index]);
      await tester.pump(const Duration(seconds: 1));
    }

    Future<void> checkVideo(String name) async {
      await tester.waitFor(
        '$name plays',
        () => (video()?.position ?? Duration.zero) > const Duration(milliseconds: 500),
        state: video,
      );
      // mdk rounds the height up
      expect(video()!.size.width, 320);
      expect(video()!.size.height, inInclusiveRange(180, 192));
      expect(video()!.error, isNull);
      await tester.screenshot(name);
    }

    Future<void> closeViewer() async {
      Navigator.of(NavigationHandler.instance.navContext).pop();
      await tester.waitFor('grid', () => find.byType(PreloadPageView, skipOffstage: false).evaluate().isEmpty);
      await tester.pump(const Duration(seconds: 1));
    }

    await open(0);
    await part('image', () async {
      await tester.waitFor('image', () => image().isLoaded.value);
      await tester.screenshot('2-image');
    });
    await next(1);
    await part('mp4', () => checkVideo('3-mp4'));
    await next(2);
    await part('webm', () => checkVideo('4-webm'));
    // Images are only split if they're higher than this limit after they were decoded, and simulators
    // scale them down to 8192 instead of 16384 pixels
    SettingsHandler.instance.preloadHeight = 8192;
    await next(3);
    await part('tall image', () async {
      final loadAnyway = find.text(loc.media.loading.loadAnyway, skipOffstage: false);
      await tester.waitFor('tall image is too big', () => loadAnyway.evaluate().isNotEmpty);
      await tester.tapOn(loadAnyway.first);
      await tester.waitFor('tall image', () => image().isLoaded.value);
      expect(image().isTiled, isTrue);
      expect(image().tiledProviders, hasLength(5));
      await tester.screenshot('5-tall');
    });
    await closeViewer();

    // Other video players
    for (final mode in VideoBackendMode.allowedValues.where((m) => !m.isDefault)) {
      switch (mode) {
        case VideoBackendMode.normal:
          MediaKitVideoPlayer.registerNative();
        case VideoBackendMode.mpv:
          MediaKitVideoPlayer.registerWith();
        case VideoBackendMode.mdk:
          fvp.registerWith();
      }
      SettingsHandler.instance.videoBackendMode = mode;
      await open(1);
      await part('${mode.name} mp4', () => checkVideo('5-${mode.name}-mp4'));
      if (!mode.isNormal) {
        await next(2);
        await part('${mode.name} webm', () => checkVideo('5-${mode.name}-webm'));
      }
      await closeViewer();
    }

    // Slices have to be in the right order
    await part('slices', () async {
      final tall = File('${(await getTemporaryDirectory()).path}/tall.png');
      await tall.writeAsBytes(tallPng);
      final slices = await ServiceHandler.sliceImage(tall.path, 4096);
      expect(slices, PlatformExt.isDesktop ? isNull : hasLength(5));
      for (final (index, slice) in (slices ?? const <Uint8List>[]).indexed) {
        final decoded = await decodeImageFromList(slice);
        expect(decoded.width, 1000);
        expect(decoded.height, index < 4 ? 4096 : 20000 - 4 * 4096);
        final pixel = (await decoded.toByteData())!.buffer.asUint8List(0, 3);
        final row = index * 4096 ~/ 1000;
        final expected = [row * 37 % 256, row * 91 % 256, 255 - row * 12];
        for (int i = 0; i < 3; i++) {
          expect(pixel[i], closeTo(expected[i], 6), reason: 'slice $index');
        }
      }
    });

    final settings = SettingsHandler.instance;
    await part('saving', () async {
      final pictures = Directory(await ServiceHandler.getPicturesDir());
      SnatchHandler.instance.queue([items[0], items[1]], tab.selectedBooru.value, 0, false);
      await tester.waitFor('saved', () => items[0].isSnatched.value == true && items[1].isSnatched.value == true);
      final saved = pictures.listSync().whereType<File>().toList();
      expect(saved.map((f) => f.lengthSync()).toSet(), {previewPng.length, videoMp4.length});
      if (Platform.isIOS) {
        // The part of the app's files which others can open
        expect(pictures.path, startsWith((await getApplicationDocumentsDirectory()).path));
      }
    });

    await part('database', () async {
      await tab.toggleItemFavourite(4);
      expect(await settings.dbHandler.getMultipleTrackedValues([items[0], items[4]]), [
        [true, false],
        [false, true],
      ]);
    });

    // Settings
    for (final page in const [
      LanguageSettingsPage(),
      BooruPage(),
      UserInterfacePage(),
      ThemePage(),
      GalleryPage(),
      VideoSettingsPage(),
      SaveCachePage(),
      TagsFiltersPage(),
      DatabasePage(),
      BackupRestorePage(),
      NetworkPage(),
      PrivacyPage(),
      PerformancePage(),
      AboutPage(),
    ]) {
      final navigator = Navigator.of(NavigationHandler.instance.navContext);
      unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => page)));
      await tester.waitFor('$page', () => find.byWidget(page, skipOffstage: false).evaluate().isNotEmpty);
      await tester.pump(const Duration(seconds: 1));
      if (page is SaveCachePage || page is BackupRestorePage) await tester.screenshot('6-$page');
      navigator.pop();
      await tester.pump(const Duration(seconds: 1));
    }

    await part('files', () async {
      // Written when settings are saved
      expect(await settings.saveSettings(restate: false), isTrue);
      expect(File('${config.path}settings.json').existsSync(), isTrue);
      expect(File('${config.path}store.db').existsSync(), isTrue);
    });

    if (Platform.isIOS) {
      await part('backup', () async {
        final folder = Directory('${(await getApplicationDocumentsDirectory()).path}/Backup');
        await folder.create();
        final path = await ServiceHandler.platform.invokeMethod<String>('rememberFolder', {'uri': folder.path});
        settings.backupPath = path!;
        final navigator = Navigator.of(NavigationHandler.instance.navContext);
        unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => const BackupRestorePage())));
        final texts = loc.settings.backupAndRestore;
        await tester.waitFor(
          'backups',
          () => find.text(texts.backupDatabase, skipOffstage: false).evaluate().isNotEmpty,
        );
        await tester.pump(const Duration(seconds: 1));
        for (final (button, name) in [
          (texts.backupSettings, 'settings.json'),
          (texts.backupBoorus, 'boorus.json'),
          (texts.backupDatabase, 'store.db'),
        ]) {
          final file = File('${folder.path}/$name');
          await tester.tapOn(find.text(button, skipOffstage: false).first);
          await tester.waitFor(name, () => file.existsSync() && file.lengthSync() > 0);
          await tester.pump(const Duration(seconds: 1));
        }
        await tester.screenshot('7-backup');
        navigator.pop();

        expect(await ServiceHandler.testSAFPersistence(path), isTrue);
        expect(await ServiceHandler.testSAFPersistence('content://android'), isFalse);
        expect(
          (await ServiceHandler.listFileNamesFromSAFDirectory(path)).toSet(),
          {'settings.json', 'boorus.json', 'store.db'},
        );
        // The first part of restoring it, the app closes itself after the last one
        final restored = await Directory('${config.path}restored').create();
        expect(await ServiceHandler.copySafFileToDir(path, 'store.db', restored.path), isTrue);
        await const DatabaseBackupService().validate(File('${restored.path}/store.db'));
        expect(await ServiceHandler.deleteFileFromSAFDirectory(path, 'store.db'), isTrue);
        expect(await ServiceHandler.existsFileFromSAFDirectory(path, 'store.db'), isFalse);
      });
    }

    await tester.screenshot('8-end');
    await site.close(force: true);
    FlutterError.onError = onError;
    ErrorWidget.builder = errorBuilder;
    expect(failed, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 40)));

  // ignore: avoid_print
  tearDownAll(() => print('FINISHED'));
}

typedef VideoPlayerControllerValue = ({Duration position, Size size, String? error});
