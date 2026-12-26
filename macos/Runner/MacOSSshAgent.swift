import Foundation

/// The SSH agent socket (`~/.nxp-ssh.sock`) for Terminal, `ssh`, `git`,
/// `scp` and anything else that speaks the OpenSSH agent protocol. Dart
/// (`lib/features/ssh_agent/`) parses each message and signs through Rust;
/// the private keys never reach Swift. See `docs/ssh-agent.md`.
enum MacOSSshAgent {
  static let shared = MacOSSocketAgent(
    config: .init(
      tag: "ssh agent",
      channelName: "com.nexxserve.nexxpass/ssh_agent",
      linkName: ".nxp-ssh.sock",
      // OpenSSH's own limit for one agent message.
      maxMessage: 256 * 1024,
      // `SSH_AGENT_FAILURE`.
      failureReply: Data([5]),
      defaultReason: "use an SSH key"
    )
  )
}
