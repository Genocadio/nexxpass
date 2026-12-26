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

class MacOSQuickAccessViewController: NSViewController, NSTextFieldDelegate {
  var addButton: MenuBarCircleButton!
  var openAppButton: MenuBarClickableCardView!
  var openAppLabel: NSTextField!
  var searchContainer: MenuBarGlassPillView!
  var searchField: NSTextField!
  var rowViewsByUuid: [String: (card: MenuBarClickableCardView, subtitleLabel: NSTextField, originalSubtitle: String)] = [:]
  var listStackView: NSStackView!
  var listDocumentView: MenuBarFlippedView!
  var scrollView: NSScrollView!
  var addEntryContainer: NSView!
  var addTypeControl: NSSegmentedControl!
  var addTitleField: MenuBarTextField!
  var addUsernameField: MenuBarTextField!
  var addPasswordField: MenuBarTextField!
  var addGenerateButton: MenuBarCircleButton!
  var addUrlField: MenuBarTextField!
  var addStatusLabel: NSTextField!
  var addSaveButton: MenuBarPillButton!
  var addCancelButton: MenuBarPillButton!
  var isAddMode: Bool = false
  var totpCache: [String: (code: String, period: Int, remaining: Int, fetchedAt: Date)] = [:]
  var totpPillsByUuid: [String: MenuBarTotpPillView] = [:]
  var totpTimer: Timer?
  var isFetchingTotps: Bool = false
  var lockedContainer: NSView!
  var lockTitleLabel: NSTextField!
  var lockSubtitleLabel: NSTextField!
  var unlockBarView: NSView!
  var passwordField: NSSecureTextField!
  var unlockActionButton: MenuBarCircleButton!
  var openSetupButton: MenuBarPillButton!
  var lockedStatusLabel: NSTextField!
  var generatorCard: MenuBarClickableCardView!
  var generatorHeaderView: NSView!
  var generatorConfigContainer: NSView!
  var generatorConfigButton: MenuBarCircleButton!
  var generatorLengthLabel: NSTextField!
  var generatorLengthSlider: NSSlider!
  var generatorUpperCheck: NSButton!
  var generatorLowerCheck: NSButton!
  var generatorDigitsCheck: NSButton!
  var generatorSymbolsCheck: NSButton!
  var generatorAmbiguousCheck: NSButton!
  var generatorPasswordLabel: NSTextField!
  var generatorHintLabel: NSTextField!
  var lockButton: MenuBarCircleButton!
  var filteredItems: [MenuBarCredentialItem] = []
  var currentGeneratedPassword: String = ""
  var isGeneratorExpanded: Bool = false

  // Generator configuration state (persisted in UserDefaults)
  var genLength: Int = 20
  var genUseUpper: Bool = true
  var genUseLower: Bool = true
  var genUseDigits: Bool = true
  var genUseSymbols: Bool = true
  var genExcludeAmbiguous: Bool = true

  override func loadView() {
    // The app's flat neutral canvas (see MacOSMenuBarStyle.swift).
    let root = MenuBarCanvasView(frame: NSRect(x: 0, y: 0, width: 360, height: 460))

    // 1. Top Pill Search Bar + Circular Lock Button (Unlocked)
    let searchPill = MenuBarGlassPillView(
      frame: NSRect(x: 16, y: 412, width: 286, height: 34),
      cornerRadius: MenuBarRadius.small
    )
    if #available(macOS 11.0, *),
       let searchImg = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Search") {
      let iconView = NSImageView(frame: NSRect(x: 12, y: 9, width: 15, height: 15))
      iconView.image = searchImg.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)) ?? searchImg
      iconView.contentTintColor = MenuBarPalette.secondaryText
      searchPill.addSubview(iconView)
    }
    self.searchContainer = searchPill
    root.addSubview(searchPill)

    let search = NSTextField(frame: NSRect(x: 32, y: 7, width: 242, height: 20))
    search.placeholderString = "Search"
    search.font = NSFont.systemFont(ofSize: 13)
    search.textColor = MenuBarPalette.text
    search.isBordered = false
    search.drawsBackground = false
    search.focusRingType = .none
    search.delegate = self
    self.searchField = search
    searchPill.addSubview(search)

    // 2. Scrollable Credentials List (Unlocked)
    let scroll = NSScrollView(frame: NSRect(x: 16, y: 118, width: 328, height: 284))
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.autohidesScrollers = true

    let docView = MenuBarFlippedView(frame: NSRect(x: 0, y: 0, width: 328, height: 300))
    self.listDocumentView = docView

    let stack = NSStackView(frame: NSRect(x: 0, y: 0, width: 328, height: 0))
    stack.orientation = .vertical
    stack.alignment = .centerX
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    docView.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: docView.topAnchor),
      stack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: docView.trailingAnchor)
    ])
    self.listStackView = stack
    scroll.documentView = docView
    self.scrollView = scroll
    root.addSubview(scroll)

    // 3b. Inline New Entry Form (Unlocked, toggled via + button)
    let addBox = NSView(frame: NSRect(x: 16, y: 126, width: 328, height: 254))
    addBox.isHidden = true

    let typeSeg = NSSegmentedControl(labels: ["Login", "Card", "Note"], trackingMode: .selectOne, target: self, action: #selector(handleAddTypeChanged))
    typeSeg.selectedSegment = 0
    typeSeg.frame = NSRect(x: 0, y: 224, width: 328, height: 26)
    self.addTypeControl = typeSeg
    addBox.addSubview(typeSeg)

    let titleFld = MenuBarTextField(frame: NSRect(x: 0, y: 186, width: 328, height: 28))
    titleFld.placeholderString = "Title (e.g. GitHub)"
    self.addTitleField = titleFld
    addBox.addSubview(titleFld)

    let userFld = MenuBarTextField(frame: NSRect(x: 0, y: 148, width: 328, height: 28))
    userFld.placeholderString = "Username or Email"
    self.addUsernameField = userFld
    addBox.addSubview(userFld)

    let passFld = MenuBarTextField(frame: NSRect(x: 0, y: 110, width: 294, height: 28))
    passFld.placeholderString = "Password"
    self.addPasswordField = passFld
    addBox.addSubview(passFld)

    let genFillBtn = MenuBarCircleButton(
      symbolName: "wand.and.stars",
      fallbackTitle: "G",
      size: 28,
      pointSize: 12,
      toolTip: "Fill Generated Password",
      target: self,
      action: #selector(handleFillGeneratedPassword)
    )
    genFillBtn.frame = NSRect(x: 300, y: 110, width: 28, height: 28)
    self.addGenerateButton = genFillBtn
    addBox.addSubview(genFillBtn)

    let urlFld = MenuBarTextField(frame: NSRect(x: 0, y: 72, width: 328, height: 28))
    urlFld.placeholderString = "Website (optional, e.g. github.com)"
    self.addUrlField = urlFld
    addBox.addSubview(urlFld)

    let addStat = NSTextField(labelWithString: "")
    addStat.font = NSFont.systemFont(ofSize: 11, weight: .medium)
    addStat.textColor = MenuBarPalette.errorText
    addStat.alignment = .center
    addStat.frame = NSRect(x: 0, y: 44, width: 328, height: 18)
    self.addStatusLabel = addStat
    addBox.addSubview(addStat)

    let cancelAddBtn = MenuBarPillButton(title: "Cancel", primary: false, target: self, action: #selector(handleCancelAddEntry))
    cancelAddBtn.frame = NSRect(x: 68, y: 4, width: 88, height: 30)
    self.addCancelButton = cancelAddBtn
    addBox.addSubview(cancelAddBtn)

    let saveAddBtn = MenuBarPillButton(title: "Save", primary: true, target: self, action: #selector(handleSaveAddEntry))
    saveAddBtn.keyEquivalent = "\r"
    saveAddBtn.frame = NSRect(x: 172, y: 4, width: 88, height: 30)
    self.addSaveButton = saveAddBtn
    addBox.addSubview(saveAddBtn)

    self.addEntryContainer = addBox
    root.addSubview(addBox)

    // 4. Locked State View (Direct Password + Touch ID Unlock in Menu Bar)
    let locked = NSView(frame: NSRect(x: 16, y: 110, width: 328, height: 270))
    locked.wantsLayer = true
    locked.layer?.masksToBounds = true

    // The padlock tile: ink, like the app's lock screen.
    let lockHeroBg = MenuBarAccentTileView(frame: NSRect(x: 140, y: 200, width: 48, height: 48))
    lockHeroBg.applyMenuBarCorner(MenuBarRadius.medium + 2)
    if #available(macOS 11.0, *),
       let lockHeroImg = NSImage(systemSymbolName: "lock", accessibilityDescription: "Vault Locked") {
      let iv = NSImageView(frame: NSRect(x: 12, y: 12, width: 24, height: 24))
      let config = NSImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
      iv.image = lockHeroImg.withSymbolConfiguration(config) ?? lockHeroImg
      iv.contentTintColor = MenuBarPalette.onAccentText
      lockHeroBg.addSubview(iv)
    }
    locked.addSubview(lockHeroBg)

    let lockTitle = NSTextField(labelWithString: "NexxPass is locked")
    lockTitle.font = NSFont.systemFont(ofSize: 17, weight: .semibold)
    lockTitle.textColor = MenuBarPalette.text
    lockTitle.alignment = .center
    lockTitle.frame = NSRect(x: 12, y: 158, width: 304, height: 24)
    self.lockTitleLabel = lockTitle
    locked.addSubview(lockTitle)

    let unlockBar = MenuBarGlassPillView(
      frame: NSRect(x: 8, y: 100, width: 312, height: 42),
      cornerRadius: MenuBarRadius.medium
    )
    self.unlockBarView = unlockBar
    locked.addSubview(unlockBar)

    let pwField = NSSecureTextField(frame: NSRect(x: 16, y: 10, width: 250, height: 22))
    pwField.placeholderString = "Master password"
    pwField.isBordered = false
    pwField.drawsBackground = false
    pwField.focusRingType = .none
    pwField.font = NSFont.systemFont(ofSize: 13.5)
    pwField.textColor = MenuBarPalette.text
    pwField.target = self
    pwField.action = #selector(handleMenuBarPasswordUnlock)
    pwField.delegate = self
    self.passwordField = pwField
    unlockBar.addSubview(pwField)

    let actionBtn = MenuBarCircleButton(
      symbolName: "touchid",
      fallbackTitle: "→",
      size: 34,
      pointSize: 15,
      toolTip: "Unlock with Touch ID",
      target: self,
      action: #selector(handleMenuBarUnlockAction)
    )
    actionBtn.frame = NSRect(x: 274, y: 4, width: 34, height: 34)
    self.unlockActionButton = actionBtn
    unlockBar.addSubview(actionBtn)

    let lockMsg = NSTextField(labelWithString: "Empty field uses Touch ID")
    lockMsg.font = NSFont.systemFont(ofSize: 12, weight: .regular)
    lockMsg.textColor = MenuBarPalette.secondaryText
    lockMsg.alignment = .center
    lockMsg.frame = NSRect(x: 12, y: 72, width: 304, height: 18)
    self.lockSubtitleLabel = lockMsg
    locked.addSubview(lockMsg)

    let setupBtn = MenuBarPillButton(title: "Open NexxPass Setup", primary: true, target: self, action: #selector(handleOpenMainApp))
    setupBtn.keyEquivalent = "\r"
    setupBtn.frame = NSRect(x: 44, y: 104, width: 240, height: 34)
    setupBtn.isHidden = true
    self.openSetupButton = setupBtn
    locked.addSubview(setupBtn)

    let lockErr = NSTextField(labelWithString: "")
    lockErr.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    lockErr.textColor = MenuBarPalette.errorText
    lockErr.alignment = .center
    lockErr.lineBreakMode = .byTruncatingTail
    lockErr.frame = NSRect(x: 12, y: 42, width: 304, height: 18)
    self.lockedStatusLabel = lockErr
    locked.addSubview(lockErr)

    self.lockedContainer = locked
    root.addSubview(locked)

    // 5. Quick Password Generator Card (52px pill card with "Click to copy" + sparkles icon)
    loadGeneratorConfigFromDefaults()

    let genCard = MenuBarClickableCardView(frame: NSRect(x: 16, y: 58, width: 328, height: 52))
    genCard.toolTip = "Click to copy password (automatically generates a new one after copy)"
    genCard.clickableRegion = NSRect(x: 0, y: 0, width: 282, height: 52)
    genCard.onClick = { [weak self] in
      self?.handleCopyGeneratedPassword()
    }
    self.generatorCard = genCard

    let genHeader = NSView(frame: NSRect(x: 0, y: 0, width: 328, height: 52))
    self.generatorHeaderView = genHeader

    let pwLabel = NSTextField(labelWithString: "")
    pwLabel.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
    pwLabel.textColor = MenuBarPalette.text
    pwLabel.lineBreakMode = .byTruncatingMiddle
    pwLabel.frame = NSRect(x: 14, y: 26, width: 266, height: 18)
    self.generatorPasswordLabel = pwLabel
    genHeader.addSubview(pwLabel)

    let genHint = NSTextField(labelWithString: "Click to copy")
    genHint.font = NSFont.systemFont(ofSize: 11, weight: .regular)
    genHint.textColor = MenuBarPalette.secondaryText
    genHint.alignment = .left
    genHint.frame = NSRect(x: 14, y: 9, width: 266, height: 15)
    self.generatorHintLabel = genHint
    genHeader.addSubview(genHint)

    let configBtn = MenuBarCircleButton(
      symbolName: "sparkles",
      fallbackTitle: "✦",
      size: 30,
      pointSize: 13,
      toolTip: "Configure Generator",
      target: self,
      action: #selector(handleToggleGeneratorConfig)
    )
    configBtn.frame = NSRect(x: 288, y: 11, width: 30, height: 30)
    self.generatorConfigButton = configBtn
    genHeader.addSubview(configBtn)

    genCard.addSubview(genHeader)

    // Expandable configuration panel (hidden when minimized)
    let configContainer = NSView(frame: NSRect(x: 0, y: 0, width: 328, height: 62))
    configContainer.isHidden = true
    self.generatorConfigContainer = configContainer

    let configDivider = NSBox(frame: NSRect(x: 12, y: 61, width: 304, height: 1))
    configDivider.boxType = .separator
    configContainer.addSubview(configDivider)

    let lenLabel = NSTextField(labelWithString: "Length: \(genLength)")
    lenLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
    lenLabel.textColor = MenuBarPalette.text
    lenLabel.frame = NSRect(x: 16, y: 34, width: 76, height: 16)
    self.generatorLengthLabel = lenLabel
    configContainer.addSubview(lenLabel)

    let lenSlider = NSSlider(
      value: Double(genLength),
      minValue: 8,
      maxValue: 64,
      target: self,
      action: #selector(handleGeneratorLengthChanged(_:))
    )
    lenSlider.isContinuous = true
    lenSlider.controlSize = .small
    lenSlider.trackFillColor = MenuBarPalette.text
    lenSlider.frame = NSRect(x: 96, y: 33, width: 216, height: 18)
    self.generatorLengthSlider = lenSlider
    configContainer.addSubview(lenSlider)

    func makeOptionCheckbox(title: String, hint: String, tooltip: String, checked: Bool) -> MenuBarHoverCheckbox {
      let btn = MenuBarHoverCheckbox(checkboxWithTitle: title, target: self, action: #selector(handleGeneratorOptionChanged(_:)))
      btn.controlSize = .small
      btn.font = NSFont.systemFont(ofSize: 11, weight: .medium)
      btn.state = checked ? .on : .off
      btn.toolTip = tooltip
      btn.onHoverChanged = { [weak self] hovering in
        self?.generatorHintLabel.stringValue = hovering ? hint : "Click to copy"
      }
      btn.sizeToFit()
      return btn
    }

    let upperChk = makeOptionCheckbox(
      title: "A-Z",
      hint: "Uppercase A–Z",
      tooltip: "Include uppercase letters (A–Z)",
      checked: genUseUpper
    )
    self.generatorUpperCheck = upperChk

    let lowerChk = makeOptionCheckbox(
      title: "a-z",
      hint: "Lowercase a–z",
      tooltip: "Include lowercase letters (a–z)",
      checked: genUseLower
    )
    self.generatorLowerCheck = lowerChk

    let digitsChk = makeOptionCheckbox(
      title: "0-9",
      hint: "Numbers 0–9",
      tooltip: "Include numbers (0–9)",
      checked: genUseDigits
    )
    self.generatorDigitsCheck = digitsChk

    let symbolsChk = makeOptionCheckbox(
      title: "!@#",
      hint: "Symbols !@#$",
      tooltip: "Include special symbols (!@#$%^&*-_=+)",
      checked: genUseSymbols
    )
    self.generatorSymbolsCheck = symbolsChk

    let ambigChk = makeOptionCheckbox(
      title: "No I1O0",
      hint: "No I, l, 1, O, 0",
      tooltip: "Exclude ambiguous characters (I, l, 1, O, 0)",
      checked: genExcludeAmbiguous
    )
    self.generatorAmbiguousCheck = ambigChk

    let optionsRow = NSStackView(views: [upperChk, lowerChk, digitsChk, symbolsChk, ambigChk])
    optionsRow.orientation = .horizontal
    optionsRow.alignment = .centerY
    optionsRow.distribution = .equalSpacing
    optionsRow.frame = NSRect(x: 14, y: 8, width: 300, height: 20)
    configContainer.addSubview(optionsRow)

    genCard.addSubview(configContainer)
    root.addSubview(genCard)

    // 6. Top-Right Circular Lock Button + Bottom Full-Width "Open NexxPass" Pill
    let addBtn = MenuBarCircleButton(
      symbolName: "plus",
      fallbackTitle: "+",
      size: 28,
      pointSize: 13,
      toolTip: "Add New Entry",
      target: self,
      action: #selector(handleToggleAddEntry)
    )
    addBtn.isHidden = true
    self.addButton = addBtn
    root.addSubview(addBtn)

    let lockBtn = MenuBarCircleButton(
      symbolName: "lock",
      fallbackTitle: "L",
      size: 34,
      pointSize: 13.5,
      toolTip: "Lock Vault",
      target: self,
      action: #selector(handleLockVault)
    )
    lockBtn.frame = NSRect(x: 310, y: 412, width: 34, height: 34)
    self.lockButton = lockBtn
    root.addSubview(lockBtn)

    let openPill = MenuBarClickableCardView(frame: NSRect(x: 16, y: 12, width: 328, height: 38))
    openPill.layer?.cornerRadius = MenuBarRadius.small
    openPill.onClick = { [weak self] in
      self?.handleOpenMainApp()
    }
    let openLbl = NSTextField(labelWithString: "Open NexxPass")
    openLbl.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
    openLbl.textColor = MenuBarPalette.text
    openLbl.alignment = .center
    openLbl.frame = NSRect(x: 12, y: 10, width: 304, height: 18)
    openPill.addSubview(openLbl)
    self.openAppLabel = openLbl
    self.openAppButton = openPill
    root.addSubview(openPill)

    self.view = root
    regenerateQuickPassword()
    reloadState()
  }

  func controlTextDidChange(_ obj: Notification) {
    if let field = obj.object as? NSTextField, field === passwordField {
      updateMenuBarUnlockActionButton()
    } else {
      applySearchFilter()
    }
  }

  override func viewWillDisappear() {
    super.viewWillDisappear()
    stopTotpTimer()
  }

  func reloadState() {
    guard isViewLoaded else { return }
    let agent = MacOSMenuBarAgent.shared
    if agent.isUnlocked {
      addButton.isHidden = true
      scrollView.isHidden = isAddMode
      searchContainer.isHidden = isAddMode
      searchField.isHidden = isAddMode
      lockButton.isHidden = false
      lockButton.isEnabled = true
      generatorCard.isHidden = false
      addEntryContainer.isHidden = !isAddMode
      lockedContainer.isHidden = true
      searchField.isEnabled = !isAddMode
      if !isAddMode {
        applySearchFilter()
        refreshMenuBarTotps(force: true)
        startTotpTimerIfNeeded()
      } else {
        stopTotpTimer()
      }
    } else if !agent.hasVault {
      isAddMode = false
      addButton.isHidden = true
      addEntryContainer.isHidden = true
      stopTotpTimer()
      scrollView.isHidden = true
      searchContainer.isHidden = true
      searchField.isHidden = true
      lockButton.isHidden = true
      generatorCard.isHidden = true
      lockedContainer.isHidden = false
      searchField.isEnabled = false
      lockButton.isEnabled = false

      lockTitleLabel.stringValue = "Setup Required"
      lockSubtitleLabel.stringValue = "Create or link your vault in NexxPass to get started."
      unlockBarView.isHidden = true
      passwordField.isHidden = true
      unlockActionButton.isHidden = true
      lockedStatusLabel.isHidden = true
      openSetupButton.isHidden = false
    } else {
      isAddMode = false
      addButton.isHidden = true
      addEntryContainer.isHidden = true
      stopTotpTimer()
      scrollView.isHidden = true
      searchContainer.isHidden = true
      searchField.isHidden = true
      lockButton.isHidden = true
      generatorCard.isHidden = true
      lockedContainer.isHidden = false
      searchField.isEnabled = false
      lockButton.isEnabled = false

      lockTitleLabel.stringValue = "NexxPass is locked"
      unlockBarView.isHidden = false
      passwordField.isHidden = false
      unlockActionButton.isHidden = false
      lockedStatusLabel.isHidden = false
      openSetupButton.isHidden = true

      let showTouchId = MacOSBiometricHandler.shared.canUseTouchID
      lockSubtitleLabel.stringValue = showTouchId
        ? "Empty field uses Touch ID"
        : "Enter your master password to unlock"
      updateMenuBarUnlockActionButton()
    }
  }

}
