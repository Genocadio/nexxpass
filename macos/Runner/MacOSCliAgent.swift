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
