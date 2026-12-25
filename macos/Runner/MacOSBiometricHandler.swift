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

/// Native host channel handler for macOS Biometric (Touch ID) authentication & key sealing.
class MacOSBiometricHandler {
  static let shared = MacOSBiometricHandler()

  private let channelName = "com.nexxserve.nexxpass/biometric"
  private let keychainService = "com.nexxserve.nexxpass.biometric"

  /// Where the enrolment key lives, reported as `backing` in the seal
  /// metadata (Android reports `strongbox`, `hardware` or `software`).
  #if DEBUG
  private static let keyBacking = "software"
  #else
  private static let keyBacking = "keychain"
  #endif
  private let keychainAccount = "biometric_key"
  private let userDefaultsKey = "nexxpass_biometric_key_data"
  /// Which approvals the stored key accepts besides Touch ID, recorded at
  /// enrolment (not secret: the Keychain access control is what enforces
  /// them). The unlock prompt offers exactly these, so an approval it
  /// accepts can always open the key.
  private let factorsDefaultsKey = "nexxpass_biometric_unlock_factors"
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

    case "isWatchAvailable":
      // A paired, unlocked Apple Watch on the wrist that can approve.
      var error: NSError?
      result(LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithWatch, error: &error))

    case "enroll":
      guard let args = call.arguments as? [String: Any],
            let secretData = extractData(args["secret"]) else {
        result(FlutterError(code: "denied", message: "Missing secret for biometric enrollment", details: nil))
        return
      }
      let allowDeviceCredential = args["allowDeviceCredential"] as? Bool ?? false
      let allowWatch = args["allowWatch"] as? Bool ?? false
      enroll(
        secretData: secretData,
        allowDeviceCredential: allowDeviceCredential,
        allowWatch: allowWatch,
        result: result
      )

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

  /// The prompt for a key with these factors. Never widens: without the
  /// password fallback the login password is never offered, even when Touch
  /// ID and the Watch are both out of reach. Then the prompt fails, and the
  /// user unlocks with the master password instead.
  private func getEvaluationPolicy(allowDeviceCredential: Bool, allowWatch: Bool = false) -> LAPolicy {
    if allowDeviceCredential {
      // Touch ID, Apple Watch or the login password.
      return .deviceOwnerAuthentication
    }
    return allowWatch
      ? .deviceOwnerAuthenticationWithBiometricsOrWatch
      : .deviceOwnerAuthenticationWithBiometrics
  }

  /// The approvals the stored key was enrolled with, or nil for a key
  /// enrolled before they were recorded.
  private func enrolledFactors() -> (passcode: Bool, watch: Bool)? {
    guard let stored = UserDefaults.standard.dictionary(forKey: factorsDefaultsKey) else {
      return nil
    }
    return (stored["passcode"] as? Bool ?? false, stored["watch"] as? Bool ?? false)
  }

  /// The unlock prompt's policy: what the key accepts. A key enrolled
  /// before the factors were recorded gets the strictest prompt (Touch ID
  /// only); enrolling again records its factors.
  private func unlockPolicy() -> LAPolicy {
    guard let factors = enrolledFactors() else {
      return getEvaluationPolicy(allowDeviceCredential: false)
    }
    return getEvaluationPolicy(
      allowDeviceCredential: factors.passcode,
      allowWatch: factors.watch
    )
  }

  private func enroll(
    secretData: Data,
    allowDeviceCredential: Bool,
    allowWatch: Bool,
    result: @escaping FlutterResult
  ) {
    let context = LAContext()
    let policy = getEvaluationPolicy(allowDeviceCredential: allowDeviceCredential, allowWatch: allowWatch)
    let promptReason = "turn on quick unlock for your NexxPass vault"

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
          guard self.saveKeyData(
            keyData,
            allowDeviceCredential: allowDeviceCredential,
            allowWatch: allowWatch,
            context: context
          ) else {
            result(FlutterError(code: "keychain_error", message: "Could not securely store biometric key in Keychain.", details: nil))
            return
          }
          UserDefaults.standard.set(
            ["passcode": allowDeviceCredential, "watch": allowWatch],
            forKey: self.factorsDefaultsKey
          )

          let response: [String: Any] = [
            "keyAlias": "macos_touch_id_key",
            "iv": FlutterStandardTypedData(bytes: iv),
            "wrappedSecret": FlutterStandardTypedData(bytes: wrappedSecret),
            // A software AES key, not a Secure Enclave key: Release keeps it
            // in the Data Protection Keychain behind a Touch ID access
            // control, Debug in UserDefaults (see saveKeyData).
            "backing": Self.keyBacking,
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
    let policy = unlockPolicy()
    let promptReason = "unlock your NexxPass vault"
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
  private func saveKeyData(
    _ keyData: Data,
    allowDeviceCredential: Bool,
    allowWatch: Bool,
    context: LAContext
  ) -> Bool {
    // 1. Delete the existing key from both keychains. Release stores it in
    // the data-protection keychain; a delete without that flag only reaches
    // the legacy one, and the add below would then fail as a duplicate.
    deleteStoredKey()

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
    // Touch ID (the current fingerprints), or any of the opt-in factors.
    var flags: SecAccessControlCreateFlags = [.biometryCurrentSet]
    if allowDeviceCredential { flags.insert(.devicePasscode) }
    if allowWatch { flags.insert(.watch) }
    if allowDeviceCredential || allowWatch { flags.insert(.or) }
    var accessControl = SecAccessControlCreateWithFlags(
      kCFAllocatorDefault,
      kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      flags,
      &accessControlError
    )
    // Fallbacks never widen what opens the key: `.userPresence` (which
    // includes the login password) only when the password was chosen, a
    // Watch-only gate when only the Watch was. Otherwise enrolment fails.
    if accessControl == nil {
      let fallback: SecAccessControlCreateFlags? =
        allowDeviceCredential ? [.userPresence] : (allowWatch ? [.watch] : nil)
      if let fallback = fallback {
        accessControl = SecAccessControlCreateWithFlags(
          kCFAllocatorDefault,
          kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
          fallback,
          &accessControlError
        )
      }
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
    deleteStoredKey()
    UserDefaults.standard.removeObject(forKey: factorsDefaultsKey)
  }

  /// Removes the key wherever an enrolment may have put it: the legacy
  /// keychain, the data-protection keychain and the Debug copy.
  private func deleteStoredKey() {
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
