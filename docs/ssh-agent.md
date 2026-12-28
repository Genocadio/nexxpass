# SSH agent (macOS)

NexxPass on macOS can act as an OpenSSH agent, so `ssh`, `git`, `scp`,
`rsync`, `ssh-add` and anything else that speaks the agent protocol can use
the SSH Key items in the vault: from Terminal, iTerm, VS Code's terminal, or
an SSH session that forwards the agent. It is off until the user turns it on
in **Settings › Developer** (with the `nxp` command line).

## Using it

Settings › Developer sets each of these up with one switch
(`macos/Runner/MacOSDeveloperSetup.swift`). Each switch adds a marked block
to the end of one file, and turning it off, or *Uninstall / Clean Up
Integrations…*, removes exactly that block:

| Switch | File | What the block does |
|---|---|---|
| *Use with ssh and git* (SSH Agent) | `~/.ssh/config` | `Host *` / `IdentityAgent "~/.nxp-ssh.sock"` |
| *Use in Terminal* (Command Line) | `~/.zshrc`; for bash the first of `~/.bash_profile`, `~/.bash_login` and `~/.profile` that exists; `~/.config/fish/config.fish` | puts `~/.local/bin` on the PATH once, and sets `SSH_AUTH_SOCK` only while `~/.nxp-ssh.sock` is a live socket |
| *Sign Git commits* (SSH Agent) | `~/.gitconfig` | `[include]`s `~/Library/Application Support/com.nexxserve.nexxpass/git-signing.gitconfig`, which NexxPass writes: `gpg.format ssh`, `user.signingkey "key::…"`, `commit.gpgsign` and `tag.gpgsign` |

- Blocks go at the end of the file. In `~/.ssh/config` the user's own
  earlier lines still win for the hosts they name. In `~/.gitconfig` the
  include wins over the user's own signing lines, and the pane says so.
- Git's settings stay in an included file, so a later `git config --global`
  never writes inside NexxPass's block: git adds keys to the user's own
  sections.
- Git signs through `ssh-keygen`, which finds the agent through
  `SSH_AUTH_SOCK` and does not read `~/.ssh/config`. So Git signing relies on
  *Use in Terminal*, and the pane says so.
- The login shell comes from the account (`getpwuid`). Other shells get the
  lines to copy by hand.
- The first change to a file copies it once to `<file>.nexxpass-backup`.
- The sandbox grants exactly these files and their backups, not their
  folders (`~/.ssh` holds the keys). So files are written in place, and a
  missing folder is reported, not created.
- A block is removed only when it is exactly what NexxPass wrote. A file
  that is a symbolic link (a dotfiles repository), is not UTF-8, or has a
  block that was changed by hand is never edited. A `~/.ssh/config` that
  already points at NexxPass by hand shows as on and is left alone.

When a switch cannot do it, the pane opens *Set up by hand* with the same
lines to copy:

```sh
# This shell (add to ~/.zshrc to keep it)
export SSH_AUTH_SOCK=~/.nxp-ssh.sock

# Or only for ssh and git, in ~/.ssh/config
Host *
  IdentityAgent "~/.nxp-ssh.sock"
```

`ssh-add -L` lists the keys NexxPass offers. Signing Git commits and tags
uses the same agent:

```sh
git config --global gpg.format ssh
git config --global user.signingkey "key::ssh-ed25519 AAAA… comment"
git config --global commit.gpgsign true
```

The settings pane shows these lines with the user's own path and public key,
ready to copy.

## Keys

- **Supported:** Ed25519 and ECDSA (P-256, P-384, P-521) private keys in
  OpenSSH format,
  plain or passphrase-protected (the passphrase is read from the item's
  passphrase field).
- **Not supported:** RSA. The `rsa` crate has an open timing side-channel
  advisory (RUSTSEC-2023-0071), so it is not a dependency. RSA items are
  listed with the reason and are not offered.
- Each usable key can be hidden from the agent in the settings pane: servers
  allow only a few authentication attempts, so offering many keys can lock
  out a login.

## Flow

```
ssh / git ──► ~/.nxp-ssh.sock ─symlink─► <container home>/.nxp-ssh.sock
                                             │  MacOSSshAgent.swift
                                             │  (frames, peer, Touch ID)
                                             ▼
                              SshAgentService (Dart: policy, approvals)
                                             │
                                             ▼
                           rust/src/api/ssh_agent.rs → vault/ssh_agent.rs
                           (parse, list public keys, sign)
```

- `rust/src/vault/ssh_agent.rs`: the agent protocol (draft-miller-ssh-agent),
  what a sign request is for (SSH login, `SSHSIG` with its namespace), the
  `session-bind@openssh.com` check, key loading and signing.
- `rust/src/api/ssh_agent.rs`: the bridge surface. It lists SSH key records
  (public halves only) and signs with the record a request names. It checks
  that the record is a live SSH key whose public key is the one requested.
- `lib/features/ssh_agent/ssh_agent_service.dart`: decides what to answer
  and when to ask the user.
- `lib/features/ssh_agent/ssh_agent_settings_screen.dart`: the settings
  pane.
- `macos/Runner/MacOSSshAgent.swift`: the agent's settings for
  `macos/Runner/MacOSSocketAgent.swift`, which owns the socket, the symlink,
  the peer lookup and the Touch ID / password prompt (shared with the `nxp`
  command's socket, `docs/cli-env.md`).

## Security properties

- **Private keys stay in Rust.** They are decrypted, parsed, used and dropped
  inside one call; `ssh_key::PrivateKey` zeroizes on drop. Swift and Dart
  only see public key blobs and signatures.
- **Same user only.** The socket is mode `0600`, and every connection is
  checked with `getpeereid`: a process of another user is dropped.
- **Every signature is approved.** Each signature needs Touch ID or the login
  password (`LAContext`, `.deviceOwnerAuthentication`). The prompt names:
  - the program and its parent (`ssh (from git)`);
  - the key;
  - what is being signed: a login as a user on a host, identified by its
    host key fingerprint; a Git commit or tag; or other data.
- **Approvals are short-lived.** An approval can be remembered for a key,
  program and purpose together: never, for 5 minutes (the default), or until
  the vault locks. Locking always clears them. Approvals are never remembered
  on a forwarded connection.
- **Session binding.** OpenSSH 8.9+ sends `session-bind@openssh.com`,
  signed by the server's host key.
  - **Ed25519 and ECDSA host keys:** the agent verifies the signature. A
    binding that does not verify taints its connection, and nothing more is
    signed on it.
  - **Other host key types (RSA, common on older servers and bastions):** the
    agent can't verify them. It declines the binding with
    `SSH_AGENT_FAILURE` but does **not** taint the connection, so an Ed25519
    login to an RSA-keyed server still works. The binding's session ID and
    forwarding flag come from the local `ssh` client, so they still count.
    The prompt then names no host.
  - On a bound connection, a login is signed only for a session bound on it.
    One socket can carry several (ControlMaster, chained forwarding).
- **Forwarded agents sign logins only.** A Git `SSHSIG` or any other
  signature request over a forwarded connection is refused without a prompt.
  A compromised remote host must not be able to sign commits with your keys.
- **At most 64 connections at once.** More are closed as they arrive, so a
  runaway script cannot use up threads or file descriptors.
- **Read-only.** Requests to add, remove or lock keys, and unknown
  extensions, are refused. Keys come from the vault only.
- **Fails closed.** These all answer `SSH_AGENT_FAILURE`:
  - a locked vault, an unknown or hidden key, or a refused prompt;
  - a malformed or oversized message (over 256 KiB);
  - no reply within 2 minutes;
  - any error.

  The one exception is a key list asked for while the vault is locked: that
  gets an empty list, so `ssh` moves on to its other methods.

## Sandbox

The app is sandboxed, so the socket is bound in its container home. This is
the same place the browser host's `.nxp.sock` uses. The app then points
`~/.nxp-ssh.sock` at it with a symlink, which a home-relative file exception
for that single path allows (`Release.entitlements`, `DebugProfile.entitlements`).

The app never replaces a file at that path unless it is a symlink. If
another file is in the way, the settings pane says so and shows the full
socket path to use instead. Turning the agent off, or quitting NexxPass,
removes both the socket and the link. After a crash or force-quit, the next
launch with the agent off removes them. Neither is removed while something
still answers on the socket, since a second NexxPass instance shares the
same container path.

The agent is available while NexxPass runs, in the menu bar included. With
the vault locked it offers no keys.

## Tests

- **`rust/src/tests/ssh_agent_tests.rs`:**
  - wire parsing, including truncated, oversized and trailing data;
  - sign purposes and session-bind verification (verified, unsupported RSA
    host key, invalid);
  - signing with keys made by `ssh-keygen` (fixtures in
    `rust/src/tests/fixtures/ssh/`);
  - the vault-backed list and sign, including the fail-closed cases;
  - an end-to-end run where real `ssh-add -L` and `ssh-keygen -Y sign` /
    `-Y verify` (what Git signing runs) talk to the agent over a Unix socket.
    It is skipped when OpenSSH is not installed.
- **`test/features/ssh_agent/ssh_agent_service_test.dart`:** which keys are
  offered, the approval rules and windows, refusals, session binding (RSA
  host keys, multiplexed sockets), forwarding (logins only), and prompts running one at a time.
- **`test/ui/contrast_audit_test.dart`:** the settings pane.
