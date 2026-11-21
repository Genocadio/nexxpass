import AppKit
import FlutterMacOS
import Foundation

/// Manages browser extension support on macOS
/// 
/// Responsible for:
/// - Detecting installed browser extensions
/// - Checking native messaging host status
/// - Managing extension permissions & IDs
/// - Listing connected browsers
/// - Bridging DistributedNotificationCenter IPC from nexxpass_native_host
class BrowserExtensionManager {
  static let shared = BrowserExtensionManager()

  static let defaultChromiumExtensionId = "eekmfpjpmljkcaonbgkngdminlblkhog"
  static let defaultFirefoxExtensionId = "nexxpass@nexxserve.com"

  private let fileManager = FileManager.default
  private static let ipcRequestNotification = Notification.Name("com.nexxserve.nexxpass.nativehost.request")
  private static let ipcResponseNotification = Notification.Name("com.nexxserve.nexxpass.nativehost.response")
  private var bridgeStarted = false
  private weak var platformChannel: FlutterMethodChannel?
  private var activeSessions: [String: (sessionId: String, lastConnected: String)] = [:]
  private var sessionDeniedBrowsers: Set<String> = []
  private var pendingApprovals: [String: [(requestId: String, messageId: String, json: [String: Any], extensionId: String, sessionId: String)]] = [:]
  private var activeApprovalBrowsers: Set<String> = []
  private var pendingSocketReplies: [String: ([String: Any]) -> Void] = [:]
  private var serverSocketFd: Int32 = -1
  private let socketQueue = DispatchQueue(label: "com.nexxserve.nexxpass.nativehost.socket", qos: .userInitiated)

  static var realHomeDirectory: String {
    if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
      return String(cString: dir)
    }
    return NSHomeDirectory()
  }

  static var nativeHostBinaryPath: String {
    Bundle.main.bundlePath + "/Contents/MacOS/nexxpass_native_host"
  }

  // MARK: - Public Methods

  func startNativeMessagingBridge(channel: FlutterMethodChannel) {
    self.platformChannel = channel
    guard !bridgeStarted else { return }
    bridgeStarted = true

    if UserDefaults.standard.object(forKey: "NexxPass_BrowserExtensionEnabled") as? Bool ?? true {
      registerNativeHost()
    }

    startUnixSocketListener()

    DistributedNotificationCenter.default().addObserver(
      forName: Self.ipcRequestNotification,
      object: nil,
      queue: .main
    ) { [weak self] notification in
      self?.handleNativeHostNotification(notification)
    }
  }

  static var nativeHostSocketPath: String {
    return NSHomeDirectory() + "/.nxp.sock"
  }

  private func startUnixSocketListener() {
    socketQueue.async { [weak self] in
      guard let self = self else { return }
      let sockPath = Self.nativeHostSocketPath
      unlink(sockPath)

      let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
      guard fd >= 0 else { return }

      var addr = sockaddr_un()
      addr.sun_family = sa_family_t(AF_UNIX)
      let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
      let pathBytes = Array(sockPath.utf8CString)
      guard pathBytes.count <= maxLen else {
        Darwin.close(fd)
        return
      }
      withUnsafeMutableBytes(of: &addr.sun_path) { rawPtr in
        rawPtr.baseAddress?.copyMemory(from: pathBytes, byteCount: pathBytes.count)
      }

      let addrLen = socklen_t(MemoryLayout<sa_family_t>.size + pathBytes.count)
      let bindRes = withUnsafePointer(to: &addr) { ptr -> Int32 in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
          Darwin.bind(fd, sockPtr, addrLen)
        }
      }
      guard bindRes == 0 else {
        Darwin.close(fd)
        return
      }
      Darwin.chmod(sockPath, 0o600)
      guard Darwin.listen(fd, 16) == 0 else {
        Darwin.close(fd)
        return
      }

      self.serverSocketFd = fd
      while self.serverSocketFd >= 0 {
        let clientFd = Darwin.accept(fd, nil, nil)
        if clientFd < 0 {
          if errno == EINTR { continue }
          break
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
          self?.handleSocketClient(clientFd: clientFd)
        }
      }
    }
  }

  private func handleSocketClient(clientFd: Int32) {
    guard let header = readExactBytes(fd: clientFd, count: 4) else {
      Darwin.close(clientFd)
      return
    }
    let length = header.withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
    guard length > 0, length <= 1024 * 1024,
          let frameData = readExactBytes(fd: clientFd, count: Int(length)),
          let envelope = (try? JSONSerialization.jsonObject(with: frameData)) as? [String: Any],
          let requestId = envelope["requestId"] as? String else {
      Darwin.close(clientFd)
      return
    }

    DispatchQueue.main.async { [weak self] in
      guard let self = self else {
        Darwin.close(clientFd)
        return
      }
      self.pendingSocketReplies[requestId] = { responseObj in
        DispatchQueue.global(qos: .userInitiated).async {
          if let respData = try? JSONSerialization.data(withJSONObject: responseObj) {
            var lenLE = UInt32(respData.count).littleEndian
            var out = Data(bytes: &lenLE, count: 4)
            out.append(respData)
            _ = self.writeAllBytes(fd: clientFd, data: out)
          }
          Darwin.close(clientFd)
        }
      }
      self.handleNativeHostEnvelope(envelope)
    }
  }

  private func readExactBytes(fd: Int32, count: Int) -> Data? {
    var buf = Data(count: count)
    var received = 0
    let ok = buf.withUnsafeMutableBytes { rawPtr -> Bool in
      guard let base = rawPtr.baseAddress else { return false }
      while received < count {
        let n = Darwin.read(fd, base.advanced(by: received), count - received)
        if n <= 0 { return false }
        received += n
      }
      return true
    }
    return ok ? buf : nil
  }

  private func writeAllBytes(fd: Int32, data: Data) -> Bool {
    var sent = 0
    return data.withUnsafeBytes { rawPtr -> Bool in
      guard let base = rawPtr.baseAddress else { return false }
      while sent < data.count {
        let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
        if n <= 0 { return false }
        sent += n
      }
      return true
    }
  }

  /// Check if the native messaging host is properly installed and registered
  func checkNativeMessagingHostStatus() -> Bool {
    guard fileManager.isExecutableFile(atPath: Self.nativeHostBinaryPath) else {
      return false
    }
    for path in [
      Self.chromeNativeHostPath,
      Self.firefoxNativeHostPath,
      Self.edgeNativeHostPath,
      Self.braveNativeHostPath,
      Self.chromiumNativeHostPath
    ] {
      if fileManager.fileExists(atPath: path) {
        return true
      }
    }
    return false
  }

  /// Get list of connected browsers with their extension information
  func getConnectedBrowsers() -> [[String: Any]] {
    var browsers: [[String: Any]] = []

    // Check Chrome
    if let chromeBrowser = getChromeBrowserInfo() {
      browsers.append(chromeBrowser)
    }

    // Check Firefox
    if let firefoxBrowser = getFirefoxBrowserInfo() {
      browsers.append(firefoxBrowser)
    }

    // Check Safari (if available)
    if let safariBrowser = getSafariBrowserInfo() {
      browsers.append(safariBrowser)
    }

    // Check Edge
    if let edgeBrowser = getEdgeBrowserInfo() {
      browsers.append(edgeBrowser)
    }

    // Check Brave
    if isAppInstalled(bundleId: "com.brave.Browser") {
      browsers.append(buildBrowserInfo(
        key: "brave",
        name: "Brave",
        bundleId: "com.brave.Browser",
        extensionId: UserDefaults.standard.string(forKey: Self.browserIdKey("brave")) ?? ""
      ))
    }

    // Check Chromium
    if isAppInstalled(bundleId: "org.chromium.Chromium") {
      browsers.append(buildBrowserInfo(
        key: "chromium",
        name: "Chromium",
        bundleId: "org.chromium.Chromium",
        extensionId: UserDefaults.standard.string(forKey: Self.browserIdKey("chromium")) ?? ""
      ))
    }

    return browsers
  }

  /// Revoke access for a specific browser extension (clears registration, allowed flag, and session)
  func revokeBrowserAccess(extensionId: String, browser: String? = nil) {
    let defaults = UserDefaults.standard
    var allowedExtensions = defaults.array(forKey: "NexxPass_AllowedExtensions") as? [String] ?? []
    allowedExtensions.removeAll { $0 == extensionId }
    defaults.set(allowedExtensions, forKey: "NexxPass_AllowedExtensions")

    if let browserKey = browser?.lowercased(), !browserKey.isEmpty {
      defaults.set(false, forKey: Self.browserAllowedKey(browserKey))
      defaults.removeObject(forKey: Self.browserIdKey(browserKey))
      activeSessions.removeValue(forKey: browserKey)
    } else {
      for key in ["chrome", "firefox", "edge", "safari", "brave", "chromium"] {
        if let id = defaults.string(forKey: Self.browserIdKey(key)), id == extensionId {
          defaults.set(false, forKey: Self.browserAllowedKey(key))
          defaults.removeObject(forKey: Self.browserIdKey(key))
          activeSessions.removeValue(forKey: key)
        }
      }
    }
    platformChannel?.invokeMethod("revokeBrowserExtensionSession", arguments: nil)
    registerNativeHost()
  }

  /// Whether all browsers are allowed or only explicitly registered/allowed browsers
  func getAllowAllBrowsers() -> Bool {
    return UserDefaults.standard.bool(forKey: "NexxPass_AllowAllBrowsers")
  }

  func setAllowAllBrowsers(_ allowAll: Bool) {
    UserDefaults.standard.set(allowAll, forKey: "NexxPass_AllowAllBrowsers")
    if !allowAll {
      let knownBrowsers = ["chrome", "firefox", "edge", "safari", "brave", "chromium"]
      let allKeys = Set(knownBrowsers).union(activeSessions.keys.map { $0.lowercased() })
      for key in allKeys {
        UserDefaults.standard.set(false, forKey: Self.browserAllowedKey(key))
      }
      UserDefaults.standard.removeObject(forKey: "NexxPass_AllowedExtensions")
      platformChannel?.invokeMethod("revokeBrowserExtensionSession", arguments: nil)
    }
    registerNativeHost()
  }

  func isBrowserAllowed(_ browserKey: String) -> Bool {
    if getAllowAllBrowsers() { return true }
    return UserDefaults.standard.bool(forKey: Self.browserAllowedKey(browserKey.lowercased()))
  }

  func setBrowserAllowed(browser: String, allowed: Bool) {
    let key = browser.lowercased()
    UserDefaults.standard.set(allowed, forKey: Self.browserAllowedKey(key))
    if allowed {
      sessionDeniedBrowsers.remove(key)
    } else {
      sessionDeniedBrowsers.insert(key)
      platformChannel?.invokeMethod("revokeBrowserExtensionSession", arguments: nil)
    }
    registerNativeHost()
  }

  /// Generates a shell command that installs the native messaging host manifests
  /// into the user's real ~/Library/Application Support directories (useful when
  /// App Sandbox prevents direct writes outside the app container).
  func getManifestInstallCommand() -> String {
    let origins = collectAllowedChromiumOrigins()
    let defaults = UserDefaults.standard
    let firefoxId = defaults.string(forKey: "NexxPass_FirefoxExtensionId") ?? ""

    let ffAllowed = firefoxId.isEmpty ? Self.defaultFirefoxExtensionId : firefoxId
    let hostBin = Self.nativeHostBinaryPath.replacingOccurrences(of: "'", with: "'\\''")

    let chromiumJson = (try? JSONSerialization.data(withJSONObject: [
      "name": "com.nexxserve.nexxpass",
      "description": "NexxPass native messaging host",
      "path": hostBin,
      "type": "stdio",
      "allowed_origins": origins
    ], options: [.prettyPrinted]))
      .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"

    let firefoxJson = (try? JSONSerialization.data(withJSONObject: [
      "name": "com.nexxserve.nexxpass",
      "description": "NexxPass native messaging host",
      "path": hostBin,
      "type": "stdio",
      "allowed_extensions": [ffAllowed]
    ], options: [.prettyPrinted]))
      .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"

    return """
    mkdir -p "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts" "$HOME/Library/Application Support/Microsoft Edge/NativeMessagingHosts" "$HOME/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts" "$HOME/Library/Application Support/Chromium/NativeMessagingHosts" "$HOME/Library/Application Support/Mozilla/NativeMessagingHosts" && \
    cat <<'EOF' > "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.nexxserve.nexxpass.json"
    \(chromiumJson)
    EOF
    cp "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.nexxserve.nexxpass.json" "$HOME/Library/Application Support/Microsoft Edge/NativeMessagingHosts/com.nexxserve.nexxpass.json" && \
    cp "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.nexxserve.nexxpass.json" "$HOME/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts/com.nexxserve.nexxpass.json" && \
    cp "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.nexxserve.nexxpass.json" "$HOME/Library/Application Support/Chromium/NativeMessagingHosts/com.nexxserve.nexxpass.json" && \
    cat <<'EOF' > "$HOME/Library/Application Support/Mozilla/NativeMessagingHosts/com.nexxserve.nexxpass.json"
    \(firefoxJson)
    EOF
    """
  }

  private static func browserAllowedKey(_ key: String) -> String {
    "NexxPass_BrowserAllowed_\(key)"
  }

  private static func browserIdKey(_ key: String) -> String {
    switch key {
    case "chrome": return "NexxPass_ChromeExtensionId"
    case "edge": return "NexxPass_EdgeExtensionId"
    case "firefox": return "NexxPass_FirefoxExtensionId"
    default: return "NexxPass_ExtensionId_\(key)"
    }
  }

  /// Enable or disable browser extension support
  func setBrowserExtensionEnabled(_ enabled: Bool) {
    let defaults = UserDefaults.standard
    defaults.set(enabled, forKey: "NexxPass_BrowserExtensionEnabled")
  }

  /// Return configured extension IDs and native host binary path
  func getExtensionConfig() -> [String: Any] {
    let defaults = UserDefaults.standard
    return [
      "chromeExtensionId": defaults.string(forKey: "NexxPass_ChromeExtensionId") ?? "",
      "edgeExtensionId": defaults.string(forKey: "NexxPass_EdgeExtensionId") ?? "",
      "firefoxExtensionId": defaults.string(forKey: "NexxPass_FirefoxExtensionId") ?? "",
      "nativeHostPath": Self.nativeHostBinaryPath,
      "nativeHostInstalled": fileManager.isExecutableFile(atPath: Self.nativeHostBinaryPath),
      "chromeManifestPath": Self.chromeNativeHostPath,
      "firefoxManifestPath": Self.firefoxNativeHostPath,
      "edgeManifestPath": Self.edgeNativeHostPath
    ]
  }

  /// Save extension ID for a browser ("chrome", "edge", or "firefox"), mark it allowed, and re-register manifests
  func setExtensionId(browser: String, extensionId: String) {
    let defaults = UserDefaults.standard
    let key = browser.lowercased()
    let trimmed = extensionId.trimmingCharacters(in: .whitespacesAndNewlines)
    defaults.set(trimmed, forKey: Self.browserIdKey(key))
    if !trimmed.isEmpty {
      defaults.set(true, forKey: Self.browserAllowedKey(key))
    }
    registerNativeHost()
  }

  private func handleNativeHostNotification(_ notification: Notification) {
    guard let userInfo = notification.userInfo else { return }
    handleNativeHostEnvelope(userInfo)
  }

  private func handleNativeHostEnvelope(_ userInfo: [AnyHashable: Any]) {
    guard let requestId = userInfo["requestId"] as? String,
          let payload = userInfo["payload"] as? String,
          let data = payload.data(using: .utf8),
          let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
      return
    }

    let messageId = (json["id"] as? String) ?? ""
    let action = (json["action"] as? String) ?? ""
    let callerBrowser = ((userInfo["callerBrowser"] as? String) ?? "unknown").lowercased()
    let callerExtensionId = (userInfo["callerExtensionId"] as? String) ?? ""
    let callerSessionId = (userInfo["callerSessionId"] as? String) ?? ""

    let enabled = UserDefaults.standard.object(forKey: "NexxPass_BrowserExtensionEnabled") as? Bool ?? true
    guard enabled else {
      postNativeHostResponse(
        requestId: requestId,
        obj: makeErrorPayload(id: messageId, code: "EXTENSION_DISABLED", message: "Browser extension support is disabled in NexxPass settings.")
      )
      return
    }

    // Track per-browser session differentiation
    if callerBrowser != "unknown" {
      let nowIso = ISO8601DateFormatter().string(from: Date())
      activeSessions[callerBrowser] = (sessionId: callerSessionId, lastConnected: nowIso)
      recordRequest(extensionId: callerBrowser)
    }

    // Enforce browser policy: Allow all vs Only allowed/registered browsers (KeePass-style approval prompt)
    if !getAllowAllBrowsers() && action != "ping" {
      let allowed = UserDefaults.standard.bool(forKey: Self.browserAllowedKey(callerBrowser))
      let registeredId = UserDefaults.standard.string(forKey: Self.browserIdKey(callerBrowser)) ?? ""
      let idMatches = registeredId.isEmpty || callerExtensionId.isEmpty || registeredId == callerExtensionId

      if callerBrowser == "unknown" || sessionDeniedBrowsers.contains(callerBrowser) || (allowed && !idMatches) {
        postNativeHostResponse(
          requestId: requestId,
          obj: makeErrorPayload(
            id: messageId,
            code: "BROWSER_NOT_ALLOWED",
            message: "Browser '\(callerBrowser)' is not allowed to connect to NexxPass."
          )
        )
        return
      }

      if !allowed {
        var queue = pendingApprovals[callerBrowser] ?? []
        queue.append((requestId: requestId, messageId: messageId, json: json, extensionId: callerExtensionId, sessionId: callerSessionId))
        pendingApprovals[callerBrowser] = queue

        if !activeApprovalBrowsers.contains(callerBrowser) {
          activeApprovalBrowsers.insert(callerBrowser)
          DispatchQueue.main.async { [weak self] in
            self?.promptBrowserApproval(for: callerBrowser, extensionId: callerExtensionId)
          }
        }
        return
      }
    }

    forwardToFlutterChannel(requestId: requestId, messageId: messageId, action: action, json: json)
  }

  private func promptBrowserApproval(for browserKey: String, extensionId: String) {
    let displayName: String
    switch browserKey {
    case "chrome": displayName = "Google Chrome"
    case "edge": displayName = "Microsoft Edge"
    case "firefox": displayName = "Mozilla Firefox"
    case "brave": displayName = "Brave"
    case "chromium": displayName = "Chromium"
    case "safari": displayName = "Safari"
    default: displayName = browserKey.capitalized
    }

    let alert = NSAlert()
    alert.messageText = "Allow \(displayName) to connect?"
    if extensionId.isEmpty {
      alert.informativeText = "The NexxPass browser extension in \(displayName) is requesting access to your vault for autofill and password generation."
    } else {
      alert.informativeText = "The NexxPass browser extension in \(displayName) (\(extensionId)) is requesting access to your vault for autofill and password generation."
    }
    alert.alertStyle = .informational
    alert.addButton(withTitle: "Allow")
    alert.addButton(withTitle: "Deny")
    alert.window.level = .floating

    let response = alert.runModal()
    let approved = (response == .alertFirstButtonReturn)
    activeApprovalBrowsers.remove(browserKey)

    let queued = pendingApprovals.removeValue(forKey: browserKey) ?? []
    if approved {
      UserDefaults.standard.set(true, forKey: Self.browserAllowedKey(browserKey))
      let extIdToSave = extensionId.isEmpty
        ? (browserKey == "firefox" ? Self.defaultFirefoxExtensionId : Self.defaultChromiumExtensionId)
        : extensionId
      UserDefaults.standard.set(extIdToSave, forKey: Self.browserIdKey(browserKey))
      sessionDeniedBrowsers.remove(browserKey)
      registerNativeHost()
      for item in queued {
        let action = (item.json["action"] as? String) ?? ""
        forwardToFlutterChannel(
          requestId: item.requestId,
          messageId: item.messageId,
          action: action,
          json: item.json
        )
      }
    } else {
      UserDefaults.standard.set(false, forKey: Self.browserAllowedKey(browserKey))
      sessionDeniedBrowsers.insert(browserKey)
      for item in queued {
        postNativeHostResponse(
          requestId: item.requestId,
          obj: makeErrorPayload(
            id: item.messageId,
            code: "BROWSER_NOT_ALLOWED",
            message: "Connection from '\(displayName)' was denied by user."
          )
        )
      }
    }
  }

  private func forwardToFlutterChannel(
    requestId: String,
    messageId: String,
    action: String,
    json: [String: Any]
  ) {
    if let channel = platformChannel {
      channel.invokeMethod("onBrowserExtensionRequest", arguments: json) { [weak self] reply in
        guard let self = self else { return }
        if let replyDict = reply as? [String: Any] {
          self.postNativeHostResponse(requestId: requestId, obj: replyDict)
        } else if action == "ping" || action == "getVaultStatus" {
          self.postNativeHostResponse(
            requestId: requestId,
            obj: [
              "version": "1.0",
              "id": messageId,
              "success": true,
              "data": ["status": "locked", "vaultStatus": "locked"],
              "timestamp": Int64(Date().timeIntervalSince1970 * 1000)
            ]
          )
        } else {
          self.postNativeHostResponse(
            requestId: requestId,
            obj: self.makeErrorPayload(id: messageId, code: "VAULT_LOCKED", message: "Unlock NexxPass desktop app to continue.")
          )
        }
      }
    } else {
      postNativeHostResponse(
        requestId: requestId,
        obj: makeErrorPayload(id: messageId, code: "APP_NOT_READY", message: "NexxPass window is not ready.")
      )
    }
  }

  private func makeErrorPayload(id: String, code: String, message: String) -> [String: Any] {
    return [
      "version": "1.0",
      "id": id,
      "success": false,
      "error": ["code": code, "message": message],
      "timestamp": Int64(Date().timeIntervalSince1970 * 1000)
    ]
  }

  private func postNativeHostResponse(requestId: String, obj: [String: Any]) {
    if let socketReply = pendingSocketReplies.removeValue(forKey: requestId) {
      socketReply(obj)
      return
    }
    guard let data = try? JSONSerialization.data(withJSONObject: obj),
          let jsonString = String(data: data, encoding: .utf8) else {
      return
    }
    DistributedNotificationCenter.default().postNotificationName(
      Self.ipcResponseNotification,
      object: nil,
      userInfo: [
        "requestId": requestId,
        "payload": jsonString
      ],
      deliverImmediately: true
    )
  }

  // MARK: - Private Methods - Chrome

  private func buildBrowserInfo(
    key: String,
    name: String,
    bundleId: String,
    extensionId: String
  ) -> [String: Any] {
    let isRunning = isAppRunning(bundleId: bundleId)
    let isRegistered = !extensionId.isEmpty
    let isAllowed = isBrowserAllowed(key)
    let session = activeSessions[key]

    return [
      "key": key,
      "name": name,
      "bundleId": bundleId,
      "extensionId": extensionId,
      "isRegistered": isRegistered,
      "isAllowed": isAllowed,
      "isConnected": isRunning && (session != nil),
      "sessionId": session?.sessionId ?? "",
      "lastConnected": session?.lastConnected ?? "",
      "requestCount": getRequestCount(for: key),
      "platform": "macOS"
    ]
  }

  private func getChromeBrowserInfo() -> [String: Any]? {
    guard isAppInstalled(bundleId: "com.google.Chrome") else {
      return nil
    }
    return buildBrowserInfo(
      key: "chrome",
      name: "Chrome",
      bundleId: "com.google.Chrome",
      extensionId: getChromeExtensionId() ?? ""
    )
  }

  private func getChromeExtensionId() -> String? {
    let defaults = UserDefaults.standard
    return defaults.string(forKey: "NexxPass_ChromeExtensionId")
  }

  // MARK: - Private Methods - Firefox

  private func getFirefoxBrowserInfo() -> [String: Any]? {
    guard isAppInstalled(bundleId: "org.mozilla.firefox") else {
      return nil
    }
    return buildBrowserInfo(
      key: "firefox",
      name: "Firefox",
      bundleId: "org.mozilla.firefox",
      extensionId: getFirefoxExtensionId() ?? ""
    )
  }

  private func getFirefoxExtensionId() -> String? {
    let defaults = UserDefaults.standard
    return defaults.string(forKey: "NexxPass_FirefoxExtensionId")
  }

  // MARK: - Private Methods - Safari

  private func getSafariBrowserInfo() -> [String: Any]? {
    guard isAppInstalled(bundleId: "com.apple.Safari") else {
      return nil
    }
    return buildBrowserInfo(
      key: "safari",
      name: "Safari",
      bundleId: "com.apple.Safari",
      extensionId: "safari-builtin"
    )
  }

  // MARK: - Private Methods - Edge

  private func getEdgeBrowserInfo() -> [String: Any]? {
    guard isAppInstalled(bundleId: "com.microsoft.edgemac") else {
      return nil
    }
    return buildBrowserInfo(
      key: "edge",
      name: "Microsoft Edge",
      bundleId: "com.microsoft.edgemac",
      extensionId: getEdgeExtensionId() ?? ""
    )
  }

  private func getEdgeExtensionId() -> String? {
    let defaults = UserDefaults.standard
    return defaults.string(forKey: "NexxPass_EdgeExtensionId")
  }

  // MARK: - Utility Methods

  private func isAppInstalled(bundleId: String) -> Bool {
    return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) != nil
  }

  private func isAppRunning(bundleId: String) -> Bool {
    let workspace = NSWorkspace.shared
    let runningApps = workspace.runningApplications
    return runningApps.contains { $0.bundleIdentifier == bundleId }
  }

  private func getRequestCount(for extensionId: String) -> Int {
    let defaults = UserDefaults.standard
    let key = "NexxPass_RequestCount_\(extensionId)"
    return defaults.integer(forKey: key)
  }

  func recordRequest(extensionId: String) {
    let defaults = UserDefaults.standard
    let key = "NexxPass_RequestCount_\(extensionId)"
    let count = defaults.integer(forKey: key)
    defaults.set(count + 1, forKey: key)
  }

  // MARK: - Paths

  static var chromeNativeHostPath: String {
    realHomeDirectory + "/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.nexxserve.nexxpass.json"
  }

  static var firefoxNativeHostPath: String {
    realHomeDirectory + "/Library/Application Support/Mozilla/NativeMessagingHosts/com.nexxserve.nexxpass.json"
  }

  static var edgeNativeHostPath: String {
    realHomeDirectory + "/Library/Application Support/Microsoft Edge/NativeMessagingHosts/com.nexxserve.nexxpass.json"
  }

  static var braveNativeHostPath: String {
    realHomeDirectory + "/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts/com.nexxserve.nexxpass.json"
  }

  static var chromiumNativeHostPath: String {
    realHomeDirectory + "/Library/Application Support/Chromium/NativeMessagingHosts/com.nexxserve.nexxpass.json"
  }

  static var vivaldiNativeHostPath: String {
    realHomeDirectory + "/Library/Application Support/Vivaldi/NativeMessagingHosts/com.nexxserve.nexxpass.json"
  }

  static var safariExtensionPath: String {
    realHomeDirectory + "/Library/Safari/LocalStorage/nexxpass"
  }

  /// Removes all installed browser Native Messaging Host manifests and IPC socket files
  func unregisterAllNativeHostManifests() {
    if serverSocketFd >= 0 {
      Darwin.close(serverSocketFd)
      serverSocketFd = -1
    }
    unlink(Self.nativeHostSocketPath)
    let manifestPaths = [
      Self.chromeNativeHostPath,
      Self.firefoxNativeHostPath,
      Self.edgeNativeHostPath,
      Self.braveNativeHostPath,
      Self.chromiumNativeHostPath,
      Self.vivaldiNativeHostPath
    ]
    for path in manifestPaths {
      try? fileManager.removeItem(atPath: path)
    }
  }

  private func collectAllowedChromiumOrigins() -> [String] {
    let defaults = UserDefaults.standard
    var allowedOrigins: [String] = ["chrome-extension://\(Self.defaultChromiumExtensionId)/"]
    for key in ["chrome", "edge", "brave", "chromium"] {
      if let extId = defaults.string(forKey: Self.browserIdKey(key)),
         !extId.isEmpty {
        let origin = "chrome-extension://\(extId)/"
        if !allowedOrigins.contains(origin) {
          allowedOrigins.append(origin)
        }
      }
    }
    return allowedOrigins
  }

  // MARK: - Native Host Installation

  /// Register the native messaging host with Chrome, Edge, Brave, Chromium, and Firefox
  func registerNativeHost() {
    registerChromiumNativeHost(
      hostDir: Self.realHomeDirectory + "/Library/Application Support/Google/Chrome/NativeMessagingHosts",
      label: "Chrome"
    )
    registerChromiumNativeHost(
      hostDir: Self.realHomeDirectory + "/Library/Application Support/Microsoft Edge/NativeMessagingHosts",
      label: "Edge"
    )
    registerChromiumNativeHost(
      hostDir: Self.realHomeDirectory + "/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts",
      label: "Brave"
    )
    registerChromiumNativeHost(
      hostDir: Self.realHomeDirectory + "/Library/Application Support/Chromium/NativeMessagingHosts",
      label: "Chromium"
    )
    registerFirefoxNativeHost()
  }

  private func registerChromiumNativeHost(hostDir: String, label: String) {
    do {
      try fileManager.createDirectory(
        atPath: hostDir,
        withIntermediateDirectories: true,
        attributes: nil
      )

      let hostPath = hostDir + "/com.nexxserve.nexxpass.json"
      let appPath = Self.nativeHostBinaryPath
      let allowedOrigins = collectAllowedChromiumOrigins()

      let hostConfig: [String: Any] = [
        "name": "com.nexxserve.nexxpass",
        "description": "NexxPass native messaging host",
        "path": appPath,
        "type": "stdio",
        "allowed_origins": allowedOrigins
      ]

      if let jsonData = try? JSONSerialization.data(withJSONObject: hostConfig, options: .prettyPrinted) {
        try jsonData.write(to: URL(fileURLWithPath: hostPath), options: .atomic)
      }
    } catch {
      print("Failed to register \(label) native host: \(error)")
    }
  }

  private func registerFirefoxNativeHost() {
    let hostDir = Self.realHomeDirectory + "/Library/Application Support/Mozilla/NativeMessagingHosts"
    
    do {
      try fileManager.createDirectory(
        atPath: hostDir,
        withIntermediateDirectories: true,
        attributes: nil
      )

      let hostPath = hostDir + "/com.nexxserve.nexxpass.json"
      let appPath = Self.nativeHostBinaryPath
      let firefoxId = UserDefaults.standard.string(forKey: "NexxPass_FirefoxExtensionId")
      let allowedExtension = (firefoxId?.isEmpty == false) ? firefoxId! : Self.defaultFirefoxExtensionId

      let hostConfig: [String: Any] = [
        "name": "com.nexxserve.nexxpass",
        "description": "NexxPass native messaging host",
        "path": appPath,
        "type": "stdio",
        "allowed_extensions": [allowedExtension]
      ]

      if let jsonData = try? JSONSerialization.data(withJSONObject: hostConfig, options: .prettyPrinted) {
        try jsonData.write(to: URL(fileURLWithPath: hostPath), options: .atomic)
      }
    } catch {
      print("Failed to register Firefox native host: \(error)")
    }
  }
}
