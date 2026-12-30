import Flutter
import ImageIO
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// Counterpart of MainActivity.kt, called by service_handler.dart.
final class NativeServices: NSObject {
  private struct Failure: Error {
    let message: String
  }

  private let channel: FlutterMethodChannel
  private let folders = FolderAccess()
  private let queue = DispatchQueue(label: "com.noaisu.loliSnatcher.services", qos: .userInitiated, attributes: .concurrent)

  /// Result of the picker which is currently open.
  private var pendingResult: FlutterResult?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "com.noaisu.loliSnatcher/services", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = Arguments(call.arguments as? [String: Any] ?? [:])

    switch call.method {
    case "shareText":
      respond(result) { try self.share([arguments.string("text")]) }
    case "shareFile":
      respond(result) {
        let url = URL(fileURLWithPath: try arguments.string("path"))
        let text = arguments.optionalString("text")
        return try self.share(text == nil ? [url] : [url, text!])
      }

    case "disableSleep":
      UIApplication.shared.isIdleTimerDisabled = true
      result(nil)
    case "enableSleep":
      UIApplication.shared.isIdleTimerDisabled = false
      result(nil)

    // iOS has no way to start an app again
    case "restartApp":
      result(nil)
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { exit(0) }

    case "sliceImage":
      respondInBackground(result) {
        try Self.sliceImage(
          at: URL(fileURLWithPath: arguments.string("path")),
          sliceHeight: arguments.int("sliceHeight"),
          quality: Double(arguments.optionalInt("quality") ?? 90) / 100
        )
      }

    case "selectImage":
      var configuration = PHPickerConfiguration()
      configuration.filter = .images
      let picker = PHPickerViewController(configuration: configuration)
      picker.delegate = self
      open(picker, result: result)
    case "getFileBytes":
      respondInBackground(result) {
        FlutterStandardTypedData(bytes: try Data(contentsOf: URL(fileURLWithPath: arguments.string("uri"))))
      }
    case "getFileExtension":
      respond(result) { URL(fileURLWithPath: try arguments.string("uri")).pathExtension }

    // Folders chosen by the user, "uri" is what getTempDirAccess returned
    case "getTempDirAccess":
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
      picker.delegate = self
      open(picker, result: result)
    #if DEBUG
    // Tests can't use the picker
    case "rememberFolder":
      respond(result) { self.folders.remember(URL(fileURLWithPath: try arguments.string("uri"), isDirectory: true)) }
    #endif
    case "testSAF":
      respondInBackground(result) {
        try self.folders.access(arguments.string("uri")) { _ in "ok" }
      }
    case "listFileNames":
      respondInBackground(result) {
        try self.folders.access(arguments.string("uri")) { folder in
          try FileManager.default.contentsOfDirectory(atPath: folder.path)
        }
      }
    case "existsFileByName", "existsFileByNameFast":
      respondInBackground(result) {
        try self.folders.access(arguments.string("uri")) { folder in
          FileManager.default.fileExists(atPath: folder.appendingPathComponent(try arguments.fileName()).path)
        }
      }
    case "getFileByName":
      respondInBackground(result) {
        try self.folders.access(arguments.string("uri")) { folder in
          FlutterStandardTypedData(bytes: try Data(contentsOf: folder.appendingPathComponent(arguments.fileName())))
        }
      }
    case "deleteFileByName":
      respondInBackground(result) {
        try self.folders.access(arguments.string("uri")) { folder in
          try FileManager.default.removeItem(at: folder.appendingPathComponent(arguments.fileName()))
          return true
        }
      }
    case "copySafFileToDir":
      respondInBackground(result) {
        try self.folders.access(arguments.string("uri")) { folder in
          let name = try arguments.fileName()
          let target = URL(fileURLWithPath: try arguments.string("targetPath"), isDirectory: true)
          return try Self.copy(folder.appendingPathComponent(name), to: target.appendingPathComponent(name))
        }
      }
    case "copyFileToSafDir":
      respondInBackground(result) {
        try self.folders.access(arguments.string("uri")) { folder in
          let name = try arguments.fileName()
          let source = URL(fileURLWithPath: try arguments.string("sourcePath"), isDirectory: true)
          return try Self.copy(source.appendingPathComponent(name), to: folder.appendingPathComponent(name))
        }
      }
    case "writeImage":
      respondInBackground(result) {
        try self.folders.access(arguments.string("extPathOverride")) { folder in
          let name = "\(try arguments.fileName()).\(try arguments.string("fileExt"))"
          try arguments.data("imageData").write(to: folder.appendingPathComponent(name), options: .atomic)
          return name
        }
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func respond(_ result: FlutterResult, _ action: () throws -> Any?) {
    do {
      result(try action())
    } catch {
      result(Self.describe(error))
    }
  }

  private func respondInBackground(_ result: @escaping FlutterResult, _ action: @escaping () throws -> Any?) {
    queue.async {
      let response: Any?
      do {
        response = try action()
      } catch {
        response = Self.describe(error)
      }
      DispatchQueue.main.async { result(response) }
    }
  }

  private static func describe(_ error: Error) -> FlutterError {
    let message = (error as? Failure)?.message ?? error.localizedDescription
    return FlutterError(code: "NATIVE_ERROR", message: message, details: nil)
  }

  /// Replaces an existing file only after everything was copied.
  private static func copy(_ source: URL, to target: URL) throws -> Bool {
    let files = FileManager.default
    let temporary = target.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
    defer { try? files.removeItem(at: temporary) }
    try files.copyItem(at: source, to: temporary)
    if files.fileExists(atPath: target.path) {
      _ = try files.replaceItemAt(target, withItemAt: temporary)
    } else {
      try files.moveItem(at: temporary, to: target)
    }
    return true
  }

  // MARK: - Windows

  private func topViewController() throws -> UIViewController {
    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
    guard var controller = (windows.first { $0.isKeyWindow } ?? windows.first)?.rootViewController else {
      throw Failure(message: "There is no window")
    }
    while let presented = controller.presentedViewController, !presented.isBeingDismissed {
      controller = presented
    }
    return controller
  }

  private func share(_ items: [Any]) throws -> Any? {
    let controller = try topViewController()
    let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
    // Required on iPads
    if let popover = sheet.popoverPresentationController, let view = controller.view {
      popover.sourceView = view
      popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
      popover.permittedArrowDirections = []
    }
    controller.present(sheet, animated: true)
    return nil
  }

  private func open(_ picker: UIViewController, result: @escaping FlutterResult) {
    respond(result: result) {
      let controller = try self.topViewController()
      self.finishPicking("")
      self.pendingResult = result
      // Its delegate isn't called when it's closed by swiping down
      picker.presentationController?.delegate = self
      controller.present(picker, animated: true)
    }
  }

  /// Only responds if there was an error.
  private func respond(result: FlutterResult, unlessFails action: () throws -> Void) {
    do {
      try action()
    } catch {
      result(Self.describe(error))
    }
  }

  private func finishPicking(_ value: Any?) {
    pendingResult?(value)
    pendingResult = nil
  }

  // MARK: - Images

  /// Parts of a tall image, because the size of textures is limited.
  private static func sliceImage(at url: URL, sliceHeight: Int, quality: Double) throws -> [FlutterStandardTypedData] {
    let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
    guard sliceHeight > 0,
      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, options)
    else {
      throw Failure(message: "Failed to decode the image")
    }

    return try stride(from: 0, to: image.height, by: sliceHeight).map { y in
      try autoreleasepool {
        let rect = CGRect(x: 0, y: y, width: image.width, height: min(sliceHeight, image.height - y))
        let data = NSMutableData()
        guard let slice = image.cropping(to: rect),
          let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else {
          throw Failure(message: "Failed to slice the image")
        }
        let properties = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, slice, properties)
        guard CGImageDestinationFinalize(destination) else {
          throw Failure(message: "Failed to encode the image")
        }
        return FlutterStandardTypedData(bytes: data as Data)
      }
    }
  }

  private struct Arguments {
    init(_ values: [String: Any]) {
      self.values = values
    }

    private let values: [String: Any]

    private func value<T>(_ name: String) throws -> T {
      guard let value = values[name] as? T else {
        throw Failure(message: "Invalid argument \(name)")
      }
      return value
    }

    func optionalString(_ name: String) -> String? { values[name] as? String }
    func optionalInt(_ name: String) -> Int? { values[name] as? Int }
    func string(_ name: String) throws -> String { try value(name) }
    func int(_ name: String) throws -> Int { try value(name) }

    func data(_ name: String) throws -> Data {
      let data: FlutterStandardTypedData = try value(name)
      return data.data
    }

    func fileName() throws -> String {
      let name = try string("fileName")
      guard !name.isEmpty, !name.contains("/"), name != ".." else {
        throw Failure(message: "Invalid file name")
      }
      return name
    }
  }
}

extension NativeServices: UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    finishPicking(urls.first.flatMap(folders.remember) ?? "")
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finishPicking("")
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    finishPicking("")
  }
}

extension NativeServices: PHPickerViewControllerDelegate {
  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    guard let provider = results.first?.itemProvider else { return finishPicking("") }

    provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
      // The file is deleted when this returns
      var path = ""
      if let url = url {
        let copy = FileManager.default.temporaryDirectory
          .appendingPathComponent("picked-\(UUID().uuidString).\(url.pathExtension)")
        if (try? FileManager.default.copyItem(at: url, to: copy)) != nil { path = copy.path }
      }
      DispatchQueue.main.async { self.finishPicking(path) }
    }
  }
}

/// Remembers folders outside of the app which the user has chosen.
private final class FolderAccess {
  private static let key = "folderBookmarks"

  /// Returns the string to use it with.
  func remember(_ url: URL) -> String? {
    let isAccessing = url.startAccessingSecurityScopedResource()
    defer { if isAccessing { url.stopAccessingSecurityScopedResource() } }

    guard let bookmark = try? url.bookmarkData() else { return nil }
    save(bookmark, for: url.path)
    return url.path
  }

  func access<T>(_ path: String, _ action: (URL) throws -> T) throws -> T {
    let bookmarks = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: Data]
    guard let bookmark = bookmarks?[path] else { throw CocoaError(.fileReadNoPermission) }

    var isStale = false
    let url = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale)
    let isAccessing = url.startAccessingSecurityScopedResource()
    defer { if isAccessing { url.stopAccessingSecurityScopedResource() } }

    if isStale, let renewed = try? url.bookmarkData() { save(renewed, for: path) }
    guard try url.checkResourceIsReachable() else { throw CocoaError(.fileNoSuchFile) }
    return try action(url)
  }

  private func save(_ bookmark: Data, for path: String) {
    var bookmarks = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: Data] ?? [:]
    bookmarks[path] = bookmark
    UserDefaults.standard.set(bookmarks, forKey: Self.key)
  }
}
