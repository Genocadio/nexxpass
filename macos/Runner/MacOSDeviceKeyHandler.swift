import FlutterMacOS
import Foundation
import Security

/// Keeps the device Secret Key (`lib/services/device_key_service.dart`,
/// `docs/vault-format.md` §10) in the Keychain, never next to the vault.
///
/// Team-signed builds use the data-protection Keychain (this device only,
/// never synced). Builds without a developer team cannot, so they use the
/// login keychain: encrypted under the Mac login password, outside the app's
/// container. After each rebuild of such a build macOS asks once for the
/// login password before handing the key back ("Always Allow").
///
/// A key found in the login keychain moves to the data-protection Keychain
/// as soon as that one accepts writes.
final class MacOSDeviceKeyHandler {
  static let shared = MacOSDeviceKeyHandler()

  static let channelName = "com.nexxserve.nexxpass/device_key"
  private let service = "com.nexxserve.nexxpass.device-key"
  private let account = "vault"
  /// Keychain calls can wait on a login-password prompt: never on main.
  private let queue = DispatchQueue(label: "com.nexxserve.nexxpass.device-key")

  func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "UNAVAILABLE", message: nil, details: nil))
        return
      }
      let reply: (Any?) -> Void = { value in DispatchQueue.main.async { result(value) } }
      switch call.method {
      case "read":
        self.queue.async { reply(self.read().map { FlutterStandardTypedData(bytes: $0) }) }
      case "write":
        guard let args = call.arguments as? [String: Any],
              let key = (args["key"] as? FlutterStandardTypedData)?.data,
              key.count == 32
        else {
          result(FlutterError(code: "bad_args", message: "a 32-byte key is required", details: nil))
          return
        }
        self.queue.async { reply(self.write(key)) }
      case "delete":
        self.queue.async { reply(self.delete()) }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  // MARK: - Keychain

  private func baseQuery(dataProtection: Bool) -> [String: Any] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    if dataProtection {
      query[kSecUseDataProtectionKeychain as String] = true
    }
    return query
  }

  private func copy(dataProtection: Bool) -> Data? {
    var query = baseQuery(dataProtection: dataProtection)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess, let data = item as? Data, data.count == 32 else {
      if status != errSecItemNotFound && status != errSecSuccess {
        NSLog("[DeviceKey] keychain read refused (OSStatus \(status), dataProtection=\(dataProtection))")
      }
      return nil
    }
    return data
  }

  private func add(_ key: Data, dataProtection: Bool) -> OSStatus {
    var query = baseQuery(dataProtection: dataProtection)
    query[kSecValueData as String] = key
    query[kSecAttrSynchronizable as String] = false
    query[kSecAttrLabel as String] = "NexxPass device Secret Key"
    if dataProtection {
      query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    }
    return SecItemAdd(query as CFDictionary, nil)
  }

  private func remove(dataProtection: Bool) {
    SecItemDelete(baseQuery(dataProtection: dataProtection) as CFDictionary)
  }

  private func read() -> Data? {
    if let key = copy(dataProtection: true) { return key }
    guard let key = copy(dataProtection: false) else { return nil }
    // Move it once the data-protection Keychain accepts it (team-signed).
    if add(key, dataProtection: true) == errSecSuccess {
      if copy(dataProtection: true) == key {
        remove(dataProtection: false)
      } else {
        remove(dataProtection: true)
      }
    }
    return key
  }

  /// Stores `key` in the data-protection Keychain, or the login keychain
  /// when this build may not use the former. Replaces any old key.
  private func write(_ key: Data) -> Bool {
    _ = delete()
    let status = add(key, dataProtection: true)
    if status == errSecSuccess { return true }
    NSLog("[DeviceKey] data-protection keychain unavailable (OSStatus \(status)); using the login keychain")
    let legacy = add(key, dataProtection: false)
    if legacy != errSecSuccess {
      NSLog("[DeviceKey] login keychain write refused (OSStatus \(legacy))")
      return false
    }
    return true
  }

  private func delete() -> Bool {
    remove(dataProtection: true)
    remove(dataProtection: false)
    return copy(dataProtection: true) == nil && copy(dataProtection: false) == nil
  }
}
