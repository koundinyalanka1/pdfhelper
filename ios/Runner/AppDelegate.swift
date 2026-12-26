import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "DocumentOpener") {
      DocumentOpener.register(with: registrar)
    }
  }
}

/// Files other apps hand DocHelper: "Open in DocHelper", the share sheet,
/// the Files app. Each is copied into the app's Documents folder, where the
/// Files tab lists it, edits to it are kept and the Files app shows it
/// (On My iPhone > DocHelper). Its path goes to Dart on the channel Android
/// uses for the same job (`getPdfIntentData`), and `documentOpened` tells a
/// running app that one has arrived.
final class DocumentOpener: NSObject, FlutterPlugin, FlutterSceneLifeCycleDelegate {
  private let channel: FlutterMethodChannel

  /// The file last handed over, until Dart asks for it.
  private var pending: String?

  init(channel: FlutterMethodChannel) {
    self.channel = channel
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.yourmateapps.pdfhelper/pdf", binaryMessenger: registrar.messenger())
    let opener = DocumentOpener(channel: channel)
    registrar.addMethodCallDelegate(opener, channel: channel)
    registrar.addSceneDelegate(opener)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getPdfIntentData":
      let path = pending
      pending = nil
      result(path.map { ["path": $0] })
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // Opened to show a file.
  @objc(scene:willConnectToSession:options:)
  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    guard let contexts = connectionOptions?.urlContexts, !contexts.isEmpty else { return false }
    return receive(contexts)
  }

  // Handed a file while running.
  @objc(scene:openURLContexts:)
  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    return receive(URLContexts)
  }

  private func receive(_ contexts: Set<UIOpenURLContext>) -> Bool {
    guard let url = contexts.map(\.url).first(where: \.isFileURL),
      let path = Self.importFile(url)
    else { return false }
    pending = path
    channel.invokeMethod("documentOpened", arguments: nil)
    return true
  }

  /// A copy of [url] in the app's Documents folder, under its own name or
  /// the first free "name (2).ext". A file already there, other than one
  /// iOS left in Documents/Inbox, opens where it is.
  static func importFile(_ url: URL) -> String? {
    let fileManager = FileManager.default
    guard let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
    else { return nil }
    let inbox = documents.appendingPathComponent("Inbox", isDirectory: true)
    let source = url.standardizedFileURL
    let inDocuments = source.path.hasPrefix(documents.standardizedFileURL.path + "/")
    let inInbox = source.path.hasPrefix(inbox.standardizedFileURL.path + "/")
    if inDocuments && !inInbox { return source.path }

    // Another app's file, or one in iCloud: read with permission, through a
    // file coordinator so that one not yet downloaded is fetched first.
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }

    let name = url.lastPathComponent
    let stem = (name as NSString).deletingPathExtension
    let ext = (name as NSString).pathExtension
    var target = documents.appendingPathComponent(name)
    var number = 2
    while fileManager.fileExists(atPath: target.path) {
      let numbered = ext.isEmpty ? "\(stem) (\(number))" : "\(stem) (\(number)).\(ext)"
      target = documents.appendingPathComponent(numbered)
      number += 1
    }

    var copied = false
    var coordinationError: NSError?
    NSFileCoordinator().coordinate(
      readingItemAt: url, options: .withoutChanges, error: &coordinationError
    ) { readable in
      copied = (try? fileManager.copyItem(at: readable, to: target)) != nil
    }
    guard copied, coordinationError == nil else { return nil }
    // iOS's own copy in the inbox is no longer needed.
    if inInbox { try? fileManager.removeItem(at: url) }
    return target.path
  }
}
