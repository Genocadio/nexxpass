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

/// Native host channel handler for `com.nexxserve.nexxpass/platform` on macOS:
/// - Concealed & local-only clipboard (`org.nspasteboard.ConcealedType`, `.currentHostOnly`)
/// - Window screen-capture protection (`NSWindow.SharingType`)
/// - Sandboxed file export (`NSSavePanel`)
class MacOSPlatformChannelHandler {
  static let shared = MacOSPlatformChannelHandler()

  private let channelName = "com.nexxserve.nexxpass/platform"
  private weak var window: NSWindow?
  private var channel: FlutterMethodChannel?

  func register(messenger: FlutterBinaryMessenger, window: NSWindow) {
    self.window = window
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { [weak self] (call, result) in
      self?.handle(call: call, result: result)
    }
    BrowserExtensionManager.shared.startNativeMessagingBridge(channel: channel)
  }

  func requestMenuBarUnlock(
    mode: String,
    password: String? = nil,
    completion: @escaping (Bool, String?) -> Void
  ) {
    guard let channel = self.channel else {
      completion(false, "App channel is not ready.")
      return
    }
    var args: [String: Any] = ["mode": mode]
    if let password = password {
      args["password"] = password
    }
    channel.invokeMethod("onMenuBarUnlockRequest", arguments: args) { response in
      if let dict = response as? [String: Any] {
        let unlocked = (dict["unlocked"] as? Bool) ?? false
        let error = dict["error"] as? String
        completion(unlocked, error)
      } else {
        completion(false, "Unlock failed.")
      }
    }
  }

  private func handle(call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "setSecureFlag":
      let args = call.arguments as? [String: Any]
      let enabled = args?["enabled"] as? Bool ?? false
      window?.sharingType = enabled ? .none : .readOnly
      result(nil)

    case "setSensitiveClip":
      let args = call.arguments as? [String: Any]
      guard let text = args?["text"] as? String else {
        result(nil)
        return
      }
      let timeoutMs = args?["timeoutMs"] as? Int
      let autoClearSecs: TimeInterval? = timeoutMs != nil ? TimeInterval(timeoutMs!) / 1000.0 : nil
      if let localOnly = args?["localOnly"] as? Bool {
        UserDefaults.standard.set(localOnly, forKey: "nexxpass_local_only_clipboard")
      }
      let localOnly = (args?["localOnly"] as? Bool)
        ?? (UserDefaults.standard.object(forKey: "nexxpass_local_only_clipboard") as? Bool ?? true)
      copyConcealed(text: text, autoClearSeconds: autoClearSecs, localOnly: localOnly)
      result(nil)

    case "clearSensitiveClip":
      NSPasteboard.general.clearContents()
      result(nil)

    case "saveToDownloads":
      guard let args = call.arguments as? [String: Any],
            let filename = args["filename"] as? String else {
        result(nil)
        return
      }
      let bytesData: Data?
      if let typed = args["bytes"] as? FlutterStandardTypedData {
        bytesData = typed.data
      } else if let arr = args["bytes"] as? [UInt8] {
        bytesData = Data(arr)
      } else {
        bytesData = nil
      }
      guard let data = bytesData else {
        result(nil)
        return
      }

      let savePanel = NSSavePanel()
      savePanel.nameFieldStringValue = (filename as NSString).lastPathComponent
      savePanel.canCreateDirectories = true
      if let hostWindow = self.window {
        savePanel.beginSheetModal(for: hostWindow) { response in
          guard response == .OK, let targetURL = savePanel.url else {
            result(nil)
            return
          }
          do {
            try data.write(to: targetURL, options: [.atomic])
            result(targetURL.path)
          } catch {
            result(nil)
          }
        }
      } else {
        let response = savePanel.runModal()
        guard response == .OK, let targetURL = savePanel.url else {
          result(nil)
          return
        }
        do {
          try data.write(to: targetURL, options: [.atomic])
          result(targetURL.path)
        } catch {
          result(nil)
        }
      }

    case "registerCredentialExport", "importFromProvider":
      result(nil)

    case "setVaultUnlocked":
      let args = call.arguments as? [String: Any]
      let unlocked = args?["unlocked"] as? Bool ?? false
      MacOSMenuBarAgent.shared.setVaultUnlocked(unlocked)
      result(nil)

    case "setVaultExists":
      let args = call.arguments as? [String: Any]
      let exists = args?["exists"] as? Bool ?? false
      MacOSMenuBarAgent.shared.setVaultExists(exists)
      result(nil)

    case "showUnlockPrompt":
      DispatchQueue.main.async {
        let openedMenu = MacOSMenuBarAgent.shared.openPopoverForUnlock()
        if !openedMenu {
          MainFlutterWindow.shared?.showAndActivate()
        }
        result(["mode": openedMenu ? "menubar" : "window"])
      }

    case "quitApp":
      DispatchQueue.main.async {
        NSApp.terminate(nil)
      }
      result(true)

    // Vault notices (sync conflicts, sync errors, expiring cards) as macOS
    // notifications. One per notice id, so a repeat replaces the last one.
    // No vault data goes in: only the notice's own title and short line.
    case "postNotice":
      guard let args = call.arguments as? [String: Any],
            let id = args["id"] as? String,
            let title = args["title"] as? String else {
        result(false)
        return
      }
      let body = (args["body"] as? String) ?? ""
      let center = UNUserNotificationCenter.current()
      center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
        guard granted else {
          DispatchQueue.main.async { result(false) }
          return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.threadIdentifier = "nexxpass.notices"
        let request = UNNotificationRequest(
          identifier: "nexxpass.notice.\(id)", content: content, trigger: nil)
        center.add(request) { error in
          DispatchQueue.main.async { result(error == nil) }
        }
      }

    case "clearNotice":
      guard let args = call.arguments as? [String: Any],
            let id = args["id"] as? String else {
        result(false)
        return
      }
      let ids = ["nexxpass.notice.\(id)"]
      let center = UNUserNotificationCenter.current()
      center.removeDeliveredNotifications(withIdentifiers: ids)
      center.removePendingNotificationRequests(withIdentifiers: ids)
      result(true)

    case "performUninstallCleanup":
      let args = call.arguments as? [String: Any]
      let deleteVaultData = args?["deleteVaultData"] as? Bool ?? false
      let moveAppToTrash = args?["moveAppToTrash"] as? Bool ?? false
      let quitAfter = args?["quitAfter"] as? Bool ?? true
      DispatchQueue.main.async {
        MacOSBackgroundAndLoginManager.shared.performUninstallCleanup(
          deleteVaultData: deleteVaultData,
          moveAppToTrash: moveAppToTrash,
          quitAfter: quitAfter
        )
        result(true)
      }

    default:
      if !BrowserExtensionPlatformChannel.handle(call: call, result: result) {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private var clearTimer: Timer?

  /// Copies a secret to the macOS pasteboard marked concealed and optionally local-only (`.currentHostOnly`),
  /// optionally auto-clearing it after `autoClearSeconds` if the pasteboard has not changed.
  func copyConcealed(
    text: String,
    autoClearSeconds: TimeInterval? = 30.0,
    localOnly: Bool? = nil
  ) {
    clearTimer?.invalidate()
    let pasteboard = NSPasteboard.general
    let restrictToHost = localOnly
      ?? (UserDefaults.standard.object(forKey: "nexxpass_local_only_clipboard") as? Bool ?? true)
    if #available(macOS 10.15, *), restrictToHost {
      pasteboard.prepareForNewContents(with: [.currentHostOnly])
    } else {
      pasteboard.clearContents()
    }
    pasteboard.setString(text, forType: .string)
    let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    let autoGeneratedType = NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")
    pasteboard.setData(Data(), forType: concealedType)
    pasteboard.setData(Data(), forType: transientType)
    pasteboard.setData(Data(), forType: autoGeneratedType)

    let expectedChangeCount = pasteboard.changeCount
    if let delay = autoClearSeconds, delay > 0 {
      clearTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in
        if NSPasteboard.general.changeCount == expectedChangeCount {
          NSPasteboard.general.clearContents()
        }
      }
    }
  }
}

/// Native host channel handler for macOS AutoFill and Credential Provider integration.
class MacOSAutofillHandler {
  static let shared = MacOSAutofillHandler()

  static let appGroupIdentifier = "group.com.nexxserve.nexxpass"
  private let channelName = "com.nexxserve.nexxpass/autofill_host"
  private let ipcKeychainService = "com.nexxserve.nexxpass.autofill.ipc"
  private var channel: FlutterMethodChannel?
  private var ipcObserverRegistered = false

  func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    self.channel = channel

    channel.setMethodCallHandler { [weak self] (call, result) in
      self?.handle(call: call, result: result)
    }

    registerOnDemandIPCObserver()
    purgeLegacyPlaintextCache()
  }

  /// Resolves the shared App Group container directory (`group.com.nexxserve.nexxpass`)
  /// so the sandboxed host app and sandboxed Credential Provider extension share metadata.
  static func sharedContainerDirectory() -> URL? {
    let fileManager = FileManager.default
    if let groupURL = fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
      let dir = groupURL.appendingPathComponent("Library/Application Support/com.nexxserve.nexxpass", isDirectory: true)
      try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
      return dir
    }
    #if DEBUG
    if let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
      let dir = appSupport.appendingPathComponent("com.nexxserve.nexxpass", isDirectory: true)
      try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
      return dir
    }
    #endif
    return nil
  }

  /// Actively deletes any legacy `autofill_cache.json` files so plaintext credentials
  /// never remain on disk.
  private func purgeLegacyPlaintextCache() {
    let fileManager = FileManager.default
    if let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
      let legacyURL = appSupport
        .appendingPathComponent("com.nexxserve.nexxpass", isDirectory: true)
        .appendingPathComponent("autofill_cache.json")
      try? fileManager.removeItem(at: legacyURL)
    }
    if let sharedDir = Self.sharedContainerDirectory() {
      let sharedLegacyURL = sharedDir.appendingPathComponent("autofill_cache.json")
      try? fileManager.removeItem(at: sharedLegacyURL)
    }
  }

  // MARK: - Fill socket
  //
  // The Credential Provider extension asks for one secret at a time over a
  // Unix socket named `fill` in the App Group container. A frame is a 4-byte
  // little-endian length, then JSON. Before reading a byte the peer's code
  // signature is checked from the socket's audit token (FillPeer), so only our
  // own extension, inside this app, gets an answer; the extension checks the
  // same of us. Replies are {"value": "..."} or {"error": "..."}.

  static let fillSocketName = "fill"
  private static let maxFillRequest = 64 * 1024
  private let fillQueue = DispatchQueue(label: "com.nexxserve.nexxpass.autofill.fill", qos: .userInitiated)
  private var fillListenFd: Int32 = -1

  typealias FillReply = ([String: Any]) -> Void

  static var credentialProviderURL: URL? {
    Bundle.main.builtInPlugInsURL?.appendingPathComponent("NexxPassCredentialProvider.appex")
  }

  private func registerOnDemandIPCObserver() {
    guard !ipcObserverRegistered else { return }
    ipcObserverRegistered = true
    removeLegacyIPCKeys()
    startFillSocket()
  }

  private func startFillSocket() {
    guard let container = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier
    ) else {
      NSLog("[NexxPass] fill socket: no App Group container")
      return
    }
    let path = container.appendingPathComponent(Self.fillSocketName).path

    fillQueue.async { [weak self] in
      guard let self = self else { return }
      unlink(path)
      let fd = socket(AF_UNIX, SOCK_STREAM, 0)
      guard fd >= 0 else { return }

      var addr = sockaddr_un()
      addr.sun_family = sa_family_t(AF_UNIX)
      let pathBytes = Array(path.utf8CString)
      guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
        NSLog("[NexxPass] fill socket: path too long")
        close(fd)
        return
      }
      withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        raw.baseAddress?.copyMemory(from: pathBytes, byteCount: pathBytes.count)
      }
      let bound = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
      guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 8) == 0 else {
        NSLog("[NexxPass] fill socket: bind/listen failed (\(errno))")
        close(fd)
        return
      }
      self.fillListenFd = fd

      while self.fillListenFd >= 0 {
        let client = accept(fd, nil, nil)
        if client < 0 {
          if errno == EINTR { continue }
          break
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
          self?.serveFillClient(client)
        }
      }
    }
  }

  private func serveFillClient(_ fd: Int32) {
    var noSigPipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    var tv = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

    guard let appex = Self.credentialProviderURL,
          let appexId = Bundle(url: appex)?.bundleIdentifier,
          FillPeer.check(fd, bundleURL: appex, identifier: appexId)
    else {
      NSLog("[NexxPass] fill socket: refused a peer that is not our extension")
      close(fd)
      return
    }
    guard let header = Self.readExactly(fd, 4) else {
      close(fd)
      return
    }
    let size = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
    guard size > 0, size <= Self.maxFillRequest,
          let body = Self.readExactly(fd, size),
          let request = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    else {
      close(fd)
      return
    }

    // Answers once, whichever path finishes; the socket closes after.
    let lock = NSLock()
    var answered = false
    let reply: FillReply = { response in
      lock.lock()
      if answered {
        lock.unlock()
        return
      }
      answered = true
      lock.unlock()
      DispatchQueue.global(qos: .userInitiated).async {
        if var data = try? JSONSerialization.data(withJSONObject: response) {
          var length = UInt32(data.count).littleEndian
          _ = Self.writeAll(fd, Data(bytes: &length, count: 4) + data)
          data.resetBytes(in: 0..<data.count)
        }
        close(fd)
      }
    }

    DispatchQueue.main.async { [weak self] in
      guard let self = self else {
        reply(["error": "unavailable"])
        return
      }
      self.dispatchFillRequest(request, reply: reply)
    }
  }

  private func dispatchFillRequest(_ request: [String: Any], reply: @escaping FillReply) {
    let action = (request["action"] as? String) ?? "resolve_password"
    switch action {
    case "register_passkey":
      handlePasskeyRegistrationRequest(
        reply: reply,
        rpId: (request["rpId"] as? String) ?? "",
        userName: (request["userName"] as? String) ?? "",
        userHandleB64u: (request["userHandleB64u"] as? String) ?? "",
        clientDataHashB64u: (request["clientDataHashB64u"] as? String) ?? "",
        recordUuid: request["recordUuid"] as? String
      )
    case "authenticate_passkey":
      handlePasskeyAssertionRequest(
        reply: reply,
        rpId: (request["rpId"] as? String) ?? "",
        credentialIdB64u: (request["credentialIdB64u"] as? String) ?? "",
        clientDataHashB64u: (request["clientDataHashB64u"] as? String) ?? ""
      )
    case "resolve_password":
      guard let uuid = request["uuid"] as? String, !uuid.isEmpty else {
        reply(["error": "bad_request"])
        return
      }
      handleOnDemandCredentialRequest(reply: reply, uuid: uuid)
    default:
      reply(["error": "bad_request"])
    }
  }

  private static func readExactly(_ fd: Int32, _ count: Int) -> Data? {
    var data = Data(count: count)
    var got = 0
    let ok = data.withUnsafeMutableBytes { buf -> Bool in
      while got < count {
        let n = read(fd, buf.baseAddress! + got, count - got)
        if n <= 0 { return false }
        got += n
      }
      return true
    }
    return ok ? data : nil
  }

  private static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { buf in
      var sent = 0
      while sent < buf.count {
        let n = write(fd, buf.baseAddress! + sent, buf.count - sent)
        if n <= 0 { return false }
        sent += n
      }
      return true
    }
  }

  /// Per-request keys the old notification channel left in the keychain.
  private func removeLegacyIPCKeys() {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: ipcKeychainService,
    ]
    SecItemDelete(query as CFDictionary)
  }

  private var fillEnabled: Bool {
    UserDefaults.standard.object(forKey: "nexxpass_autofill_enabled") as? Bool ?? true
  }

  private func handleOnDemandCredentialRequest(reply: @escaping FillReply, uuid: String) {
    guard fillEnabled, let channel = self.channel else {
      reply(["error": "locked_or_disabled"])
      return
    }
    channel.invokeMethod("resolveCredentialPassword", arguments: ["uuid": uuid]) { response in
      guard let password = response as? String, !password.isEmpty else {
        reply(["error": "vault_locked_or_not_found"])
        return
      }
      reply(["value": password])
    }
  }

  private func handlePasskeyRegistrationRequest(
    reply: @escaping FillReply,
    rpId: String,
    userName: String,
    userHandleB64u: String,
    clientDataHashB64u: String,
    recordUuid: String?
  ) {
    guard fillEnabled, let channel = self.channel else {
      reply(["error": "locked_or_disabled"])
      return
    }
    var args: [String: Any] = [
      "rpId": rpId,
      "userName": userName,
      "userHandleB64u": userHandleB64u,
      "clientDataHashB64u": clientDataHashB64u
    ]
    if let recordUuid = recordUuid, !recordUuid.isEmpty {
      args["recordUuid"] = recordUuid
    }
    channel.invokeMethod("registerPasskeyFromExtension", arguments: args) { response in
      guard let json = response as? String, !json.isEmpty else {
        reply(["error": "passkey_registration_failed"])
        return
      }
      reply(["value": json])
    }
  }

  private func handlePasskeyAssertionRequest(
    reply: @escaping FillReply,
    rpId: String,
    credentialIdB64u: String,
    clientDataHashB64u: String
  ) {
    guard fillEnabled, let channel = self.channel else {
      reply(["error": "locked_or_disabled"])
      return
    }
    let args: [String: Any] = [
      "rpId": rpId,
      "credentialIdB64u": credentialIdB64u,
      "clientDataHashB64u": clientDataHashB64u
    ]
    channel.invokeMethod("authenticatePasskeyFromExtension", arguments: args) { response in
      guard let json = response as? String, !json.isEmpty else {
        reply(["error": "passkey_assertion_failed"])
        return
      }
      reply(["value": json])
    }
  }

  private func handle(call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "isActive":
      // On macOS, NexxPass AutoFill is enabled by default
      result(true)

    case "isFillEnabled":
      let enabled = UserDefaults.standard.object(forKey: "nexxpass_autofill_enabled") as? Bool ?? true
      result(enabled)

    case "setFillEnabled":
      let args = call.arguments as? [String: Any]
      let enabled = args?["enabled"] as? Bool ?? true
      UserDefaults.standard.set(enabled, forKey: "nexxpass_autofill_enabled")
      result(nil)

    case "isInlineSuggestions":
      result(true)

    case "setInlineSuggestions":
      result(nil)

    case "openSettings":
      if let url = URL(string: "x-apple.systempreferences:com.apple.Passwords") {
        NSWorkspace.shared.open(url)
      }
      result(nil)

    case "syncCredentialIdentities":
      guard let args = call.arguments as? [String: Any],
            let records = args["records"] as? [[String: Any]] else {
        result(false)
        return
      }
      syncToSystem(records: records)
      result(true)

    case "drainPendingSaves":
      result([String]())

    case "addPendingSave":
      result(nil)

    case "isAutofillUnlock":
      result(false)

    case "shouldSuppressAutoLock":
      result(false)

    case "finishAutofillUnlock":
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// On-demand single-record password resolution for the in-process Menu Bar Quick-Access Agent.
  func resolvePasswordForMenuBar(uuid: String, completion: @escaping (String?) -> Void) {
    guard let channel = self.channel else {
      completion(nil)
      return
    }
    channel.invokeMethod("resolveCredentialPassword", arguments: ["uuid": uuid]) { response in
      completion(response as? String)
    }
  }

  /// On-demand single-record TOTP resolution for the in-process Menu Bar Quick-Access Agent.
  func resolveTotpForMenuBar(uuid: String, completion: @escaping (String?) -> Void) {
    guard let channel = self.channel else {
      completion(nil)
      return
    }
    channel.invokeMethod("resolveCredentialTotp", arguments: ["uuid": uuid]) { response in
      completion(response as? String)
    }
  }

  /// Batch TOTP resolution for live countdown display in the Menu Bar Quick-Access Agent.
  func resolveMenuBarTotps(uuids: [String], completion: @escaping ([String: [String: Any]]?) -> Void) {
    guard !uuids.isEmpty, let channel = self.channel else {
      completion(nil)
      return
    }
    channel.invokeMethod("resolveMenuBarTotps", arguments: ["uuids": uuids]) { response in
      completion(response as? [String: [String: Any]])
    }
  }

  /// Creates a new vault record directly from the macOS Menu Bar popover.
  func createRecordFromMenuBar(_ payload: [String: Any], completion: @escaping (Bool, String?) -> Void) {
    guard let channel = self.channel else {
      completion(false, "App bridge unavailable")
      return
    }
    channel.invokeMethod("createRecordFromMenuBar", arguments: payload) { response in
      if let map = response as? [String: Any] {
        let ok = (map["ok"] as? Bool) ?? false
        let err = map["error"] as? String
        completion(ok, err)
      } else {
        completion(false, "Failed to save entry")
      }
    }
  }

  private static func decodeBase64Url(_ str: String) -> Data? {
    var b64 = str
      .replacingOccurrences(of: "-", with: "+")
      .replacingOccurrences(of: "_", with: "/")
    let rem = b64.count % 4
    if rem > 0 {
      b64.append(String(repeating: "=", count: 4 - rem))
    }
    return Data(base64Encoded: b64)
  }

  private func syncToSystem(records: [[String: Any]]) {
    purgeLegacyPlaintextCache()

    // 1. Sanitize to non-sensitive identity metadata only (NEVER store passwords or private keys on disk)
    let sanitizedIdentities: [[String: Any]] = records.compactMap { r in
      guard let uuid = r["uuid"] as? String, !uuid.isEmpty,
            let username = r["username"] as? String, !username.isEmpty else {
        return nil
      }
      let domain = ((r["domain"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !domain.isEmpty else { return nil }
      let title = (r["title"] as? String) ?? domain
      let favorite = (r["favorite"] as? Bool) ?? false
      let hasTotp = (r["hasTotp"] as? Bool) ?? false
      let isPasskey = (r["isPasskey"] as? Bool) ?? false
      var entry: [String: Any] = [
        "uuid": uuid,
        "title": title,
        "username": username,
        "domain": domain,
        "favorite": favorite,
        "hasTotp": hasTotp,
        "isPasskey": isPasskey
      ]
      if let credId = r["credentialId"] as? String, !credId.isEmpty {
        entry["credentialId"] = credId
      }
      if let rpId = r["rpId"] as? String, !rpId.isEmpty {
        entry["rpId"] = rpId
      }
      if let userHandleB64u = r["userHandleB64u"] as? String, !userHandleB64u.isEmpty {
        entry["userHandleB64u"] = userHandleB64u
      }
      return entry
    }

    // Update the in-memory Menu Bar Quick-Access Agent (logins, authenticators, passkeys, cards)
    let menuBarItems: [[String: Any]] = records.compactMap { r in
      guard let uuid = r["uuid"] as? String, !uuid.isEmpty else { return nil }
      let recordType = (r["recordType"] as? String) ?? (((r["isPasskey"] as? Bool) ?? false) ? "passkey" : "login")
      let isMenuType = recordType == "login" || recordType == "authenticator" || recordType == "passkey" || recordType == "card"
      guard isMenuType else { return nil }
      let username = (r["username"] as? String) ?? ""
      let domain = ((r["domain"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let title = ((r["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let displayTitle = !title.isEmpty ? title : (!domain.isEmpty ? domain : "Entry")
      return [
        "uuid": uuid,
        "title": displayTitle,
        "username": username,
        "domain": domain,
        "favorite": (r["favorite"] as? Bool) ?? false,
        "hasTotp": (r["hasTotp"] as? Bool) ?? (recordType == "authenticator"),
        "hasPasskey": (r["hasPasskey"] as? Bool) ?? (recordType == "passkey"),
        "recordType": recordType,
        "cardBrand": (r["cardBrand"] as? String) ?? ""
      ]
    }
    MacOSMenuBarAgent.shared.updateItems(menuBarItems)

    if let sharedDir = Self.sharedContainerDirectory() {
      let identitiesURL = sharedDir.appendingPathComponent("autofill_identities.json")
      let payload: [String: Any] = ["identities": sanitizedIdentities]
      if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted]) {
        try? data.write(to: identitiesURL, options: [.atomic])
      }
    }

    // 2. Register non-sensitive password & passkey identities with ASCredentialIdentityStore if enabled by OS
    ASCredentialIdentityStore.shared.getState { state in
      guard state.isEnabled else { return }

      if #available(macOS 14.0, *) {
        var mixedIdentities: [any ASCredentialIdentity] = []
        for r in sanitizedIdentities {
          guard let uuid = r["uuid"] as? String,
                let username = r["username"] as? String,
                let domain = r["domain"] as? String else { continue }
          let isPasskey = (r["isPasskey"] as? Bool) ?? false
          if isPasskey,
             let credIdB64u = r["credentialId"] as? String,
             let credIdData = Self.decodeBase64Url(credIdB64u) {
            let rpId = (r["rpId"] as? String) ?? domain
            let handleData = (r["userHandleB64u"] as? String).flatMap { Self.decodeBase64Url($0) }
              ?? Data(username.utf8)
            let pkIdentity = ASPasskeyCredentialIdentity(
              relyingPartyIdentifier: rpId,
              userName: username,
              credentialID: credIdData,
              userHandle: handleData,
              recordIdentifier: uuid
            )
            if let favorite = r["favorite"] as? Bool, favorite {
              pkIdentity.rank = 10
            }
            mixedIdentities.append(pkIdentity)
          } else {
            let serviceID = ASCredentialServiceIdentifier(identifier: domain, type: .domain)
            let pwIdentity = ASPasswordCredentialIdentity(
              serviceIdentifier: serviceID,
              user: username,
              recordIdentifier: uuid
            )
            if let favorite = r["favorite"] as? Bool, favorite {
              pwIdentity.rank = 10
            }
            mixedIdentities.append(pwIdentity)
          }
        }
        ASCredentialIdentityStore.shared.replaceCredentialIdentities(mixedIdentities) { _, _ in }
      } else {
        var pwIdentities: [ASPasswordCredentialIdentity] = []
        for r in sanitizedIdentities {
          if (r["isPasskey"] as? Bool) == true { continue }
          guard let uuid = r["uuid"] as? String,
                let username = r["username"] as? String,
                let domain = r["domain"] as? String else { continue }
          let serviceID = ASCredentialServiceIdentifier(identifier: domain, type: .domain)
          let identity = ASPasswordCredentialIdentity(
            serviceIdentifier: serviceID,
            user: username,
            recordIdentifier: uuid
          )
          if let favorite = r["favorite"] as? Bool, favorite {
            identity.rank = 10
          }
          pwIdentities.append(identity)
        }
        ASCredentialIdentityStore.shared.replaceCredentialIdentities(with: pwIdentities) { _, _ in }
      }
    }
  }
}

/// Native host channel handler for macOS Biometric (Touch ID) authentication & key sealing.
class MacOSBiometricHandler {
  static let shared = MacOSBiometricHandler()

  private let channelName = "com.nexxserve.nexxpass/biometric"
  private let keychainService = "com.nexxserve.nexxpass.biometric"
  private let keychainAccount = "biometric_key"
  private let userDefaultsKey = "nexxpass_biometric_key_data"
  private var channel: FlutterMethodChannel?

  func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    self.channel = channel

    channel.setMethodCallHandler { [weak self] (call, result) in
      self?.handle(call: call, result: result)
    }

    #if DEBUG
    // Purge any legacy file-based login.keychain-db item left over from older ad-hoc builds
    // so macOS never prompts for the "login" keychain password on startup.
    let legacyDelete: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: keychainAccount
    ]
    SecItemDelete(legacyDelete as CFDictionary)
    #endif
  }

  private func handle(call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "isAvailable":
      result(isBiometricAvailable())

    case "isEnrolled":
      result(isEnrolled())

    case "enroll":
      guard let args = call.arguments as? [String: Any],
            let secretData = extractData(args["secret"]) else {
        result(FlutterError(code: "denied", message: "Missing secret for biometric enrollment", details: nil))
        return
      }
      let allowDeviceCredential = args["allowDeviceCredential"] as? Bool ?? false
      enroll(secretData: secretData, allowDeviceCredential: allowDeviceCredential, result: result)

    case "unlock":
      guard let args = call.arguments as? [String: Any],
            let ivData = extractData(args["iv"]),
            let wrappedSecretData = extractData(args["wrappedSecret"]) else {
        result(FlutterError(code: "denied", message: "Missing ciphertext or IV for biometric unlock", details: nil))
        return
      }
      unlock(ivData: ivData, wrappedSecretData: wrappedSecretData, result: result)

    case "verify":
      verify(result: result)

    case "destroy":
      destroy()
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func extractData(_ val: Any?) -> Data? {
    if let typedData = val as? FlutterStandardTypedData {
      return typedData.data
    } else if let data = val as? Data {
      return data
    } else if let array = val as? [UInt8] {
      return Data(array)
    }
    return nil
  }

  var canUseTouchID: Bool {
    return isBiometricAvailable() && isEnrolled()
  }

  private func isBiometricAvailable() -> Bool {
    let context = LAContext()
    var error: NSError?
    let canBiometric = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    if canBiometric {
      return true
    }
    let canPasscode = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    return canPasscode
  }

  private func isEnrolled() -> Bool {
    #if DEBUG
    return UserDefaults.standard.data(forKey: userDefaultsKey) != nil
    #else
    // Use the modern iOS-style Data Protection Keychain (kSecUseDataProtectionKeychain: true)
    // and check metadata attributes only (never kSecReturnData) so macOS never shows a
    // legacy "login" keychain password prompt.
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: keychainAccount,
      kSecUseDataProtectionKeychain as String: true,
      kSecReturnAttributes as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
      kSecUseAuthenticationUI as String: kSecUseAuthenticationUISkip
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    return status == errSecSuccess || status == errSecInteractionNotAllowed
    #endif
  }

  private func getEvaluationPolicy(allowDeviceCredential: Bool) -> LAPolicy {
    let context = LAContext()
    var error: NSError?
    let hasBiometrics = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    if hasBiometrics && !allowDeviceCredential {
      return .deviceOwnerAuthenticationWithBiometrics
    }
    return .deviceOwnerAuthentication
  }

  private func enroll(secretData: Data, allowDeviceCredential: Bool, result: @escaping FlutterResult) {
    let context = LAContext()
    let policy = getEvaluationPolicy(allowDeviceCredential: allowDeviceCredential)
    let promptReason = "Enable Touch ID to unlock your NexxPass vault"

    context.evaluatePolicy(policy, localizedReason: promptReason) { [weak self] (success, error) in
      guard let self = self else { return }
      DispatchQueue.main.async {
        if !success {
          if let laError = error as? LAError {
            switch laError.code {
            case .userCancel, .appCancel, .systemCancel:
              result(FlutterError(code: "cancelled", message: "User cancelled biometric enrollment", details: nil))
            case .biometryLockout:
              result(FlutterError(code: "lockout", message: "Touch ID is locked. Enter password.", details: nil))
            case .biometryNotAvailable, .biometryNotEnrolled:
              result(FlutterError(code: "not_available", message: "Touch ID not available", details: nil))
            default:
              result(FlutterError(code: "denied", message: laError.localizedDescription, details: nil))
            }
          } else {
            result(FlutterError(code: "denied", message: error?.localizedDescription ?? "Authentication failed", details: nil))
          }
          return
        }

        // Generate fresh AES-GCM 256-bit key
        let key = SymmetricKey(size: .bits256)
        let keyData = key.withUnsafeBytes { Data($0) }

        do {
          let nonce = AES.GCM.Nonce()
          let sealedBox = try AES.GCM.seal(secretData, using: key, nonce: nonce)
          let iv = Data(sealedBox.nonce)
          let wrappedSecret = sealedBox.ciphertext + sealedBox.tag

          // Store key securely in Keychain (fail closed in Release if Keychain write fails)
          guard self.saveKeyData(keyData, allowDeviceCredential: allowDeviceCredential, context: context) else {
            result(FlutterError(code: "keychain_error", message: "Could not securely store biometric key in Keychain.", details: nil))
            return
          }

          let response: [String: Any] = [
            "keyAlias": "macos_touch_id_key",
            "iv": FlutterStandardTypedData(bytes: iv),
            "wrappedSecret": FlutterStandardTypedData(bytes: wrappedSecret),
            "backing": "secure_enclave",
            "enrolledAt": Int(Date().timeIntervalSince1970 * 1000)
          ]
          result(response)
        } catch {
          result(FlutterError(code: "denied", message: "Failed to seal biometric secret: \(error.localizedDescription)", details: nil))
        }
      }
    }
  }

  private func unlock(ivData: Data, wrappedSecretData: Data, result: @escaping FlutterResult) {
    let context = LAContext()
    let policy = getEvaluationPolicy(allowDeviceCredential: true)
    let promptReason = "Unlock NexxPass vault with Touch ID"
    let wasMainWindowVisible = MainFlutterWindow.shared?.isVisible ?? false
    MacOSMenuBarAgent.shared.setBiometricUnlockInProgress(true)

    context.evaluatePolicy(policy, localizedReason: promptReason) { [weak self] (success, error) in
      guard let self = self else { return }
      DispatchQueue.main.async {
        MacOSMenuBarAgent.shared.setBiometricUnlockInProgress(false)
        if !wasMainWindowVisible, MainFlutterWindow.shared?.isVisible == true {
          MainFlutterWindow.shared?.orderOut(nil)
        }
        if !success {
          if let laError = error as? LAError {
            switch laError.code {
            case .userCancel, .appCancel, .systemCancel:
              result(FlutterError(code: "cancelled", message: "Touch ID unlock cancelled", details: nil))
            case .biometryLockout:
              result(FlutterError(code: "lockout", message: "Touch ID is locked. Enter password.", details: nil))
            case .biometryNotAvailable, .biometryNotEnrolled:
              result(FlutterError(code: "not_available", message: "Touch ID not available", details: nil))
            default:
              result(FlutterError(code: "denied", message: laError.localizedDescription, details: nil))
            }
          } else {
            result(FlutterError(code: "denied", message: error?.localizedDescription ?? "Authentication failed", details: nil))
          }
          return
        }

        guard let keyData = self.loadKeyData(context: context) else {
          result(FlutterError(code: "invalidated", message: "No biometric key found in Keychain. Please use master password.", details: nil))
          return
        }

        // Authenticated! Decrypt secret using AES-GCM
        do {
          let nonce = try AES.GCM.Nonce(data: ivData)
          guard wrappedSecretData.count > 16 else {
            result(FlutterError(code: "denied", message: "Invalid ciphertext length", details: nil))
            return
          }
          let ciphertext = wrappedSecretData.prefix(wrappedSecretData.count - 16)
          let tag = wrappedSecretData.suffix(16)
          let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
          let key = SymmetricKey(data: keyData)
          let decryptedSecret = try AES.GCM.open(box, using: key)

          result(FlutterStandardTypedData(bytes: decryptedSecret))
        } catch {
          result(FlutterError(code: "denied", message: "Failed to decrypt biometric secret: \(error.localizedDescription)", details: nil))
        }
      }
    }
  }

  private func verify(result: @escaping FlutterResult) {
    let context = LAContext()
    let policy = getEvaluationPolicy(allowDeviceCredential: true)
    let promptReason = "Verify your identity"

    context.evaluatePolicy(policy, localizedReason: promptReason) { (success, error) in
      DispatchQueue.main.async {
        if success {
          result(true)
        } else if let laError = error as? LAError, laError.code == .userCancel {
          result(false)
        } else {
          result(false)
        }
      }
    }
  }

  @discardableResult
  private func saveKeyData(_ keyData: Data, allowDeviceCredential: Bool, context: LAContext) -> Bool {
    // 1. Delete existing Keychain item if any
    let deleteQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: keychainAccount
    ]
    SecItemDelete(deleteQuery as CFDictionary)
    UserDefaults.standard.removeObject(forKey: userDefaultsKey)

    #if DEBUG
    // In ad-hoc signed Debug builds (CODE_SIGN_IDENTITY = "-"), every rebuild changes
    // the binary's CDHash signature, which causes legacy macOS Keychain ACLs to prompt
    // for the "login" keychain password on subsequent runs. Keep the key in UserDefaults
    // during Debug builds (gated by LAContext Touch ID evaluation in unlock()) and use
    // Keychain in Release builds.
    UserDefaults.standard.set(keyData, forKey: userDefaultsKey)
    return true
    #else
    // 2. Try saving with SecAccessControl
    var accessControlError: Unmanaged<CFError>?
    var flags: SecAccessControlCreateFlags = [.biometryCurrentSet]
    if allowDeviceCredential {
      flags = [.biometryCurrentSet, .or, .devicePasscode]
    }
    var accessControl = SecAccessControlCreateWithFlags(
      kCFAllocatorDefault,
      kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      flags,
      &accessControlError
    )
    if accessControl == nil {
      accessControl = SecAccessControlCreateWithFlags(
        kCFAllocatorDefault,
        kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        [.userPresence],
        &accessControlError
      )
    }

    var addQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: keychainAccount,
      kSecUseDataProtectionKeychain as String: true,
      kSecValueData as String: keyData
    ]
    addQuery[kSecUseAuthenticationContext as String] = context

    // Fail closed: the key is stored only behind Touch ID / user presence.
    // Never retry without the access control — that would leave a key any
    // process running as the user could read without authenticating.
    guard let ac = accessControl else {
      NSLog("[Biometric] Could not create keychain access control; enrollment refused")
      return false
    }
    addQuery[kSecAttrAccessControl as String] = ac
    let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
    if addStatus != errSecSuccess {
      NSLog("[Biometric] Keychain write refused (OSStatus \(addStatus)); enrollment refused")
      return false
    }
    return true
    #endif
  }

  private func loadKeyData(context: LAContext? = nil) -> Data? {
    #if DEBUG
    return UserDefaults.standard.data(forKey: userDefaultsKey)
    #else
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: keychainAccount,
      kSecUseDataProtectionKeychain as String: true,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne
    ]
    if let context = context {
      query[kSecUseAuthenticationContext as String] = context
    }
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecSuccess, let data = item as? Data {
      return data
    }
    UserDefaults.standard.removeObject(forKey: userDefaultsKey)
    return nil
    #endif
  }

  private func destroy() {
    let deleteLegacyQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: keychainAccount
    ]
    SecItemDelete(deleteLegacyQuery as CFDictionary)
    let deleteDataProtectionQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: keychainAccount,
      kSecUseDataProtectionKeychain as String: true
    ]
    SecItemDelete(deleteDataProtectionQuery as CFDictionary)
    UserDefaults.standard.removeObject(forKey: userDefaultsKey)
  }
}

// MARK: - macOS Menu Bar Quick-Access Agent (NSStatusItem + NSPopover)

struct MenuBarCredentialItem {
  let uuid: String
  let title: String
  let username: String
  let domain: String
  let favorite: Bool
  let hasTotp: Bool
  let hasPasskey: Bool
  let recordType: String
  let cardBrand: String
}

class MacOSMenuBarAgent: NSObject {
  static let shared = MacOSMenuBarAgent()

  private let menuBarEnabledDefaultsKey = "nexxpass_menu_bar_enabled"
  private var statusItem: NSStatusItem?
  private let popover = NSPopover()
  private let quickAccessVC = MacOSQuickAccessViewController()
  private(set) var items: [MenuBarCredentialItem] = []
  private(set) var isUnlocked: Bool = false
  private(set) var hasVault: Bool = false
  private(set) var isBiometricUnlockInProgress: Bool = false

  var isEnabled: Bool {
    if let explicit = UserDefaults.standard.object(forKey: menuBarEnabledDefaultsKey) as? Bool {
      return explicit
    }
    return true
  }

  func setEnabled(_ enabled: Bool) {
    UserDefaults.standard.set(enabled, forKey: menuBarEnabledDefaultsKey)
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      if enabled {
        self.setupStatusItem()
      } else {
        self.removeStatusItem()
      }
      MainFlutterWindow.shared?.notifyMenuBarEnabledChanged(enabled)
    }
  }

  func setupStatusItem() {
    guard isEnabled, hasVault else { return }
    guard statusItem == nil else { return }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    if let button = item.button {
      button.imagePosition = .imageOnly
      button.toolTip = "NexxPass Quick Access (⇧⌘K)"
      button.target = self
      button.action = #selector(togglePopover(_:))
    }
    self.statusItem = item
    updateStatusIcon()

    popover.contentSize = NSSize(width: 360, height: 460)
    popover.behavior = .transient
    popover.animates = true
    popover.contentViewController = quickAccessVC
  }

  func updateStatusIcon() {
    DispatchQueue.main.async { [weak self] in
      guard let self = self, let button = self.statusItem?.button else { return }
      if let icon = Self.makeCircularAppIcon(size: 18, isLocked: !self.isUnlocked) {
        button.image = icon
        button.title = ""
      } else {
        button.title = "NP"
      }
      button.appearsDisabled = false
      button.toolTip = self.isUnlocked
        ? "NexxPass Quick Access (Unlocked)"
        : "NexxPass Quick Access (Locked)"
    }
  }

  static func makeCircularAppIcon(size: CGFloat, isLocked: Bool = false) -> NSImage? {
    guard let baseIcon = NSImage(named: "AppIcon") ?? NSApp.applicationIconImage else {
      return nil
    }
    let outImage = NSImage(size: NSSize(width: size, height: size))
    outImage.lockFocus()
    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    let path = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))

    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    NSColor(srgbRed: 0.067, green: 0.067, blue: 0.078, alpha: 1.0).setFill()
    path.fill()
    // Scale past macOS AppIcon transparent padding so the artwork fills the circle without a square outline
    let bleed = size * 0.18
    let drawRect = rect.insetBy(dx: -bleed, dy: -bleed)
    baseIcon.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
    NSGraphicsContext.restoreGraphicsState()

    NSColor.labelColor.withAlphaComponent(0.35).setStroke()
    path.lineWidth = 0.75
    path.stroke()

    if isLocked {
      let dotSize: CGFloat = 6.0
      let dotRect = NSRect(x: size - dotSize, y: size - dotSize, width: dotSize, height: dotSize)
      let bgRing = NSBezierPath(ovalIn: dotRect.insetBy(dx: -0.75, dy: -0.75))
      NSColor.windowBackgroundColor.setFill()
      bgRing.fill()
      let dotPath = NSBezierPath(ovalIn: dotRect)
      NSColor.systemRed.setFill()
      dotPath.fill()
    }

    outImage.unlockFocus()
    outImage.isTemplate = false
    return outImage
  }

  func setVaultExists(_ exists: Bool) {
    self.hasVault = exists
    if !exists {
      self.isUnlocked = false
      self.items = []
      DispatchQueue.main.async { [weak self] in
        self?.removeStatusItem()
      }
      return
    }
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      if self.isEnabled {
        self.setupStatusItem()
      }
      self.updateStatusIcon()
      self.quickAccessVC.reloadState()
    }
  }

  func setVaultUnlocked(_ unlocked: Bool) {
    self.isUnlocked = unlocked
    if unlocked {
      self.hasVault = true
    } else {
      self.items = []
    }
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      if self.hasVault && self.isEnabled {
        self.setupStatusItem()
      }
      self.updateStatusIcon()
      self.quickAccessVC.reloadState()
    }
  }

  func updateItems(_ rawRecords: [[String: Any]]) {
    let parsed: [MenuBarCredentialItem] = rawRecords.compactMap { r in
      guard let uuid = r["uuid"] as? String, !uuid.isEmpty else { return nil }
      let username = (r["username"] as? String) ?? ""
      let domain = (r["domain"] as? String) ?? ""
      let title = (r["title"] as? String) ?? (domain.isEmpty ? "Login" : domain)
      let favorite = (r["favorite"] as? Bool) ?? false
      let hasTotp = (r["hasTotp"] as? Bool) ?? false
      let hasPasskey = (r["hasPasskey"] as? Bool) ?? false
      let recordType = (r["recordType"] as? String) ?? "login"
      let cardBrand = (r["cardBrand"] as? String) ?? ""
      return MenuBarCredentialItem(
        uuid: uuid,
        title: title,
        username: username,
        domain: domain,
        favorite: favorite,
        hasTotp: hasTotp,
        hasPasskey: hasPasskey,
        recordType: recordType,
        cardBrand: cardBrand
      )
    }
    self.items = parsed.sorted { a, b in
      if a.favorite != b.favorite { return a.favorite && !b.favorite }
      return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
    }
    if !rawRecords.isEmpty {
      self.isUnlocked = true
    }
    updateStatusIcon()
    DispatchQueue.main.async { [weak self] in
      self?.quickAccessVC.reloadState()
    }
  }

  @discardableResult
  func openPopoverForUnlock() -> Bool {
    guard let button = statusItem?.button else {
      return false
    }
    quickAccessVC.collapseGeneratorIfNeeded()
    quickAccessVC.reloadState()
    if !popover.isShown {
      popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }
    if MainFlutterWindow.shared?.isVisible == true {
      NSApp.activate(ignoringOtherApps: true)
    } else {
      popover.contentViewController?.view.window?.makeKeyAndOrderFront(nil)
    }
    quickAccessVC.focusPasswordField()
    return true
  }

  @objc func togglePopover(_ sender: Any?) {
    if popover.isShown {
      popover.performClose(sender)
    } else if let button = statusItem?.button {
      quickAccessVC.collapseGeneratorIfNeeded()
      quickAccessVC.reloadState()
      popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
      if MainFlutterWindow.shared?.isVisible == true {
        NSApp.activate(ignoringOtherApps: true)
      } else {
        popover.contentViewController?.view.window?.makeKeyAndOrderFront(nil)
      }
    }
  }

  func setBiometricUnlockInProgress(_ inProgress: Bool) {
    isBiometricUnlockInProgress = inProgress
    popover.behavior = inProgress ? .applicationDefined : .transient
  }

  func closePopover() {
    if popover.isShown {
      popover.performClose(nil)
    }
  }

  func setPopoverHeight(_ height: CGFloat) {
    popover.contentSize = NSSize(width: 360, height: height)
  }

  func removeStatusItem() {
    closePopover()
    if let item = statusItem {
      NSStatusBar.system.removeStatusItem(item)
      statusItem = nil
    }
  }
}

private final class MenuBarFlippedView: NSView {
  override var isFlipped: Bool { true }
}

private final class MenuBarCircleButton: NSButton {
  private var isHovered = false
  private var trackingAreaRef: NSTrackingArea?
  var normalBackgroundColor: NSColor = NSColor.labelColor.withAlphaComponent(0.10)
  var hoverBackgroundColor: NSColor = NSColor.labelColor.withAlphaComponent(0.20)
  var iconTintColor: NSColor = .labelColor {
    didSet { updateAppearance() }
  }

  init(
    symbolName: String,
    fallbackTitle: String,
    size: CGFloat = 28,
    pointSize: CGFloat = 12.5,
    toolTip: String,
    target: AnyObject?,
    action: Selector?
  ) {
    super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
    self.isBordered = false
    self.bezelStyle = .regularSquare
    self.imagePosition = .imageOnly
    self.title = ""
    self.toolTip = toolTip
    self.target = target
    self.action = action
    self.wantsLayer = true
    self.layer?.cornerRadius = size / 2.0
    self.layer?.borderWidth = 0.75
    self.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.10).cgColor
    if #available(macOS 11.0, *),
       let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip) {
      let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
      self.image = img.withSymbolConfiguration(config) ?? img
    } else {
      self.imagePosition = .noImage
      self.title = fallbackTitle
      self.font = NSFont.systemFont(ofSize: pointSize, weight: .semibold)
    }
    updateAppearance()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var isEnabled: Bool {
    didSet { updateAppearance() }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let existing = trackingAreaRef {
      removeTrackingArea(existing)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingAreaRef = area
  }

  override func mouseEntered(with event: NSEvent) {
    isHovered = true
    updateAppearance()
  }

  override func mouseExited(with event: NSEvent) {
    isHovered = false
    updateAppearance()
  }

  override func resetCursorRects() {
    if isEnabled {
      addCursorRect(bounds, cursor: .pointingHand)
    }
  }

  private func updateAppearance() {
    alphaValue = isEnabled ? 1.0 : 0.35
    contentTintColor = iconTintColor
    layer?.backgroundColor = (isHovered && isEnabled ? hoverBackgroundColor : normalBackgroundColor).cgColor
  }

  func setSymbol(_ symbolName: String, fallback: String, pointSize: CGFloat = 13, toolTip: String) {
    self.toolTip = toolTip
    if #available(macOS 11.0, *),
       let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip) {
      let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
      self.imagePosition = .imageOnly
      self.image = img.withSymbolConfiguration(config) ?? img
      self.title = ""
    } else {
      self.imagePosition = .noImage
      self.title = fallback
    }
    updateAppearance()
  }
}

private final class MenuBarHoverCheckbox: NSButton {
  private var trackingAreaRef: NSTrackingArea?
  var onHoverChanged: ((Bool) -> Void)?

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let existing = trackingAreaRef {
      removeTrackingArea(existing)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingAreaRef = area
  }

  override func mouseEntered(with event: NSEvent) {
    super.mouseEntered(with: event)
    onHoverChanged?(true)
  }

  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    onHoverChanged?(false)
  }
}

private final class MenuBarGlassPillView: NSView {
  private var isDarkAppearance: Bool {
    effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
  }

  init(frame frameRect: NSRect, cornerRadius: CGFloat) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.cornerRadius = cornerRadius
    if #available(macOS 10.15, *) {
      layer?.cornerCurve = .continuous
    }
    layer?.borderWidth = 0.9
    updateColors()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateColors()
  }

  private func updateColors() {
    let dark = isDarkAppearance
    let bg = dark
      ? NSColor(srgbRed: 0.21, green: 0.22, blue: 0.26, alpha: 0.86)
      : NSColor.white.withAlphaComponent(0.82)
    let border = dark
      ? NSColor.white.withAlphaComponent(0.14)
      : NSColor.black.withAlphaComponent(0.10)
    layer?.backgroundColor = bg.cgColor
    layer?.borderColor = border.cgColor
  }
}

private final class MenuBarClickableCardView: NSView {
  private var isHovered = false
  private var trackingAreaRef: NSTrackingArea?
  var onClick: (() -> Void)?
  var onHoverChanged: ((Bool) -> Void)?

  private var isDarkAppearance: Bool {
    effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.cornerRadius = 18
    if #available(macOS 10.15, *) {
      layer?.cornerCurve = .continuous
    }
    layer?.borderWidth = 0.85
    updateColors()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateColors()
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let existing = trackingAreaRef {
      removeTrackingArea(existing)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingAreaRef = area
  }

  override func mouseEntered(with event: NSEvent) {
    isHovered = true
    updateColors()
    onHoverChanged?(true)
  }

  override func mouseExited(with event: NSEvent) {
    isHovered = false
    updateColors()
    onHoverChanged?(false)
  }

  override func mouseUp(with event: NSEvent) {
    guard let onClick = onClick else {
      super.mouseUp(with: event)
      return
    }
    let pt = convert(event.locationInWindow, from: nil)
    if let region = clickableRegion {
      if region.contains(pt) {
        onClick()
      }
    } else if bounds.contains(pt) {
      onClick()
    }
  }

  var clickableRegion: NSRect?

  override func resetCursorRects() {
    if onClick != nil {
      addCursorRect(bounds, cursor: .pointingHand)
    }
  }

  private var isCopiedHighlight = false

  func flashCopied(duration: TimeInterval = 1.6) {
    isCopiedHighlight = true
    updateColors()
    DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
      self?.isCopiedHighlight = false
      self?.updateColors()
    }
  }

  private func updateColors() {
    let dark = isDarkAppearance
    let hovering = isHovered && onClick != nil
    if isCopiedHighlight {
      let greenBg = dark
        ? NSColor(srgbRed: 0.14, green: 0.27, blue: 0.21, alpha: 0.90)
        : NSColor(srgbRed: 0.84, green: 0.93, blue: 0.87, alpha: 0.94)
      let greenBorder = dark
        ? NSColor(srgbRed: 0.20, green: 0.83, blue: 0.60, alpha: 0.45)
        : NSColor(srgbRed: 0.10, green: 0.50, blue: 0.27, alpha: 0.35)
      layer?.backgroundColor = greenBg.cgColor
      layer?.borderColor = greenBorder.cgColor
      return
    }
    let bg = if dark {
      hovering
        ? NSColor(srgbRed: 0.24, green: 0.25, blue: 0.30, alpha: 0.92)
        : NSColor(srgbRed: 0.19, green: 0.20, blue: 0.24, alpha: 0.82)
    } else {
      hovering
        ? NSColor.white.withAlphaComponent(0.95)
        : NSColor.white.withAlphaComponent(0.76)
    }
    let border = dark
      ? NSColor.white.withAlphaComponent(hovering ? 0.16 : 0.10)
      : NSColor.white.withAlphaComponent(hovering ? 0.95 : 0.78)
    layer?.backgroundColor = bg.cgColor
    layer?.borderColor = border.cgColor
  }
}

private final class MenuBarTotpRingView: NSView {
  var progress: CGFloat = 1.0 {
    didSet { needsDisplay = true }
  }
  var ringColor: NSColor = .controlAccentColor {
    didSet { needsDisplay = true }
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    let center = NSPoint(x: bounds.midX, y: bounds.midY)
    let radius = min(bounds.width, bounds.height) * 0.5 - 2.0
    guard radius > 1 else { return }

    // Subtle track ring
    let track = NSBezierPath()
    track.lineWidth = 2.2
    track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
    NSColor.secondaryLabelColor.withAlphaComponent(0.22).setStroke()
    track.stroke()

    // Stroked progress arc clockwise from 12 o'clock
    let clamped = max(0.0, min(1.0, progress))
    if clamped > 0.005 {
      let endAngle = 90.0 - (clamped * 360.0)
      let arc = NSBezierPath()
      arc.lineWidth = 2.2
      arc.lineCapStyle = .round
      arc.appendArc(withCenter: center, radius: radius, startAngle: 90.0, endAngle: endAngle, clockwise: true)
      ringColor.setStroke()
      arc.stroke()
    }
  }
}

private final class MenuBarTotpPillView: NSView {
  private let ringView = MenuBarTotpRingView(frame: NSRect(x: 4, y: 4, width: 16, height: 16))
  private let codeLabel = NSTextField(labelWithString: "••• •••")
  var onTap: (() -> Void)?
  private var isHovered = false
  private var trackingAreaRef: NSTrackingArea?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.cornerRadius = 12
    if #available(macOS 10.15, *) {
      layer?.cornerCurve = .continuous
    }
    layer?.backgroundColor = NSColor.clear.cgColor

    addSubview(ringView)

    codeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
    codeLabel.textColor = .labelColor
    codeLabel.frame = NSRect(x: 24, y: 4, width: 62, height: 16)
    addSubview(codeLabel)
    toolTip = "Click to copy 2FA code"
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func update(code: String?, progress: CGFloat, urgent: Bool) {
    if let code = code, code.count == 6 {
      let idx = code.index(code.startIndex, offsetBy: 3)
      codeLabel.stringValue = "\(code[..<idx]) \(code[idx...])"
    } else if let code = code, !code.isEmpty {
      codeLabel.stringValue = code
    } else {
      codeLabel.stringValue = "••• •••"
    }
    let color: NSColor = urgent ? .systemRed : NSColor(srgbRed: 0.04, green: 0.39, blue: 0.84, alpha: 1.0)
    ringView.ringColor = color
    ringView.progress = progress
    codeLabel.textColor = urgent ? .systemRed : .labelColor
    layer?.backgroundColor = isHovered
      ? NSColor.labelColor.withAlphaComponent(0.08).cgColor
      : NSColor.clear.cgColor
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let existing = trackingAreaRef {
      removeTrackingArea(existing)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .activeInKeyWindow],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingAreaRef = area
  }

  override func mouseEntered(with event: NSEvent) {
    isHovered = true
    NSCursor.pointingHand.set()
    needsDisplay = true
  }

  override func mouseExited(with event: NSEvent) {
    isHovered = false
    NSCursor.arrow.set()
    needsDisplay = true
  }

  override func mouseUp(with event: NSEvent) {
    let pt = convert(event.locationInWindow, from: nil)
    if bounds.contains(pt) {
      onTap?()
    }
  }
}

class MacOSQuickAccessViewController: NSViewController, NSTextFieldDelegate {
  private var addButton: MenuBarCircleButton!
  private var openAppButton: MenuBarClickableCardView!
  private var openAppLabel: NSTextField!
  private var searchContainer: MenuBarGlassPillView!
  private var searchField: NSTextField!
  private var rowViewsByUuid: [String: (card: MenuBarClickableCardView, subtitleLabel: NSTextField, originalSubtitle: String)] = [:]
  private var listStackView: NSStackView!
  private var listDocumentView: MenuBarFlippedView!
  private var scrollView: NSScrollView!
  private var addEntryContainer: NSView!
  private var addTypeControl: NSSegmentedControl!
  private var addTitleField: NSTextField!
  private var addUsernameField: NSTextField!
  private var addPasswordField: NSTextField!
  private var addGenerateButton: MenuBarCircleButton!
  private var addUrlField: NSTextField!
  private var addStatusLabel: NSTextField!
  private var addSaveButton: NSButton!
  private var addCancelButton: NSButton!
  private var isAddMode: Bool = false
  private var totpCache: [String: (code: String, period: Int, remaining: Int, fetchedAt: Date)] = [:]
  private var totpPillsByUuid: [String: MenuBarTotpPillView] = [:]
  private var totpTimer: Timer?
  private var isFetchingTotps: Bool = false
  private var lockedContainer: NSView!
  private var lockTitleLabel: NSTextField!
  private var lockSubtitleLabel: NSTextField!
  private var unlockBarView: NSView!
  private var passwordField: NSSecureTextField!
  private var unlockActionButton: MenuBarCircleButton!
  private var openSetupButton: NSButton!
  private var lockedStatusLabel: NSTextField!
  private var generatorCard: MenuBarClickableCardView!
  private var generatorHeaderView: NSView!
  private var generatorConfigContainer: NSView!
  private var generatorConfigButton: MenuBarCircleButton!
  private var generatorLengthLabel: NSTextField!
  private var generatorLengthSlider: NSSlider!
  private var generatorUpperCheck: NSButton!
  private var generatorLowerCheck: NSButton!
  private var generatorDigitsCheck: NSButton!
  private var generatorSymbolsCheck: NSButton!
  private var generatorAmbiguousCheck: NSButton!
  private var generatorPasswordLabel: NSTextField!
  private var generatorHintLabel: NSTextField!
  private var lockButton: MenuBarCircleButton!
  private var filteredItems: [MenuBarCredentialItem] = []
  private var currentGeneratedPassword: String = ""
  private var isGeneratorExpanded: Bool = false

  // Generator configuration state (persisted in UserDefaults)
  private var genLength: Int = 20
  private var genUseUpper: Bool = true
  private var genUseLower: Bool = true
  private var genUseDigits: Bool = true
  private var genUseSymbols: Bool = true
  private var genExcludeAmbiguous: Bool = true

  override func loadView() {
    let root = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 360, height: 460))
    root.material = .popover
    root.blendingMode = .behindWindow
    root.state = .active

    // 1. Top Pill Search Bar + Circular Lock Button (Unlocked)
    let searchPill = MenuBarGlassPillView(
      frame: NSRect(x: 16, y: 412, width: 286, height: 34),
      cornerRadius: 17
    )
    if #available(macOS 11.0, *),
       let searchImg = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Search") {
      let iconView = NSImageView(frame: NSRect(x: 12, y: 9, width: 15, height: 15))
      iconView.image = searchImg.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)) ?? searchImg
      iconView.contentTintColor = .secondaryLabelColor
      searchPill.addSubview(iconView)
    }
    self.searchContainer = searchPill
    root.addSubview(searchPill)

    let search = NSTextField(frame: NSRect(x: 32, y: 7, width: 242, height: 20))
    search.placeholderString = "Search"
    search.font = NSFont.systemFont(ofSize: 13)
    search.isBordered = false
    search.drawsBackground = false
    search.focusRingType = .none
    search.delegate = self
    self.searchField = search
    searchPill.addSubview(search)

    // 2. Scrollable Credentials List (Unlocked)
    let scroll = NSScrollView(frame: NSRect(x: 16, y: 118, width: 328, height: 284))
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.autohidesScrollers = true

    let docView = MenuBarFlippedView(frame: NSRect(x: 0, y: 0, width: 328, height: 300))
    self.listDocumentView = docView

    let stack = NSStackView(frame: NSRect(x: 0, y: 0, width: 328, height: 0))
    stack.orientation = .vertical
    stack.alignment = .centerX
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    docView.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: docView.topAnchor),
      stack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: docView.trailingAnchor)
    ])
    self.listStackView = stack
    scroll.documentView = docView
    self.scrollView = scroll
    root.addSubview(scroll)

    // 3b. Inline New Entry Form (Unlocked, toggled via + button)
    let addBox = NSView(frame: NSRect(x: 16, y: 126, width: 328, height: 254))
    addBox.isHidden = true

    let typeSeg = NSSegmentedControl(labels: ["Login", "Card", "Note"], trackingMode: .selectOne, target: self, action: #selector(handleAddTypeChanged))
    typeSeg.selectedSegment = 0
    typeSeg.frame = NSRect(x: 0, y: 224, width: 328, height: 26)
    self.addTypeControl = typeSeg
    addBox.addSubview(typeSeg)

    let titleFld = NSTextField(frame: NSRect(x: 0, y: 186, width: 328, height: 28))
    titleFld.placeholderString = "Title (e.g. GitHub)"
    titleFld.bezelStyle = .roundedBezel
    self.addTitleField = titleFld
    addBox.addSubview(titleFld)

    let userFld = NSTextField(frame: NSRect(x: 0, y: 148, width: 328, height: 28))
    userFld.placeholderString = "Username or Email"
    userFld.bezelStyle = .roundedBezel
    self.addUsernameField = userFld
    addBox.addSubview(userFld)

    let passFld = NSTextField(frame: NSRect(x: 0, y: 110, width: 294, height: 28))
    passFld.placeholderString = "Password"
    passFld.bezelStyle = .roundedBezel
    self.addPasswordField = passFld
    addBox.addSubview(passFld)

    let genFillBtn = MenuBarCircleButton(
      symbolName: "wand.and.stars",
      fallbackTitle: "G",
      size: 28,
      pointSize: 12,
      toolTip: "Fill Generated Password",
      target: self,
      action: #selector(handleFillGeneratedPassword)
    )
    genFillBtn.frame = NSRect(x: 300, y: 110, width: 28, height: 28)
    self.addGenerateButton = genFillBtn
    addBox.addSubview(genFillBtn)

    let urlFld = NSTextField(frame: NSRect(x: 0, y: 72, width: 328, height: 28))
    urlFld.placeholderString = "Website (optional, e.g. github.com)"
    urlFld.bezelStyle = .roundedBezel
    self.addUrlField = urlFld
    addBox.addSubview(urlFld)

    let addStat = NSTextField(labelWithString: "")
    addStat.font = NSFont.systemFont(ofSize: 11, weight: .medium)
    addStat.textColor = .systemRed
    addStat.alignment = .center
    addStat.frame = NSRect(x: 0, y: 44, width: 328, height: 18)
    self.addStatusLabel = addStat
    addBox.addSubview(addStat)

    let cancelAddBtn = NSButton(title: "Cancel", target: self, action: #selector(handleCancelAddEntry))
    cancelAddBtn.bezelStyle = .rounded
    cancelAddBtn.frame = NSRect(x: 68, y: 4, width: 88, height: 30)
    self.addCancelButton = cancelAddBtn
    addBox.addSubview(cancelAddBtn)

    let saveAddBtn = NSButton(title: "Save", target: self, action: #selector(handleSaveAddEntry))
    saveAddBtn.bezelStyle = .rounded
    saveAddBtn.keyEquivalent = "\r"
    if #available(macOS 11.0, *) {
      saveAddBtn.bezelColor = .controlAccentColor
    }
    saveAddBtn.frame = NSRect(x: 172, y: 4, width: 88, height: 30)
    self.addSaveButton = saveAddBtn
    addBox.addSubview(saveAddBtn)

    self.addEntryContainer = addBox
    root.addSubview(addBox)

    // 4. Locked State View (Direct Password + Touch ID Unlock in Menu Bar)
    let locked = NSView(frame: NSRect(x: 16, y: 110, width: 328, height: 270))
    locked.wantsLayer = true
    locked.layer?.masksToBounds = true

    let accentBlue = NSColor(srgbRed: 0.04, green: 0.39, blue: 0.84, alpha: 1.0)

    let lockHeroBg = NSView(frame: NSRect(x: 136, y: 196, width: 56, height: 56))
    lockHeroBg.wantsLayer = true
    lockHeroBg.layer?.cornerRadius = 28
    lockHeroBg.layer?.backgroundColor = accentBlue.cgColor
    if #available(macOS 11.0, *),
       let lockHeroImg = NSImage(systemSymbolName: "lock", accessibilityDescription: "Vault Locked") {
      let iv = NSImageView(frame: NSRect(x: 16, y: 16, width: 24, height: 24))
      let config = NSImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
      iv.image = lockHeroImg.withSymbolConfiguration(config) ?? lockHeroImg
      iv.contentTintColor = .white
      lockHeroBg.addSubview(iv)
    }
    locked.addSubview(lockHeroBg)

    let lockTitle = NSTextField(labelWithString: "NexxPass is locked")
    lockTitle.font = NSFont.systemFont(ofSize: 17, weight: .bold)
    lockTitle.alignment = .center
    lockTitle.frame = NSRect(x: 12, y: 158, width: 304, height: 24)
    self.lockTitleLabel = lockTitle
    locked.addSubview(lockTitle)

    let unlockBar = MenuBarGlassPillView(
      frame: NSRect(x: 8, y: 100, width: 312, height: 42),
      cornerRadius: 21
    )
    self.unlockBarView = unlockBar
    locked.addSubview(unlockBar)

    let pwField = NSSecureTextField(frame: NSRect(x: 16, y: 10, width: 250, height: 22))
    pwField.placeholderString = "Master password"
    pwField.isBordered = false
    pwField.drawsBackground = false
    pwField.focusRingType = .none
    pwField.font = NSFont.systemFont(ofSize: 13.5)
    pwField.target = self
    pwField.action = #selector(handleMenuBarPasswordUnlock)
    pwField.delegate = self
    self.passwordField = pwField
    unlockBar.addSubview(pwField)

    let actionBtn = MenuBarCircleButton(
      symbolName: "touchid",
      fallbackTitle: "→",
      size: 34,
      pointSize: 15,
      toolTip: "Unlock with Touch ID",
      target: self,
      action: #selector(handleMenuBarUnlockAction)
    )
    actionBtn.frame = NSRect(x: 274, y: 4, width: 34, height: 34)
    self.unlockActionButton = actionBtn
    unlockBar.addSubview(actionBtn)

    let lockMsg = NSTextField(labelWithString: "Empty field uses Touch ID")
    lockMsg.font = NSFont.systemFont(ofSize: 12, weight: .regular)
    lockMsg.textColor = .secondaryLabelColor
    lockMsg.alignment = .center
    lockMsg.frame = NSRect(x: 12, y: 72, width: 304, height: 18)
    self.lockSubtitleLabel = lockMsg
    locked.addSubview(lockMsg)

    let setupBtn = NSButton(title: "Open NexxPass Setup", target: self, action: #selector(handleOpenMainApp))
    setupBtn.bezelStyle = .rounded
    setupBtn.keyEquivalent = "\r"
    setupBtn.frame = NSRect(x: 44, y: 104, width: 240, height: 34)
    setupBtn.isHidden = true
    self.openSetupButton = setupBtn
    locked.addSubview(setupBtn)

    let lockErr = NSTextField(labelWithString: "")
    lockErr.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    lockErr.textColor = .systemRed
    lockErr.alignment = .center
    lockErr.lineBreakMode = .byTruncatingTail
    lockErr.frame = NSRect(x: 12, y: 42, width: 304, height: 18)
    self.lockedStatusLabel = lockErr
    locked.addSubview(lockErr)

    self.lockedContainer = locked
    root.addSubview(locked)

    // 5. Quick Password Generator Card (52px pill card with "Click to copy" + sparkles icon)
    loadGeneratorConfigFromDefaults()

    let genCard = MenuBarClickableCardView(frame: NSRect(x: 16, y: 58, width: 328, height: 52))
    genCard.toolTip = "Click to copy password (automatically generates a new one after copy)"
    genCard.clickableRegion = NSRect(x: 0, y: 0, width: 282, height: 52)
    genCard.onClick = { [weak self] in
      self?.handleCopyGeneratedPassword()
    }
    self.generatorCard = genCard

    let genHeader = NSView(frame: NSRect(x: 0, y: 0, width: 328, height: 52))
    self.generatorHeaderView = genHeader

    let pwLabel = NSTextField(labelWithString: "")
    pwLabel.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
    pwLabel.lineBreakMode = .byTruncatingMiddle
    pwLabel.frame = NSRect(x: 14, y: 26, width: 266, height: 18)
    self.generatorPasswordLabel = pwLabel
    genHeader.addSubview(pwLabel)

    let genHint = NSTextField(labelWithString: "Click to copy")
    genHint.font = NSFont.systemFont(ofSize: 11, weight: .regular)
    genHint.textColor = .secondaryLabelColor
    genHint.alignment = .left
    genHint.frame = NSRect(x: 14, y: 9, width: 266, height: 15)
    self.generatorHintLabel = genHint
    genHeader.addSubview(genHint)

    let configBtn = MenuBarCircleButton(
      symbolName: "sparkles",
      fallbackTitle: "✦",
      size: 30,
      pointSize: 13,
      toolTip: "Configure Generator",
      target: self,
      action: #selector(handleToggleGeneratorConfig)
    )
    configBtn.frame = NSRect(x: 288, y: 11, width: 30, height: 30)
    self.generatorConfigButton = configBtn
    genHeader.addSubview(configBtn)

    genCard.addSubview(genHeader)

    // Expandable configuration panel (hidden when minimized)
    let configContainer = NSView(frame: NSRect(x: 0, y: 0, width: 328, height: 62))
    configContainer.isHidden = true
    self.generatorConfigContainer = configContainer

    let configDivider = NSBox(frame: NSRect(x: 12, y: 61, width: 304, height: 1))
    configDivider.boxType = .separator
    configContainer.addSubview(configDivider)

    let lenLabel = NSTextField(labelWithString: "Length: \(genLength)")
    lenLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
    lenLabel.textColor = .labelColor
    lenLabel.frame = NSRect(x: 16, y: 34, width: 76, height: 16)
    self.generatorLengthLabel = lenLabel
    configContainer.addSubview(lenLabel)

    let lenSlider = NSSlider(
      value: Double(genLength),
      minValue: 8,
      maxValue: 64,
      target: self,
      action: #selector(handleGeneratorLengthChanged(_:))
    )
    lenSlider.isContinuous = true
    lenSlider.controlSize = .small
    lenSlider.frame = NSRect(x: 96, y: 33, width: 216, height: 18)
    self.generatorLengthSlider = lenSlider
    configContainer.addSubview(lenSlider)

    func makeOptionCheckbox(title: String, hint: String, tooltip: String, checked: Bool) -> MenuBarHoverCheckbox {
      let btn = MenuBarHoverCheckbox(checkboxWithTitle: title, target: self, action: #selector(handleGeneratorOptionChanged(_:)))
      btn.controlSize = .small
      btn.font = NSFont.systemFont(ofSize: 11, weight: .medium)
      btn.state = checked ? .on : .off
      btn.toolTip = tooltip
      btn.onHoverChanged = { [weak self] hovering in
        self?.generatorHintLabel.stringValue = hovering ? hint : "Click to copy"
      }
      btn.sizeToFit()
      return btn
    }

    let upperChk = makeOptionCheckbox(
      title: "A-Z",
      hint: "Uppercase A–Z",
      tooltip: "Include uppercase letters (A–Z)",
      checked: genUseUpper
    )
    self.generatorUpperCheck = upperChk

    let lowerChk = makeOptionCheckbox(
      title: "a-z",
      hint: "Lowercase a–z",
      tooltip: "Include lowercase letters (a–z)",
      checked: genUseLower
    )
    self.generatorLowerCheck = lowerChk

    let digitsChk = makeOptionCheckbox(
      title: "0-9",
      hint: "Numbers 0–9",
      tooltip: "Include numbers (0–9)",
      checked: genUseDigits
    )
    self.generatorDigitsCheck = digitsChk

    let symbolsChk = makeOptionCheckbox(
      title: "!@#",
      hint: "Symbols !@#$",
      tooltip: "Include special symbols (!@#$%^&*-_=+)",
      checked: genUseSymbols
    )
    self.generatorSymbolsCheck = symbolsChk

    let ambigChk = makeOptionCheckbox(
      title: "No I1O0",
      hint: "No I, l, 1, O, 0",
      tooltip: "Exclude ambiguous characters (I, l, 1, O, 0)",
      checked: genExcludeAmbiguous
    )
    self.generatorAmbiguousCheck = ambigChk

    let optionsRow = NSStackView(views: [upperChk, lowerChk, digitsChk, symbolsChk, ambigChk])
    optionsRow.orientation = .horizontal
    optionsRow.alignment = .centerY
    optionsRow.distribution = .equalSpacing
    optionsRow.frame = NSRect(x: 14, y: 8, width: 300, height: 20)
    configContainer.addSubview(optionsRow)

    genCard.addSubview(configContainer)
    root.addSubview(genCard)

    // 6. Top-Right Circular Lock Button + Bottom Full-Width "Open NexxPass" Pill
    let addBtn = MenuBarCircleButton(
      symbolName: "plus",
      fallbackTitle: "+",
      size: 28,
      pointSize: 13,
      toolTip: "Add New Entry",
      target: self,
      action: #selector(handleToggleAddEntry)
    )
    addBtn.isHidden = true
    self.addButton = addBtn
    root.addSubview(addBtn)

    let lockBtn = MenuBarCircleButton(
      symbolName: "lock",
      fallbackTitle: "L",
      size: 34,
      pointSize: 13.5,
      toolTip: "Lock Vault",
      target: self,
      action: #selector(handleLockVault)
    )
    lockBtn.frame = NSRect(x: 310, y: 412, width: 34, height: 34)
    self.lockButton = lockBtn
    root.addSubview(lockBtn)

    let openPill = MenuBarClickableCardView(frame: NSRect(x: 16, y: 12, width: 328, height: 38))
    openPill.layer?.cornerRadius = 19
    openPill.onClick = { [weak self] in
      self?.handleOpenMainApp()
    }
    let openLbl = NSTextField(labelWithString: "Open NexxPass")
    openLbl.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
    openLbl.alignment = .center
    openLbl.frame = NSRect(x: 12, y: 10, width: 304, height: 18)
    openPill.addSubview(openLbl)
    self.openAppLabel = openLbl
    self.openAppButton = openPill
    root.addSubview(openPill)

    self.view = root
    regenerateQuickPassword()
    reloadState()
  }

  func controlTextDidChange(_ obj: Notification) {
    if let field = obj.object as? NSTextField, field === passwordField {
      updateMenuBarUnlockActionButton()
    } else {
      applySearchFilter()
    }
  }

  override func viewWillDisappear() {
    super.viewWillDisappear()
    stopTotpTimer()
  }

  func reloadState() {
    guard isViewLoaded else { return }
    let agent = MacOSMenuBarAgent.shared
    if agent.isUnlocked {
      addButton.isHidden = true
      scrollView.isHidden = isAddMode
      searchContainer.isHidden = isAddMode
      searchField.isHidden = isAddMode
      lockButton.isHidden = false
      lockButton.isEnabled = true
      generatorCard.isHidden = false
      addEntryContainer.isHidden = !isAddMode
      lockedContainer.isHidden = true
      searchField.isEnabled = !isAddMode
      if !isAddMode {
        applySearchFilter()
        refreshMenuBarTotps(force: true)
        startTotpTimerIfNeeded()
      } else {
        stopTotpTimer()
      }
    } else if !agent.hasVault {
      isAddMode = false
      addButton.isHidden = true
      addEntryContainer.isHidden = true
      stopTotpTimer()
      scrollView.isHidden = true
      searchContainer.isHidden = true
      searchField.isHidden = true
      lockButton.isHidden = true
      generatorCard.isHidden = true
      lockedContainer.isHidden = false
      searchField.isEnabled = false
      lockButton.isEnabled = false

      lockTitleLabel.stringValue = "Setup Required"
      lockSubtitleLabel.stringValue = "Create or link your vault in NexxPass to get started."
      unlockBarView.isHidden = true
      passwordField.isHidden = true
      unlockActionButton.isHidden = true
      lockedStatusLabel.isHidden = true
      openSetupButton.isHidden = false
    } else {
      isAddMode = false
      addButton.isHidden = true
      addEntryContainer.isHidden = true
      stopTotpTimer()
      scrollView.isHidden = true
      searchContainer.isHidden = true
      searchField.isHidden = true
      lockButton.isHidden = true
      generatorCard.isHidden = true
      lockedContainer.isHidden = false
      searchField.isEnabled = false
      lockButton.isEnabled = false

      lockTitleLabel.stringValue = "NexxPass is locked"
      unlockBarView.isHidden = false
      passwordField.isHidden = false
      unlockActionButton.isHidden = false
      lockedStatusLabel.isHidden = false
      openSetupButton.isHidden = true

      let showTouchId = MacOSBiometricHandler.shared.canUseTouchID
      lockSubtitleLabel.stringValue = showTouchId
        ? "Empty field uses Touch ID"
        : "Enter your master password to unlock"
      updateMenuBarUnlockActionButton()
    }
  }

  private func applySearchFilter() {
    let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let all = MacOSMenuBarAgent.shared.items
    if query.isEmpty {
      filteredItems = all
    } else {
      filteredItems = all.filter { item in
        item.title.lowercased().contains(query) ||
        item.username.lowercased().contains(query) ||
        item.domain.lowercased().contains(query)
      }
    }
    rebuildRows()
  }

  private func rebuildRows() {
    totpPillsByUuid.removeAll()
    rowViewsByUuid.removeAll()
    for sub in listStackView.arrangedSubviews {
      listStackView.removeArrangedSubview(sub)
      sub.removeFromSuperview()
    }

    if filteredItems.isEmpty {
      let emptyLabel = NSTextField(labelWithString: "No matching credentials found.")
      emptyLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
      emptyLabel.textColor = .secondaryLabelColor
      emptyLabel.alignment = .center
      emptyLabel.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        emptyLabel.widthAnchor.constraint(equalToConstant: 328),
        emptyLabel.heightAnchor.constraint(equalToConstant: 40)
      ])
      listStackView.addArrangedSubview(emptyLabel)
      listDocumentView.frame = NSRect(x: 0, y: 0, width: 328, height: 284)
      return
    }

    let palette: [NSColor] = [
      NSColor(srgbRed: 0.04, green: 0.39, blue: 0.84, alpha: 1.0), // Blue
      NSColor(srgbRed: 0.48, green: 0.25, blue: 0.75, alpha: 1.0), // Purple
      NSColor(srgbRed: 0.10, green: 0.50, blue: 0.27, alpha: 1.0), // Green
      NSColor(srgbRed: 0.71, green: 0.33, blue: 0.04, alpha: 1.0), // Amber
      NSColor(srgbRed: 0.37, green: 0.37, blue: 0.39, alpha: 1.0)  // Slate
    ]

    let visibleItems = Array(filteredItems.prefix(30))
    var totalHeight: CGFloat = 0
    for (index, item) in visibleItems.enumerated() {
      let rowHeight: CGFloat = 58
      totalHeight += rowHeight + 8

      let row = MenuBarClickableCardView(frame: NSRect(x: 0, y: 0, width: 328, height: rowHeight))
      row.clickableRegion = NSRect(x: 0, y: 0, width: item.hasTotp ? 228 : 328, height: rowHeight)
      row.onClick = { [weak self] in
        self?.copyPasswordForIndex(index)
      }

      // Leading 34x34 solid colored circle icon matching Menu bar app.png / dark.png
      let avatar = NSView(frame: NSRect(x: 12, y: (rowHeight - 34) * 0.5, width: 34, height: 34))
      avatar.wantsLayer = true
      avatar.layer?.cornerRadius = 17
      let isCard = item.recordType == "card"
      let isPasskeyOnly = item.recordType == "passkey"
      let isAuth = item.recordType == "authenticator"
      let isNote = item.recordType == "secure_note"
      let colorIndex = abs(item.title.hashValue) % palette.count
      let badgeColor: NSColor = isCard
        ? palette[3]
        : (isNote ? palette[4] : palette[colorIndex])
      avatar.layer?.backgroundColor = badgeColor.cgColor

      let symbolName = isCard
        ? "creditcard"
        : (isPasskeyOnly ? "person.badge.key" : (isAuth ? "clock" : (isNote ? "doc.text" : "key.horizontal")))
      if #available(macOS 11.0, *),
         let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
        let iv = NSImageView(frame: NSRect(x: 8, y: 8, width: 18, height: 18))
        iv.image = img.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)) ?? img
        iv.contentTintColor = .white
        avatar.addSubview(iv)
      }
      row.addSubview(avatar)

      let textWidth: CGFloat = item.hasTotp ? 168 : 262
      let titleField = NSTextField(labelWithString: item.title)
      titleField.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
      titleField.lineBreakMode = .byTruncatingTail
      titleField.frame = NSRect(x: 56, y: 31, width: textWidth, height: 18)
      row.addSubview(titleField)

      let subText = item.username.isEmpty
        ? (isCard && !item.cardBrand.isEmpty ? item.cardBrand : item.domain)
        : item.username
      let subField = NSTextField(labelWithString: subText)
      subField.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
      subField.textColor = .secondaryLabelColor
      subField.lineBreakMode = .byTruncatingTail
      subField.frame = NSRect(x: 56, y: 12, width: textWidth, height: 16)
      row.addSubview(subField)

      rowViewsByUuid[item.uuid] = (card: row, subtitleLabel: subField, originalSubtitle: subText)

      if item.hasTotp {
        let pill = MenuBarTotpPillView(frame: NSRect(x: 230, y: (rowHeight - 24) * 0.5, width: 90, height: 24))
        pill.onTap = { [weak self] in
          self?.copyCachedOrResolveTotp(item: item)
        }
        row.addSubview(pill)
        totpPillsByUuid[item.uuid] = pill
        updateTotpPill(pill, uuid: item.uuid)
      }

      row.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        row.widthAnchor.constraint(equalToConstant: 328),
        row.heightAnchor.constraint(equalToConstant: rowHeight)
      ])
      listStackView.addArrangedSubview(row)
    }

    let contentHeight = max(284, totalHeight + 8)
    listDocumentView.frame = NSRect(x: 0, y: 0, width: 328, height: contentHeight)
  }

  private func loadGeneratorConfigFromDefaults() {
    let d = UserDefaults.standard
    if let savedLen = d.object(forKey: "nexxpass_menubar_gen_length") as? Int {
      genLength = min(64, max(8, savedLen))
    }
    if let u = d.object(forKey: "nexxpass_menubar_gen_upper") as? Bool { genUseUpper = u }
    if let l = d.object(forKey: "nexxpass_menubar_gen_lower") as? Bool { genUseLower = l }
    if let n = d.object(forKey: "nexxpass_menubar_gen_digits") as? Bool { genUseDigits = n }
    if let s = d.object(forKey: "nexxpass_menubar_gen_symbols") as? Bool { genUseSymbols = s }
    if let a = d.object(forKey: "nexxpass_menubar_gen_ambig") as? Bool { genExcludeAmbiguous = a }
    if !genUseUpper && !genUseLower && !genUseDigits && !genUseSymbols {
      genUseLower = true
      genUseDigits = true
    }
  }

  private func saveGeneratorConfigToDefaults() {
    let d = UserDefaults.standard
    d.set(genLength, forKey: "nexxpass_menubar_gen_length")
    d.set(genUseUpper, forKey: "nexxpass_menubar_gen_upper")
    d.set(genUseLower, forKey: "nexxpass_menubar_gen_lower")
    d.set(genUseDigits, forKey: "nexxpass_menubar_gen_digits")
    d.set(genUseSymbols, forKey: "nexxpass_menubar_gen_symbols")
    d.set(genExcludeAmbiguous, forKey: "nexxpass_menubar_gen_ambig")
  }

  func collapseGeneratorIfNeeded() {
    guard isViewLoaded, isGeneratorExpanded else { return }
    isGeneratorExpanded = false
    applyGeneratorExpandLayout(animated: false)
  }

  private func applyGeneratorExpandLayout(animated: Bool = false) {
    let extra: CGFloat = isGeneratorExpanded ? 62 : 0
    let cardHeight: CGFloat = 52 + extra
    let headerY: CGFloat = extra
    let scrollY: CGFloat = 118 + extra
    let scrollHeight: CGFloat = 284 - extra
    let addY: CGFloat = isGeneratorExpanded ? 176 : 126

    generatorConfigContainer.isHidden = !isGeneratorExpanded
    generatorCard.clickableRegion = NSRect(x: 0, y: headerY, width: 282, height: 52)
    generatorConfigButton.iconTintColor = isGeneratorExpanded ? .controlAccentColor : .labelColor
    generatorConfigButton.toolTip = isGeneratorExpanded
      ? "Minimize Generator Settings"
      : "Configure Generator"

    if animated {
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.16
        ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        generatorCard.animator().frame = NSRect(x: 16, y: 58, width: 328, height: cardHeight)
        generatorHeaderView.animator().frame = NSRect(x: 0, y: headerY, width: 328, height: 52)
        scrollView.animator().frame = NSRect(x: 16, y: scrollY, width: 328, height: scrollHeight)
        addEntryContainer.animator().frame = NSRect(x: 16, y: addY, width: 328, height: 254)
      }
    } else {
      generatorCard.frame = NSRect(x: 16, y: 58, width: 328, height: cardHeight)
      generatorHeaderView.frame = NSRect(x: 0, y: headerY, width: 328, height: 52)
      scrollView.frame = NSRect(x: 16, y: scrollY, width: 328, height: scrollHeight)
      addEntryContainer.frame = NSRect(x: 16, y: addY, width: 328, height: 254)
    }
  }

  @objc private func handleToggleAddEntry() {
    guard MacOSMenuBarAgent.shared.isUnlocked else { return }
    isAddMode.toggle()
    addStatusLabel.stringValue = ""
    if isAddMode {
      addTypeControl.selectedSegment = 0
      handleAddTypeChanged()
      addTitleField.stringValue = ""
      addUsernameField.stringValue = ""
      addPasswordField.stringValue = ""
      addUrlField.stringValue = ""
    }
    reloadState()
    if isAddMode {
      view.window?.makeFirstResponder(addTitleField)
    }
  }

  @objc private func handleCancelAddEntry() {
    isAddMode = false
    addStatusLabel.stringValue = ""
    reloadState()
  }

  @objc private func handleAddTypeChanged() {
    let seg = addTypeControl.selectedSegment
    if seg == 0 {
      // Login
      addTitleField.placeholderString = "Title (e.g. GitHub)"
      addUsernameField.isHidden = false
      addUsernameField.placeholderString = "Username or Email"
      addPasswordField.isHidden = false
      addPasswordField.frame = NSRect(x: 0, y: 140, width: 294, height: 28)
      addPasswordField.placeholderString = "Password"
      addGenerateButton.isHidden = false
      addUrlField.isHidden = false
      addUrlField.placeholderString = "Website (optional, e.g. github.com)"
    } else if seg == 1 {
      // Card
      addTitleField.placeholderString = "Card Name (e.g. Personal Visa)"
      addUsernameField.isHidden = false
      addUsernameField.placeholderString = "Cardholder Name"
      addPasswordField.isHidden = false
      addPasswordField.frame = NSRect(x: 0, y: 140, width: 328, height: 28)
      addPasswordField.placeholderString = "Card Number"
      addGenerateButton.isHidden = true
      addUrlField.isHidden = true
    } else {
      // Note
      addTitleField.placeholderString = "Note Title"
      addUsernameField.isHidden = true
      addPasswordField.isHidden = false
      addPasswordField.frame = NSRect(x: 0, y: 140, width: 328, height: 66)
      addPasswordField.placeholderString = "Secure Note Content"
      addGenerateButton.isHidden = true
      addUrlField.isHidden = true
    }
  }

  @objc private func handleFillGeneratedPassword() {
    regenerateQuickPassword()
    addPasswordField.stringValue = currentGeneratedPassword
  }

  @objc private func handleSaveAddEntry() {
    let seg = addTypeControl.selectedSegment
    let recordType = seg == 0 ? "login" : (seg == 1 ? "card" : "secure_note")
    let title = addTitleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let username = addUsernameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let password = addPasswordField.stringValue
    let url = addUrlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

    if title.isEmpty && username.isEmpty && password.isEmpty && url.isEmpty {
      addStatusLabel.stringValue = "Enter a title or credential first."
      return
    }

    addSaveButton.isEnabled = false
    addStatusLabel.textColor = .secondaryLabelColor
    addStatusLabel.stringValue = "Saving…"

    let payload: [String: Any] = [
      "recordType": recordType,
      "title": title,
      "username": username,
      "password": password,
      "url": url,
      "notes": recordType == "secure_note" ? password : ""
    ]

    MacOSAutofillHandler.shared.createRecordFromMenuBar(payload) { [weak self] ok, err in
      DispatchQueue.main.async {
        guard let self = self else { return }
        self.addSaveButton.isEnabled = true
        if ok {
          self.isAddMode = false
          self.addStatusLabel.stringValue = ""
          self.reloadState()
          self.showFeedback("✓ Saved to vault")
        } else {
          self.addStatusLabel.textColor = .systemRed
          self.addStatusLabel.stringValue = err ?? "Failed to save entry"
        }
      }
    }
  }

  private func startTotpTimerIfNeeded() {
    guard totpTimer == nil else { return }
    let hasTotpItems = filteredItems.prefix(30).contains { $0.hasTotp }
    guard hasTotpItems else { return }
    totpTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
      self?.tickTotpCountdown()
    }
  }

  private func stopTotpTimer() {
    totpTimer?.invalidate()
    totpTimer = nil
  }

  private func refreshMenuBarTotps(force: Bool = false) {
    guard !isFetchingTotps, MacOSMenuBarAgent.shared.isUnlocked else { return }
    let uuids = Array(filteredItems.prefix(30).filter { $0.hasTotp }.map { $0.uuid })
    guard !uuids.isEmpty else { return }
    isFetchingTotps = true
    MacOSAutofillHandler.shared.resolveMenuBarTotps(uuids: uuids) { [weak self] result in
      DispatchQueue.main.async {
        guard let self = self else { return }
        self.isFetchingTotps = false
        guard let map = result else { return }
        let now = Date()
        for (uuid, info) in map {
          if let code = info["code"] as? String, !code.isEmpty {
            let period = max(1, (info["period"] as? Int) ?? 30)
            let remaining = max(0, (info["remaining"] as? Int) ?? period)
            self.totpCache[uuid] = (code: code, period: period, remaining: remaining, fetchedAt: now)
            if let pill = self.totpPillsByUuid[uuid] {
              self.updateTotpPill(pill, uuid: uuid)
            }
          }
        }
        self.startTotpTimerIfNeeded()
      }
    }
  }

  private func tickTotpCountdown() {
    guard MacOSMenuBarAgent.shared.isUnlocked, !isAddMode else {
      stopTotpTimer()
      return
    }
    var needsRefresh = false
    for (uuid, pill) in totpPillsByUuid {
      if updateTotpPill(pill, uuid: uuid) {
        needsRefresh = true
      }
    }
    if needsRefresh {
      refreshMenuBarTotps(force: true)
    }
  }

  @discardableResult
  private func updateTotpPill(_ pill: MenuBarTotpPillView, uuid: String) -> Bool {
    guard let entry = totpCache[uuid] else {
      pill.update(code: nil, progress: 1.0, urgent: false)
      return false
    }
    let periodMs = Double(entry.period) * 1000.0
    let nowMs = Date().timeIntervalSince1970 * 1000.0
    let remMs = periodMs - nowMs.truncatingRemainder(dividingBy: periodMs)
    let progress = CGFloat(min(1.0, max(0.0, remMs / periodMs)))
    let urgent = remMs <= periodMs * 0.2
    pill.update(code: entry.code, progress: progress, urgent: urgent)

    let currentStep = Int(floor(Date().timeIntervalSince1970 / Double(entry.period)))
    let fetchedStep = Int(floor(entry.fetchedAt.timeIntervalSince1970 / Double(entry.period)))
    return currentStep > fetchedStep
  }

  private func flashRowCopied(uuid: String, message: String) {
    guard let rowInfo = rowViewsByUuid[uuid] else { return }
    rowInfo.card.flashCopied(duration: 1.8)
    rowInfo.subtitleLabel.stringValue = message
    rowInfo.subtitleLabel.textColor = .systemGreen
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
      guard let current = self?.rowViewsByUuid[uuid] else { return }
      current.subtitleLabel.stringValue = current.originalSubtitle
      current.subtitleLabel.textColor = .secondaryLabelColor
    }
  }

  private func copyCachedOrResolveTotp(item: MenuBarCredentialItem) {
    if let cached = totpCache[item.uuid], !cached.code.isEmpty {
      MacOSPlatformChannelHandler.shared.copyConcealed(
        text: cached.code,
        autoClearSeconds: 30.0
      )
      flashRowCopied(uuid: item.uuid, message: "✓ 2FA code copied")
      showFeedback("✓ Copied 2FA code: \(cached.code)")
      return
    }
    MacOSAutofillHandler.shared.resolveTotpForMenuBar(uuid: item.uuid) { [weak self] code in
      DispatchQueue.main.async {
        guard let self = self else { return }
        guard let totp = code, !totp.isEmpty else {
          self.showFeedback("2FA unavailable or vault locked")
          return
        }
        MacOSPlatformChannelHandler.shared.copyConcealed(
          text: totp,
          autoClearSeconds: 30.0
        )
        self.flashRowCopied(uuid: item.uuid, message: "✓ 2FA code copied")
        self.showFeedback("✓ Copied 2FA code: \(totp)")
      }
    }
  }

  @objc private func handleToggleGeneratorConfig() {
    isGeneratorExpanded.toggle()
    applyGeneratorExpandLayout(animated: true)
  }

  @objc private func handleGeneratorLengthChanged(_ sender: NSSlider) {
    let nextLen = min(64, max(8, Int(round(sender.doubleValue))))
    sender.integerValue = nextLen
    if nextLen != genLength {
      genLength = nextLen
      generatorLengthLabel.stringValue = "Length: \(genLength)"
      saveGeneratorConfigToDefaults()
      regenerateQuickPassword()
    }
  }

  @objc private func handleGeneratorOptionChanged(_ sender: NSButton) {
    genUseUpper = (generatorUpperCheck.state == .on)
    genUseLower = (generatorLowerCheck.state == .on)
    genUseDigits = (generatorDigitsCheck.state == .on)
    genUseSymbols = (generatorSymbolsCheck.state == .on)
    genExcludeAmbiguous = (generatorAmbiguousCheck.state == .on)

    // Ensure at least one character pool remains enabled
    if !genUseUpper && !genUseLower && !genUseDigits && !genUseSymbols {
      genUseLower = true
      generatorLowerCheck.state = .on
    }

    saveGeneratorConfigToDefaults()
    regenerateQuickPassword()
  }

  private func regenerateQuickPassword() {
    let upper = Array(genExcludeAmbiguous ? "ABCDEFGHJKLMNPQRSTUVWXYZ" : "ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    let lower = Array(genExcludeAmbiguous ? "abcdefghijkmnopqrstuvwxyz" : "abcdefghijklmnopqrstuvwxyz")
    let digits = Array(genExcludeAmbiguous ? "23456789" : "0123456789")
    let symbols = Array("!@#$%^&*-_=+")

    var pools: [[Character]] = []
    if genUseUpper { pools.append(upper) }
    if genUseLower { pools.append(lower) }
    if genUseDigits { pools.append(digits) }
    if genUseSymbols { pools.append(symbols) }
    if pools.isEmpty { pools.append(lower) }

    let all = pools.flatMap { $0 }
    let targetLength = min(64, max(8, genLength))

    var bytes = [UInt8](repeating: 0, count: targetLength)
    _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)

    var chars: [Character] = []
    chars.reserveCapacity(targetLength)
    for (idx, pool) in pools.enumerated() where idx < targetLength {
      chars.append(pool[Int(bytes[idx]) % pool.count])
    }
    for i in chars.count..<targetLength {
      chars.append(all[Int(bytes[i]) % all.count])
    }

    // Fisher-Yates shuffle using CSPRNG bytes
    var shuffleBytes = [UInt8](repeating: 0, count: targetLength)
    _ = SecRandomCopyBytes(kSecRandomDefault, shuffleBytes.count, &shuffleBytes)
    for i in stride(from: chars.count - 1, through: 1, by: -1) {
      let j = Int(shuffleBytes[i]) % (i + 1)
      chars.swapAt(i, j)
    }

    currentGeneratedPassword = String(chars)
    generatorPasswordLabel?.stringValue = currentGeneratedPassword
  }

  private func showFeedback(_ message: String) {
    generatorHintLabel?.stringValue = message
    generatorHintLabel?.isHidden = false
    generatorPasswordLabel?.frame = NSRect(x: 12, y: 13, width: 186, height: 18)
    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
      guard let self = self else { return }
      self.generatorHintLabel?.stringValue = "Click to copy"
      self.generatorHintLabel?.isHidden = true
      self.generatorPasswordLabel?.frame = NSRect(x: 12, y: 13, width: 268, height: 18)
    }
  }

  @objc private func handleCopyGeneratedPassword() {
    guard !currentGeneratedPassword.isEmpty else { return }
    let copiedPassword = currentGeneratedPassword
    MacOSPlatformChannelHandler.shared.copyConcealed(
      text: copiedPassword,
      autoClearSeconds: 30.0
    )
    // Automatically generate a fresh password immediately after copying
    regenerateQuickPassword()
    generatorCard?.flashCopied()
    generatorHintLabel?.stringValue = "Copied! • Next ready"
    generatorHintLabel?.textColor = .controlAccentColor
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
      self?.generatorHintLabel?.stringValue = "Click to copy"
      self?.generatorHintLabel?.textColor = .tertiaryLabelColor
    }
    showFeedback("✓ Copied password (30s) • Generated next")
  }

  @objc private func handleCopyUsername(_ sender: NSButton) {
    let idx = sender.tag
    guard idx >= 0, idx < filteredItems.count else { return }
    let item = filteredItems[idx]
    MacOSPlatformChannelHandler.shared.copyConcealed(
      text: item.username,
      autoClearSeconds: 30.0
    )
    showFeedback("✓ Copied username for \(item.title)")
  }

  @objc private func handleCopyPassword(_ sender: NSButton) {
    copyPasswordForIndex(sender.tag)
  }

  private func copyPasswordForIndex(_ idx: Int) {
    guard idx >= 0, idx < filteredItems.count else { return }
    let item = filteredItems[idx]
    MacOSAutofillHandler.shared.resolvePasswordForMenuBar(uuid: item.uuid) { [weak self] password in
      DispatchQueue.main.async {
        guard let self = self else { return }
        guard let pw = password, !pw.isEmpty else {
          self.showFeedback("Vault locked — unlock NexxPass first")
          return
        }
        MacOSPlatformChannelHandler.shared.copyConcealed(
          text: pw,
          autoClearSeconds: 30.0
        )
        if let rowInfo = self.rowViewsByUuid[item.uuid] {
          rowInfo.card.flashCopied(duration: 1.8)
          rowInfo.subtitleLabel.stringValue = "✓ Password copied"
          rowInfo.subtitleLabel.textColor = .systemGreen
          DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            guard let current = self?.rowViewsByUuid[item.uuid] else { return }
            current.subtitleLabel.stringValue = current.originalSubtitle
            current.subtitleLabel.textColor = .secondaryLabelColor
          }
        }
        self.showFeedback("✓ Password copied")
      }
    }
  }

  @objc private func handleCopyTotp(_ sender: NSButton) {
    let idx = sender.tag
    guard idx >= 0, idx < filteredItems.count else { return }
    let item = filteredItems[idx]
    MacOSAutofillHandler.shared.resolveTotpForMenuBar(uuid: item.uuid) { [weak self] code in
      DispatchQueue.main.async {
        guard let self = self else { return }
        guard let totp = code, !totp.isEmpty else {
          self.showFeedback("2FA unavailable or vault locked")
          return
        }
        MacOSPlatformChannelHandler.shared.copyConcealed(
          text: totp,
          autoClearSeconds: 30.0
        )
        self.showFeedback("✓ Copied 2FA code: \(totp)")
      }
    }
  }

  func focusPasswordField() {
    DispatchQueue.main.async { [weak self] in
      guard let self = self, self.isViewLoaded, !self.lockedContainer.isHidden else { return }
      self.view.window?.makeFirstResponder(self.passwordField)
    }
  }

  @objc private func handleMenuBarPasswordUnlock() {
    let pw = passwordField.stringValue
    guard !pw.isEmpty else {
      lockedStatusLabel.stringValue = "Enter your master password."
      return
    }
    let wasMainWindowVisible = MainFlutterWindow.shared?.isVisible ?? false
    setMenuBarUnlockBusy(true, message: "Unlocking…")
    MacOSPlatformChannelHandler.shared.requestMenuBarUnlock(mode: "password", password: pw) { [weak self] unlocked, error in
      DispatchQueue.main.async {
        if !wasMainWindowVisible, MainFlutterWindow.shared?.isVisible == true {
          MainFlutterWindow.shared?.orderOut(nil)
        }
        guard let self = self else { return }
        self.setMenuBarUnlockBusy(false, message: nil)
        if unlocked {
          self.passwordField.stringValue = ""
          self.lockedStatusLabel.stringValue = ""
          MacOSMenuBarAgent.shared.setVaultUnlocked(true)
        } else {
          self.lockedStatusLabel.stringValue = error ?? "Incorrect master password."
        }
      }
    }
  }

  @objc private func handleMenuBarBiometricUnlock() {
    let wasMainWindowVisible = MainFlutterWindow.shared?.isVisible ?? false
    MacOSMenuBarAgent.shared.setBiometricUnlockInProgress(true)
    setMenuBarUnlockBusy(true, message: "Waiting for Touch ID…")
    MacOSPlatformChannelHandler.shared.requestMenuBarUnlock(mode: "biometric") { [weak self] unlocked, error in
      DispatchQueue.main.async {
        MacOSMenuBarAgent.shared.setBiometricUnlockInProgress(false)
        if !wasMainWindowVisible, MainFlutterWindow.shared?.isVisible == true {
          MainFlutterWindow.shared?.orderOut(nil)
        }
        guard let self = self else { return }
        self.setMenuBarUnlockBusy(false, message: nil)
        if unlocked {
          self.passwordField.stringValue = ""
          self.lockedStatusLabel.stringValue = ""
          MacOSMenuBarAgent.shared.setVaultUnlocked(true)
        } else {
          self.lockedStatusLabel.stringValue = error ?? "Touch ID unlock failed."
        }
      }
    }
  }

  private func updateMenuBarUnlockActionButton() {
    let hasText = !passwordField.stringValue.isEmpty
    let useBiometric = !hasText && MacOSBiometricHandler.shared.canUseTouchID
    let accentBlue = NSColor(srgbRed: 0.04, green: 0.39, blue: 0.84, alpha: 1.0)
    if useBiometric {
      unlockActionButton.normalBackgroundColor = accentBlue
      unlockActionButton.hoverBackgroundColor = accentBlue.withAlphaComponent(0.88)
      unlockActionButton.iconTintColor = .white
      unlockActionButton.setSymbol("touchid", fallback: "ID", pointSize: 15, toolTip: "Unlock with Touch ID")
    } else {
      unlockActionButton.normalBackgroundColor = accentBlue
      unlockActionButton.hoverBackgroundColor = accentBlue.withAlphaComponent(0.88)
      unlockActionButton.iconTintColor = .white
      unlockActionButton.setSymbol("arrow.right", fallback: "→", pointSize: 14, toolTip: "Unlock")
    }
  }

  @objc private func handleMenuBarUnlockAction() {
    if passwordField.stringValue.isEmpty && MacOSBiometricHandler.shared.canUseTouchID {
      handleMenuBarBiometricUnlock()
    } else {
      handleMenuBarPasswordUnlock()
    }
  }

  private func setMenuBarUnlockBusy(_ busy: Bool, message: String?) {
    passwordField.isEnabled = !busy
    unlockActionButton.isEnabled = !busy
    if let message = message {
      lockedStatusLabel.textColor = .secondaryLabelColor
      lockedStatusLabel.stringValue = message
    } else {
      lockedStatusLabel.textColor = .systemRed
    }
  }

  @objc private func handleOpenMainApp() {
    MacOSMenuBarAgent.shared.closePopover()
    MainFlutterWindow.shared?.showAndActivate()
  }

  @objc private func handleLockVault() {
    MainFlutterWindow.shared?.dispatchMenuCommand("lock_vault")
    MacOSMenuBarAgent.shared.setVaultUnlocked(false)
  }
}

// MARK: - macOS Login Item (SMAppService) & Background Stability (App Nap Prevention)

class MacOSBackgroundAndLoginManager {
  static let shared = MacOSBackgroundAndLoginManager()

  private let launchAtLoginDefaultsKey = "nexxpass_launch_at_login"
  private let didRequestLoginItemKey = "nexxpass_did_request_login_item"
  private let keepInBackgroundDefaultsKey = "nexxpass_keep_in_background"
  private let launchAgentLabel = "com.nexxserve.nexxpass.login"

  /// Active ProcessInfo activity token that prevents macOS App Nap from throttling
  /// the Flutter engine, Menu Bar Quick-Access Agent, AutoFill IPC responder, and
  /// background sync timers when the main window is hidden (`orderOut(nil)`).
  private var backgroundActivityToken: NSObjectProtocol?

  /// Callback invoked whenever the Launch at Login or Keep in Background state changes,
  /// allowing the native Application Menu Bar to update checkmarks immediately.
  var onStateChanged: (() -> Void)?

  /// Latched flag set if the process was started automatically at login or system auto-restart.
  private var latchedLaunchedAtLogin = false

  /// True if the process was started automatically at login or system auto-restart.
  var wasLaunchedAtLogin: Bool {
    if latchedLaunchedAtLogin {
      return true
    }
    if CommandLine.arguments.contains("--launched-at-login") {
      latchedLaunchedAtLogin = true
      return true
    }
    if let event = NSAppleEventManager.shared().currentAppleEvent,
       event.eventClass == kCoreEventClass,
       event.eventID == kAEOpenApplication,
       let prop = event.paramDescriptor(forKeyword: keyAEPropData),
       prop.enumCodeValue == keyAELaunchedAsLogInItem {
      latchedLaunchedAtLogin = true
      return true
    }
    return false
  }

  func recordLaunchNotification(_ notification: Notification) {
    _ = wasLaunchedAtLogin
    if let isDefault = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool,
       !isDefault {
      latchedLaunchedAtLogin = true
    }
  }

  /// Starts stable background mode on app launch according to user preference (default: true).
  func startStableBackgroundMode() {
    if isKeepInBackgroundEnabled() {
      acquireBackgroundActivityIfNeeded()
    } else {
      releaseBackgroundActivity()
    }
  }

  /// Re-verifies background activity assertions and Menu Bar agent after macOS wakes from sleep.
  func handleSystemDidWake() {
    MacOSMenuBarAgent.shared.setupStatusItem()
    if isKeepInBackgroundEnabled() {
      releaseBackgroundActivity()
      acquireBackgroundActivityIfNeeded()
    }
  }

  /// Automatically requests/registers Open at Login on first launch so macOS prompts/notifies
  /// the user that NexxPass can start at login and run in the Menu Bar.
  func requestLaunchAtLoginOnFirstRunIfNeeded() {
    #if DEBUG
    // Never register temporary Flutter/Xcode debug builds as a macOS Login Item
    // or LaunchAgent, which would spawn a second background instance alongside `flutter run`.
    return
    #else
    let defaults = UserDefaults.standard
    if !defaults.bool(forKey: didRequestLoginItemKey) {
      defaults.set(true, forKey: didRequestLoginItemKey)
      _ = setLaunchAtLogin(enabled: true)
    } else if defaults.object(forKey: launchAtLoginDefaultsKey) as? Bool == true {
      // Ensure login item registration remains intact across app updates/moves
      _ = setLaunchAtLogin(enabled: true)
    }
    #endif
  }

  func isKeepInBackgroundEnabled() -> Bool {
    let defaults = UserDefaults.standard
    if let explicit = defaults.object(forKey: keepInBackgroundDefaultsKey) as? Bool {
      return explicit
    }
    return true
  }

  func setKeepInBackground(enabled: Bool) {
    UserDefaults.standard.set(enabled, forKey: keepInBackgroundDefaultsKey)
    if enabled {
      acquireBackgroundActivityIfNeeded()
    } else {
      releaseBackgroundActivity()
    }
    MainFlutterWindow.shared?.notifyKeepInBackgroundChanged(enabled)
    onStateChanged?()
  }

  func isLaunchAtLoginEnabled() -> Bool {
    if #available(macOS 13.0, *) {
      let status = SMAppService.mainApp.status
      if status == .enabled {
        return true
      }
      if status == .requiresApproval {
        // Registered with macOS; awaiting or managed in System Settings > Login Items
        if let saved = UserDefaults.standard.object(forKey: launchAtLoginDefaultsKey) as? Bool {
          return saved
        }
        return true
      }
    }
    if let plistURL = launchAgentPlistURL(),
       FileManager.default.fileExists(atPath: plistURL.path) {
      return true
    }
    if let saved = UserDefaults.standard.object(forKey: launchAtLoginDefaultsKey) as? Bool {
      return saved
    }
    return false
  }

  @discardableResult
  func setLaunchAtLogin(enabled: Bool) -> Bool {
    UserDefaults.standard.set(enabled, forKey: launchAtLoginDefaultsKey)
    if enabled {
      // Launching at login starts in the background with the Menu Bar icon, so ensure both are active
      if !isKeepInBackgroundEnabled() {
        setKeepInBackground(enabled: true)
      }
      if !MacOSMenuBarAgent.shared.isEnabled {
        MacOSMenuBarAgent.shared.setEnabled(true)
      }
    }

    // Always write the LaunchAgent plist with `--launched-at-login` when enabled so macOS
    // login launches deterministically start in background + Menu Bar mode without opening
    // the main window. Also register/unregister SMAppService when supported.
    if enabled {
      let wroteAgent = writeFallbackLaunchAgent()
      if #available(macOS 13.0, *), !wroteAgent {
        try? SMAppService.mainApp.register()
      } else if #available(macOS 13.0, *), wroteAgent {
        // Avoid duplicate launch if LaunchAgent with --launched-at-login is active
        if SMAppService.mainApp.status == .enabled {
          try? SMAppService.mainApp.unregister()
        }
      }
    } else {
      removeFallbackLaunchAgent()
      if #available(macOS 13.0, *) {
        if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
          try? SMAppService.mainApp.unregister()
        }
      }
    }

    MainFlutterWindow.shared?.notifyLaunchAtLoginChanged(enabled)
    onStateChanged?()
    return true
  }

  func openSystemLoginItemsSettings() {
    if #available(macOS 13.0, *) {
      SMAppService.openSystemSettingsLoginItems()
      return
    }
    if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
      NSWorkspace.shared.open(url)
    } else if let fallbackURL = URL(string: "x-apple.systempreferences:com.apple.preferences.users") {
      NSWorkspace.shared.open(fallbackURL)
    }
  }

  // MARK: - Private Helpers

  private func acquireBackgroundActivityIfNeeded() {
    guard backgroundActivityToken == nil else { return }
    backgroundActivityToken = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiatedAllowingIdleSystemSleep],
      reason: "NexxPass Menu Bar Quick Access, AutoFill IPC responder, and background vault sync"
    )
  }

  private func releaseBackgroundActivity() {
    if let token = backgroundActivityToken {
      ProcessInfo.processInfo.endActivity(token)
      backgroundActivityToken = nil
    }
  }

  private func launchAgentPlistURL() -> URL? {
    guard let libraryDir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else {
      return nil
    }
    return libraryDir
      .appendingPathComponent("LaunchAgents", isDirectory: true)
      .appendingPathComponent("\(launchAgentLabel).plist", isDirectory: false)
  }

  private func writeFallbackLaunchAgent() -> Bool {
    guard let plistURL = launchAgentPlistURL(),
          let executablePath = Bundle.main.executablePath else {
      return false
    }
    let dirURL = plistURL.deletingLastPathComponent()
    // Self-cleaning launch script: if NexxPass.app still exists, launch it in background mode;
    // if the user moved NexxPass.app to Trash, automatically clean up browser manifests,
    // preferences, group container metadata, and this LaunchAgent plist.
    let selfCleaningScript = """
    if [ -x "$1" ]; then
      exec "$1" --launched-at-login
    else
      rm -f "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.nexxserve.nexxpass.json"
      rm -f "$HOME/Library/Application Support/Chromium/NativeMessagingHosts/com.nexxserve.nexxpass.json"
      rm -f "$HOME/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts/com.nexxserve.nexxpass.json"
      rm -f "$HOME/Library/Application Support/Microsoft Edge/NativeMessagingHosts/com.nexxserve.nexxpass.json"
      rm -f "$HOME/Library/Application Support/Vivaldi/NativeMessagingHosts/com.nexxserve.nexxpass.json"
      rm -f "$HOME/Library/Application Support/Mozilla/NativeMessagingHosts/com.nexxserve.nexxpass.json"
      rm -rf "$HOME/Library/Group Containers/group.com.nexxserve.nexxpass/Library/Application Support/com.nexxserve.nexxpass/native_messaging_ipc"
      rm -f "$HOME/Library/Group Containers/group.com.nexxserve.nexxpass/Library/Application Support/com.nexxserve.nexxpass/autofill_identities.json"
      rm -f "$HOME/.nxp.sock"
      defaults delete com.nexxserve.nexxpass >/dev/null 2>&1 || true
      rm -f "$HOME/Library/LaunchAgents/\(launchAgentLabel).plist"
    fi
    """
    do {
      try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
      let plistDict: [String: Any] = [
        "Label": launchAgentLabel,
        "ProgramArguments": ["/bin/sh", "-c", selfCleaningScript, "nexxpass-login", executablePath],
        "RunAtLoad": true,
        "KeepAlive": false,
        "ProcessType": "Interactive"
      ]
      let data = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)
      try data.write(to: plistURL, options: [.atomic])
      return true
    } catch {
      return false
    }
  }

  private func removeFallbackLaunchAgent() {
    guard let plistURL = launchAgentPlistURL() else { return }
    try? FileManager.default.removeItem(at: plistURL)
  }

  /// Removes all macOS integrations (Login Item, LaunchAgent, Browser Native Messaging manifests,
  /// AutoFill credential store identities, Keychain entries, and concealed clipboard), and optionally
  /// deletes all local vault data and moves NexxPass.app to the Trash.
  func performUninstallCleanup(
    deleteVaultData: Bool,
    moveAppToTrash: Bool = false,
    quitAfter: Bool = true
  ) {
    // 1. Unregister Login Item & remove LaunchAgent plist
    removeFallbackLaunchAgent()
    if #available(macOS 13.0, *) {
      try? SMAppService.mainApp.unregister()
    }
    releaseBackgroundActivity()

    // 2. Remove all Browser Native Messaging Host JSON manifests & IPC sockets
    BrowserExtensionManager.shared.unregisterAllNativeHostManifests()

    // 3. Remove AutoFill credential identities registered with macOS
    ASCredentialIdentityStore.shared.removeAllCredentialIdentities { _, _ in }

    // 4. Purge Keychain items (both legacy and Data Protection Keychain)
    for service in ["com.nexxserve.nexxpass.biometric", "com.nexxserve.nexxpass.autofill.ipc"] {
      let legacyQuery: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service
      ]
      SecItemDelete(legacyQuery as CFDictionary)
      let dpQuery: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecUseDataProtectionKeychain as String: true
      ]
      SecItemDelete(dpQuery as CFDictionary)
    }

    // 5. Clear pasteboard
    NSPasteboard.general.clearContents()

    // 6. Clean shared AutoFill & Native Messaging metadata files
    let fm = FileManager.default
    if let sharedDir = MacOSAutofillHandler.sharedContainerDirectory() {
      try? fm.removeItem(at: sharedDir.appendingPathComponent("autofill_identities.json"))
      try? fm.removeItem(at: sharedDir.appendingPathComponent("browser_extension_ids.json"))
      try? fm.removeItem(at: sharedDir.appendingPathComponent("native_messaging_ipc"))
    }

    // 7. Optionally wipe local vault database, Documents, Application Support, Caches, Group Container, and UserDefaults
    let realHome = BrowserExtensionManager.realHomeDirectory
    if deleteVaultData {
      // Wipe vault database (nexxpass.vault.db, -wal, -shm) and attachments in Documents
      if let docsDir = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
        if let entries = try? fm.contentsOfDirectory(at: docsDir, includingPropertiesForKeys: nil) {
          for entry in entries {
            try? fm.removeItem(at: entry)
          }
        }
      }
      if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
        try? fm.removeItem(at: appSupport.appendingPathComponent("com.nexxserve.nexxpass"))
        try? fm.removeItem(at: appSupport.appendingPathComponent("nexxpass"))
        if let entries = try? fm.contentsOfDirectory(at: appSupport, includingPropertiesForKeys: nil) {
          for entry in entries {
            try? fm.removeItem(at: entry)
          }
        }
      }
      if let cachesDir = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
        if let entries = try? fm.contentsOfDirectory(at: cachesDir, includingPropertiesForKeys: nil) {
          for entry in entries {
            try? fm.removeItem(at: entry)
          }
        }
      }
      let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      if let entries = try? fm.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: nil) {
        for entry in entries {
          try? fm.removeItem(at: entry)
        }
      }
      if let libraryDir = fm.urls(for: .libraryDirectory, in: .userDomainMask).first {
        let savedState = libraryDir.appendingPathComponent("Saved Application State", isDirectory: true)
        try? fm.removeItem(at: savedState)
      }
      if let groupURL = fm.containerURL(forSecurityApplicationGroupIdentifier: MacOSAutofillHandler.appGroupIdentifier) {
        try? fm.removeItem(at: groupURL)
      }
      try? fm.removeItem(atPath: realHome + "/Library/Application Support/com.nexxserve.nexxpass")
      try? fm.removeItem(atPath: realHome + "/Library/Group Containers/group.com.nexxserve.nexxpass")
      try? fm.removeItem(atPath: realHome + "/Library/Containers/com.nexxserve.nexxpass/Data/Documents/nexxpass.vault.db")
      try? fm.removeItem(atPath: realHome + "/Library/Containers/com.nexxserve.nexxpass/Data/Documents/nexxpass.vault.db-wal")
      try? fm.removeItem(atPath: realHome + "/Library/Containers/com.nexxserve.nexxpass/Data/Documents/nexxpass.vault.db-shm")
      if let bundleId = Bundle.main.bundleIdentifier {
        UserDefaults.standard.removePersistentDomain(forName: bundleId)
      }
      UserDefaults.standard.synchronize()
    }

    // 8. Optionally move NexxPass.app bundle to Trash / remove from /Applications
    var appPathsToRemove: [String] = [
      "/Applications/NexxPass.app",
      realHome + "/Applications/NexxPass.app"
    ]
    let runningBundlePath = Bundle.main.bundleURL.path
    if runningBundlePath.hasSuffix(".app") &&
       (runningBundlePath.hasPrefix("/Applications/") || runningBundlePath.hasPrefix(realHome + "/Applications/")) &&
       !appPathsToRemove.contains(runningBundlePath) {
      appPathsToRemove.append(runningBundlePath)
    }

    if moveAppToTrash {
      let trashDir = realHome + "/.Trash"
      for path in appPathsToRemove where fm.fileExists(atPath: path) {
        let url = URL(fileURLWithPath: path)
        if (try? fm.trashItem(at: url, resultingItemURL: nil)) == nil {
          let dest = URL(fileURLWithPath: trashDir).appendingPathComponent("NexxPass-\(Int(Date().timeIntervalSince1970)).app")
          if (try? fm.moveItem(at: url, to: dest)) == nil {
            try? fm.removeItem(at: url)
          }
        }
      }

      // Also spawn a detached post-exit cleanup shell process so if NexxPass.app was running
      // directly from /Applications, it is guaranteed to be removed right after process exit,
      // and UserDefaults / container vault files are flushed cleanly after cfprefsd releases them.
      let proc = Process()
      proc.executableURL = URL(fileURLWithPath: "/bin/sh")
      let postDeleteVaultCmd = deleteVaultData ? """
      defaults delete com.nexxserve.nexxpass >/dev/null 2>&1 || true
      rm -rf "\(realHome)/Library/Containers/com.nexxserve.nexxpass/Data/Documents/"* 2>/dev/null || true
      rm -rf "\(realHome)/Library/Containers/com.nexxserve.nexxpass/Data/Library/Application Support/"* 2>/dev/null || true
      rm -rf "\(realHome)/Library/Containers/com.nexxserve.nexxpass/Data/Library/Caches/"* 2>/dev/null || true
      rm -rf "\(realHome)/Library/Containers/com.nexxserve.nexxpass/Data/Library/Saved Application State" 2>/dev/null || true
      rm -rf "\(realHome)/Library/Containers/com.nexxserve.nexxpass/Data/tmp/"* 2>/dev/null || true
      rm -f "\(realHome)/Library/Containers/com.nexxserve.nexxpass/Data/Library/Preferences/com.nexxserve.nexxpass.plist" 2>/dev/null || true
      rm -f "\(realHome)/Library/Preferences/com.nexxserve.nexxpass.plist" 2>/dev/null || true
      """ : ""
      let script = """
      sleep 0.5
      for p in "/Applications/NexxPass.app" "\(realHome)/Applications/NexxPass.app"; do
        if [ -e "$p" ]; then
          mv -f "$p" "\(realHome)/.Trash/NexxPass-$(date +%s).app" 2>/dev/null || rm -rf "$p" 2>/dev/null || true
        fi
      done
      \(postDeleteVaultCmd)
      """
      proc.arguments = ["-c", script]
      proc.standardOutput = FileHandle.nullDevice
      proc.standardError = FileHandle.nullDevice
      try? proc.run()
    }

    if quitAfter {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
        NSApp.terminate(nil)
      }
    }
  }

  /// Presents a native macOS confirmation dialog to clean up all NexxPass integrations and uninstall.
  func presentNativeUninstallDialog() {
    let alert = NSAlert()
    alert.messageText = "Uninstall NexxPass & Clean Up macOS Integrations?"
    alert.informativeText = """
    This will remove:
    • /Applications/NexxPass.app (moved to Trash)
    • Login Item & LaunchAgent (~/Library/LaunchAgents/com.nexxserve.nexxpass.login.plist)
    • Browser Native Messaging manifests (Chrome, Brave, Edge, Firefox, Chromium, Vivaldi)
    • macOS AutoFill credential identities & Keychain keys

    Choose whether to also delete your local encrypted vault data or keep your vault backup file.
    """
    alert.alertStyle = .critical
    alert.addButton(withTitle: "Delete Everything & Uninstall App")
    alert.addButton(withTitle: "Uninstall App (Keep Vault Data)")
    alert.addButton(withTitle: "Cancel")

    let response = alert.runModal()
    if response == .alertFirstButtonReturn {
      performUninstallCleanup(deleteVaultData: true, moveAppToTrash: true, quitAfter: true)
    } else if response == .alertSecondButtonReturn {
      performUninstallCleanup(deleteVaultData: false, moveAppToTrash: true, quitAfter: true)
    }
  }
}




