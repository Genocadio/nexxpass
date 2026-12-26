import Cocoa

// The menu bar window's look, taken from the Flutter app so the two match:
// these values mirror `AppPalette` and `AppRadius` in lib/app/tokens.dart
// (neutral surfaces, ink as the only accent, 8 / 10 pt corners). Change them
// together.

enum MenuBarPalette {
  static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(
      srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
      green: CGFloat((hex >> 8) & 0xFF) / 255,
      blue: CGFloat(hex & 0xFF) / 255,
      alpha: alpha
    )
  }

  static func canvas(_ dark: Bool) -> NSColor { dark ? rgb(0x141416) : rgb(0xF5F5F7) }
  static func surface(_ dark: Bool) -> NSColor { dark ? rgb(0x1C1C1F) : rgb(0xFFFFFF) }
  static func raised(_ dark: Bool) -> NSColor { dark ? rgb(0x242428) : rgb(0xFAFAFB) }
  static func ink(_ dark: Bool) -> NSColor { dark ? rgb(0xF5F5F7) : rgb(0x111114) }
  static func inkMuted(_ dark: Bool) -> NSColor {
    dark ? rgb(0xF5F5F7, 0.6) : rgb(0x111114, 0.64)
  }
  /// Accent: ink, as in the app.
  static func accent(_ dark: Bool) -> NSColor { ink(dark) }
  static func accentHover(_ dark: Bool) -> NSColor { dark ? rgb(0xFFFFFF) : rgb(0x2C2C31) }
  /// Text or icon on the accent.
  static func onAccent(_ dark: Bool) -> NSColor { dark ? rgb(0x111114) : rgb(0xFFFFFF) }
  static func border(_ dark: Bool) -> NSColor { dark ? rgb(0xFFFFFF, 0.1) : rgb(0x111114, 0.1) }
  static func borderStrong(_ dark: Bool) -> NSColor {
    dark ? rgb(0xFFFFFF, 0.18) : rgb(0x111114, 0.18)
  }
  static func subtle(_ dark: Bool) -> NSColor { dark ? rgb(0xFFFFFF, 0.06) : rgb(0x111114, 0.05) }
  static func hover(_ dark: Bool) -> NSColor { dark ? rgb(0xFFFFFF, 0.1) : rgb(0x111114, 0.08) }
  static func green(_ dark: Bool) -> NSColor { dark ? rgb(0x22C55E) : rgb(0x16A34A) }
  static func red(_ dark: Bool) -> NSColor { dark ? rgb(0xF87171) : rgb(0xDC2626) }

  /// Text colours that follow the appearance on their own.
  static let text = NSColor(name: nil) { ink($0.isDarkMenuBar) }
  static let secondaryText = NSColor(name: nil) { inkMuted($0.isDarkMenuBar) }
  /// State colours for words, darkened in light mode to keep 4.5:1 on the
  /// surface (the values `AppColors.stateText` gives).
  static let errorText = NSColor(name: nil) { $0.isDarkMenuBar ? rgb(0xF87171) : rgb(0xC62222) }
  static let successText = NSColor(name: nil) { $0.isDarkMenuBar ? rgb(0x22C55E) : rgb(0x0F7234) }
  static let onAccentText = NSColor(name: nil) { onAccent($0.isDarkMenuBar) }
}

enum MenuBarRadius {
  /// Buttons, fields, icon tiles (`AppRadius.sm`).
  static let small: CGFloat = 8
  /// Cards and rows (`AppRadius.md`).
  static let medium: CGFloat = 10
}

extension NSAppearance {
  var isDarkMenuBar: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

extension NSView {
  var isDarkMenuBar: Bool { effectiveAppearance.isDarkMenuBar }

  func applyMenuBarCorner(_ radius: CGFloat) {
    wantsLayer = true
    layer?.cornerRadius = radius
    layer?.cornerCurve = .continuous
  }
}

/// The window's flat canvas, as behind the app's panes.
final class MenuBarCanvasView: NSView {
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    layer?.backgroundColor = MenuBarPalette.canvas(isDarkMenuBar).cgColor
  }
}

/// A tile filled with the accent (the lock screen's padlock).
final class MenuBarAccentTileView: NSView {
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    layer?.backgroundColor = MenuBarPalette.accent(isDarkMenuBar).cgColor
  }
}

/// A quiet rounded tile behind a record's icon.
final class MenuBarIconTileView: NSView {
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    applyMenuBarCorner(MenuBarRadius.small)
    layer?.borderWidth = 1
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    let dark = isDarkMenuBar
    layer?.backgroundColor = MenuBarPalette.subtle(dark).cgColor
    layer?.borderColor = MenuBarPalette.border(dark).cgColor
  }
}

/// A text button like the app's `MacosGlassPillButton`: ink fill for the
/// primary action, a quiet bordered fill otherwise.
final class MenuBarPillButton: NSButton {
  let primary: Bool
  private var isHovered = false
  private var trackingAreaRef: NSTrackingArea?

  init(title: String, primary: Bool, target: AnyObject?, action: Selector?) {
    self.primary = primary
    super.init(frame: .zero)
    self.title = title
    self.target = target
    self.action = action
    isBordered = false
    bezelStyle = .regularSquare
    applyMenuBarCorner(MenuBarRadius.small)
    layer?.borderWidth = 1
    updateAppearance()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var isEnabled: Bool {
    didSet { updateAppearance() }
  }

  override var title: String {
    didSet { updateAppearance() }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateAppearance()
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let existing = trackingAreaRef { removeTrackingArea(existing) }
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
    if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
  }

  private func updateAppearance() {
    let dark = isDarkMenuBar
    let hovering = isHovered && isEnabled
    let fill: NSColor
    let text: NSColor
    if primary {
      fill = (hovering ? MenuBarPalette.accentHover(dark) : MenuBarPalette.accent(dark))
        .withAlphaComponent(isEnabled ? 1 : 0.45)
      text = MenuBarPalette.onAccent(dark)
      layer?.borderColor = NSColor.clear.cgColor
    } else {
      fill = hovering ? MenuBarPalette.hover(dark) : MenuBarPalette.subtle(dark)
      text = isEnabled ? MenuBarPalette.ink(dark) : MenuBarPalette.inkMuted(dark)
      layer?.borderColor = MenuBarPalette.border(dark).cgColor
    }
    layer?.backgroundColor = fill.cgColor
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    attributedTitle = NSAttributedString(
      string: title,
      attributes: [
        .font: NSFont.systemFont(ofSize: 13, weight: primary ? .semibold : .medium),
        .foregroundColor: text,
        .paragraphStyle: style,
      ]
    )
  }
}

/// Keeps a field's text clear of its rounded edge and centred vertically.
final class MenuBarInsetTextFieldCell: NSTextFieldCell {
  private let inset: CGFloat = 10

  private func inner(_ rect: NSRect) -> NSRect {
    var r = rect.insetBy(dx: inset, dy: 0)
    if !wraps {
      let height = cellSize(forBounds: rect).height
      r.origin.y += max(0, (rect.height - height) / 2)
      r.size.height = min(height, rect.height)
    } else {
      r = r.insetBy(dx: 0, dy: 6)
    }
    return r
  }

  override func drawingRect(forBounds rect: NSRect) -> NSRect {
    super.drawingRect(forBounds: inner(rect))
  }

  override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
    super.edit(withFrame: inner(rect), in: controlView, editor: textObj, delegate: delegate, event: event)
  }

  override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
    super.select(withFrame: inner(rect), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
  }
}

/// A form field like the app's: quiet fill, hairline border, 8 pt corners,
/// and an ink outline while it has focus.
final class MenuBarTextField: NSTextField {
  override class var cellClass: AnyClass? {
    get { MenuBarInsetTextFieldCell.self }
    set {}
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    isBordered = false
    isBezeled = false
    drawsBackground = false
    isEditable = true
    isSelectable = true
    focusRingType = .none
    font = NSFont.systemFont(ofSize: 13)
    textColor = MenuBarPalette.text
    cell?.isScrollable = true
    cell?.wraps = false
    cell?.usesSingleLineMode = true
    applyMenuBarCorner(MenuBarRadius.small)
    layer?.borderWidth = 1
    updateColors()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// Multi-line (the note body).
  func setMultiline(_ multiline: Bool) {
    cell?.wraps = multiline
    cell?.isScrollable = !multiline
    cell?.usesSingleLineMode = !multiline
    needsDisplay = true
  }

  private var hasFocus: Bool {
    guard let editor = window?.firstResponder as? NSTextView else { return false }
    return editor.delegate as? NSTextField === self
  }

  override func becomeFirstResponder() -> Bool {
    let ok = super.becomeFirstResponder()
    updateColors(focused: ok)
    return ok
  }

  override func textDidEndEditing(_ notification: Notification) {
    super.textDidEndEditing(notification)
    updateColors(focused: false)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateColors()
  }

  private func updateColors(focused: Bool? = nil) {
    let dark = isDarkMenuBar
    let isFocused = focused ?? hasFocus
    layer?.backgroundColor = (isFocused ? MenuBarPalette.surface(dark) : MenuBarPalette.subtle(dark)).cgColor
    layer?.borderColor = (isFocused
      ? MenuBarPalette.accent(dark).withAlphaComponent(0.85)
      : MenuBarPalette.border(dark)).cgColor
    layer?.borderWidth = isFocused ? 1.5 : 1
  }
}
