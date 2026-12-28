import FlutterMacOS
import Foundation

// Settings › Developer's one-switch setups: each adds a marked block to one
// file in the home folder and removes exactly that block again (when
// switched off and at uninstall). The sandbox grants those files and their
// one-time `.nexxpass-backup` copies, never their folders, so files are
// written in place and a missing folder is reported, not made. A file that
// is a symbolic link, not UTF-8, or whose block was changed by hand is left
// alone. See `docs/ssh-agent.md`.

/// A block of lines between two markers: text only, no file access.
struct MarkedBlock {
  let begin: String
  let end: String
  /// The lines between the markers, exactly as written.
  let body: [String]

  static let notice = "Added by NexxPass (Settings > Developer); turning it off there removes it."

  var lines: [String] { [begin] + body + [end] }

  struct Scan: Equatable {
    /// The block is there once, exactly as written.
    var ours = false
    /// A marker without its pair, two blocks, or a block changed by hand:
    /// never edited.
    var damaged = false
    /// The file's own lines, outside any block.
    var outside: [String] = []
  }

  func scan(_ text: String) -> Scan {
    var s = Scan()
    var inside: [String]?
    var blocks = 0
    for raw in text.components(separatedBy: "\n") {
      let line = raw.trimmingCharacters(in: .whitespaces)
      if line == begin {
        if inside != nil { s.damaged = true }
        inside = []
        continue
      }
      if line == end {
        if let body = inside {
          blocks += 1
          if body != self.body { s.damaged = true }
        } else {
          s.damaged = true
        }
        inside = nil
        continue
      }
      if inside != nil { inside!.append(raw) } else { s.outside.append(raw) }
    }
    if inside != nil || blocks > 1 { s.damaged = true }
    s.ours = !s.damaged && blocks == 1
    return s
  }

  /// [text] with the block at the end, after a blank line.
  func adding(to text: String) -> String {
    var out = text
    if !out.isEmpty && !out.hasSuffix("\n") { out += "\n" }
    if !out.isEmpty { out += "\n" }
    return out + lines.joined(separator: "\n") + "\n"
  }

  /// [text] without the block and the blank line [adding] put before it,
  /// or nil when there is no untouched block to remove.
  func removing(from text: String) -> String? {
    guard scan(text).ours else { return nil }
    var kept: [String] = []
    var inside = false
    for raw in text.components(separatedBy: "\n") {
      let line = raw.trimmingCharacters(in: .whitespaces)
      if line == begin {
        inside = true
        if kept.last == "" { kept.removeLast() }
        continue
      }
      if inside {
        if line == end { inside = false }
        continue
      }
      kept.append(raw)
    }
    return kept.joined(separator: "\n")
  }

  /// A config line's value for [keyword] (case-insensitive, then spaces or
  /// `=`), or nil for comments and other lines.
  static func value(of keyword: String, in line: String) -> String? {
    let t = line.trimmingCharacters(in: .whitespaces)
    guard !t.hasPrefix("#"), !t.hasPrefix(";"), t.lowercased().hasPrefix(keyword.lowercased()) else {
      return nil
    }
    let rest = t.dropFirst(keyword.count)
    guard let first = rest.first, first == " " || first == "\t" || first == "=" else { return nil }
    return String(rest.drop { $0 == " " || $0 == "\t" || $0 == "=" })
  }
}

/// One file in the home folder that holds a [MarkedBlock].
struct MarkedFile {
  let path: String
  let block: MarkedBlock
  /// Permissions for a file NexxPass creates.
  let newFileMode: Int

  var folder: String { (path as NSString).deletingLastPathComponent }
  var backupPath: String { path + ".nexxpass-backup" }

  /// `~/…`, for the settings pane.
  var shownPath: String {
    let home = MacOSSocketAgent.realHome
    return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
  }

  /// The file's text: "" when there is no file, nil when it cannot be read.
  func read() -> String? {
    let fm = FileManager.default
    guard fm.fileExists(atPath: path) else { return "" }
    guard let data = fm.contents(atPath: path) else { return nil }
    return String(data: data, encoding: .utf8)
  }

  /// `state` (on, off, linked, damaged, unreadable, noFolder), `file` and
  /// `lines`,
  /// with the scan when the file could be read.
  func status() -> ([String: Any], MarkedBlock.Scan?) {
    let fm = FileManager.default
    // What the block adds, without its notice, for the pane's ⓘ.
    var result: [String: Any] = [
      "file": shownPath,
      "lines": block.body.filter { !$0.hasPrefix("#") }.joined(separator: "\n"),
    ]
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: folder, isDirectory: &isDir), isDir.boolValue else {
      result["state"] = "noFolder"
      return (result, nil)
    }
    if let type = (try? fm.attributesOfItem(atPath: path))?[.type] as? FileAttributeType,
       type == .typeSymbolicLink {
      result["state"] = "linked"
      return (result, nil)
    }
    guard let text = read() else {
      result["state"] = "unreadable"
      return (result, nil)
    }
    let scan = block.scan(text)
    result["state"] = scan.damaged ? "damaged" : scan.ours ? "on" : "off"
    return (result, scan)
  }

  /// In place (the sandbox cannot make a temporary file beside it), after
  /// copying the user's file to [backupPath] once.
  private func write(_ text: String) throws {
    let fm = FileManager.default
    let existed = fm.fileExists(atPath: path)
    if existed && !fm.fileExists(atPath: backupPath) {
      try fm.copyItem(atPath: path, toPath: backupPath)
    }
    try Data(text.utf8).write(to: URL(fileURLWithPath: path))
    if !existed {
      try fm.setAttributes([.posixPermissions: newFileMode], ofItemAtPath: path)
    }
  }

  /// Adds the block when [status] is off; nil on success or when nothing
  /// was to be done, else why the write failed.
  func add() -> String? { change(from: "off") { block.adding(to: $0) } }

  /// Removes the block when [status] is on.
  func remove() -> String? { change(from: "on") { block.removing(from: $0) } }

  private func change(from state: String, _ edit: (String) -> String?) -> String? {
    guard status().0["state"] as? String == state, let text = read(), let next = edit(text) else {
      return nil
    }
    do {
      try write(next)
      return nil
    } catch {
      NSLog("[NexxPass setup] writing %@ failed: %@", path, error.localizedDescription)
      return error.localizedDescription
    }
  }
}

/// `~/.ssh/config` sends ssh, git and scp to the agent.
enum MacOSSshConfig {
  static let file = MarkedFile(
    path: MacOSSocketAgent.realHome + "/.ssh/config",
    block: MarkedBlock(
      begin: "# >>> NexxPass SSH agent >>>",
      end: "# <<< NexxPass SSH agent <<<",
      body: ["# " + MarkedBlock.notice, "Host *", "  IdentityAgent \"~/.nxp-ssh.sock\""]
    ),
    newFileMode: 0o600
  )

  /// Adds `manual` (the user points IdentityAgent at NexxPass themselves)
  /// and `otherAgent` (another IdentityAgent outside the block).
  static func status() -> [String: Any] {
    var (result, scan) = file.status()
    var manual = false
    var other = false
    for line in scan?.outside ?? [] {
      guard let value = MarkedBlock.value(of: "IdentityAgent", in: line) else { continue }
      if value.contains(".nxp-ssh.sock") { manual = true } else { other = true }
    }
    result["otherAgent"] = other
    if manual && result["state"] as? String == "off" { result["state"] = "manual" }
    return result
  }

  /// Only from off: a hand-made setup (manual) is left as it is.
  static func enable() -> [String: Any] {
    guard status()["state"] as? String == "off" else { return status() }
    return finish(file.add())
  }

  static func disable() -> [String: Any] { finish(file.remove()) }

  private static func finish(_ error: String?) -> [String: Any] {
    var result = status()
    if let error { result["error"] = error }
    return result
  }
}

/// The login shell's startup file puts `~/.local/bin` (where `nxp` is) on
/// the PATH and, while NexxPass's agent socket is there, sets
/// `SSH_AUTH_SOCK`, which `ssh-add` and Git commit signing (`ssh-keygen`)
/// read instead of `~/.ssh/config`.
enum MacOSShellSetup {
  static let begin = "# >>> NexxPass >>>"
  static let end = "# <<< NexxPass <<<"

  static let posixBody = [
    "# " + MarkedBlock.notice,
    "case \":$PATH:\" in *\":$HOME/.local/bin:\"*) ;; *) export PATH=\"$HOME/.local/bin:$PATH\" ;; esac",
    "if [ -S \"$HOME/.nxp-ssh.sock\" ]; then export SSH_AUTH_SOCK=\"$HOME/.nxp-ssh.sock\"; fi",
  ]
  static let fishBody = [
    "# " + MarkedBlock.notice,
    "contains -- $HOME/.local/bin $PATH; or set -gx PATH $HOME/.local/bin $PATH",
    "test -S $HOME/.nxp-ssh.sock; and set -gx SSH_AUTH_SOCK $HOME/.nxp-ssh.sock",
  ]

  /// The account's login shell (`/bin/zsh`), as Terminal starts it.
  static var loginShell: String {
    if let pw = getpwuid(getuid()), let shell = pw.pointee.pw_shell {
      return String(cString: shell)
    }
    return ProcessInfo.processInfo.environment["SHELL"] ?? ""
  }

  /// The file Terminal's shell reads at start, or nil for a shell NexxPass
  /// does not set up. A login bash reads the first of `.bash_profile`,
  /// `.bash_login` and `.profile`, so making a new `.bash_profile` would
  /// hide an existing `.profile`.
  static func file(for shell: String) -> MarkedFile? {
    let home = MacOSSocketAgent.realHome
    let name = (shell as NSString).lastPathComponent
    switch name {
    case "zsh":
      return MarkedFile(path: home + "/.zshrc", block: block(posixBody), newFileMode: 0o644)
    case "bash":
      let fm = FileManager.default
      let path = ["/.bash_profile", "/.bash_login", "/.profile"]
        .map { home + $0 }
        .first { fm.fileExists(atPath: $0) } ?? home + "/.bash_profile"
      return MarkedFile(path: path, block: block(posixBody), newFileMode: 0o644)
    case "fish":
      return MarkedFile(
        path: home + "/.config/fish/config.fish", block: block(fishBody), newFileMode: 0o644)
    default:
      return nil
    }
  }

  private static func block(_ body: [String]) -> MarkedBlock {
    MarkedBlock(begin: begin, end: end, body: body)
  }

  /// `state` (also `unsupported` for another shell) and `shell` (its name).
  static func status() -> [String: Any] {
    let shell = loginShell
    let name = (shell as NSString).lastPathComponent
    guard let file = file(for: shell) else {
      return ["state": "unsupported", "shell": name]
    }
    var result = file.status().0
    result["shell"] = name
    return result
  }

  static func enable() -> [String: Any] { finish(file(for: loginShell)?.add()) }
  static func disable() -> [String: Any] { finish(file(for: loginShell)?.remove()) }

  /// At uninstall: every shell's block, in case the login shell changed.
  static func removeAll() {
    for shell in ["zsh", "bash", "fish"] { _ = file(for: shell)?.remove() }
  }

  private static func finish(_ error: String?) -> [String: Any] {
    var result = status()
    if let error { result["error"] = error }
    return result
  }
}

/// Git signs commits and tags with an SSH key from NexxPass. Its settings
/// live in a file NexxPass owns; `~/.gitconfig` only includes it, so a
/// later `git config --global` never writes inside NexxPass's lines.
enum MacOSGitSigning {
  static let settingsPath =
    MacOSSocketAgent.realHome + "/Library/Application Support/com.nexxserve.nexxpass/git-signing.gitconfig"

  static let file = MarkedFile(
    path: MacOSSocketAgent.realHome + "/.gitconfig",
    block: MarkedBlock(
      begin: "# >>> NexxPass Git signing >>>",
      end: "# <<< NexxPass Git signing <<<",
      body: [
        "# " + MarkedBlock.notice,
        "[include]",
        "\tpath = \"~/Library/Application Support/com.nexxserve.nexxpass/git-signing.gitconfig\"",
      ]
    ),
    newFileMode: 0o644
  )

  /// An OpenSSH public key on one line, or nil.
  static func validKey(_ key: String) -> String? {
    let k = key.trimmingCharacters(in: .whitespaces)
    let types = ["ssh-ed25519 ", "ecdsa-sha2-nistp256 ", "ecdsa-sha2-nistp384 ", "ecdsa-sha2-nistp521 "]
    guard types.contains(where: k.hasPrefix), !k.contains("\n"), !k.contains("\r") else { return nil }
    return k
  }

  /// The included file: the key quoted for git (`\` and `"` escaped).
  static func settings(for key: String) -> String {
    let quoted = key.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
    return """
      # Written by NexxPass (Settings > Developer > Sign Git commits).
      [gpg]
      \tformat = ssh
      [user]
      \tsigningkey = "key::\(quoted)"
      [commit]
      \tgpgsign = true
      [tag]
      \tgpgsign = true

      """
  }

  /// The public key in NexxPass's settings file, or "".
  static func currentKey() -> String {
    guard let text = try? String(contentsOfFile: settingsPath, encoding: .utf8) else { return "" }
    for line in text.components(separatedBy: "\n") {
      guard var v = MarkedBlock.value(of: "signingkey", in: line) else { continue }
      if v.hasPrefix("\"") && v.hasSuffix("\"") && v.count >= 2 { v = String(v.dropFirst().dropLast()) }
      v = v.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
      return v.hasPrefix("key::") ? String(v.dropFirst(5)) : v
    }
    return ""
  }

  /// Adds `key` (the public key it signs with) and `ownSigning` (the
  /// user's own signing settings, which NexxPass's later include overrides).
  static func status() -> [String: Any] {
    var (result, scan) = file.status()
    result["key"] = result["state"] as? String == "on" ? currentKey() : ""
    result["ownSigning"] = (scan?.outside ?? []).contains {
      MarkedBlock.value(of: "signingkey", in: $0) != nil || MarkedBlock.value(of: "gpgsign", in: $0) != nil
    }
    return result
  }

  /// Writes the settings for [publicKey] (also to switch keys while on),
  /// then includes them from `~/.gitconfig`.
  static func enable(publicKey: String) -> [String: Any] {
    guard let key = validKey(publicKey) else {
      var result = status()
      result["error"] = "Not an Ed25519 or ECDSA public key"
      return result
    }
    let state = status()["state"] as? String
    guard state == "off" || state == "on" else { return status() }
    do {
      let fm = FileManager.default
      let dir = (settingsPath as NSString).deletingLastPathComponent
      try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
      try Data(settings(for: key).utf8).write(to: URL(fileURLWithPath: settingsPath))
    } catch {
      var result = status()
      result["error"] = error.localizedDescription
      return result
    }
    let error = file.add()
    var result = status()
    if let error { result["error"] = error }
    return result
  }

  static func disable() -> [String: Any] {
    let error = file.remove()
    if status()["state"] as? String == "off" {
      try? FileManager.default.removeItem(atPath: settingsPath)
    }
    var result = status()
    if let error { result["error"] = error }
    return result
  }
}

/// The `com.nexxserve.nexxpass/dev_setup` channel: `status`, `enable` and
/// `disable`, each with `item` (ssh, shell or git; git's enable also takes
/// `publicKey`).
enum MacOSDeveloperSetup {
  static let channelName = "com.nexxserve.nexxpass/dev_setup"

  static func handle(_ method: String, _ args: [String: Any]) -> [String: Any]? {
    switch (args["item"] as? String, method) {
    case ("ssh", "status"): return MacOSSshConfig.status()
    case ("ssh", "enable"): return MacOSSshConfig.enable()
    case ("ssh", "disable"): return MacOSSshConfig.disable()
    case ("shell", "status"): return MacOSShellSetup.status()
    case ("shell", "enable"): return MacOSShellSetup.enable()
    case ("shell", "disable"): return MacOSShellSetup.disable()
    case ("git", "status"): return MacOSGitSigning.status()
    case ("git", "enable"): return MacOSGitSigning.enable(publicKey: args["publicKey"] as? String ?? "")
    case ("git", "disable"): return MacOSGitSigning.disable()
    default: return nil
    }
  }

  /// At uninstall: every block NexxPass added, so nothing points at an app
  /// that is gone; the user's own lines stay.
  static func removeAll() {
    _ = MacOSSshConfig.disable()
    MacOSShellSetup.removeAll()
    _ = MacOSGitSigning.disable()
  }

  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      let args = call.arguments as? [String: Any] ?? [:]
      if let answer = handle(call.method, args) {
        result(answer)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
