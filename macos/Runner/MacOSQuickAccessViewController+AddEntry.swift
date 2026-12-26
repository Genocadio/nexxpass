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

// The quick "add entry" form.

extension MacOSQuickAccessViewController {
  @objc func handleToggleAddEntry() {
    guard MacOSMenuBarAgent.shared.isUnlocked else { return }
    isAddMode.toggle()
    addStatusLabel.stringValue = ""
    if isAddMode {
      addTypeControl.selectedSegment = 0
      handleAddTypeChanged()
      addTitleField.stringValue = ""
      addUsernameField.stringValue = ""
      addPasswordField.stringValue = ""
      addUrlField.stringValue = ""
    }
    reloadState()
    if isAddMode {
      view.window?.makeFirstResponder(addTitleField)
    }
  }

  @objc func handleCancelAddEntry() {
    isAddMode = false
    addStatusLabel.stringValue = ""
    reloadState()
  }

  @objc func handleAddTypeChanged() {
    let seg = addTypeControl.selectedSegment
    if seg == 0 {
      // Login
      addTitleField.placeholderString = "Title (e.g. GitHub)"
      addUsernameField.isHidden = false
      addUsernameField.placeholderString = "Username or Email"
      addPasswordField.isHidden = false
      addPasswordField.frame = NSRect(x: 0, y: 110, width: 294, height: 28)
      addPasswordField.setMultiline(false)
      addPasswordField.placeholderString = "Password"
      addGenerateButton.isHidden = false
      addUrlField.isHidden = false
      addUrlField.placeholderString = "Website (optional, e.g. github.com)"
    } else if seg == 1 {
      // Card
      addTitleField.placeholderString = "Card Name (e.g. Personal Visa)"
      addUsernameField.isHidden = false
      addUsernameField.placeholderString = "Cardholder Name"
      addPasswordField.isHidden = false
      addPasswordField.frame = NSRect(x: 0, y: 110, width: 328, height: 28)
      addPasswordField.setMultiline(false)
      addPasswordField.placeholderString = "Card Number"
      addGenerateButton.isHidden = true
      addUrlField.isHidden = true
    } else {
      // Note
      addTitleField.placeholderString = "Note Title"
      addUsernameField.isHidden = true
      addPasswordField.isHidden = false
      addPasswordField.frame = NSRect(x: 0, y: 110, width: 328, height: 66)
      addPasswordField.setMultiline(true)
      addPasswordField.placeholderString = "Secure Note Content"
      addGenerateButton.isHidden = true
      addUrlField.isHidden = true
    }
  }

  @objc func handleFillGeneratedPassword() {
    regenerateQuickPassword()
    addPasswordField.stringValue = currentGeneratedPassword
  }

  @objc func handleSaveAddEntry() {
    let seg = addTypeControl.selectedSegment
    let recordType = seg == 0 ? "login" : (seg == 1 ? "card" : "secure_note")
    let title = addTitleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let username = addUsernameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let password = addPasswordField.stringValue
    let url = addUrlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

    if title.isEmpty && username.isEmpty && password.isEmpty && url.isEmpty {
      addStatusLabel.stringValue = "Enter a title or credential first."
      return
    }

    addSaveButton.isEnabled = false
    addStatusLabel.textColor = MenuBarPalette.secondaryText
    addStatusLabel.stringValue = "Saving…"

    let payload: [String: Any] = [
      "recordType": recordType,
      "title": title,
      "username": username,
      "password": password,
      "url": url,
      "notes": recordType == "secure_note" ? password : ""
    ]

    MacOSAutofillHandler.shared.createRecordFromMenuBar(payload) { [weak self] ok, err in
      DispatchQueue.main.async {
        guard let self = self else { return }
        self.addSaveButton.isEnabled = true
        if ok {
          self.isAddMode = false
          self.addStatusLabel.stringValue = ""
          self.reloadState()
          self.showFeedback("✓ Saved to vault")
        } else {
          self.addStatusLabel.textColor = MenuBarPalette.errorText
          self.addStatusLabel.stringValue = err ?? "Failed to save entry"
        }
      }
    }
  }
}
