import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fvp/fvp.dart' as fvp;
import 'package:path_provider/path_provider.dart';
import 'package:preload_page_view/preload_page_view.dart';

import 'package:lolisnatcher/main.dart' as app;
import 'package:lolisnatcher/src/censor/censor_config.dart';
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
import 'package:lolisnatcher/src/pages/settings/censoring_page.dart';
import 'package:lolisnatcher/src/pages/settings/censoring_style_page.dart';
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

/// Found with the tag `face`.
const _faceFiles = ['face.png', 'face.gif', 'face.mp4', 'tall_face.png'];

Future<HttpServer> _startSite() async {
  final site = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final base = 'http://127.0.0.1:${site.port}';
  site.listen((request) async {
    final response = request.response;
    if (request.uri.path == '/index.php') {
      final isPosts = request.uri.queryParameters['s'] == 'post';
      final isFirstPage = (request.uri.queryParameters['pid'] ?? '0') == '0';
      final isFace = request.uri.queryParameters['tags']?.contains('face') == true;
      final files = isFace ? _faceFiles : _files;
      final preview = isFace ? 'face.png' : 'preview.png';
      final posts = [
        if (isPosts && isFirstPage)
          for (int i = 0; i < (isFace ? 4 : 16); i++)
            {
              'id': i + (isFace ? 101 : 1),
              'md5': '${isFace ? 'f' : ''}$i'.padLeft(32, '0'),
              'rating': 's',
              'score': 0,
              'tags': 'tag_$i test',
              'file_url': '$base/$i/${files[i % files.length]}',
              'sample_url': '$base/$i/$preview',
              'preview_url': '$base/$i/$preview',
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
          '<?xml version="1.0" encoding="UTF-8"?><posts count="${posts.length}" offset="0">${posts.map((p) => '<post$p/>').join()}</posts>',
        );
      return response.close();
    }

    final (type, bytes) = switch (request.uri.pathSegments.last) {
      'preview.png' || 'image.png' => ('image/png', previewPng),
      'tall.png' => ('image/png', tallPng),
      'face.png' => ('image/png', facePng),
      'face.gif' => ('image/gif', faceGif),
      'face.mp4' => ('video/mp4', faceMp4),
      'tall_face.png' => ('image/png', tallFacePng),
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
    await part('censoring', () => _testCensoring(tester, binding));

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
      CensoringPage(),
      CensoringStylePage(config: CensorConfig(), part: CensorPart.face, onChanged: _ignore),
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

void _ignore(CensorConfig config) {}

const _cover = Color(0xFFFF00FF), _skin = Color(0xFFFFE0CD), _background = Color(0xFFD6E6F0);

/// How much of the screen has a color.
class _Picture {
  _Picture(this._pixels, this._width, this._ratio);

  final Uint8List _pixels;
  final int _width;
  final double _ratio;

  bool _isAt(int index, Color color) {
    int channel(double value) => (value * 255).round();
    return (_pixels[index * 4] - channel(color.r)).abs() < 14 &&
        (_pixels[index * 4 + 1] - channel(color.g)).abs() < 14 &&
        (_pixels[index * 4 + 2] - channel(color.b)).abs() < 14;
  }

  double part(Color color, Rect area) {
    int found = 0, all = 0;
    for (double y = area.top + 1; y < area.bottom - 1; y += 2) {
      for (double x = area.left + 1; x < area.right - 1; x += 2) {
        final index = (y * _ratio).toInt() * _width + (x * _ratio).toInt();
        if (index < 0 || index * 4 >= _pixels.length) continue;
        all++;
        if (_isAt(index, color)) found++;
      }
    }
    return all == 0 ? 0 : found / all;
  }
}

Future<void> _testCensoring(WidgetTester tester, LiveTestWidgetsFlutterBinding binding) async {
  Future<_Picture> takePicture() async {
    final view = binding.renderViews.first;
    final image = await (view.debugLayer! as OffsetLayer).toImage(Offset.zero & tester.view.physicalSize);
    final data = await image.toByteData();
    final width = image.width;
    image.dispose();
    return _Picture(data!.buffer.asUint8List(), width, tester.view.devicePixelRatio);
  }

  final settings = SettingsHandler.instance;
  final searches = SearchHandler.instance;
  unawaited(searches.searchAction('face', null));
  await tester.waitFor('faces', () => searches.currentTab.booruHandler.filteredFetched.value.length == 4);
  final items = searches.currentTab.booruHandler.filteredFetched.value;

  Rect areaOf(Finder finder) {
    final box = finder.evaluate().first.renderObject! as RenderBox;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  Finder thumbnail(int index) =>
      find.byWidgetPredicate((w) => w is Thumbnail && w.item == items[index], skipOffstage: false);
  Rect fitted(double aspectRatio) => Alignment.center.inscribe(
    applyBoxFit(BoxFit.contain, Size(aspectRatio, 1), tester.screen.size).destination,
    tester.screen,
  );

  Future<({double cover, double skin, double background})> check(
    String name,
    Rect Function() area, {
    required bool Function(double cover, double skin) until,
  }) async {
    late ({double cover, double skin, double background}) result;
    final watch = Stopwatch()..start();
    while (true) {
      final picture = await takePicture();
      final rect = area();
      result = (
        cover: picture.part(_cover, rect),
        skin: picture.part(_skin, rect),
        background: picture.part(_background, rect),
      );
      if (until(result.cover, result.skin)) break;
      if (watch.elapsed.inSeconds > 60) fail('$name: $result');
      await tester.pump(const Duration(milliseconds: 200));
    }
    tester.log('OK ${watch.elapsedMilliseconds} ms: $name, $result');
    return result;
  }

  bool isVisible(double cover, double skin) => cover < 0.001 && skin > 0.008;
  bool isCovered(double cover, double skin) => cover > 0.04 && skin < 0.004;

  await check('face in grid', () => areaOf(thumbnail(0)), until: isVisible);

  const style = CensorStyle(
    effect: CensorEffect.solid,
    color: 0xFFFF00FF,
    shape: CensorShape.rectangle,
    width: 1.1,
    height: 1.2,
  );
  final config = const CensorConfig(enabled: true).withPart(
    CensorPart.face,
    const CensorPartConfig(enabled: true, style: style),
  );
  settings.censoring.value = config;
  await check('censored in grid', () => areaOf(thumbnail(0)), until: isCovered);
  await check('last one in grid', () => areaOf(thumbnail(3)), until: isCovered);
  await tester.screenshot('9-censored-grid');

  await tester.tapOn(thumbnail(0).first);
  await tester.waitFor('viewer', () => ViewerHandler.instance.current.value == items[0]);
  await tester.pump(const Duration(seconds: 1));
  final image = await check('censored image', () => fitted(1), until: isCovered);
  expect(image.background, greaterThan(0.2));
  await tester.screenshot('9-censored-image');

  // Changes are visible immediately
  settings.censoring.value = const CensorConfig();
  await check('image without censoring', () => fitted(1), until: isVisible);
  settings.censoring.value = config;
  await check('image with censoring', () => fitted(1), until: isCovered);

  Future<void> next(int index) async {
    await tester.flingFrom(tester.screen.center, const Offset(-300, 0), 1500);
    await tester.waitFor('item $index', () => ViewerHandler.instance.current.value == items[index]);
    await tester.pump(const Duration(seconds: 1));
  }

  /// It has to be covered in every picture.
  Future<void> watch(String name, double aspectRatio) async {
    await check(name, () => fitted(aspectRatio), until: isCovered);
    final results = <String>[];
    double skin = 0;
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 230));
      final picture = await takePicture();
      final area = fitted(aspectRatio);
      skin = math.max(skin, picture.part(_skin, area));
      results.add(
        '${(picture.part(_cover, area) * 100).round()}/${(picture.part(_skin, area) * 100).toStringAsFixed(1)}',
      );
    }
    tester.log('$name: ${results.join(' ')}');
    await tester.screenshot('9-${name.replaceAll(' ', '-')}');
    expect(skin, lessThan(0.01), reason: name);
  }

  await next(1);
  await watch('censored animation', 200 / 112);
  await next(2);
  await watch('censored video', 480 / 270);
  for (final videos in [CensorVideos.strict, CensorVideos.hide, CensorVideos.blur, CensorVideos.show]) {
    settings.censoring.value = config.copyWith(videos: videos);
    await tester.pump(const Duration(seconds: 1));
    if (videos == CensorVideos.strict) {
      await watch('strict video', 480 / 270);
    } else {
      await check(
        'video with ${videos.name}',
        () => fitted(480 / 270),
        until: videos == CensorVideos.show ? isVisible : (cover, skin) => cover == 0 && skin == 0,
      );
      await tester.screenshot('9-video-${videos.name}');
    }
  }
  settings.censoring.value = config;

  await next(3);
  final loadAnyway = find.text(loc.media.loading.loadAnyway, skipOffstage: false);
  await tester.waitFor('tall face is too big', () => loadAnyway.evaluate().isNotEmpty);
  await tester.tapOn(loadAnyway.first);
  final viewer = find.byWidgetPredicate((w) => w is ImageViewer && w.booruItem == items[3], skipOffstage: false);
  await tester.waitFor('tall face', () => tester.state<ImageViewerState>(viewer.first).isLoaded.value);
  expect(tester.state<ImageViewerState>(viewer.first).isTiled, isTrue);
  await tester.pump(const Duration(seconds: 2));
  final tall = await takePicture();
  await tester.screenshot('9-censored-tall');
  final tallArea = fitted(0.1);
  expect(tall.part(_cover, tallArea), greaterThan(0.004));
  expect(tall.part(_skin, tallArea), lessThan(0.001));

  Navigator.of(NavigationHandler.instance.navContext).pop();
  settings.censoring.value = const CensorConfig();
  await check('grid without censoring', () => areaOf(thumbnail(0)), until: isVisible);
}

typedef VideoPlayerControllerValue = ({Duration position, Size size, String? error});
