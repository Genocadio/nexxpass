import FlutterMacOS
import Foundation

/// The `nxp` command's socket (`~/.nxp-cli.sock`): JSON requests for
/// Environment records. Dart (`lib/features/cli_agent/`) answers them and
/// asks before any value leaves the vault. See `docs/cli-env.md`.
enum MacOSCliAgent {
  static let shared = MacOSSocketAgent(
    config: .init(
      tag: "cli agent",
      channelName: "com.nexxserve.nexxpass/cli_agent",
      linkName: ".nxp-cli.sock",
      maxMessage: 1024 * 1024,
      failureReply: Data(#"{"ok":false,"error":"NexxPass could not answer"}"#.utf8),
      defaultReason: "give environment variables to a command"
    )
  )
}

/// Installs the bundled `nxp` into the PATH as `~/.local/bin/nxp`, a link
/// into this app (`Contents/MacOS/nxp`). The sandbox grants exactly that
/// one file, so the folder must already exist; the app never writes
/// anywhere else in `~/.local/bin` and never replaces a file or a link it
/// did not make (one that does not end in `NexxPass.app/Contents/MacOS/nxp`).
enum MacOSNxpInstaller {
  static let channelName = "com.nexxserve.nexxpass/nxp_install"

  static var bundledNxp: String { Bundle.main.bundlePath + "/Contents/MacOS/nxp" }
  static var binDir: String { MacOSSocketAgent.realHome + "/.local/bin" }
  static var linkPath: String { binDir + "/nxp" }

  /// macOS runs a downloaded app from a random read-only copy until it is
  /// moved: a link into that copy would break, so installing waits.
  static var isTranslocated: Bool { Bundle.main.bundlePath.contains("/AppTranslocation/") }

  /// Where a link points, or nil when [path] is not a symbolic link.
  private static func linkTarget(_ path: String) -> String? {
    let fm = FileManager.default
    guard let type = (try? fm.attributesOfItem(atPath: path))?[.type] as? FileAttributeType,
          type == .typeSymbolicLink
    else { return nil }
    return try? fm.destinationOfSymbolicLink(atPath: path)
  }

  /// A link NexxPass made, to this copy of the app or to another one.
  private static func isOurs(_ target: String) -> Bool {
    target.hasSuffix("NexxPass.app/Contents/MacOS/nxp")
  }

  /// `state`: installed (links to this app), stale (links to another copy
  /// of NexxPass), foreign (a file or link NexxPass did not make), absent,
  /// noFolder (`~/.local/bin` missing), unbundled (no nxp in this build).
  static func status() -> [String: Any] {
    let fm = FileManager.default
    var state: String
    if !fm.isExecutableFile(atPath: bundledNxp) {
      state = "unbundled"
    } else if let target = linkTarget(linkPath) {
      state = target == bundledNxp ? "installed" : (isOurs(target) ? "stale" : "foreign")
    } else if fm.fileExists(atPath: linkPath) {
      state = "foreign"
    } else {
      var isDir: ObjCBool = false
      state = fm.fileExists(atPath: binDir, isDirectory: &isDir) && isDir.boolValue
        ? "absent" : "noFolder"
    }
    return ["state": state, "translocated": isTranslocated, "path": linkPath, "nxp": bundledNxp]
  }

  /// Links `~/.local/bin/nxp` to this app's nxp when the slot is free or
  /// holds NexxPass's own link; anything else is left alone.
  static func install() -> [String: Any] {
    let current = status()
    let state = current["state"] as? String ?? ""
    guard !isTranslocated, state == "absent" || state == "stale" || state == "installed" else {
      return current
    }
    let fm = FileManager.default
    do {
      if state != "absent" { try fm.removeItem(atPath: linkPath) }
      try fm.createSymbolicLink(atPath: linkPath, withDestinationPath: bundledNxp)
    } catch {
      NSLog("[NexxPass nxp] install failed: %@", error.localizedDescription)
      var failed = status()
      failed["error"] = error.localizedDescription
      return failed
    }
    return status()
  }

  /// From Settings: removes NexxPass's own link (this copy's or an older
  /// one's); a file or link NexxPass did not make is left alone.
  static func uninstall() -> [String: Any] {
    if let target = linkTarget(linkPath), isOurs(target) {
      do {
        try FileManager.default.removeItem(atPath: linkPath)
      } catch {
        NSLog("[NexxPass nxp] uninstall failed: %@", error.localizedDescription)
        var failed = status()
        failed["error"] = error.localizedDescription
        return failed
      }
    }
    return status()
  }

  /// At uninstall: removes `~/.local/bin/nxp` only when it is a link into
  /// NexxPass.app (this copy or an older one), never a file or someone
  /// else's link.
  static func removeOwnLink() {
    if let target = linkTarget(linkPath), isOurs(target) {
      try? FileManager.default.removeItem(atPath: linkPath)
    }
  }

  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "status": result(status())
      case "install": result(install())
      case "uninstall": result(uninstall())
      default: result(FlutterMethodNotImplemented)
      }
    }
  }
}
