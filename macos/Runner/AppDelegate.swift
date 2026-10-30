import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationDidFinishLaunching(_ notification: Notification) {
    if let iconImage = NSImage(named: "AppIcon") {
      NSApplication.shared.applicationIconImage = iconImage
    }
    if let firstMenuItem = NSApplication.shared.mainMenu?.items.first {
      firstMenuItem.title = "NexxPass"
      firstMenuItem.submenu?.title = "NexxPass"
      // Also update "About <App>" and "Quit <App>" if present
      if let submenu = firstMenuItem.submenu {
        for item in submenu.items {
          if item.title.contains("APP_NAME") || item.title.contains("nexxpass") {
            item.title = item.title.replacingOccurrences(of: "APP_NAME", with: "NexxPass")
                                   .replacingOccurrences(of: "nexxpass", with: "NexxPass")
          }
        }
      }
    }
    super.applicationDidFinishLaunching(notification)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
