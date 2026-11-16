import Cocoa
import FlutterMacOS

/// Platform channel handler for browser extension management
class BrowserExtensionPlatformChannel {
  static func setup(controller: FlutterViewController) {
    let channel = FlutterMethodChannel(
      name: "com.nexxserve.nexxpass/platform",
      binaryMessenger: controller.engine.binaryMessenger
    )

    channel.setMethodCallHandler { (call: FlutterMethodCall, result: @escaping FlutterResult) in
      if !handle(call: call, result: result) {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// Handles browser-extension platform channel methods; returns true if handled.
  @discardableResult
  static func handle(call: FlutterMethodCall, result: @escaping FlutterResult) -> Bool {
    switch call.method {
    case "checkNativeMessagingHost":
      result(BrowserExtensionManager.shared.checkNativeMessagingHostStatus())
      return true

    case "registerNativeHost":
      BrowserExtensionManager.shared.registerNativeHost()
      result(BrowserExtensionManager.shared.checkNativeMessagingHostStatus())
      return true

    case "getManifestInstallCommand":
      result(BrowserExtensionManager.shared.getManifestInstallCommand())
      return true

    case "getExtensionConfig":
      result(BrowserExtensionManager.shared.getExtensionConfig())
      return true

    case "setExtensionId":
      if let args = call.arguments as? [String: Any],
         let browser = args["browser"] as? String,
         let extensionId = args["extensionId"] as? String {
        BrowserExtensionManager.shared.setExtensionId(browser: browser, extensionId: extensionId)
        result(BrowserExtensionManager.shared.getExtensionConfig())
      } else {
        result(FlutterError(
          code: "INVALID_ARGUMENT",
          message: "Missing or invalid 'browser'/'extensionId' argument",
          details: nil
        ))
      }
      return true

    case "getConnectedBrowsers":
      result(BrowserExtensionManager.shared.getConnectedBrowsers())
      return true

    case "setBrowserExtensionEnabled":
      if let args = call.arguments as? [String: Any],
         let enabled = args["enabled"] as? Bool {
        BrowserExtensionManager.shared.setBrowserExtensionEnabled(enabled)
        result(nil)
      } else {
        result(FlutterError(
          code: "INVALID_ARGUMENT",
          message: "Missing or invalid 'enabled' argument",
          details: nil
        ))
      }
      return true

    case "getAllowAllBrowsers":
      result(BrowserExtensionManager.shared.getAllowAllBrowsers())
      return true

    case "setAllowAllBrowsers":
      if let args = call.arguments as? [String: Any],
         let allowAll = args["allowAll"] as? Bool {
        BrowserExtensionManager.shared.setAllowAllBrowsers(allowAll)
        result(nil)
      } else {
        result(FlutterError(
          code: "INVALID_ARGUMENT",
          message: "Missing or invalid 'allowAll' argument",
          details: nil
        ))
      }
      return true

    case "setBrowserAllowed":
      if let args = call.arguments as? [String: Any],
         let browser = args["browser"] as? String,
         let allowed = args["allowed"] as? Bool {
        BrowserExtensionManager.shared.setBrowserAllowed(browser: browser, allowed: allowed)
        result(nil)
      } else {
        result(FlutterError(
          code: "INVALID_ARGUMENT",
          message: "Missing or invalid 'browser'/'allowed' argument",
          details: nil
        ))
      }
      return true

    case "revokeBrowserAccess":
      if let args = call.arguments as? [String: Any],
         let extensionId = args["extensionId"] as? String {
        let browser = args["browser"] as? String
        BrowserExtensionManager.shared.revokeBrowserAccess(extensionId: extensionId, browser: browser)
        result(nil)
      } else {
        result(FlutterError(
          code: "INVALID_ARGUMENT",
          message: "Missing or invalid 'extensionId' argument",
          details: nil
        ))
      }
      return true

    default:
      return false
    }
  }
}
