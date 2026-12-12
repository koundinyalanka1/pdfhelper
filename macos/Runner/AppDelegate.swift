import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override init() {
    super.init()
    addApplicationLifecycleDelegate(DesktopDocuments.shared)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}

// Finder can deliver documents before Dart has installed its channel
// handler. Retain each batch until the workspace explicitly drains it.
final class DesktopDocuments: NSObject, FlutterAppLifecycleDelegate {
  static let shared = DesktopDocuments()
  private var pending: [String] = []
  private var channel: FlutterMethodChannel?

  func connect(to messenger: FlutterBinaryMessenger) {
    let files = FlutterMethodChannel(
      name: "com.yourmateapps.pdfhelper/desktop", binaryMessenger: messenger)
    files.setMethodCallHandler { [weak self] call, result in
      if call.method == "allowFolder", let path = call.arguments as? String {
        let parent = URL(fileURLWithPath: path, isDirectory: true)
        let panel = NSOpenPanel()
        panel.directoryURL = parent
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Allow save"
        panel.message = "Choose “\(parent.lastPathComponent)” to let DocHelper verify a temporary copy in this folder before saving."
        panel.begin { response in
          result(response == .OK &&
            panel.url?.resolvingSymlinksInPath() == parent.resolvingSymlinksInPath())
        }
        return
      }
      guard let self = self, call.method == "takeFiles" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(self.takeFiles())
    }
    channel = files
  }

  func takeFiles() -> [String] {
    defer { pending.removeAll() }
    return pending
  }

  @objc(handleOpenURLs:)
  func handleOpen(_ urls: [URL]) -> Bool {
    let files = urls.filter { $0.isFileURL && ($0.host ?? "").isEmpty }
    guard !files.isEmpty else { return false }
    pending.append(contentsOf: files.map { $0.path })
    channel?.invokeMethod("filesReady", arguments: nil)
    return true
  }
}
