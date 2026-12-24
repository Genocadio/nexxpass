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

// Credential rows: search filter, row layout, TOTP pills and copy actions.

extension MacOSQuickAccessViewController {
  func applySearchFilter() {
    let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let all = MacOSMenuBarAgent.shared.items
    if query.isEmpty {
      filteredItems = all
    } else {
      filteredItems = all.filter { item in
        item.title.lowercased().contains(query) ||
        item.username.lowercased().contains(query) ||
        item.domain.lowercased().contains(query)
      }
    }
    rebuildRows()
  }

  func rebuildRows() {
    totpPillsByUuid.removeAll()
    rowViewsByUuid.removeAll()
    for sub in listStackView.arrangedSubviews {
      listStackView.removeArrangedSubview(sub)
      sub.removeFromSuperview()
    }

    if filteredItems.isEmpty {
      let emptyLabel = NSTextField(labelWithString: "No matching credentials found.")
      emptyLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
      emptyLabel.textColor = .secondaryLabelColor
      emptyLabel.alignment = .center
      emptyLabel.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        emptyLabel.widthAnchor.constraint(equalToConstant: 328),
        emptyLabel.heightAnchor.constraint(equalToConstant: 40)
      ])
      listStackView.addArrangedSubview(emptyLabel)
      listDocumentView.frame = NSRect(x: 0, y: 0, width: 328, height: 284)
      return
    }

    let palette: [NSColor] = [
      NSColor(srgbRed: 0.04, green: 0.39, blue: 0.84, alpha: 1.0), // Blue
      NSColor(srgbRed: 0.48, green: 0.25, blue: 0.75, alpha: 1.0), // Purple
      NSColor(srgbRed: 0.10, green: 0.50, blue: 0.27, alpha: 1.0), // Green
      NSColor(srgbRed: 0.71, green: 0.33, blue: 0.04, alpha: 1.0), // Amber
      NSColor(srgbRed: 0.37, green: 0.37, blue: 0.39, alpha: 1.0)  // Slate
    ]

    let visibleItems = Array(filteredItems.prefix(30))
    var totalHeight: CGFloat = 0
    for (index, item) in visibleItems.enumerated() {
      let rowHeight: CGFloat = 58
      totalHeight += rowHeight + 8

      let row = MenuBarClickableCardView(frame: NSRect(x: 0, y: 0, width: 328, height: rowHeight))
      row.clickableRegion = NSRect(x: 0, y: 0, width: item.hasTotp ? 228 : 328, height: rowHeight)
      row.onClick = { [weak self] in
        self?.copyPasswordForIndex(index)
      }

      // Leading 34x34 solid colored circle icon matching Menu bar app.png / dark.png
      let avatar = NSView(frame: NSRect(x: 12, y: (rowHeight - 34) * 0.5, width: 34, height: 34))
      avatar.wantsLayer = true
      avatar.layer?.cornerRadius = 17
      let isCard = item.recordType == "card"
      let isPasskeyOnly = item.recordType == "passkey"
      let isAuth = item.recordType == "authenticator"
      let isNote = item.recordType == "secure_note"
      let colorIndex = abs(item.title.hashValue) % palette.count
      let badgeColor: NSColor = isCard
        ? palette[3]
        : (isNote ? palette[4] : palette[colorIndex])
      avatar.layer?.backgroundColor = badgeColor.cgColor

      let symbolName = isCard
        ? "creditcard"
        : (isPasskeyOnly ? "person.badge.key" : (isAuth ? "clock" : (isNote ? "doc.text" : "key.horizontal")))
      if #available(macOS 11.0, *),
         let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
        let iv = NSImageView(frame: NSRect(x: 8, y: 8, width: 18, height: 18))
        iv.image = img.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)) ?? img
        iv.contentTintColor = .white
        avatar.addSubview(iv)
      }
      row.addSubview(avatar)

      let textWidth: CGFloat = item.hasTotp ? 168 : 262
      let titleField = NSTextField(labelWithString: item.title)
      titleField.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
      titleField.lineBreakMode = .byTruncatingTail
      titleField.frame = NSRect(x: 56, y: 31, width: textWidth, height: 18)
      row.addSubview(titleField)

      let subText = item.username.isEmpty
        ? (isCard && !item.cardBrand.isEmpty ? item.cardBrand : item.domain)
        : item.username
      let subField = NSTextField(labelWithString: subText)
      subField.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
      subField.textColor = .secondaryLabelColor
      subField.lineBreakMode = .byTruncatingTail
      subField.frame = NSRect(x: 56, y: 12, width: textWidth, height: 16)
      row.addSubview(subField)

      rowViewsByUuid[item.uuid] = (card: row, subtitleLabel: subField, originalSubtitle: subText)

      if item.hasTotp {
        let pill = MenuBarTotpPillView(frame: NSRect(x: 230, y: (rowHeight - 24) * 0.5, width: 90, height: 24))
        pill.onTap = { [weak self] in
          self?.copyCachedOrResolveTotp(item: item)
        }
        row.addSubview(pill)
        totpPillsByUuid[item.uuid] = pill
        updateTotpPill(pill, uuid: item.uuid)
      }

      row.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        row.widthAnchor.constraint(equalToConstant: 328),
        row.heightAnchor.constraint(equalToConstant: rowHeight)
      ])
      listStackView.addArrangedSubview(row)
    }

    let contentHeight = max(284, totalHeight + 8)
    listDocumentView.frame = NSRect(x: 0, y: 0, width: 328, height: contentHeight)
  }

  func startTotpTimerIfNeeded() {
    guard totpTimer == nil else { return }
    let hasTotpItems = filteredItems.prefix(30).contains { $0.hasTotp }
    guard hasTotpItems else { return }
    totpTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
      self?.tickTotpCountdown()
    }
  }

  func stopTotpTimer() {
    totpTimer?.invalidate()
    totpTimer = nil
  }

  func refreshMenuBarTotps(force: Bool = false) {
    guard !isFetchingTotps, MacOSMenuBarAgent.shared.isUnlocked else { return }
    let uuids = Array(filteredItems.prefix(30).filter { $0.hasTotp }.map { $0.uuid })
    guard !uuids.isEmpty else { return }
    isFetchingTotps = true
    MacOSAutofillHandler.shared.resolveMenuBarTotps(uuids: uuids) { [weak self] result in
      DispatchQueue.main.async {
        guard let self = self else { return }
        self.isFetchingTotps = false
        guard let map = result else { return }
        let now = Date()
        for (uuid, info) in map {
          if let code = info["code"] as? String, !code.isEmpty {
            let period = max(1, (info["period"] as? Int) ?? 30)
            let remaining = max(0, (info["remaining"] as? Int) ?? period)
            self.totpCache[uuid] = (code: code, period: period, remaining: remaining, fetchedAt: now)
            if let pill = self.totpPillsByUuid[uuid] {
              self.updateTotpPill(pill, uuid: uuid)
            }
          }
        }
        self.startTotpTimerIfNeeded()
      }
    }
  }

  func tickTotpCountdown() {
    guard MacOSMenuBarAgent.shared.isUnlocked, !isAddMode else {
      stopTotpTimer()
      return
    }
    var needsRefresh = false
    for (uuid, pill) in totpPillsByUuid {
      if updateTotpPill(pill, uuid: uuid) {
        needsRefresh = true
      }
    }
    if needsRefresh {
      refreshMenuBarTotps(force: true)
    }
  }

  @discardableResult
  func updateTotpPill(_ pill: MenuBarTotpPillView, uuid: String) -> Bool {
    guard let entry = totpCache[uuid] else {
      pill.update(code: nil, progress: 1.0, urgent: false)
      return false
    }
    let periodMs = Double(entry.period) * 1000.0
    let nowMs = Date().timeIntervalSince1970 * 1000.0
    let remMs = periodMs - nowMs.truncatingRemainder(dividingBy: periodMs)
    let progress = CGFloat(min(1.0, max(0.0, remMs / periodMs)))
    let urgent = remMs <= periodMs * 0.2
    pill.update(code: entry.code, progress: progress, urgent: urgent)

    let currentStep = Int(floor(Date().timeIntervalSince1970 / Double(entry.period)))
    let fetchedStep = Int(floor(entry.fetchedAt.timeIntervalSince1970 / Double(entry.period)))
    return currentStep > fetchedStep
  }

  func flashRowCopied(uuid: String, message: String) {
    guard let rowInfo = rowViewsByUuid[uuid] else { return }
    rowInfo.card.flashCopied(duration: 1.8)
    rowInfo.subtitleLabel.stringValue = message
    rowInfo.subtitleLabel.textColor = .systemGreen
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
      guard let current = self?.rowViewsByUuid[uuid] else { return }
      current.subtitleLabel.stringValue = current.originalSubtitle
      current.subtitleLabel.textColor = .secondaryLabelColor
    }
  }

  func copyCachedOrResolveTotp(item: MenuBarCredentialItem) {
    if let cached = totpCache[item.uuid], !cached.code.isEmpty {
      MacOSPlatformChannelHandler.shared.copyConcealed(
        text: cached.code,
        autoClearSeconds: 30.0
      )
      flashRowCopied(uuid: item.uuid, message: "✓ 2FA code copied")
      showFeedback("✓ Copied 2FA code: \(cached.code)")
      return
    }
    MacOSAutofillHandler.shared.resolveTotpForMenuBar(uuid: item.uuid) { [weak self] code in
      DispatchQueue.main.async {
        guard let self = self else { return }
        guard let totp = code, !totp.isEmpty else {
          self.showFeedback("2FA unavailable or vault locked")
          return
        }
        MacOSPlatformChannelHandler.shared.copyConcealed(
          text: totp,
          autoClearSeconds: 30.0
        )
        self.flashRowCopied(uuid: item.uuid, message: "✓ 2FA code copied")
        self.showFeedback("✓ Copied 2FA code: \(totp)")
      }
    }
  }

  @objc func handleCopyUsername(_ sender: NSButton) {
    let idx = sender.tag
    guard idx >= 0, idx < filteredItems.count else { return }
    let item = filteredItems[idx]
    MacOSPlatformChannelHandler.shared.copyConcealed(
      text: item.username,
      autoClearSeconds: 30.0
    )
    showFeedback("✓ Copied username for \(item.title)")
  }

  @objc func handleCopyPassword(_ sender: NSButton) {
    copyPasswordForIndex(sender.tag)
  }

  func copyPasswordForIndex(_ idx: Int) {
    guard idx >= 0, idx < filteredItems.count else { return }
    let item = filteredItems[idx]
    MacOSAutofillHandler.shared.resolvePasswordForMenuBar(uuid: item.uuid) { [weak self] password in
      DispatchQueue.main.async {
        guard let self = self else { return }
        guard let pw = password, !pw.isEmpty else {
          self.showFeedback("Vault locked — unlock NexxPass first")
          return
        }
        MacOSPlatformChannelHandler.shared.copyConcealed(
          text: pw,
          autoClearSeconds: 30.0
        )
        if let rowInfo = self.rowViewsByUuid[item.uuid] {
          rowInfo.card.flashCopied(duration: 1.8)
          rowInfo.subtitleLabel.stringValue = "✓ Password copied"
          rowInfo.subtitleLabel.textColor = .systemGreen
          DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            guard let current = self?.rowViewsByUuid[item.uuid] else { return }
            current.subtitleLabel.stringValue = current.originalSubtitle
            current.subtitleLabel.textColor = .secondaryLabelColor
          }
        }
        self.showFeedback("✓ Password copied")
      }
    }
  }

  @objc func handleCopyTotp(_ sender: NSButton) {
    let idx = sender.tag
    guard idx >= 0, idx < filteredItems.count else { return }
    let item = filteredItems[idx]
    MacOSAutofillHandler.shared.resolveTotpForMenuBar(uuid: item.uuid) { [weak self] code in
      DispatchQueue.main.async {
        guard let self = self else { return }
        guard let totp = code, !totp.isEmpty else {
          self.showFeedback("2FA unavailable or vault locked")
          return
        }
        MacOSPlatformChannelHandler.shared.copyConcealed(
          text: totp,
          autoClearSeconds: 30.0
        )
        self.showFeedback("✓ Copied 2FA code: \(totp)")
      }
    }
  }
}
