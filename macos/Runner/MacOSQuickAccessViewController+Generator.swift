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

// The quick password generator: options, persistence and generation.

extension MacOSQuickAccessViewController {
  func loadGeneratorConfigFromDefaults() {
    let d = UserDefaults.standard
    if let savedLen = d.object(forKey: "nexxpass_menubar_gen_length") as? Int {
      genLength = min(64, max(8, savedLen))
    }
    if let u = d.object(forKey: "nexxpass_menubar_gen_upper") as? Bool { genUseUpper = u }
    if let l = d.object(forKey: "nexxpass_menubar_gen_lower") as? Bool { genUseLower = l }
    if let n = d.object(forKey: "nexxpass_menubar_gen_digits") as? Bool { genUseDigits = n }
    if let s = d.object(forKey: "nexxpass_menubar_gen_symbols") as? Bool { genUseSymbols = s }
    if let a = d.object(forKey: "nexxpass_menubar_gen_ambig") as? Bool { genExcludeAmbiguous = a }
    if !genUseUpper && !genUseLower && !genUseDigits && !genUseSymbols {
      genUseLower = true
      genUseDigits = true
    }
  }

  func saveGeneratorConfigToDefaults() {
    let d = UserDefaults.standard
    d.set(genLength, forKey: "nexxpass_menubar_gen_length")
    d.set(genUseUpper, forKey: "nexxpass_menubar_gen_upper")
    d.set(genUseLower, forKey: "nexxpass_menubar_gen_lower")
    d.set(genUseDigits, forKey: "nexxpass_menubar_gen_digits")
    d.set(genUseSymbols, forKey: "nexxpass_menubar_gen_symbols")
    d.set(genExcludeAmbiguous, forKey: "nexxpass_menubar_gen_ambig")
  }

  func collapseGeneratorIfNeeded() {
    guard isViewLoaded, isGeneratorExpanded else { return }
    isGeneratorExpanded = false
    applyGeneratorExpandLayout(animated: false)
  }

  func applyGeneratorExpandLayout(animated: Bool = false) {
    let extra: CGFloat = isGeneratorExpanded ? 62 : 0
    let cardHeight: CGFloat = 52 + extra
    let headerY: CGFloat = extra
    let scrollY: CGFloat = 118 + extra
    let scrollHeight: CGFloat = 284 - extra
    let addY: CGFloat = isGeneratorExpanded ? 176 : 126

    generatorConfigContainer.isHidden = !isGeneratorExpanded
    generatorCard.clickableRegion = NSRect(x: 0, y: headerY, width: 282, height: 52)
    generatorConfigButton.iconTintColor = isGeneratorExpanded ? .controlAccentColor : .labelColor
    generatorConfigButton.toolTip = isGeneratorExpanded
      ? "Minimize Generator Settings"
      : "Configure Generator"

    if animated {
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.16
        ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        generatorCard.animator().frame = NSRect(x: 16, y: 58, width: 328, height: cardHeight)
        generatorHeaderView.animator().frame = NSRect(x: 0, y: headerY, width: 328, height: 52)
        scrollView.animator().frame = NSRect(x: 16, y: scrollY, width: 328, height: scrollHeight)
        addEntryContainer.animator().frame = NSRect(x: 16, y: addY, width: 328, height: 254)
      }
    } else {
      generatorCard.frame = NSRect(x: 16, y: 58, width: 328, height: cardHeight)
      generatorHeaderView.frame = NSRect(x: 0, y: headerY, width: 328, height: 52)
      scrollView.frame = NSRect(x: 16, y: scrollY, width: 328, height: scrollHeight)
      addEntryContainer.frame = NSRect(x: 16, y: addY, width: 328, height: 254)
    }
  }

  @objc func handleToggleGeneratorConfig() {
    isGeneratorExpanded.toggle()
    applyGeneratorExpandLayout(animated: true)
  }

  @objc func handleGeneratorLengthChanged(_ sender: NSSlider) {
    let nextLen = min(64, max(8, Int(round(sender.doubleValue))))
    sender.integerValue = nextLen
    if nextLen != genLength {
      genLength = nextLen
      generatorLengthLabel.stringValue = "Length: \(genLength)"
      saveGeneratorConfigToDefaults()
      regenerateQuickPassword()
    }
  }

  @objc func handleGeneratorOptionChanged(_ sender: NSButton) {
    genUseUpper = (generatorUpperCheck.state == .on)
    genUseLower = (generatorLowerCheck.state == .on)
    genUseDigits = (generatorDigitsCheck.state == .on)
    genUseSymbols = (generatorSymbolsCheck.state == .on)
    genExcludeAmbiguous = (generatorAmbiguousCheck.state == .on)

    // Ensure at least one character pool remains enabled
    if !genUseUpper && !genUseLower && !genUseDigits && !genUseSymbols {
      genUseLower = true
      generatorLowerCheck.state = .on
    }

    saveGeneratorConfigToDefaults()
    regenerateQuickPassword()
  }

  func regenerateQuickPassword() {
    let upper = Array(genExcludeAmbiguous ? "ABCDEFGHJKLMNPQRSTUVWXYZ" : "ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    let lower = Array(genExcludeAmbiguous ? "abcdefghijkmnopqrstuvwxyz" : "abcdefghijklmnopqrstuvwxyz")
    let digits = Array(genExcludeAmbiguous ? "23456789" : "0123456789")
    let symbols = Array("!@#$%^&*-_=+")

    var pools: [[Character]] = []
    if genUseUpper { pools.append(upper) }
    if genUseLower { pools.append(lower) }
    if genUseDigits { pools.append(digits) }
    if genUseSymbols { pools.append(symbols) }
    if pools.isEmpty { pools.append(lower) }

    let all = pools.flatMap { $0 }
    let targetLength = min(64, max(8, genLength))

    var bytes = [UInt8](repeating: 0, count: targetLength)
    _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)

    var chars: [Character] = []
    chars.reserveCapacity(targetLength)
    for (idx, pool) in pools.enumerated() where idx < targetLength {
      chars.append(pool[Int(bytes[idx]) % pool.count])
    }
    for i in chars.count..<targetLength {
      chars.append(all[Int(bytes[i]) % all.count])
    }

    // Fisher-Yates shuffle using CSPRNG bytes
    var shuffleBytes = [UInt8](repeating: 0, count: targetLength)
    _ = SecRandomCopyBytes(kSecRandomDefault, shuffleBytes.count, &shuffleBytes)
    for i in stride(from: chars.count - 1, through: 1, by: -1) {
      let j = Int(shuffleBytes[i]) % (i + 1)
      chars.swapAt(i, j)
    }

    currentGeneratedPassword = String(chars)
    generatorPasswordLabel?.stringValue = currentGeneratedPassword
  }

  func showFeedback(_ message: String) {
    generatorHintLabel?.stringValue = message
    generatorHintLabel?.isHidden = false
    generatorPasswordLabel?.frame = NSRect(x: 12, y: 13, width: 186, height: 18)
    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
      guard let self = self else { return }
      self.generatorHintLabel?.stringValue = "Click to copy"
      self.generatorHintLabel?.isHidden = true
      self.generatorPasswordLabel?.frame = NSRect(x: 12, y: 13, width: 268, height: 18)
    }
  }

  @objc func handleCopyGeneratedPassword() {
    guard !currentGeneratedPassword.isEmpty else { return }
    let copiedPassword = currentGeneratedPassword
    MacOSPlatformChannelHandler.shared.copyConcealed(
      text: copiedPassword,
      autoClearSeconds: 30.0
    )
    // Automatically generate a fresh password immediately after copying
    regenerateQuickPassword()
    generatorCard?.flashCopied()
    generatorHintLabel?.stringValue = "Copied! • Next ready"
    generatorHintLabel?.textColor = .controlAccentColor
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
      self?.generatorHintLabel?.stringValue = "Click to copy"
      self?.generatorHintLabel?.textColor = .tertiaryLabelColor
    }
    showFeedback("✓ Copied password (30s) • Generated next")
  }
}
