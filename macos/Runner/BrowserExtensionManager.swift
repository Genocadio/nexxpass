import AppKit
import CryptoKit
import FlutterMacOS
import Foundation
import Security

/// Manages browser extension support on macOS
/// 
/// Responsible for:
/// - Detecting installed browser extensions
/// - Checking native messaging host status
/// - Managing extension permissions & IDs
/// - Listing connected browsers
/// - Bridging authenticated Unix domain socket IPC from nexxpass_native_host
class BrowserExtensionManager {
  static let shared = BrowserExtensionManager()

  static let defaultChromiumExtensionId = "eekmfpjpmljkcaonbgkngdminlblkhog"
  static let defaultFirefoxExtensionId = "nexxpass@nexxserve.com"

  private let fileManager = FileManager.default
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

  private func verifySocketPeer(clientFd: Int32) -> Bool {
    var peerUid: uid_t = 0
    var peerGid: gid_t = 0
    guard Darwin.getpeereid(clientFd, &peerUid, &peerGid) == 0,
          peerUid == Darwin.getuid() else {
      return false
    }

    var token = audit_token_t()
    var tokenLen = socklen_t(MemoryLayout<audit_token_t>.size)
    guard Darwin.getsockopt(clientFd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &tokenLen) == 0,
          Int(tokenLen) == MemoryLayout<audit_token_t>.size else {
      return false
    }

    let tokenData = withUnsafeBytes(of: &token) { Data($0) }
    let attrs: [CFString: Any] = [kSecGuestAttributeAudit: tokenData]
    var peerCodeRef: SecCode?
    guard SecCodeCopyGuestWithAttributes(nil, attrs as CFDictionary, [], &peerCodeRef) == errSecSuccess,
          let peerCode = peerCodeRef else {
      return false
    }

    var staticCodeRef: SecStaticCode?
    guard SecCodeCopyStaticCode(peerCode, [], &staticCodeRef) == errSecSuccess,
          let staticCode = staticCodeRef else {
      return false
    }

    var pathUrlRef: CFURL?
    guard SecCodeCopyPath(staticCode, [], &pathUrlRef) == errSecSuccess,
          let peerUrl = (pathUrlRef as URL?)?.resolvingSymlinksInPath() else {
      return false
    }

    let expectedUrl = URL(fileURLWithPath: Self.nativeHostBinaryPath).resolvingSymlinksInPath()
    guard peerUrl.path == expectedUrl.path else {
      return false
    }

    // Verify code signature validity of the connecting native host binary
    guard SecCodeCheckValidity(peerCode, [], nil) == errSecSuccess else {
      return false
    }

    return true
  }

  private func handleSocketClient(clientFd: Int32) {
    guard verifySocketPeer(clientFd: clientFd),
          let header = readExactBytes(fd: clientFd, count: 4) else {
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

  /// Revoke access for a specific browser extension (clears registration, allowed flag, and session,
  /// and marks the browser as revoked so it stops auto-re-requesting until the user explicitly requests access).
  func revokeBrowserAccess(extensionId: String, browser: String? = nil) {
    let defaults = UserDefaults.standard
    var allowedExtensions = defaults.array(forKey: "NexxPass_AllowedExtensions") as? [String] ?? []
    allowedExtensions.removeAll { $0 == extensionId }
    defaults.set(allowedExtensions, forKey: "NexxPass_AllowedExtensions")

    var revokedBrowserKey: String? = nil
    if let browserKey = browser?.lowercased(), !browserKey.isEmpty {
      defaults.set(false, forKey: Self.browserAllowedKey(browserKey))
      defaults.set(true, forKey: Self.browserRevokedKey(browserKey))
      defaults.removeObject(forKey: Self.browserIdKey(browserKey))
      defaults.removeObject(forKey: Self.browserPairingHashKey(browserKey))
      activeSessions.removeValue(forKey: browserKey)
      sessionDeniedBrowsers.insert(browserKey)
      revokedBrowserKey = browserKey
    } else {
      for key in ["chrome", "firefox", "edge", "safari", "brave", "chromium"] {
        if let id = defaults.string(forKey: Self.browserIdKey(key)), id == extensionId {
          defaults.set(false, forKey: Self.browserAllowedKey(key))
          defaults.set(true, forKey: Self.browserRevokedKey(key))
          defaults.removeObject(forKey: Self.browserIdKey(key))
          defaults.removeObject(forKey: Self.browserPairingHashKey(key))
          activeSessions.removeValue(forKey: key)
          sessionDeniedBrowsers.insert(key)
          revokedBrowserKey = key
        }
      }
    }
    platformChannel?.invokeMethod("revokeBrowserExtensionSession", arguments: revokedBrowserKey)
    registerNativeHost()
  }

  /// Whether all browsers are allowed or only explicitly registered/allowed browsers
  func getAllowAllBrowsers() -> Bool {
    return UserDefaults.standard.bool(forKey: "NexxPass_AllowAllBrowsers")
  }

  /// Updates ONLY the connection policy without wiping existing allowed browser sessions.
  func setAllowAllBrowsers(_ allowAll: Bool) {
    UserDefaults.standard.set(allowAll, forKey: "NexxPass_AllowAllBrowsers")
    registerNativeHost()
  }

  func isBrowserAllowed(_ browserKey: String) -> Bool {
    return UserDefaults.standard.bool(forKey: Self.browserAllowedKey(browserKey.lowercased()))
  }

  func setBrowserAllowed(browser: String, allowed: Bool) {
    let key = browser.lowercased()
    UserDefaults.standard.set(allowed, forKey: Self.browserAllowedKey(key))
    if allowed {
      UserDefaults.standard.set(false, forKey: Self.browserRevokedKey(key))
      sessionDeniedBrowsers.remove(key)
    } else {
      UserDefaults.standard.set(true, forKey: Self.browserRevokedKey(key))
      UserDefaults.standard.removeObject(forKey: Self.browserPairingHashKey(key))
      sessionDeniedBrowsers.insert(key)
      platformChannel?.invokeMethod("revokeBrowserExtensionSession", arguments: key)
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

  private static func browserRevokedKey(_ key: String) -> String {
    "NexxPass_BrowserRevoked_\(key)"
  }

  private static func browserPromptedKey(_ key: String) -> String {
    "NexxPass_BrowserPrompted_\(key)"
  }

  private static func browserPairingHashKey(_ key: String) -> String {
    "NexxPass_BrowserPairingHash_\(key)"
  }

  private static func browserTeamIdKey(_ key: String) -> String {
    "NexxPass_BrowserTeamId_\(key)"
  }

  private static func computePairingHashAndFingerprint(_ base64Key: String?) -> (hash: String, fingerprint: String)? {
    guard let raw = base64Key?.trimmingCharacters(in: .whitespacesAndNewlines),
          !raw.isEmpty,
          let data = Data(base64Encoded: raw),
          data.count >= 16 else {
      return nil
    }
    let digest = SHA256.hash(data: data)
    let hex = digest.map { String(format: "%02x", $0) }.joined()
    let upper = Array(hex.uppercased().prefix(6))
    let fp = "\(upper[0])\(upper[1])-\(upper[2])\(upper[3])-\(upper[4])\(upper[5])"
    return (hex, fp)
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

  private func handleNativeHostEnvelope(_ userInfo: [AnyHashable: Any]) {
    guard let requestId = userInfo["requestId"] as? String,
          let payload = userInfo["payload"] as? String,
          let data = payload.data(using: .utf8),
          let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
      return
    }

    let messageId = (json["id"] as? String) ?? ""
    let action = (json["action"] as? String) ?? ""
    let params = (json["params"] as? [String: Any]) ?? [:]
    let incomingPairingKey = params["clientPairingKey"] as? String
    let incomingPairing = Self.computePairingHashAndFingerprint(incomingPairingKey)
    let callerBrowser = ((userInfo["callerBrowser"] as? String) ?? "unknown").lowercased()
    let callerDisplayName = (userInfo["callerDisplayName"] as? String) ?? ""
    let callerBundleId = (userInfo["callerBundleId"] as? String) ?? ""
    let callerTeamId = (userInfo["callerTeamId"] as? String) ?? ""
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

    let defaults = UserDefaults.standard
    let allowAll = getAllowAllBrowsers()
    let allowed = defaults.bool(forKey: Self.browserAllowedKey(callerBrowser))
    let revoked = defaults.bool(forKey: Self.browserRevokedKey(callerBrowser)) || sessionDeniedBrowsers.contains(callerBrowser)

    // Explicit user-initiated access request from the extension UI ("Request Access" button)
    if action == "requestAccess" {
      guard callerBrowser != "unknown" else {
        postNativeHostResponse(
          requestId: requestId,
          obj: makeErrorPayload(id: messageId, code: "BROWSER_NOT_ALLOWED", message: "Unrecognized browser cannot request access.")
        )
        return
      }
      defaults.set(false, forKey: Self.browserRevokedKey(callerBrowser))
      sessionDeniedBrowsers.remove(callerBrowser)

      if allowAll {
        defaults.set(true, forKey: Self.browserAllowedKey(callerBrowser))
        let extIdToSave = callerExtensionId.isEmpty
          ? ((callerBrowser == "firefox" || callerBrowser == "zen") ? Self.defaultFirefoxExtensionId : Self.defaultChromiumExtensionId)
          : callerExtensionId
        defaults.set(extIdToSave, forKey: Self.browserIdKey(callerBrowser))
        if let pairHash = incomingPairing?.hash {
          defaults.set(pairHash, forKey: Self.browserPairingHashKey(callerBrowser))
        }
        if !callerTeamId.isEmpty {
          defaults.set(callerTeamId, forKey: Self.browserTeamIdKey(callerBrowser))
        }
        registerNativeHost()
        postNativeHostResponse(
          requestId: requestId,
          obj: [
            "version": "1.0",
            "id": messageId,
            "success": true,
            "data": ["accessState": "allowed"],
            "timestamp": Int64(Date().timeIntervalSince1970 * 1000)
          ]
        )
        return
      }

      var queue = pendingApprovals[callerBrowser] ?? []
      queue.append((requestId: requestId, messageId: messageId, json: json, extensionId: callerExtensionId, sessionId: callerSessionId))
      pendingApprovals[callerBrowser] = queue
      if !activeApprovalBrowsers.contains(callerBrowser) {
        activeApprovalBrowsers.insert(callerBrowser)
        DispatchQueue.main.async { [weak self] in
          self?.promptBrowserApproval(
            for: callerBrowser,
            displayNameOverride: callerDisplayName,
            bundleId: callerBundleId,
            teamId: callerTeamId,
            extensionId: callerExtensionId,
            pairingHash: incomingPairing?.hash,
            pairingFingerprint: incomingPairing?.fingerprint
          )
        }
      }
      return
    }

    // Track per-browser session differentiation for allowed browsers
    if callerBrowser != "unknown" && !revoked {
      let nowIso = ISO8601DateFormatter().string(from: Date())
      activeSessions[callerBrowser] = (sessionId: callerSessionId, lastConnected: nowIso)
      recordRequest(extensionId: callerBrowser)
    }

    if callerBrowser == "unknown" {
      postNativeHostResponse(
        requestId: requestId,
        obj: makeErrorPayload(
          id: messageId,
          code: "BROWSER_NOT_ALLOWED",
          message: "Unrecognized browser is not allowed to connect."
        )
      )
      return
    }

    // Revoked browsers stay revoked without auto-re-requesting until user explicitly clicks "Request Access"
    if revoked {
      postNativeHostResponse(
        requestId: requestId,
        obj: makeErrorPayload(
          id: messageId,
          code: "EXTENSION_REVOKED",
          message: "Access for this browser was revoked in NexxPass settings."
        )
      )
      return
    }

    if !allowed {
      if allowAll {
        // Auto-allow and persist session so switching policies later preserves configured browsers
        defaults.set(true, forKey: Self.browserAllowedKey(callerBrowser))
        let extIdToSave = callerExtensionId.isEmpty
          ? ((callerBrowser == "firefox" || callerBrowser == "zen") ? Self.defaultFirefoxExtensionId : Self.defaultChromiumExtensionId)
          : callerExtensionId
        defaults.set(extIdToSave, forKey: Self.browserIdKey(callerBrowser))
        if let pairHash = incomingPairing?.hash {
          defaults.set(pairHash, forKey: Self.browserPairingHashKey(callerBrowser))
        }
        if !callerTeamId.isEmpty {
          defaults.set(callerTeamId, forKey: Self.browserTeamIdKey(callerBrowser))
        }
        registerNativeHost()
      } else {
        // 'Ask each time': prompt once on brand-new browser install; afterwards report APPROVAL_REQUIRED
        // so the extension shows its state cleanly instead of spamming prompts.
        let alreadyPrompted = defaults.bool(forKey: Self.browserPromptedKey(callerBrowser))
        if alreadyPrompted {
          postNativeHostResponse(
            requestId: requestId,
            obj: makeErrorPayload(
              id: messageId,
              code: "APPROVAL_REQUIRED",
              message: "This browser needs approval in NexxPass to connect."
            )
          )
          return
        }

        defaults.set(true, forKey: Self.browserPromptedKey(callerBrowser))
        var queue = pendingApprovals[callerBrowser] ?? []
        queue.append((requestId: requestId, messageId: messageId, json: json, extensionId: callerExtensionId, sessionId: callerSessionId))
        pendingApprovals[callerBrowser] = queue

        if !activeApprovalBrowsers.contains(callerBrowser) {
          activeApprovalBrowsers.insert(callerBrowser)
          DispatchQueue.main.async { [weak self] in
            self?.promptBrowserApproval(
              for: callerBrowser,
              displayNameOverride: callerDisplayName,
              bundleId: callerBundleId,
              teamId: callerTeamId,
              extensionId: callerExtensionId,
              pairingHash: incomingPairing?.hash,
              pairingFingerprint: incomingPairing?.fingerprint
            )
          }
        }
        return
      }
    } else {
      let registeredId = defaults.string(forKey: Self.browserIdKey(callerBrowser)) ?? ""
      let idMatches = registeredId.isEmpty || callerExtensionId.isEmpty || registeredId == callerExtensionId
      let savedPairingHash = defaults.string(forKey: Self.browserPairingHashKey(callerBrowser)) ?? ""
      let pairingMatches = savedPairingHash.isEmpty || incomingPairing == nil || savedPairingHash == incomingPairing?.hash
      let savedTeamId = defaults.string(forKey: Self.browserTeamIdKey(callerBrowser)) ?? ""
      let teamMatches = savedTeamId.isEmpty || callerTeamId.isEmpty || savedTeamId == callerTeamId

      if !idMatches || !pairingMatches || !teamMatches {
        postNativeHostResponse(
          requestId: requestId,
          obj: makeErrorPayload(
            id: messageId,
            code: "EXTENSION_REVOKED",
            message: "Browser pairing session is no longer valid. Request access again in NexxPass."
          )
        )
        return
      }
      if savedPairingHash.isEmpty, let pairHash = incomingPairing?.hash {
        defaults.set(pairHash, forKey: Self.browserPairingHashKey(callerBrowser))
      }
      if savedTeamId.isEmpty, !callerTeamId.isEmpty {
        defaults.set(callerTeamId, forKey: Self.browserTeamIdKey(callerBrowser))
      }
    }

    forwardToFlutterChannel(requestId: requestId, messageId: messageId, action: action, callerBrowser: callerBrowser, json: json)
  }

  private func promptBrowserApproval(
    for browserKey: String,
    displayNameOverride: String = "",
    bundleId: String = "",
    teamId: String = "",
    extensionId: String,
    pairingHash: String? = nil,
    pairingFingerprint: String? = nil
  ) {
    let displayName: String
    switch browserKey {
    case "chrome": displayName = "Google Chrome"
    case "edge": displayName = "Microsoft Edge"
    case "firefox": displayName = "Mozilla Firefox"
    case "zen": displayName = "Zen Browser"
    case "brave": displayName = "Brave"
    case "arc": displayName = "Arc"
    case "vivaldi": displayName = "Vivaldi"
    case "opera": displayName = "Opera"
    case "chromium": displayName = "Chromium"
    case "safari": displayName = "Safari"
    default: displayName = !displayNameOverride.isEmpty ? displayNameOverride : browserKey.capitalized
    }

    let isCustomFork = !["chrome", "edge", "firefox", "zen", "brave", "arc", "vivaldi", "opera", "chromium", "safari"].contains(browserKey)
    var detailParts: [String] = []
    if isCustomFork && !bundleId.isEmpty {
      detailParts.append("Bundle ID: \(bundleId)")
    }
    if isCustomFork && !teamId.isEmpty {
      detailParts.append("Apple Team ID: \(teamId)")
    }
    if let fp = pairingFingerprint, !fp.isEmpty {
      detailParts.append("Pairing Fingerprint: \(fp)")
    }
    let detailSuffix = detailParts.isEmpty ? "" : "\n" + detailParts.joined(separator: "\n")

    let alert = NSAlert()
    alert.messageText = "Allow \(displayName) to connect?"
    if extensionId.isEmpty {
      alert.informativeText = "The NexxPass browser extension in \(displayName) is requesting access to your vault for autofill and password generation.\(detailSuffix)"
    } else {
      alert.informativeText = "The NexxPass browser extension in \(displayName) (\(extensionId)) is requesting access to your vault for autofill and password generation.\(detailSuffix)"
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
      UserDefaults.standard.set(false, forKey: Self.browserRevokedKey(browserKey))
      UserDefaults.standard.set(true, forKey: Self.browserPromptedKey(browserKey))
      let extIdToSave = extensionId.isEmpty
        ? ((browserKey == "firefox" || browserKey == "zen") ? Self.defaultFirefoxExtensionId : Self.defaultChromiumExtensionId)
        : extensionId
      UserDefaults.standard.set(extIdToSave, forKey: Self.browserIdKey(browserKey))
      if let pairHash = pairingHash, !pairHash.isEmpty {
        UserDefaults.standard.set(pairHash, forKey: Self.browserPairingHashKey(browserKey))
      }
      if !teamId.isEmpty {
        UserDefaults.standard.set(teamId, forKey: Self.browserTeamIdKey(browserKey))
      }
      sessionDeniedBrowsers.remove(browserKey)
      registerNativeHost()
      for item in queued {
        let action = (item.json["action"] as? String) ?? ""
        if action == "requestAccess" {
          postNativeHostResponse(
            requestId: item.requestId,
            obj: [
              "version": "1.0",
              "id": item.messageId,
              "success": true,
              "data": ["accessState": "allowed"],
              "timestamp": Int64(Date().timeIntervalSince1970 * 1000)
            ]
          )
        } else {
          forwardToFlutterChannel(
            requestId: item.requestId,
            messageId: item.messageId,
            action: action,
            callerBrowser: browserKey,
            json: item.json
          )
        }
      }
    } else {
      UserDefaults.standard.set(false, forKey: Self.browserAllowedKey(browserKey))
      UserDefaults.standard.set(true, forKey: Self.browserRevokedKey(browserKey))
      UserDefaults.standard.set(true, forKey: Self.browserPromptedKey(browserKey))
      UserDefaults.standard.removeObject(forKey: Self.browserPairingHashKey(browserKey))
      UserDefaults.standard.removeObject(forKey: Self.browserTeamIdKey(browserKey))
      sessionDeniedBrowsers.insert(browserKey)
      for item in queued {
        postNativeHostResponse(
          requestId: item.requestId,
          obj: makeErrorPayload(
            id: item.messageId,
            code: "EXTENSION_REVOKED",
            message: "Access for '\(displayName)' was denied."
          )
        )
      }
    }
  }

  private func forwardToFlutterChannel(
    requestId: String,
    messageId: String,
    action: String,
    callerBrowser: String,
    json: [String: Any]
  ) {
    var enriched = json
    enriched["_callerBrowser"] = callerBrowser
    if let channel = platformChannel {
      channel.invokeMethod("onBrowserExtensionRequest", arguments: enriched) { [weak self] reply in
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
    }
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
