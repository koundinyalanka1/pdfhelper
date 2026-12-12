import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  // Route the close button through Flutter's cancellable exit request.
  override func performClose(_ sender: Any?) {
    NSApp.terminate(sender)
  }

  override func awakeFromNib() {
    // FFI lookup uses the process symbol table. Load from our own signed
    // bundle, including when Xcode stripped an otherwise unused linker input.
    if let frameworks = Bundle.main.privateFrameworksURL {
      for engine in ["pdf", "text", "sheet", "word", "slide", "archive"] {
        let library = frameworks.appendingPathComponent("lib\(engine)_ffi.dylib")
        if dlopen(library.path, RTLD_NOW | RTLD_GLOBAL) == nil {
          NSLog("DocHelper could not load the %@ engine", engine)
        }
      }
    }
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(constrainFrameRect(windowFrame, to: screen), display: true)
    center()

    DesktopDocuments.shared.connect(to: flutterViewController.engine.binaryMessenger)
    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}
