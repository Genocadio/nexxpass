import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    var windowFrame = self.frame
    windowFrame.size = NSSize(width: 960, height: 680)
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    self.minSize = NSSize(width: 720, height: 500)
    self.center()

    // Transparent, unified title bar so Flutter UI extends to the very top edge
    self.titleVisibility = .hidden
    self.titlebarAppearsTransparent = true
    self.styleMask.insert(.fullSizeContentView)
    self.isMovableByWindowBackground = true

    // Platform channel to support in-UI window dragging and controls from Flutter
    let windowChannel = FlutterMethodChannel(
      name: "com.nexxserve.nexxpass/macos_window",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    windowChannel.setMethodCallHandler { [weak self] (call, result) in
      guard let self = self else {
        result(FlutterError(code: "UNAVAILABLE", message: "Window unavailable", details: nil))
        return
      }
      switch call.method {
      case "performWindowDrag":
        if let currentEvent = NSApp.currentEvent {
          self.performDrag(with: currentEvent)
          result(true)
        } else {
          result(false)
        }
      case "minimize":
        self.miniaturize(nil)
        result(true)
      case "zoom":
        self.zoom(nil)
        result(true)
      case "close":
        self.close()
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}
