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

final class MenuBarFlippedView: NSView {
  override var isFlipped: Bool { true }
}

final class MenuBarCircleButton: NSButton {
  private var isHovered = false
  private var trackingAreaRef: NSTrackingArea?
  /// Accent buttons are filled with ink (the primary action); quiet ones
  /// use the app's bordered neutral fill.
  var isAccent = false {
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
    self.applyMenuBarCorner(MenuBarRadius.small)
    self.layer?.borderWidth = 1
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

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateAppearance()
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
    let dark = isDarkMenuBar
    let hovering = isHovered && isEnabled
    alphaValue = isEnabled ? 1.0 : 0.4
    if isAccent {
      contentTintColor = MenuBarPalette.onAccent(dark)
      layer?.backgroundColor = (hovering ? MenuBarPalette.accentHover(dark) : MenuBarPalette.accent(dark)).cgColor
      layer?.borderColor = NSColor.clear.cgColor
    } else {
      contentTintColor = MenuBarPalette.ink(dark)
      layer?.backgroundColor = (hovering ? MenuBarPalette.hover(dark) : MenuBarPalette.subtle(dark)).cgColor
      layer?.borderColor = MenuBarPalette.border(dark).cgColor
    }
  }

  func setSymbol(_ symbolName: String, fallback: String, pointSize: CGFloat = 13, toolTip: String) {
    self.toolTip = toolTip
    if #available(macOS 11.0, *),
       let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip) {
      let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
      self.imagePosition = .imageOnly
      self.image = img.withSymbolConfiguration(config) ?? img
      self.title = ""
    } else {
      self.imagePosition = .noImage
      self.title = fallback
    }
    updateAppearance()
  }
}

final class MenuBarHoverCheckbox: NSButton {
  private var trackingAreaRef: NSTrackingArea?
  var onHoverChanged: ((Bool) -> Void)?

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let existing = trackingAreaRef {
      removeTrackingArea(existing)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingAreaRef = area
  }

  override func mouseEntered(with event: NSEvent) {
    super.mouseEntered(with: event)
    onHoverChanged?(true)
  }

  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    onHoverChanged?(false)
  }
}

final class MenuBarGlassPillView: NSView {
  private var isDarkAppearance: Bool {
    effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
  }

  init(frame frameRect: NSRect, cornerRadius: CGFloat) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.cornerRadius = cornerRadius
    if #available(macOS 10.15, *) {
      layer?.cornerCurve = .continuous
    }
    layer?.borderWidth = 1
    updateColors()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateColors()
  }

  private func updateColors() {
    let dark = isDarkAppearance
    layer?.backgroundColor = MenuBarPalette.surface(dark).cgColor
    layer?.borderColor = MenuBarPalette.border(dark).cgColor
  }
}

final class MenuBarClickableCardView: NSView {
  private var isHovered = false
  private var trackingAreaRef: NSTrackingArea?
  var onClick: (() -> Void)?
  var onHoverChanged: ((Bool) -> Void)?

  private var isDarkAppearance: Bool {
    effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    applyMenuBarCorner(MenuBarRadius.medium)
    layer?.borderWidth = 1
    updateColors()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateColors()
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
    onHoverChanged?(true)
  }

  override func mouseExited(with event: NSEvent) {
    isHovered = false
    updateColors()
    onHoverChanged?(false)
  }

  override func mouseUp(with event: NSEvent) {
    guard let onClick = onClick else {
      super.mouseUp(with: event)
      return
    }
    let pt = convert(event.locationInWindow, from: nil)
    if let region = clickableRegion {
      if region.contains(pt) {
        onClick()
      }
    } else if bounds.contains(pt) {
      onClick()
    }
  }

  var clickableRegion: NSRect?

  override func resetCursorRects() {
    if onClick != nil {
      addCursorRect(bounds, cursor: .pointingHand)
    }
  }

  private var isCopiedHighlight = false

  func flashCopied(duration: TimeInterval = 1.6) {
    isCopiedHighlight = true
    updateColors()
    DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
      self?.isCopiedHighlight = false
      self?.updateColors()
    }
  }

  private func updateColors() {
    let dark = isDarkAppearance
    let hovering = isHovered && onClick != nil
    if isCopiedHighlight {
      let green = MenuBarPalette.green(dark)
      layer?.backgroundColor = green.withAlphaComponent(dark ? 0.16 : 0.10).cgColor
      layer?.borderColor = green.withAlphaComponent(0.45).cgColor
      return
    }
    // The app's pane surface; hovering lifts it like the app's list rows.
    layer?.backgroundColor = (hovering
      ? (dark ? MenuBarPalette.raised(dark) : MenuBarPalette.rgb(0xF2F2F4))
      : MenuBarPalette.surface(dark)).cgColor
    layer?.borderColor = (hovering ? MenuBarPalette.borderStrong(dark) : MenuBarPalette.border(dark)).cgColor
  }
}

final class MenuBarTotpRingView: NSView {
  var progress: CGFloat = 1.0 {
    didSet { needsDisplay = true }
  }
  var ringColor: NSColor = MenuBarPalette.text {
    didSet { needsDisplay = true }
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    let center = NSPoint(x: bounds.midX, y: bounds.midY)
    let radius = min(bounds.width, bounds.height) * 0.5 - 2.0
    guard radius > 1 else { return }

    // Subtle track ring
    let track = NSBezierPath()
    track.lineWidth = 2.2
    track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
    MenuBarPalette.inkMuted(isDarkMenuBar).withAlphaComponent(0.25).setStroke()
    track.stroke()

    // Stroked progress arc clockwise from 12 o'clock
    let clamped = max(0.0, min(1.0, progress))
    if clamped > 0.005 {
      let endAngle = 90.0 - (clamped * 360.0)
      let arc = NSBezierPath()
      arc.lineWidth = 2.2
      arc.lineCapStyle = .round
      arc.appendArc(withCenter: center, radius: radius, startAngle: 90.0, endAngle: endAngle, clockwise: true)
      ringColor.setStroke()
      arc.stroke()
    }
  }
}

final class MenuBarTotpPillView: NSView {
  private let ringView = MenuBarTotpRingView(frame: NSRect(x: 4, y: 4, width: 16, height: 16))
  private let codeLabel = NSTextField(labelWithString: "••• •••")
  var onTap: (() -> Void)?
  private var isHovered = false
  private var trackingAreaRef: NSTrackingArea?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    applyMenuBarCorner(MenuBarRadius.small)
    layer?.backgroundColor = NSColor.clear.cgColor

    addSubview(ringView)

    codeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
    codeLabel.textColor = MenuBarPalette.text
    codeLabel.frame = NSRect(x: 24, y: 4, width: 62, height: 16)
    addSubview(codeLabel)
    toolTip = "Click to copy 2FA code"
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func update(code: String?, progress: CGFloat, urgent: Bool) {
    if let code = code, code.count == 6 {
      let idx = code.index(code.startIndex, offsetBy: 3)
      codeLabel.stringValue = "\(code[..<idx]) \(code[idx...])"
    } else if let code = code, !code.isEmpty {
      codeLabel.stringValue = code
    } else {
      codeLabel.stringValue = "••• •••"
    }
    // Ink like the app's TOTP ring; red in the last seconds.
    let color: NSColor = urgent ? MenuBarPalette.errorText : MenuBarPalette.text
    ringView.ringColor = color
    ringView.progress = progress
    codeLabel.textColor = color
    layer?.backgroundColor = isHovered
      ? MenuBarPalette.hover(isDarkMenuBar).cgColor
      : NSColor.clear.cgColor
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let existing = trackingAreaRef {
      removeTrackingArea(existing)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .activeInKeyWindow],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingAreaRef = area
  }

  override func mouseEntered(with event: NSEvent) {
    isHovered = true
    NSCursor.pointingHand.set()
    updateHover()
  }

  override func mouseExited(with event: NSEvent) {
    isHovered = false
    NSCursor.arrow.set()
    updateHover()
  }

  private func updateHover() {
    layer?.backgroundColor = isHovered
      ? MenuBarPalette.hover(isDarkMenuBar).cgColor
      : NSColor.clear.cgColor
  }

  override func mouseUp(with event: NSEvent) {
    let pt = convert(event.locationInWindow, from: nil)
    if bounds.contains(pt) {
      onTap?()
    }
  }
}
