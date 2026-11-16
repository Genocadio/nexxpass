import Cocoa
import FlutterMacOS
import AuthenticationServices
import LocalAuthentication
import Security
import CryptoKit
import ServiceManagement
import CoreImage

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

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if MacOSBackgroundAndLoginManager.shared.isKeepInBackgroundEnabled() {
      // Hide the main window instead of destroying the Flutter engine so the
      // Menu Bar Quick-Access Agent (NSStatusItem), AutoFill IPC responder,
      // and background sync stay responsive without App Nap throttling.
      self.orderOut(nil)
      return false
    }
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
          self.orderOut(nil)
        } else {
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

    // If launched automatically at login (--launched-at-login), start quietly
    // in the macOS Menu Bar without popping the main window over the desktop.
    if MacOSBackgroundAndLoginManager.shared.wasLaunchedAtLogin {
      DispatchQueue.main.async { [weak self] in
        self?.orderOut(nil)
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
      copyConcealed(text: text, autoClearSeconds: autoClearSecs)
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

    case "showUnlockPrompt":
      DispatchQueue.main.async {
        let openedMenu = MacOSMenuBarAgent.shared.openPopoverForUnlock()
        if !openedMenu {
          MainFlutterWindow.shared?.showAndActivate()
        }
        result(["mode": openedMenu ? "menubar" : "window"])
      }

    default:
      if !BrowserExtensionPlatformChannel.handle(call: call, result: result) {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private var clearTimer: Timer?

  /// Copies a secret to the macOS pasteboard marked concealed and local-only (`.currentHostOnly`),
  /// optionally auto-clearing it after `autoClearSeconds` if the pasteboard has not changed.
  func copyConcealed(text: String, autoClearSeconds: TimeInterval? = 30.0) {
    clearTimer?.invalidate()
    let pasteboard = NSPasteboard.general
    if #available(macOS 10.15, *) {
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
  private let ipcRequestNotification = Notification.Name("com.nexxserve.nexxpass.autofill.request")
  private let ipcResponseNotification = Notification.Name("com.nexxserve.nexxpass.autofill.response")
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

  /// Listens for on-demand single-credential & passkey ceremony requests from the Credential Provider
  /// extension and responds with an AES-256-GCM sealed payload in memory.
  private func registerOnDemandIPCObserver() {
    guard !ipcObserverRegistered else { return }
    ipcObserverRegistered = true

    DistributedNotificationCenter.default().addObserver(
      forName: ipcRequestNotification,
      object: nil,
      queue: .main
    ) { [weak self] notification in
      guard let self = self,
            let userInfo = notification.userInfo,
            let requestId = userInfo["requestId"] as? String,
            !requestId.isEmpty else {
        return
      }
      let action = (userInfo["action"] as? String) ?? "resolve_password"
      switch action {
      case "register_passkey":
        let rpId = (userInfo["rpId"] as? String) ?? ""
        let userName = (userInfo["userName"] as? String) ?? ""
        let userHandleB64u = (userInfo["userHandleB64u"] as? String) ?? ""
        let clientDataHashB64u = (userInfo["clientDataHashB64u"] as? String) ?? ""
        let recordUuid = userInfo["recordUuid"] as? String
        self.handlePasskeyRegistrationRequest(
          requestId: requestId,
          rpId: rpId,
          userName: userName,
          userHandleB64u: userHandleB64u,
          clientDataHashB64u: clientDataHashB64u,
          recordUuid: recordUuid
        )
      case "authenticate_passkey":
        let rpId = (userInfo["rpId"] as? String) ?? ""
        let credentialIdB64u = (userInfo["credentialIdB64u"] as? String) ?? ""
        let clientDataHashB64u = (userInfo["clientDataHashB64u"] as? String) ?? ""
        self.handlePasskeyAssertionRequest(
          requestId: requestId,
          rpId: rpId,
          credentialIdB64u: credentialIdB64u,
          clientDataHashB64u: clientDataHashB64u
        )
      default:
        guard let uuid = userInfo["uuid"] as? String, !uuid.isEmpty else { return }
        self.handleOnDemandCredentialRequest(requestId: requestId, uuid: uuid)
      }
    }
  }

  private func handleOnDemandCredentialRequest(requestId: String, uuid: String) {
    let fillEnabled = UserDefaults.standard.object(forKey: "nexxpass_autofill_enabled") as? Bool ?? true
    guard fillEnabled, let channel = self.channel else {
      postIPCResponse(requestId: requestId, sealedBase64: nil, error: "locked_or_disabled")
      return
    }

    channel.invokeMethod("resolveCredentialPassword", arguments: ["uuid": uuid]) { [weak self] response in
      guard let self = self else { return }
      guard let password = response as? String, !password.isEmpty else {
        self.postIPCResponse(requestId: requestId, sealedBase64: nil, error: "vault_locked_or_not_found")
        return
      }
      self.sealAndPostIPCResponse(requestId: requestId, plaintext: password)
    }
  }

  private func handlePasskeyRegistrationRequest(
    requestId: String,
    rpId: String,
    userName: String,
    userHandleB64u: String,
    clientDataHashB64u: String,
    recordUuid: String?
  ) {
    let fillEnabled = UserDefaults.standard.object(forKey: "nexxpass_autofill_enabled") as? Bool ?? true
    guard fillEnabled, let channel = self.channel else {
      postIPCResponse(requestId: requestId, sealedBase64: nil, error: "locked_or_disabled")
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

    channel.invokeMethod("registerPasskeyFromExtension", arguments: args) { [weak self] response in
      guard let self = self else { return }
      guard let responseJson = response as? String, !responseJson.isEmpty else {
        self.postIPCResponse(requestId: requestId, sealedBase64: nil, error: "passkey_registration_failed")
        return
      }
      self.sealAndPostIPCResponse(requestId: requestId, plaintext: responseJson)
    }
  }

  private func handlePasskeyAssertionRequest(
    requestId: String,
    rpId: String,
    credentialIdB64u: String,
    clientDataHashB64u: String
  ) {
    let fillEnabled = UserDefaults.standard.object(forKey: "nexxpass_autofill_enabled") as? Bool ?? true
    guard fillEnabled, let channel = self.channel else {
      postIPCResponse(requestId: requestId, sealedBase64: nil, error: "locked_or_disabled")
      return
    }

    let args: [String: Any] = [
      "rpId": rpId,
      "credentialIdB64u": credentialIdB64u,
      "clientDataHashB64u": clientDataHashB64u
    ]

    channel.invokeMethod("authenticatePasskeyFromExtension", arguments: args) { [weak self] response in
      guard let self = self else { return }
      guard let responseJson = response as? String, !responseJson.isEmpty else {
        self.postIPCResponse(requestId: requestId, sealedBase64: nil, error: "passkey_assertion_failed")
        return
      }
      self.sealAndPostIPCResponse(requestId: requestId, plaintext: responseJson)
    }
  }

  private func sealAndPostIPCResponse(requestId: String, plaintext: String) {
    guard let keyData = loadEphemeralIPCKey(requestId: requestId) else {
      postIPCResponse(requestId: requestId, sealedBase64: nil, error: "missing_ipc_key")
      return
    }
    var plainBytes = Array(plaintext.utf8)
    defer {
      for i in plainBytes.indices {
        plainBytes[i] = 0
      }
    }
    do {
      let key = SymmetricKey(data: keyData)
      let sealedBox = try AES.GCM.seal(Data(plainBytes), using: key)
      if let combined = sealedBox.combined {
        postIPCResponse(
          requestId: requestId,
          sealedBase64: combined.base64EncodedString(),
          error: nil
        )
      } else {
        postIPCResponse(requestId: requestId, sealedBase64: nil, error: "seal_failed")
      }
    } catch {
      postIPCResponse(requestId: requestId, sealedBase64: nil, error: "seal_failed")
    }
  }

  private func loadEphemeralIPCKey(requestId: String) -> Data? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: ipcKeychainService,
      kSecAttrAccount as String: requestId,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecSuccess, let data = item as? Data {
      return data
    }
    return nil
  }

  private func postIPCResponse(requestId: String, sealedBase64: String?, error: String?) {
    var info: [String: Any] = ["requestId": requestId]
    if let sealedBase64 = sealedBase64 {
      info["sealed"] = sealedBase64
    }
    if let error = error {
      info["error"] = error
    }
    DistributedNotificationCenter.default().postNotificationName(
      ipcResponseNotification,
      object: nil,
      userInfo: info,
      deliverImmediately: true
    )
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

    // Update the in-memory Menu Bar Quick-Access Agent (login items only)
    let menuBarLoginItems = sanitizedIdentities.filter { ($0["isPasskey"] as? Bool) != true }
    MacOSMenuBarAgent.shared.updateItems(menuBarLoginItems)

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
    return loadKeyData() != nil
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
    guard let keyData = loadKeyData() else {
      result(FlutterError(code: "invalidated", message: "No biometric key found in Keychain. Please use master password.", details: nil))
      return
    }

    let context = LAContext()
    let policy = getEvaluationPolicy(allowDeviceCredential: true)
    let promptReason = "Unlock NexxPass vault with Touch ID"
    let wasMainWindowVisible = MainFlutterWindow.shared?.isVisible ?? false
    MacOSMenuBarAgent.shared.setBiometricUnlockInProgress(true)

    context.evaluatePolicy(policy, localizedReason: promptReason) { (success, error) in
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
      kSecValueData as String: keyData
    ]
    if let ac = accessControl {
      addQuery[kSecAttrAccessControl as String] = ac
      addQuery[kSecUseAuthenticationContext as String] = context
    }

    var addStatus = SecItemAdd(addQuery as CFDictionary, nil)
    if addStatus != errSecSuccess {
      // If access control failed (e.g. sandbox entitlement in debug), fallback to standard protected Keychain item
      addQuery.removeValue(forKey: kSecAttrAccessControl as String)
      addQuery.removeValue(forKey: kSecUseAuthenticationContext as String)
      addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      addStatus = SecItemAdd(addQuery as CFDictionary, nil)
    }

    if addStatus == errSecSuccess {
      return true
    }

    #if DEBUG
    // Debug-only fallback for unsigned local developer testing; never enabled in Release builds.
    UserDefaults.standard.set(keyData, forKey: userDefaultsKey)
    return true
    #else
    return false
    #endif
  }

  private func loadKeyData() -> Data? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: keychainAccount,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecSuccess, let data = item as? Data {
      return data
    }
    #if DEBUG
    return UserDefaults.standard.data(forKey: userDefaultsKey)
    #else
    UserDefaults.standard.removeObject(forKey: userDefaultsKey)
    return nil
    #endif
  }

  private func destroy() {
    let deleteQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: keychainAccount
    ]
    SecItemDelete(deleteQuery as CFDictionary)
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
}

class MacOSMenuBarAgent: NSObject {
  static let shared = MacOSMenuBarAgent()

  private let menuBarEnabledDefaultsKey = "nexxpass_menu_bar_enabled"
  private var statusItem: NSStatusItem?
  private let popover = NSPopover()
  private let quickAccessVC = MacOSQuickAccessViewController()
  private(set) var items: [MenuBarCredentialItem] = []
  private(set) var isUnlocked: Bool = false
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
    guard isEnabled else { return }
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

  func setVaultUnlocked(_ unlocked: Bool) {
    self.isUnlocked = unlocked
    if !unlocked {
      self.items = []
    }
    updateStatusIcon()
    DispatchQueue.main.async { [weak self] in
      self?.quickAccessVC.reloadState()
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
      return MenuBarCredentialItem(
        uuid: uuid,
        title: title,
        username: username,
        domain: domain,
        favorite: favorite,
        hasTotp: hasTotp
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
  var normalBackgroundColor: NSColor = NSColor.labelColor.withAlphaComponent(0.07)
  var hoverBackgroundColor: NSColor = NSColor.labelColor.withAlphaComponent(0.15)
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
}

private final class MenuBarClickableCardView: NSView {
  private var isHovered = false
  private var trackingAreaRef: NSTrackingArea?
  var onClick: (() -> Void)?
  var normalColor: NSColor = NSColor.labelColor.withAlphaComponent(0.05) {
    didSet { updateColors() }
  }
  var hoverColor: NSColor = NSColor.labelColor.withAlphaComponent(0.095) {
    didSet { updateColors() }
  }
  var borderColor: NSColor = NSColor.separatorColor.withAlphaComponent(0.35) {
    didSet { updateColors() }
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.cornerRadius = 10
    if #available(macOS 10.15, *) {
      layer?.cornerCurve = .continuous
    }
    layer?.borderWidth = 0.75
    updateColors()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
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
  }

  override func mouseExited(with event: NSEvent) {
    isHovered = false
    updateColors()
  }

  override func mouseUp(with event: NSEvent) {
    guard let onClick = onClick else {
      super.mouseUp(with: event)
      return
    }
    let pt = convert(event.locationInWindow, from: nil)
    if bounds.contains(pt) {
      onClick()
    }
  }

  override func resetCursorRects() {
    if onClick != nil {
      addCursorRect(bounds, cursor: .pointingHand)
    }
  }

  func flashCopied() {
    layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.8).cgColor
    layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
      self?.updateColors()
    }
  }

  private func updateColors() {
    layer?.backgroundColor = (isHovered && onClick != nil ? hoverColor : normalColor).cgColor
    layer?.borderColor = borderColor.cgColor
  }
}

class MacOSQuickAccessViewController: NSViewController, NSSearchFieldDelegate {
  private var searchField: NSSearchField!
  private var listStackView: NSStackView!
  private var listDocumentView: MenuBarFlippedView!
  private var scrollView: NSScrollView!
  private var lockedContainer: NSView!
  private var passwordField: NSSecureTextField!
  private var unlockSubmitButton: NSButton!
  private var touchIdButton: NSButton!
  private var lockedStatusLabel: NSTextField!
  private var generatorCard: MenuBarClickableCardView!
  private var generatorPasswordLabel: NSTextField!
  private var generatorHintLabel: NSTextField!
  private var feedbackLabel: NSTextField!
  private var lockButton: MenuBarCircleButton!
  private var filteredItems: [MenuBarCredentialItem] = []
  private var currentGeneratedPassword: String = ""

  override func loadView() {
    let root = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 360, height: 460))
    root.material = .popover
    root.blendingMode = .behindWindow
    root.state = .active

    // 1. Header Bar
    let brandIconView = NSImageView(frame: NSRect(x: 16, y: 421, width: 22, height: 22))
    brandIconView.image = MacOSMenuBarAgent.makeCircularAppIcon(size: 22, isLocked: false)
    root.addSubview(brandIconView)

    let titleLabel = NSTextField(labelWithString: "NexxPass")
    titleLabel.font = NSFont.systemFont(ofSize: 14, weight: .bold)
    titleLabel.frame = NSRect(x: 44, y: 423, width: 90, height: 18)
    root.addSubview(titleLabel)

    let lockBtn = MenuBarCircleButton(
      symbolName: "lock.fill",
      fallbackTitle: "L",
      size: 28,
      pointSize: 12,
      toolTip: "Lock Vault",
      target: self,
      action: #selector(handleLockVault)
    )
    lockBtn.frame = NSRect(x: 248, y: 418, width: 28, height: 28)
    self.lockButton = lockBtn
    root.addSubview(lockBtn)

    let openAppBtn = MenuBarCircleButton(
      symbolName: "arrow.up.forward.app",
      fallbackTitle: "↗",
      size: 28,
      pointSize: 12.5,
      toolTip: "Open NexxPass",
      target: self,
      action: #selector(handleOpenMainApp)
    )
    openAppBtn.frame = NSRect(x: 282, y: 418, width: 28, height: 28)
    root.addSubview(openAppBtn)

    let quitBtn = MenuBarCircleButton(
      symbolName: "power",
      fallbackTitle: "⏻",
      size: 28,
      pointSize: 12,
      toolTip: "Quit NexxPass",
      target: self,
      action: #selector(handleQuitApp)
    )
    quitBtn.frame = NSRect(x: 316, y: 418, width: 28, height: 28)
    root.addSubview(quitBtn)

    let headerDivider = NSBox(frame: NSRect(x: 16, y: 409, width: 328, height: 1))
    headerDivider.boxType = .separator
    root.addSubview(headerDivider)

    // 2. Search Bar (Unlocked)
    let search = NSSearchField(frame: NSRect(x: 16, y: 372, width: 328, height: 28))
    search.placeholderString = "Search logins, usernames, domains…"
    search.delegate = self
    self.searchField = search
    root.addSubview(search)

    // 3. Scrollable Credentials List (Unlocked)
    let scroll = NSScrollView(frame: NSRect(x: 16, y: 112, width: 328, height: 252))
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true

    let docView = MenuBarFlippedView(frame: NSRect(x: 0, y: 0, width: 328, height: 252))
    self.listDocumentView = docView

    let stack = NSStackView(frame: NSRect(x: 0, y: 0, width: 328, height: 0))
    stack.orientation = .vertical
    stack.alignment = .leading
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

    // 4. Locked State View (Direct Password + Touch ID Unlock in Menu Bar)
    let locked = NSView(frame: NSRect(x: 16, y: 112, width: 328, height: 288))

    let lockHeroBg = NSView(frame: NSRect(x: 140, y: 214, width: 48, height: 48))
    lockHeroBg.wantsLayer = true
    lockHeroBg.layer?.cornerRadius = 24
    lockHeroBg.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
    if #available(macOS 11.0, *),
       let lockHeroImg = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Vault Locked") {
      let iv = NSImageView(frame: NSRect(x: 13, y: 13, width: 22, height: 22))
      let config = NSImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
      iv.image = lockHeroImg.withSymbolConfiguration(config) ?? lockHeroImg
      iv.contentTintColor = .controlAccentColor
      lockHeroBg.addSubview(iv)
    }
    locked.addSubview(lockHeroBg)

    let lockTitle = NSTextField(labelWithString: "Vault is Locked")
    lockTitle.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
    lockTitle.alignment = .center
    lockTitle.frame = NSRect(x: 16, y: 186, width: 296, height: 20)
    locked.addSubview(lockTitle)

    let lockMsg = NSTextField(labelWithString: "Unlock with master password or Touch ID")
    lockMsg.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
    lockMsg.textColor = .secondaryLabelColor
    lockMsg.alignment = .center
    lockMsg.frame = NSRect(x: 16, y: 164, width: 296, height: 16)
    locked.addSubview(lockMsg)

    let pwField = NSSecureTextField(frame: NSRect(x: 24, y: 122, width: 280, height: 30))
    pwField.placeholderString = "Master password"
    pwField.bezelStyle = .roundedBezel
    pwField.font = NSFont.systemFont(ofSize: 13)
    pwField.target = self
    pwField.action = #selector(handleMenuBarPasswordUnlock)
    self.passwordField = pwField
    locked.addSubview(pwField)

    let unlockBtn = NSButton(title: "Unlock", target: self, action: #selector(handleMenuBarPasswordUnlock))
    unlockBtn.bezelStyle = .rounded
    unlockBtn.keyEquivalent = "\r"
    if #available(macOS 11.0, *) {
      unlockBtn.hasDestructiveAction = false
    }
    unlockBtn.frame = NSRect(x: 24, y: 80, width: 134, height: 30)
    self.unlockSubmitButton = unlockBtn
    locked.addSubview(unlockBtn)

    let touchBtn = NSButton(title: "Touch ID", target: self, action: #selector(handleMenuBarBiometricUnlock))
    touchBtn.bezelStyle = .rounded
    if #available(macOS 11.0, *),
       let fpImg = NSImage(systemSymbolName: "touchid", accessibilityDescription: "Touch ID") {
      touchBtn.image = fpImg
      touchBtn.imagePosition = .imageLeading
    }
    touchBtn.frame = NSRect(x: 170, y: 80, width: 134, height: 30)
    self.touchIdButton = touchBtn
    locked.addSubview(touchBtn)

    let lockErr = NSTextField(labelWithString: "")
    lockErr.font = NSFont.systemFont(ofSize: 11, weight: .medium)
    lockErr.textColor = .systemRed
    lockErr.alignment = .center
    lockErr.lineBreakMode = .byTruncatingTail
    lockErr.frame = NSRect(x: 16, y: 50, width: 296, height: 18)
    self.lockedStatusLabel = lockErr
    locked.addSubview(lockErr)

    self.lockedContainer = locked
    root.addSubview(locked)

    // 5. Quick Password Generator Card (Click anywhere to copy + circular regenerate icon)
    let genCard = MenuBarClickableCardView(frame: NSRect(x: 16, y: 40, width: 328, height: 60))
    genCard.toolTip = "Click to copy generated password"
    genCard.onClick = { [weak self] in
      self?.handleCopyGeneratedPassword()
    }
    self.generatorCard = genCard

    let genTitle = NSTextField(labelWithString: "PASSWORD GENERATOR")
    genTitle.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
    genTitle.textColor = .secondaryLabelColor
    genTitle.frame = NSRect(x: 12, y: 37, width: 160, height: 14)
    genCard.addSubview(genTitle)

    let genHint = NSTextField(labelWithString: "Click to copy")
    genHint.font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
    genHint.textColor = .tertiaryLabelColor
    genHint.alignment = .right
    genHint.frame = NSRect(x: 176, y: 37, width: 102, height: 14)
    self.generatorHintLabel = genHint
    genCard.addSubview(genHint)

    let pwLabel = NSTextField(labelWithString: "")
    pwLabel.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
    pwLabel.lineBreakMode = .byTruncatingMiddle
    pwLabel.frame = NSRect(x: 12, y: 11, width: 268, height: 18)
    self.generatorPasswordLabel = pwLabel
    genCard.addSubview(pwLabel)

    let regenBtn = MenuBarCircleButton(
      symbolName: "arrow.clockwise",
      fallbackTitle: "↻",
      size: 28,
      pointSize: 12,
      toolTip: "Regenerate Password",
      target: self,
      action: #selector(handleRegeneratePassword)
    )
    regenBtn.frame = NSRect(x: 288, y: 16, width: 28, height: 28)
    genCard.addSubview(regenBtn)

    root.addSubview(genCard)

    // 6. Footer Status Strip
    let feedback = NSTextField(labelWithString: "Concealed clipboard • 30s auto-clear")
    feedback.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
    feedback.textColor = .secondaryLabelColor
    feedback.alignment = .center
    feedback.lineBreakMode = .byTruncatingTail
    feedback.frame = NSRect(x: 16, y: 12, width: 328, height: 16)
    self.feedbackLabel = feedback
    root.addSubview(feedback)

    self.view = root
    regenerateQuickPassword()
    reloadState()
  }

  func controlTextDidChange(_ obj: Notification) {
    applySearchFilter()
  }

  func reloadState() {
    guard isViewLoaded else { return }
    let agent = MacOSMenuBarAgent.shared
    if agent.isUnlocked {
      scrollView.isHidden = false
      searchField.isHidden = false
      lockedContainer.isHidden = true
      searchField.isEnabled = true
      lockButton.isEnabled = true
      applySearchFilter()
    } else {
      scrollView.isHidden = true
      searchField.isHidden = true
      lockedContainer.isHidden = false
      searchField.isEnabled = false
      lockButton.isEnabled = false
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
        emptyLabel.widthAnchor.constraint(equalToConstant: 320),
        emptyLabel.heightAnchor.constraint(equalToConstant: 40)
      ])
      listStackView.addArrangedSubview(emptyLabel)
      listDocumentView.frame = NSRect(x: 0, y: 0, width: 328, height: 252)
      return
    }

    let visibleItems = Array(filteredItems.prefix(30))
    for (index, item) in visibleItems.enumerated() {
      let row = MenuBarClickableCardView(frame: NSRect(x: 0, y: 0, width: 320, height: 52))
      row.onClick = { [weak self] in
        self?.copyPasswordForIndex(index)
      }

      // Monogram badge
      let avatar = NSView(frame: NSRect(x: 10, y: 10, width: 32, height: 32))
      avatar.wantsLayer = true
      avatar.layer?.cornerRadius = 16
      avatar.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.15).cgColor
      let initial = String(item.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)).uppercased()
      let avatarLabel = NSTextField(labelWithString: initial.isEmpty ? "•" : initial)
      avatarLabel.font = NSFont.systemFont(ofSize: 13, weight: .bold)
      avatarLabel.textColor = .controlAccentColor
      avatarLabel.alignment = .center
      avatarLabel.frame = NSRect(x: 0, y: 7, width: 32, height: 18)
      avatar.addSubview(avatarLabel)
      row.addSubview(avatar)

      let titleText = item.favorite ? "★ \(item.title)" : item.title
      let titleField = NSTextField(labelWithString: titleText)
      titleField.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
      titleField.lineBreakMode = .byTruncatingTail
      let textWidth: CGFloat = item.hasTotp ? 168 : 198
      titleField.frame = NSRect(x: 50, y: 27, width: textWidth, height: 16)
      row.addSubview(titleField)

      let subText = item.username.isEmpty ? item.domain : item.username
      let subField = NSTextField(labelWithString: subText)
      subField.font = NSFont.systemFont(ofSize: 11, weight: .regular)
      subField.textColor = .secondaryLabelColor
      subField.lineBreakMode = .byTruncatingTail
      subField.frame = NSRect(x: 50, y: 9, width: textWidth, height: 15)
      row.addSubview(subField)

      if item.hasTotp {
        let userBtn = MenuBarCircleButton(
          symbolName: "person",
          fallbackTitle: "U",
          size: 26,
          pointSize: 11,
          toolTip: "Copy Username",
          target: self,
          action: #selector(handleCopyUsername(_:))
        )
        userBtn.tag = index
        userBtn.frame = NSRect(x: 226, y: 13, width: 26, height: 26)
        row.addSubview(userBtn)

        let passBtn = MenuBarCircleButton(
          symbolName: "key.fill",
          fallbackTitle: "P",
          size: 26,
          pointSize: 11,
          toolTip: "Copy Password (Concealed)",
          target: self,
          action: #selector(handleCopyPassword(_:))
        )
        passBtn.tag = index
        passBtn.frame = NSRect(x: 256, y: 13, width: 26, height: 26)
        row.addSubview(passBtn)

        let totpBtn = MenuBarCircleButton(
          symbolName: "clock",
          fallbackTitle: "2F",
          size: 26,
          pointSize: 11,
          toolTip: "Copy 2FA Code",
          target: self,
          action: #selector(handleCopyTotp(_:))
        )
        totpBtn.tag = index
        totpBtn.frame = NSRect(x: 286, y: 13, width: 26, height: 26)
        row.addSubview(totpBtn)
      } else {
        let userBtn = MenuBarCircleButton(
          symbolName: "person",
          fallbackTitle: "U",
          size: 26,
          pointSize: 11,
          toolTip: "Copy Username",
          target: self,
          action: #selector(handleCopyUsername(_:))
        )
        userBtn.tag = index
        userBtn.frame = NSRect(x: 256, y: 13, width: 26, height: 26)
        row.addSubview(userBtn)

        let passBtn = MenuBarCircleButton(
          symbolName: "key.fill",
          fallbackTitle: "P",
          size: 26,
          pointSize: 11,
          toolTip: "Copy Password (Concealed)",
          target: self,
          action: #selector(handleCopyPassword(_:))
        )
        passBtn.tag = index
        passBtn.frame = NSRect(x: 286, y: 13, width: 26, height: 26)
        row.addSubview(passBtn)
      }

      row.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        row.widthAnchor.constraint(equalToConstant: 320),
        row.heightAnchor.constraint(equalToConstant: 52)
      ])
      listStackView.addArrangedSubview(row)
    }

    let contentHeight = max(252, CGFloat(visibleItems.count) * 58.0)
    listDocumentView.frame = NSRect(x: 0, y: 0, width: 328, height: contentHeight)
  }

  private func regenerateQuickPassword() {
    let upper = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
    let lower = Array("abcdefghijkmnopqrstuvwxyz")
    let digits = Array("23456789")
    let symbols = Array("!@#$%^&*-_=+")
    let all = upper + lower + digits + symbols

    var bytes = [UInt8](repeating: 0, count: 20)
    _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)

    var chars: [Character] = [
      upper[Int(bytes[0]) % upper.count],
      lower[Int(bytes[1]) % lower.count],
      digits[Int(bytes[2]) % digits.count],
      symbols[Int(bytes[3]) % symbols.count]
    ]
    for i in 4..<20 {
      chars.append(all[Int(bytes[i]) % all.count])
    }
    // Fisher-Yates shuffle using CSPRNG bytes
    var shuffleBytes = [UInt8](repeating: 0, count: 20)
    _ = SecRandomCopyBytes(kSecRandomDefault, shuffleBytes.count, &shuffleBytes)
    for i in stride(from: chars.count - 1, through: 1, by: -1) {
      let j = Int(shuffleBytes[i]) % (i + 1)
      chars.swapAt(i, j)
    }

    currentGeneratedPassword = String(chars)
    generatorPasswordLabel?.stringValue = currentGeneratedPassword
  }

  private func showFeedback(_ message: String) {
    feedbackLabel?.stringValue = message
    feedbackLabel?.textColor = .controlAccentColor
  }

  @objc private func handleRegeneratePassword() {
    regenerateQuickPassword()
    showFeedback("Generated fresh 20-char password")
  }

  @objc private func handleCopyGeneratedPassword() {
    guard !currentGeneratedPassword.isEmpty else { return }
    MacOSPlatformChannelHandler.shared.copyConcealed(
      text: currentGeneratedPassword,
      autoClearSeconds: 30.0
    )
    generatorCard?.flashCopied()
    generatorHintLabel?.stringValue = "Copied!"
    generatorHintLabel?.textColor = .controlAccentColor
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
      self?.generatorHintLabel?.stringValue = "Click to copy"
      self?.generatorHintLabel?.textColor = .tertiaryLabelColor
    }
    showFeedback("✓ Copied generated password (clears in 30s)")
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
        self.showFeedback("✓ Copied password for \(item.title) (30s)")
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
          self.feedbackLabel?.stringValue = "Concealed clipboard • 30s auto-clear"
          self.feedbackLabel?.textColor = .secondaryLabelColor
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
          self.feedbackLabel?.stringValue = "Concealed clipboard • 30s auto-clear"
          self.feedbackLabel?.textColor = .secondaryLabelColor
        } else {
          self.lockedStatusLabel.stringValue = error ?? "Touch ID unlock failed."
        }
      }
    }
  }

  private func setMenuBarUnlockBusy(_ busy: Bool, message: String?) {
    passwordField.isEnabled = !busy
    unlockSubmitButton.isEnabled = !busy
    touchIdButton.isEnabled = !busy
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
    showFeedback("Vault locked")
  }

  @objc private func handleQuitApp() {
    NSApp.terminate(nil)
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

  /// True if the process was started automatically at login or system auto-restart.
  var wasLaunchedAtLogin: Bool {
    if CommandLine.arguments.contains("--launched-at-login") {
      return true
    }
    if let event = NSAppleEventManager.shared().currentAppleEvent,
       event.eventClass == kCoreEventClass,
       event.eventID == kAEOpenApplication,
       let prop = event.paramDescriptor(forKeyword: keyAEPropData),
       prop.enumCodeValue == keyAELaunchedAsLogInItem {
      return true
    }
    return false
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
    let defaults = UserDefaults.standard
    if !defaults.bool(forKey: didRequestLoginItemKey) {
      defaults.set(true, forKey: didRequestLoginItemKey)
      _ = setLaunchAtLogin(enabled: true)
    } else if defaults.object(forKey: launchAtLoginDefaultsKey) as? Bool == true {
      // Ensure login item registration remains intact across app updates/moves
      _ = setLaunchAtLogin(enabled: true)
    }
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
    var registeredViaSMAppService = false

    if #available(macOS 13.0, *) {
      do {
        if enabled {
          if SMAppService.mainApp.status != .enabled {
            try SMAppService.mainApp.register()
          }
          removeFallbackLaunchAgent()
          registeredViaSMAppService = true
        } else {
          if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
            try SMAppService.mainApp.unregister()
          }
          removeFallbackLaunchAgent()
          registeredViaSMAppService = true
        }
      } catch {
        // In ad-hoc or unsigned debug builds, SMAppService.mainApp.register() may throw
        // Invalid argument / entitlement error. Fall back cleanly to LaunchAgent plist.
        registeredViaSMAppService = false
      }
    }

    if !registeredViaSMAppService {
      if enabled {
        _ = writeFallbackLaunchAgent()
      } else {
        removeFallbackLaunchAgent()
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
    do {
      try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
      let plistDict: [String: Any] = [
        "Label": launchAgentLabel,
        "ProgramArguments": [executablePath, "--launched-at-login"],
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
}




