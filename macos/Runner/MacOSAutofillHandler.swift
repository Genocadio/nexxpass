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
      // Whether NexxPass is turned on in System Settings › AutoFill &
      // Passwords. Without the credential provider extension (no Apple
      // developer certificate) this is false, which is accurate.
      ASCredentialIdentityStore.shared.getState { state in
        DispatchQueue.main.async { result(state.isEnabled) }
      }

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
      // A site on the blocklist stays in the menu bar but never reaches
      // AutoFill (the app marks it `autofill: false`).
      guard (r["autofill"] as? Bool) != false else { return nil }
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
