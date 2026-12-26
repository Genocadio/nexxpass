import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  private static let showMainWindowNotification = Notification.Name("com.nexxserve.nexxpass.showMainWindow")
  private static let terminateOtherInstancesNotification = Notification.Name("com.nexxserve.nexxpass.terminateOtherInstances")
  private var launchAtLoginMenuItem: NSMenuItem?
  private var keepInBackgroundMenuItem: NSMenuItem?

  override func applicationWillFinishLaunching(_ notification: Notification) {
    MacOSBackgroundAndLoginManager.shared.recordLaunchNotification(notification)
    enforceSingleInstanceIfNeeded()
    registerSingleInstanceObservers()
    super.applicationWillFinishLaunching(notification)
  }

  private func registerSingleInstanceObservers() {
    let myPid = ProcessInfo.processInfo.processIdentifier
    DistributedNotificationCenter.default().addObserver(
      forName: Self.showMainWindowNotification,
      object: nil,
      queue: .main
    ) { _ in
      MainFlutterWindow.shared?.showAndActivate()
    }
    #if DEBUG
    DistributedNotificationCenter.default().addObserver(
      forName: Self.terminateOtherInstancesNotification,
      object: nil,
      queue: .main
    ) { notification in
      if let senderPidStr = notification.object as? String,
         let senderPid = Int32(senderPidStr),
         senderPid != myPid {
        NSApp.terminate(nil)
      }
    }
    #endif
  }

  private func enforceSingleInstanceIfNeeded() {
    guard let bundleId = Bundle.main.bundleIdentifier else { return }
    let currentPid = ProcessInfo.processInfo.processIdentifier
    let otherInstances = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
      .filter { $0.processIdentifier != currentPid && !$0.isTerminated }
    guard !otherInstances.isEmpty else { return }

    if MacOSBackgroundAndLoginManager.shared.wasLaunchedAtLogin {
      // Background/login/native-host auto-launch while NexxPass is already running: exit quietly.
      exit(0)
    }

    #if DEBUG
    // In `flutter run` / Xcode debug sessions, ask any stale background instance to
    // self-terminate via DistributedNotificationCenter. Note: macOS App Sandbox only
    // permits `userInfo: nil` on distributed notifications, so pass the sender PID in `object`.
    DistributedNotificationCenter.default().postNotificationName(
      Self.terminateOtherInstancesNotification,
      object: "\(currentPid)",
      userInfo: nil,
      deliverImmediately: true
    )
    for app in otherInstances {
      app.terminate()
    }
    #else
    // In release builds, hand focus to the existing instance and exit the duplicate.
    DistributedNotificationCenter.default().postNotificationName(
      Self.showMainWindowNotification,
      object: nil,
      userInfo: nil,
      deliverImmediately: true
    )
    otherInstances.first?.activate(options: [.activateIgnoringOtherApps])
    exit(0)
    #endif
  }

  override func applicationDidFinishLaunching(_ notification: Notification) {
    MacOSBackgroundAndLoginManager.shared.recordLaunchNotification(notification)
    if let iconImage = NSImage(named: "AppIcon") {
      NSApplication.shared.applicationIconImage = iconImage
    }
    MacOSBackgroundAndLoginManager.shared.onStateChanged = { [weak self] in
      self?.refreshBackgroundMenuStates()
    }
    MacOSBackgroundAndLoginManager.shared.startStableBackgroundMode()
    MacOSBackgroundAndLoginManager.shared.requestLaunchAtLoginOnFirstRunIfNeeded()
    buildNativeMainMenu()
    super.applicationDidFinishLaunching(notification)

    if MacOSBackgroundAndLoginManager.shared.wasLaunchedAtLogin {
      MainFlutterWindow.shared?.hideToMenuBarBackground()
      DispatchQueue.main.async {
        MainFlutterWindow.shared?.hideToMenuBarBackground()
      }
    }
  }

  override func applicationWillTerminate(_ notification: Notification) {
    // Leave no `~/.nxp-ssh.sock` pointing at a closed socket.
    MacOSSshAgent.shared.stop()
    MacOSCliAgent.shared.stop()
    super.applicationWillTerminate(notification)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    // Keep NexxPass alive in the macOS Menu Bar (NSStatusItem) when the main window is closed
    // unless the user explicitly disabled background execution.
    return !MacOSBackgroundAndLoginManager.shared.isKeepInBackgroundEnabled()
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag && !MacOSMenuBarAgent.shared.isBiometricUnlockInProgress {
      MainFlutterWindow.shared?.showAndActivate()
    }
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  // MARK: - Native macOS Dock Context Menu

  override func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
    let dockMenu = NSMenu(title: "NexxPass")

    let openItem = NSMenuItem(
      title: "Open NexxPass Vault",
      action: #selector(handleMenuShowMainWindow(_:)),
      keyEquivalent: ""
    )
    openItem.target = self
    dockMenu.addItem(openItem)

    let quickAccessItem = NSMenuItem(
      title: "Quick Access Popover",
      action: #selector(handleMenuToggleQuickAccess(_:)),
      keyEquivalent: ""
    )
    quickAccessItem.target = self
    dockMenu.addItem(quickAccessItem)

    dockMenu.addItem(NSMenuItem.separator())

    let newItem = NSMenuItem(
      title: "New Item…",
      action: #selector(handleMenuNewItem(_:)),
      keyEquivalent: ""
    )
    newItem.target = self
    dockMenu.addItem(newItem)

    let generatorItem = NSMenuItem(
      title: "Password Generator…",
      action: #selector(handleMenuGenerator(_:)),
      keyEquivalent: ""
    )
    generatorItem.target = self
    dockMenu.addItem(generatorItem)

    let monitorItem = NSMenuItem(
      title: "Security Health",
      action: #selector(handleMenuViewMonitor(_:)),
      keyEquivalent: ""
    )
    monitorItem.target = self
    dockMenu.addItem(monitorItem)

    dockMenu.addItem(NSMenuItem.separator())

    let lockItem = NSMenuItem(
      title: "Lock Vault",
      action: #selector(handleMenuLockVault(_:)),
      keyEquivalent: ""
    )
    lockItem.target = self
    dockMenu.addItem(lockItem)

    return dockMenu
  }

  // MARK: - Native macOS Application Menu Bar (NexxPass, File, Edit, View, Window, Help)

  private func buildNativeMainMenu() {
    let mainMenu = NSMenu(title: "MainMenu")

    // 1. NexxPass App Menu
    let appMenuItem = NSMenuItem(title: "NexxPass", action: nil, keyEquivalent: "")
    let appMenu = NSMenu(title: "NexxPass")

    let aboutItem = NSMenuItem(
      title: "About NexxPass",
      action: #selector(handleMenuAbout(_:)),
      keyEquivalent: ""
    )
    aboutItem.target = self
    appMenu.addItem(aboutItem)
    appMenu.addItem(NSMenuItem.separator())

    let settingsItem = NSMenuItem(
      title: "Settings…",
      action: #selector(handleMenuSettings(_:)),
      keyEquivalent: ","
    )
    settingsItem.keyEquivalentModifierMask = [.command]
    settingsItem.target = self
    appMenu.addItem(settingsItem)

    // System AutoFill needs a team-signed build; without one there is no
    // AutoFill settings page to open (docs/macos-no-devlicense.md).
    if FillPeer.ownTeamIdentifier() != nil {
      let autofillItem = NSMenuItem(
        title: "AutoFill & Passkeys…",
        action: #selector(handleMenuAutofill(_:)),
        keyEquivalent: ""
      )
      autofillItem.target = self
      appMenu.addItem(autofillItem)
    }

    let loginItem = NSMenuItem(
      title: "Open at Login",
      action: #selector(handleMenuToggleLaunchAtLogin(_:)),
      keyEquivalent: ""
    )
    loginItem.target = self
    loginItem.state = MacOSBackgroundAndLoginManager.shared.isLaunchAtLoginEnabled() ? .on : .off
    self.launchAtLoginMenuItem = loginItem
    appMenu.addItem(loginItem)

    let keepBgItem = NSMenuItem(
      title: "Keep Running in Background",
      action: #selector(handleMenuToggleKeepInBackground(_:)),
      keyEquivalent: ""
    )
    keepBgItem.target = self
    keepBgItem.state = MacOSBackgroundAndLoginManager.shared.isKeepInBackgroundEnabled() ? .on : .off
    self.keepInBackgroundMenuItem = keepBgItem
    appMenu.addItem(keepBgItem)

    appMenu.addItem(NSMenuItem.separator())

    let lockItem = NSMenuItem(
      title: "Lock Vault",
      action: #selector(handleMenuLockVault(_:)),
      keyEquivalent: "l"
    )
    lockItem.keyEquivalentModifierMask = [.command]
    lockItem.target = self
    appMenu.addItem(lockItem)

    appMenu.addItem(NSMenuItem.separator())

    let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
    let servicesMenu = NSMenu(title: "Services")
    servicesItem.submenu = servicesMenu
    NSApp.servicesMenu = servicesMenu
    appMenu.addItem(servicesItem)

    appMenu.addItem(NSMenuItem.separator())

    let hideItem = NSMenuItem(
      title: "Hide NexxPass",
      action: #selector(NSApplication.hide(_:)),
      keyEquivalent: "h"
    )
    appMenu.addItem(hideItem)

    let hideOthersItem = NSMenuItem(
      title: "Hide Others",
      action: #selector(NSApplication.hideOtherApplications(_:)),
      keyEquivalent: "h"
    )
    hideOthersItem.keyEquivalentModifierMask = [.command, .option]
    appMenu.addItem(hideOthersItem)

    let showAllItem = NSMenuItem(
      title: "Show All",
      action: #selector(NSApplication.unhideAllApplications(_:)),
      keyEquivalent: ""
    )
    appMenu.addItem(showAllItem)

    appMenu.addItem(NSMenuItem.separator())

    let uninstallItem = NSMenuItem(
      title: "Uninstall / Clean Up Integrations…",
      action: #selector(handleMenuUninstall(_:)),
      keyEquivalent: ""
    )
    uninstallItem.target = self
    appMenu.addItem(uninstallItem)

    let quitItem = NSMenuItem(
      title: "Quit NexxPass",
      action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q"
    )
    appMenu.addItem(quitItem)

    appMenuItem.submenu = appMenu
    mainMenu.addItem(appMenuItem)

    // 2. File Menu
    let fileMenuItem = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
    let fileMenu = NSMenu(title: "File")

    let newItem = NSMenuItem(
      title: "New Item…",
      action: #selector(handleMenuNewItem(_:)),
      keyEquivalent: "n"
    )
    newItem.keyEquivalentModifierMask = [.command]
    newItem.target = self
    fileMenu.addItem(newItem)

    let generatorItem = NSMenuItem(
      title: "Password Generator…",
      action: #selector(handleMenuGenerator(_:)),
      keyEquivalent: "g"
    )
    generatorItem.keyEquivalentModifierMask = [.command]
    generatorItem.target = self
    fileMenu.addItem(generatorItem)

    fileMenu.addItem(NSMenuItem.separator())

    let importItem = NSMenuItem(
      title: "Import Vault Data…",
      action: #selector(handleMenuImport(_:)),
      keyEquivalent: "i"
    )
    importItem.keyEquivalentModifierMask = [.command, .shift]
    importItem.target = self
    fileMenu.addItem(importItem)

    let exportItem = NSMenuItem(
      title: "Export Vault Backup…",
      action: #selector(handleMenuExport(_:)),
      keyEquivalent: "e"
    )
    exportItem.keyEquivalentModifierMask = [.command, .shift]
    exportItem.target = self
    fileMenu.addItem(exportItem)

    fileMenu.addItem(NSMenuItem.separator())

    let closeWindowItem = NSMenuItem(
      title: "Close Window",
      action: #selector(handleMenuCloseWindow(_:)),
      keyEquivalent: "w"
    )
    closeWindowItem.keyEquivalentModifierMask = [.command]
    closeWindowItem.target = self
    fileMenu.addItem(closeWindowItem)

    fileMenuItem.submenu = fileMenu
    mainMenu.addItem(fileMenuItem)

    // 3. Edit Menu
    let editMenuItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
    let editMenu = NSMenu(title: "Edit")

    editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
    redoItem.keyEquivalentModifierMask = [.command, .shift]
    editMenu.addItem(redoItem)
    editMenu.addItem(NSMenuItem.separator())
    editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editMenu.addItem(NSMenuItem.separator())

    let findItem = NSMenuItem(
      title: "Find in Vault…",
      action: #selector(handleMenuSearch(_:)),
      keyEquivalent: "f"
    )
    findItem.keyEquivalentModifierMask = [.command]
    findItem.target = self
    editMenu.addItem(findItem)

    editMenuItem.submenu = editMenu
    mainMenu.addItem(editMenuItem)

    // 4. View Menu
    let viewMenuItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
    let viewMenu = NSMenu(title: "View")

    let toggleSidebarItem = NSMenuItem(
      title: "Toggle Sidebar",
      action: #selector(handleMenuToggleSidebar(_:)),
      keyEquivalent: "\\"
    )
    toggleSidebarItem.keyEquivalentModifierMask = [.command]
    toggleSidebarItem.target = self
    viewMenu.addItem(toggleSidebarItem)

    viewMenu.addItem(NSMenuItem.separator())

    let allItemsItem = NSMenuItem(
      title: "All Vault Items",
      action: #selector(handleMenuViewAll(_:)),
      keyEquivalent: "1"
    )
    allItemsItem.keyEquivalentModifierMask = [.command]
    allItemsItem.target = self
    viewMenu.addItem(allItemsItem)

    let monitorItem = NSMenuItem(
      title: "Security Health",
      action: #selector(handleMenuViewMonitor(_:)),
      keyEquivalent: "2"
    )
    monitorItem.keyEquivalentModifierMask = [.command]
    monitorItem.target = self
    viewMenu.addItem(monitorItem)

    let quickGenItem = NSMenuItem(
      title: "Floating Generator",
      action: #selector(handleMenuGenerator(_:)),
      keyEquivalent: "3"
    )
    quickGenItem.keyEquivalentModifierMask = [.command]
    quickGenItem.target = self
    viewMenu.addItem(quickGenItem)

    viewMenu.addItem(NSMenuItem.separator())

    let refreshItem = NSMenuItem(
      title: "Refresh Vault",
      action: #selector(handleMenuRefresh(_:)),
      keyEquivalent: "r"
    )
    refreshItem.keyEquivalentModifierMask = [.command]
    refreshItem.target = self
    viewMenu.addItem(refreshItem)

    viewMenu.addItem(NSMenuItem.separator())

    let fullScreenItem = NSMenuItem(
      title: "Enter Full Screen",
      action: #selector(NSWindow.toggleFullScreen(_:)),
      keyEquivalent: "f"
    )
    fullScreenItem.keyEquivalentModifierMask = [.command, .control]
    viewMenu.addItem(fullScreenItem)

    viewMenuItem.submenu = viewMenu
    mainMenu.addItem(viewMenuItem)

    // 5. Window Menu
    let windowMenuItem = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
    let windowMenu = NSMenu(title: "Window")

    let showMainItem = NSMenuItem(
      title: "NexxPass Main Window",
      action: #selector(handleMenuShowMainWindow(_:)),
      keyEquivalent: "0"
    )
    showMainItem.keyEquivalentModifierMask = [.command]
    showMainItem.target = self
    windowMenu.addItem(showMainItem)

    let quickAccessItem = NSMenuItem(
      title: "Toggle Menu Bar Quick Access",
      action: #selector(handleMenuToggleQuickAccess(_:)),
      keyEquivalent: "k"
    )
    quickAccessItem.keyEquivalentModifierMask = [.command, .shift]
    quickAccessItem.target = self
    windowMenu.addItem(quickAccessItem)

    windowMenu.addItem(NSMenuItem.separator())
    windowMenu.addItem(
      withTitle: "Minimize",
      action: #selector(NSWindow.performMiniaturize(_:)),
      keyEquivalent: "m"
    )
    windowMenu.addItem(
      withTitle: "Zoom",
      action: #selector(NSWindow.performZoom(_:)),
      keyEquivalent: ""
    )
    windowMenu.addItem(NSMenuItem.separator())
    windowMenu.addItem(
      withTitle: "Bring All to Front",
      action: #selector(NSApplication.arrangeInFront(_:)),
      keyEquivalent: ""
    )

    windowMenuItem.submenu = windowMenu
    NSApp.windowsMenu = windowMenu
    mainMenu.addItem(windowMenuItem)

    // 6. Help Menu
    let helpMenuItem = NSMenuItem(title: "Help", action: nil, keyEquivalent: "")
    let helpMenu = NSMenu(title: "Help")
    let securityHelpItem = NSMenuItem(
      title: "NexxPass Encryption & Security Architecture",
      action: #selector(handleMenuAbout(_:)),
      keyEquivalent: ""
    )
    securityHelpItem.target = self
    helpMenu.addItem(securityHelpItem)
    helpMenuItem.submenu = helpMenu
    NSApp.helpMenu = helpMenu
    mainMenu.addItem(helpMenuItem)

    NSApplication.shared.mainMenu = mainMenu
  }

  // MARK: - Menu Action Handlers

  private func sendCommand(_ command: String, activateWindow: Bool = true) {
    if activateWindow {
      MainFlutterWindow.shared?.showAndActivate()
    }
    MainFlutterWindow.shared?.dispatchMenuCommand(command)
  }

  @objc private func handleMenuAbout(_ sender: Any?) {
    sendCommand("about")
  }

  @objc private func handleMenuSettings(_ sender: Any?) {
    sendCommand("settings")
  }

  @objc private func handleMenuAutofill(_ sender: Any?) {
    sendCommand("autofill_settings")
  }

  @objc private func handleMenuLockVault(_ sender: Any?) {
    sendCommand("lock_vault", activateWindow: false)
  }

  @objc private func handleMenuNewItem(_ sender: Any?) {
    sendCommand("new_item")
  }

  @objc private func handleMenuGenerator(_ sender: Any?) {
    sendCommand("generator")
  }

  @objc private func handleMenuImport(_ sender: Any?) {
    sendCommand("import_data")
  }

  @objc private func handleMenuExport(_ sender: Any?) {
    sendCommand("export_data")
  }

  @objc private func handleMenuCloseWindow(_ sender: Any?) {
    if MacOSBackgroundAndLoginManager.shared.isKeepInBackgroundEnabled() {
      MainFlutterWindow.shared?.hideToMenuBarBackground()
    } else {
      MainFlutterWindow.shared?.close()
    }
  }

  @objc private func handleMenuSearch(_ sender: Any?) {
    sendCommand("search")
  }

  @objc private func handleMenuToggleSidebar(_ sender: Any?) {
    sendCommand("toggle_sidebar")
  }

  @objc private func handleMenuViewAll(_ sender: Any?) {
    sendCommand("view_all")
  }

  @objc private func handleMenuViewMonitor(_ sender: Any?) {
    sendCommand("view_monitor")
  }

  @objc private func handleMenuRefresh(_ sender: Any?) {
    sendCommand("refresh")
  }

  @objc private func handleMenuShowMainWindow(_ sender: Any?) {
    MainFlutterWindow.shared?.showAndActivate()
  }

  @objc private func handleMenuToggleQuickAccess(_ sender: Any?) {
    MacOSMenuBarAgent.shared.togglePopover(sender)
  }

  @objc private func handleMenuToggleLaunchAtLogin(_ sender: Any?) {
    let nextState = !MacOSBackgroundAndLoginManager.shared.isLaunchAtLoginEnabled()
    _ = MacOSBackgroundAndLoginManager.shared.setLaunchAtLogin(enabled: nextState)
    refreshBackgroundMenuStates()
  }

  @objc private func handleMenuToggleKeepInBackground(_ sender: Any?) {
    let nextState = !MacOSBackgroundAndLoginManager.shared.isKeepInBackgroundEnabled()
    MacOSBackgroundAndLoginManager.shared.setKeepInBackground(enabled: nextState)
    refreshBackgroundMenuStates()
  }

  @objc private func handleMenuUninstall(_ sender: Any?) {
    MacOSBackgroundAndLoginManager.shared.presentNativeUninstallDialog()
  }

  private func refreshBackgroundMenuStates() {
    launchAtLoginMenuItem?.state =
      MacOSBackgroundAndLoginManager.shared.isLaunchAtLoginEnabled() ? .on : .off
    keepInBackgroundMenuItem?.state =
      MacOSBackgroundAndLoginManager.shared.isKeepInBackgroundEnabled() ? .on : .off
  }
}
