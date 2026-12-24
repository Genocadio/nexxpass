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

// Unlocking from the menu bar: password or Touch ID.

extension MacOSQuickAccessViewController {
  func focusPasswordField() {
    DispatchQueue.main.async { [weak self] in
      guard let self = self, self.isViewLoaded, !self.lockedContainer.isHidden else { return }
      self.view.window?.makeFirstResponder(self.passwordField)
    }
  }

  @objc func handleMenuBarPasswordUnlock() {
    let pw = passwordField.stringValue
    guard !pw.isEmpty else {
      lockedStatusLabel.stringValue = "Enter your master password."
      return
    }
    let wasMainWindowVisible = MainFlutterWindow.shared?.isVisible ?? false
    setMenuBarUnlockBusy(true, message: "Unlocking…")
    MacOSPlatformChannelHandler.shared.requestMenuBarUnlock(mode: "password", password: pw) { [weak self] unlocked, error in
      DispatchQueue.main.async {
        if !wasMainWindowVisible, MainFlutterWindow.shared?.isVisible == true {
          MainFlutterWindow.shared?.orderOut(nil)
        }
        guard let self = self else { return }
        self.setMenuBarUnlockBusy(false, message: nil)
        if unlocked {
          self.passwordField.stringValue = ""
          self.lockedStatusLabel.stringValue = ""
          MacOSMenuBarAgent.shared.setVaultUnlocked(true)
        } else {
          self.lockedStatusLabel.stringValue = error ?? "Incorrect master password."
        }
      }
    }
  }

  @objc func handleMenuBarBiometricUnlock() {
    let wasMainWindowVisible = MainFlutterWindow.shared?.isVisible ?? false
    MacOSMenuBarAgent.shared.setBiometricUnlockInProgress(true)
    setMenuBarUnlockBusy(true, message: "Waiting for Touch ID…")
    MacOSPlatformChannelHandler.shared.requestMenuBarUnlock(mode: "biometric") { [weak self] unlocked, error in
      DispatchQueue.main.async {
        MacOSMenuBarAgent.shared.setBiometricUnlockInProgress(false)
        if !wasMainWindowVisible, MainFlutterWindow.shared?.isVisible == true {
          MainFlutterWindow.shared?.orderOut(nil)
        }
        guard let self = self else { return }
        self.setMenuBarUnlockBusy(false, message: nil)
        if unlocked {
          self.passwordField.stringValue = ""
          self.lockedStatusLabel.stringValue = ""
          MacOSMenuBarAgent.shared.setVaultUnlocked(true)
        } else {
          self.lockedStatusLabel.stringValue = error ?? "Touch ID unlock failed."
        }
      }
    }
  }

  func updateMenuBarUnlockActionButton() {
    let hasText = !passwordField.stringValue.isEmpty
    let useBiometric = !hasText && MacOSBiometricHandler.shared.canUseTouchID
    let accentBlue = NSColor(srgbRed: 0.04, green: 0.39, blue: 0.84, alpha: 1.0)
    if useBiometric {
      unlockActionButton.normalBackgroundColor = accentBlue
      unlockActionButton.hoverBackgroundColor = accentBlue.withAlphaComponent(0.88)
      unlockActionButton.iconTintColor = .white
      unlockActionButton.setSymbol("touchid", fallback: "ID", pointSize: 15, toolTip: "Unlock with Touch ID")
    } else {
      unlockActionButton.normalBackgroundColor = accentBlue
      unlockActionButton.hoverBackgroundColor = accentBlue.withAlphaComponent(0.88)
      unlockActionButton.iconTintColor = .white
      unlockActionButton.setSymbol("arrow.right", fallback: "→", pointSize: 14, toolTip: "Unlock")
    }
  }

  @objc func handleMenuBarUnlockAction() {
    if passwordField.stringValue.isEmpty && MacOSBiometricHandler.shared.canUseTouchID {
      handleMenuBarBiometricUnlock()
    } else {
      handleMenuBarPasswordUnlock()
    }
  }

  func setMenuBarUnlockBusy(_ busy: Bool, message: String?) {
    passwordField.isEnabled = !busy
    unlockActionButton.isEnabled = !busy
    if let message = message {
      lockedStatusLabel.textColor = .secondaryLabelColor
      lockedStatusLabel.stringValue = message
    } else {
      lockedStatusLabel.textColor = .systemRed
    }
  }

  @objc func handleOpenMainApp() {
    MacOSMenuBarAgent.shared.closePopover()
    MainFlutterWindow.shared?.showAndActivate()
  }

  @objc func handleLockVault() {
    MainFlutterWindow.shared?.dispatchMenuCommand("lock_vault")
    MacOSMenuBarAgent.shared.setVaultUnlocked(false)
  }
}
