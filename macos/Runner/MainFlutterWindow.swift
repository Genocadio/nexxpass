import Cocoa
import FlutterMacOS
import AuthenticationServices
import LocalAuthentication
import Security
import CryptoKit
import ServiceManagement
import CoreImage
import QuartzCore
import UserNotifications

class MainFlutterWindow: NSWindow, NSWindowDelegate {
  static weak var shared: MainFlutterWindow?
  private var windowChannelRef: FlutterMethodChannel?

  func showAndActivate() {
    NSApp.activate(ignoringOtherApps: true)
    self.makeKeyAndOrderFront(nil)
    self.orderFrontRegardless()
  }

  func dispatchMenuCommand(_ command: String) {
    windowChannelRef?.invokeMethod("onMacMenuCommand", arguments: ["command": command])
  }

  func notifyLaunchAtLoginChanged(_ enabled: Bool) {
    windowChannelRef?.invokeMethod("onLaunchAtLoginChanged", arguments: ["enabled": enabled])
  }

  func notifyKeepInBackgroundChanged(_ enabled: Bool) {
    windowChannelRef?.invokeMethod("onKeepInBackgroundChanged", arguments: ["enabled": enabled])
  }

  func notifyMenuBarEnabledChanged(_ enabled: Bool) {
    windowChannelRef?.invokeMethod("onMenuBarEnabledChanged", arguments: ["enabled": enabled])
  }

  func hideToMenuBarBackground() {
    windowChannelRef?.invokeMethod("onMainWindowClosed", arguments: nil)
    if !MacOSMenuBarAgent.shared.isEnabled {
      MacOSMenuBarAgent.shared.setEnabled(true)
    }
    MacOSBackgroundAndLoginManager.shared.startStableBackgroundMode()
    self.orderOut(nil)
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if MacOSBackgroundAndLoginManager.shared.isKeepInBackgroundEnabled() {
      // Hide the main window instead of destroying the Flutter engine so the
      // Menu Bar Quick-Access Agent (NSStatusItem), AutoFill IPC responder,
      // and background sync stay responsive without App Nap throttling.
      hideToMenuBarBackground()
      return false
    }
    windowChannelRef?.invokeMethod("onMainWindowClosed", arguments: nil)
    return true
  }

  override func awakeFromNib() {
    Self.shared = self
    self.delegate = self
    let flutterViewController = FlutterViewController()
    var windowFrame = self.frame
    windowFrame.size = NSSize(width: 960, height: 680)
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    self.minSize = NSSize(width: 720, height: 500)
    self.center()
    // Automatically save and restore the user's preferred window size, position, and display across launches
    self.setFrameAutosaveName("NexxPassMainWindow")

    // Transparent, unified title bar so Flutter UI extends to the very top edge
    self.titleVisibility = .hidden
    self.titlebarAppearsTransparent = true
    self.styleMask.insert(.fullSizeContentView)
    self.isMovableByWindowBackground = true

    // Modern macOS unified toolbar: elevates titlebar height to standard 52pt
    // and vertically centers the native traffic light buttons (close/minimize/zoom)
    // away from the very top edge.
    let windowToolbar = NSToolbar(identifier: "NexxPassToolbar")
    windowToolbar.showsBaselineSeparator = false
    self.toolbar = windowToolbar
    if #available(macOS 11.0, *) {
      self.toolbarStyle = .unified
    }

    // Native macOS glass vibrancy and translucency
    let visualEffect = NSVisualEffectView()
    visualEffect.blendingMode = .behindWindow
    visualEffect.state = .active
    visualEffect.material = .underWindowBackground
    visualEffect.autoresizingMask = [.width, .height]
    visualEffect.frame = flutterViewController.view.bounds
    flutterViewController.view.addSubview(visualEffect, positioned: .below, relativeTo: nil)
    flutterViewController.backgroundColor = .clear
    self.isOpaque = false
    self.backgroundColor = .clear

    // Helper to retrieve current macOS system accent color in ARGB hex format (#AARRGGBB)
    func getSystemAccentColor() -> String {
      if #available(macOS 10.14, *) {
        if let rgb = NSColor.controlAccentColor.usingColorSpace(.sRGB) {
          let r = Int(round(rgb.redComponent * 255.0))
          let g = Int(round(rgb.greenComponent * 255.0))
          let b = Int(round(rgb.blueComponent * 255.0))
          let a = Int(round(rgb.alphaComponent * 255.0))
          return String(format: "#%02X%02X%02X%02X", a, r, g, b)
        }
      }
      return "#FF007AFF"
    }

    // Platform channel to support in-UI window dragging and controls from Flutter
    let windowChannel = FlutterMethodChannel(
      name: "com.nexxserve.nexxpass/macos_window",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    self.windowChannelRef = windowChannel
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
        if MacOSBackgroundAndLoginManager.shared.isKeepInBackgroundEnabled() {
          self.hideToMenuBarBackground()
        } else {
          self.windowChannelRef?.invokeMethod("onMainWindowClosed", arguments: nil)
          self.close()
        }
        result(true)
      case "getSystemAccentColor":
        result(getSystemAccentColor())
      case "getSigningInfo":
        // Which certificate-only features this copy can offer: system
        // AutoFill and the Keychain-backed Touch ID unlock need a team
        // signature (docs/macos-no-devlicense.md). Debug keeps its own
        // Touch ID unlock that needs none.
        #if DEBUG
        let debugBuild = true
        #else
        let debugBuild = false
        #endif
        result([
          "teamSigned": FillPeer.ownTeamIdentifier() != nil,
          "debug": debugBuild,
        ])
      case "getLaunchAtLogin":
        result(MacOSBackgroundAndLoginManager.shared.isLaunchAtLoginEnabled())
      case "setLaunchAtLogin":
        let args = call.arguments as? [String: Any]
        let enabled = args?["enabled"] as? Bool ?? true
        let ok = MacOSBackgroundAndLoginManager.shared.setLaunchAtLogin(enabled: enabled)
        result(ok)
      case "getKeepInBackground":
        result(MacOSBackgroundAndLoginManager.shared.isKeepInBackgroundEnabled())
      case "setKeepInBackground":
        let args = call.arguments as? [String: Any]
        let enabled = args?["enabled"] as? Bool ?? true
        MacOSBackgroundAndLoginManager.shared.setKeepInBackground(enabled: enabled)
        result(true)
      case "getMenuBarEnabled":
        result(MacOSMenuBarAgent.shared.isEnabled)
      case "setMenuBarEnabled":
        let args = call.arguments as? [String: Any]
        let enabled = args?["enabled"] as? Bool ?? true
        MacOSMenuBarAgent.shared.setEnabled(enabled)
        result(true)
      case "openLoginItemsSettings":
        MacOSBackgroundAndLoginManager.shared.openSystemLoginItemsSettings()
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // Observe macOS system appearance & accent color changes in real time
    NotificationCenter.default.addObserver(
      forName: NSColor.systemColorsDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak windowChannel] _ in
      windowChannel?.invokeMethod("onSystemAccentColorChanged", arguments: ["color": getSystemAccentColor()])
    }
    NotificationCenter.default.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak windowChannel] _ in
      windowChannel?.invokeMethod("onSystemAccentColorChanged", arguments: ["color": getSystemAccentColor()])
    }

    // Observe macOS screen lock, sleep, and user session switch to auto-lock the vault
    let workspaceNC = NSWorkspace.shared.notificationCenter
    for sleepNotif in [
      NSWorkspace.willSleepNotification,
      NSWorkspace.screensDidSleepNotification,
      NSWorkspace.sessionDidResignActiveNotification
    ] {
      workspaceNC.addObserver(
        forName: sleepNotif,
        object: nil,
        queue: .main
      ) { [weak windowChannel] _ in
        windowChannel?.invokeMethod("onSystemScreenLocked", arguments: nil)
      }
    }
    // Observe system wake to restore background activity assertions and Menu Bar agent
    workspaceNC.addObserver(
      forName: NSWorkspace.didWakeNotification,
      object: nil,
      queue: .main
    ) { [weak windowChannel] _ in
      MacOSBackgroundAndLoginManager.shared.handleSystemDidWake()
      windowChannel?.invokeMethod("onSystemDidWake", arguments: nil)
    }
    DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name("com.apple.screenIsLocked"),
      object: nil,
      queue: .main
    ) { [weak windowChannel] _ in
      windowChannel?.invokeMethod("onSystemScreenLocked", arguments: nil)
    }

    // Register macOS native Platform channel (concealed clipboard, screen-capture protection, attachment save)
    MacOSPlatformChannelHandler.shared.register(
      messenger: flutterViewController.engine.binaryMessenger,
      window: self
    )

    // Register macOS native Autofill Host & Credential Provider channel
    MacOSAutofillHandler.shared.register(messenger: flutterViewController.engine.binaryMessenger)

    // Register macOS native Biometric (Touch ID) channel
    MacOSBiometricHandler.shared.register(messenger: flutterViewController.engine.binaryMessenger)

    // Register the device Secret Key store (Keychain)
    MacOSDeviceKeyHandler.shared.register(messenger: flutterViewController.engine.binaryMessenger)

    // Register the SSH agent channel (~/.nxp-ssh.sock; off until enabled)
    MacOSSshAgent.shared.register(messenger: flutterViewController.engine.binaryMessenger)
    MacOSCliAgent.shared.register(messenger: flutterViewController.engine.binaryMessenger)
    MacOSNxpInstaller.register(messenger: flutterViewController.engine.binaryMessenger)
    MacOSDeveloperSetup.register(messenger: flutterViewController.engine.binaryMessenger)

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()

    // If launched automatically at login (--launched-at-login or Login Item event),
    // start quietly in the macOS Menu Bar without popping the main window over the desktop.
    if MacOSBackgroundAndLoginManager.shared.wasLaunchedAtLogin {
      self.setIsVisible(false)
      self.orderOut(nil)
      DispatchQueue.main.async { [weak self] in
        self?.hideToMenuBarBackground()
      }
    }
  }
}
