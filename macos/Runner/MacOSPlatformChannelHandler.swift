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

/// Native host channel handler for `com.nexxserve.nexxpass/platform` on macOS:
/// - Concealed & local-only clipboard (`org.nspasteboard.ConcealedType`, `.currentHostOnly`)
/// - Window screen-capture protection (`NSWindow.SharingType`)
/// - Sandboxed file export (`NSSavePanel`)
class MacOSPlatformChannelHandler {
  static let shared = MacOSPlatformChannelHandler()

  private let channelName = "com.nexxserve.nexxpass/platform"
  private weak var window: NSWindow?
  private var channel: FlutterMethodChannel?

  /// Whether every NexxPass window (main window, menu bar popover, sheets)
  /// is hidden from screenshots, screen recording and screen sharing. On
  /// until Dart applies the saved setting, so no frame is ever capturable
  /// before the preference is known.
  private(set) static var captureProtected = true
  private var windowObserver: NSObjectProtocol?

  /// `.none` hides a window's contents from capture; `.readOnly` is the
  /// default for ordinary windows.
  static func applyCaptureProtection(to window: NSWindow?) {
    window?.sharingType = captureProtected ? .none : .readOnly
  }

  private static func applyCaptureProtectionToAllWindows() {
    for window in NSApp.windows {
      applyCaptureProtection(to: window)
    }
  }

  func register(messenger: FlutterBinaryMessenger, window: NSWindow) {
    self.window = window
    Self.applyCaptureProtection(to: window)
    // Windows made later (the menu bar popover, panels, sheets) pick up the
    // setting the first time they come forward.
    if windowObserver == nil {
      windowObserver = NotificationCenter.default.addObserver(
        forName: NSWindow.didUpdateNotification, object: nil, queue: .main
      ) { note in
        guard let w = note.object as? NSWindow else { return }
        let wanted: NSWindow.SharingType = Self.captureProtected ? .none : .readOnly
        if w.sharingType != wanted { w.sharingType = wanted }
      }
    }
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
      // A malformed call keeps protection on rather than dropping it.
      Self.captureProtected = args?["enabled"] as? Bool ?? true
      Self.applyCaptureProtectionToAllWindows()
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
