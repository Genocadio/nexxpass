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

    // 6b. The SSH agent and `nxp` socket links in the home folder (the
    // sandbox grants exactly these two paths), so no link is left pointing
    // at an app that is gone.
    for link in [".nxp-ssh.sock", ".nxp-cli.sock"] {
      try? fm.removeItem(atPath: (realHome as NSString).appendingPathComponent(link))
    }
    // 6c. The `nxp` command link, only when it points into NexxPass.app.
    MacOSNxpInstaller.removeOwnLink()
    // 6d. NexxPass's blocks in ~/.ssh/config, the shell's startup file
    // and ~/.gitconfig, so nothing points at an agent that is gone; the
    // user's own lines stay.
    MacOSDeveloperSetup.removeAll()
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
    • The ssh and nxp links NexxPass made, and its lines in ~/.ssh/config,
      your shell's startup file and ~/.gitconfig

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
