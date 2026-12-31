# Building LoliSnatcher from Source

This guide covers how to build LoliSnatcher locally for development and testing.

## Prerequisites

### Flutter SDK

See `pubspec.yaml` for currently used Flutter SDK version

1. Install Flutter following the [official guide](https://docs.flutter.dev/get-started/install)
2. Verify installation:
   ```bash
   flutter --version
   flutter doctor
   ```

### Dart SDK

See `pubspec.yaml` for currently used Dart SDK version

## Clone and Setup

```bash
# Clone the repository
git clone https://github.com/NO-ob/LoliSnatcher_Droid.git
cd LoliSnatcher_Droid

# Install dependencies
flutter pub get
```

## Build Commands

### Android

```bash
# Build APK for manual install
sh ./build.sh
```

Output locations:
- APK: `build/app/outputs/flutter-apk/LoliSnatcher_[version]_[build]_[arch]_[store/github/test].apk`

### Web

```bash
./tool/build_censor_worker.sh
flutter build web --no-web-resources-cdn
dart run tool/web_server.dart
```

The first command downloads [ONNX Runtime](https://www.npmjs.com/package/onnxruntime-web) and compiles the worker which censors images. It has to be repeated after changes in `lib/src/censor`. Without it everything except censoring works.


Then open http://127.0.0.1:8080/. `--no-web-resources-cdn` bundles the renderer instead of loading it from Google's servers.

Browsers don't let a page request data from other sites unless these allow it, and almost no booru does. That's why the app comes with its own server: besides the files in `build/web` it provides `/proxy`, which makes these requests for the app. Hosted without it, the app starts and shows a warning, but most boorus won't load.

By default only this computer can connect. See `dart run tool/web_server.dart --help` for all options, i.e.:

```bash
# Allow other devices in your network, open it with the IP address of this computer
dart run tool/web_server.dart --host 0.0.0.0

# Behind a reverse proxy
dart run tool/web_server.dart --allowed-host booru.example.com
```

> [!WARNING]
> Without a password everyone who can open the page can send requests through your computer. Always set one before exposing the server to the internet, see below. Browsers also limit some features, such as copying to the clipboard, to `https` and `localhost`.

To ask for a password, set `LS_WEB_PASSWORD` (at least 12 characters). `--allowed-host` isn't needed then:

```bash
LS_WEB_PASSWORD='...' dart run tool/web_server.dart --host 0.0.0.0
```

#### Hosting

The `Dockerfile` builds an image with the app and the server. It works with any host which can run containers and provides `https`, and doesn't start without a password:

```bash
docker build -t snatcher-web .
docker run -p 8080:8080 -e LS_WEB_PASSWORD='...' snatcher-web
```

If there are compressed copies of a file (`main.dart.js.br` or `main.dart.js.gz` next to `main.dart.js`), the server sends these. The `Dockerfile` creates them.

The server stores nothing, so it doesn't need a volume and can be stopped while nobody uses it. All images and videos pass through it, so look at the price of traffic when choosing a host. Set `PORT` if the host expects another port than 8080.

`.github/workflows/deploy-web.yml` deploys to [Fly.io](https://fly.io) with the settings in `fly.toml`. To use it in a fork, change `app` in `fly.toml` (has to be unique) and the branch in the workflow, and add the repository secrets `FLY_API_TOKEN` (organization access token) and `LS_WEB_PASSWORD`.

#### Data and limitations

Settings, booru configs and the database are stored in the browser and belong to the address the app was opened with. Use `Settings > Backup and restore` to move them, backups are compatible with the Android version.

Not available on web:
- Captcha and login pages which need a webview
- LoliSync, custom proxies and self-signed certificates
- Choosing where files are saved: snatched files go to the browser's downloads
- Media cache settings, the browser manages its cache itself
- Alternative video players: only formats supported by the browser can be played
- Download progress of images

Thumbnails, images and videos are `<img>` and `<video>` elements, so browser extensions can work with them. They are behind the canvas, which has holes for them (see `html_layer_web.dart`), and their URLs are signed, so that extensions can load them without the login. Such a URL works for anyone for one to two weeks. The exceptions are icons of boorus and GIF thumbnails while `GIF thumbnails` is disabled in the settings, because elements always play animations.

#### Debugging

For hot reload, run the server for the requests only, and tell the app where it is:

```bash
dart run tool/web_server.dart --port 8081 --dir web --allowed-origin http://localhost:8080
flutter run -d chrome --web-port 8080 --dart-define=LS_WEB_PROXY=http://localhost:8081/proxy
```

`web/sqlite3.wasm` and `web/sqflite_sw.js` have to match the `sqflite_common_ffi_web` version, after updating it run `dart run sqflite_common_ffi_web:setup --force`.

### iOS

Needs macOS with Xcode 26 and [CocoaPods](https://cocoapods.org), the app runs on iOS 16 and newer:

```bash
flutter build ios --release --no-codesign
mkdir -p build/ipa/Payload
cp -R build/ios/iphoneos/Runner.app build/ipa/Payload/
(cd build/ipa && zip -qry LoliSnatcher.ipa Payload)
```

Without a Mac, let GitHub do it: `.github/workflows/build-ios.yml` builds the `.ipa` and attaches it to the run (`Actions > Build iOS`). To use it in a fork, change the branch in the workflow, and `runs-on` to `macos-26-intel` or another Mac that's available to it.

#### Installing

The `.ipa` isn't signed, and iOS only runs signed apps. These tools sign it with your Apple ID while they install it: [SideStore](https://sidestore.io), [AltStore](https://altstore.io) or [Sideloadly](https://sideloadly.io). With a free Apple ID the signature is valid for 7 days, after that the app has to be refreshed with the same tool. Its data is kept.

#### Data and limitations

Snatched files are in the `Files` app under `On My iPhone > LoliSnatcher > Pictures`. Backups are compatible with the Android and web versions.

Different from Android:
- Restarting only closes the app, iOS doesn't let it open itself again
- The volume buttons can't be used for scrolling
- iOS pauses downloads soon after the app was left
- Snatched files can't be saved to another folder

#### Testing

`integration_test/run_ios.sh` starts the app in a simulator with a local site and checks the grid, the viewer, videos, censoring, snatching, backups and all settings pages. Screenshots are saved to `build/ios_test`. The workflow runs it, too.

## Censoring

The code is in `lib/src/censor`, the models are in `assets/censor`, see its `README.md`.

- `censor_config.dart` has the settings, `censor_detector.dart` prepares images for the models and reads their results, `censor_layout.dart` merges overlapping parts, `censor_renderer.dart` draws the styles. They are shared by all platforms and don't depend on Flutter.
- In browsers, `censor_worker.dart` does all of it outside of the page. Images and animations are encoded again, so `<img>` elements and browser extensions only get the censored ones. Videos have a canvas above them, and a second, invisible `<video>` plays ahead to find out what has to be covered.
- The apps use [flutter_onnxruntime](https://pub.dev/packages/flutter_onnxruntime). `CensoredImage` wraps the provider of an image and censors every picture before it's shown. `CensoredVideo` takes pictures of the player and shows them slightly later with the covers.

What couldn't be checked is blurred or hidden, unless the settings allow to show it.

## Running in Debug Mode

```bash
# Run app on connected device/emulator
flutter run

# Run on specific device
flutter devices              # List available devices
flutter run -d <device_id>   # Run on specific device
```

## Code Generation

Some features (i.e. localization changes) require code generation. Run after modifying relevant files:

```bash
# Generate localization types (after editing i18n JSON files)
dart run ./loc_build.dart

# General build runner (if needed)
dart run build_runner build
```

## IDE Setup

### VS Code

1. Install [Flutter](https://marketplace.visualstudio.com/items?itemName=Dart-Code.flutter) and [Dart](https://marketplace.visualstudio.com/items?itemName=Dart-Code.dart-code) extensions
2. Open the project folder
3. VS Code will detect Flutter project automatically
4. Use `F5` to run/debug

## Additional Resources

- [Flutter Documentation](https://docs.flutter.dev/)
- [Dart Documentation](https://dart.dev/guides)
- [Our Discord](https://discord.gg/yD47ANdEXW) for help
