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
      MacOSPlatformChannelHandler.applyCaptureProtection(to: popover.contentViewController?.view.window)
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
      MacOSPlatformChannelHandler.applyCaptureProtection(to: popover.contentViewController?.view.window)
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
