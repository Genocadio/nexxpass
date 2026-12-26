# macOS without an Apple Developer licence

NexxPass builds and runs on macOS with ad-hoc signing (`CODE_SIGN_IDENTITY =
"-"`). This page lists what works that way, what needs a paid Apple
Developer account, and how the build keeps the two apart. The rules for
changing any of it are in `CLAUDE.md` §5 (macOS).

## Works with ad-hoc signing

- **The app**: vault, sync, import/export, settings, sandboxed
  (`com.apple.security.app-sandbox`).
- **Menu bar quick access** and the window/background behaviour.
- **Browser extension** (Chrome, Edge, Brave, Chromium, Vivaldi, Firefox)
  through the native messaging host, including filling, saving and passkeys
  (the extension hooks WebAuthn in the page; no Apple API involved).
- **Touch ID as a confirmation** (`LAContext`), for example before revealing
  or using a secret.
- **Concealed clipboard** (`NSPasteboard` concealed/transient types,
  `.currentHostOnly`, `changeCount`-checked clearing).

## Needs a paid developer account

| Capability | Why | What happens without it |
|---|---|---|
| AutoFill & Passwords (system passwords and passkeys in Safari and apps) | `com.apple.developer.authentication-services.autofill-credential-provider` is a restricted entitlement, honoured only with an embedded provisioning profile | The extension is built, signed and registered but macOS never lists it |
| Touch ID unlock that survives restarts | The key is stored in the data-protection Keychain behind `biometryCurrentSet`, which needs a team-signed app | Release builds refuse to enable Touch ID unlock (fail closed); see below for Debug |
| Device Secret Key in the data-protection Keychain | Same team-signing requirement | The key is kept in the login keychain instead (encrypted under the Mac login password); macOS asks once for that password after each rebuild |
| Notarized distribution | Developer ID signing, hardened runtime, timestamp | Gatekeeper warns on other Macs; fine for local use |
| `com.apple.security.application-groups` on the app | Needs a team prefix | Left commented out in `macos/Runner/*.entitlements`; the app reaches the group container through a temporary-exception path instead (below) |

## What the app shows

The app checks its own signature at start (`getSigningInfo` on the
`macos_window` channel, from `FillPeer.ownTeamIdentifier()`) and offers only
what this copy can do:

- **No Team ID**: the AutoFill settings page, its sidebar entry and the
  app menu's **AutoFill & Passkeys…** are hidden. A request for that page
  opens Browsers instead.
- **No Team ID, Release build**: **Unlock with Touch ID**, **Also allow
  Apple Watch** and **Require master password** (Security) are hidden,
  unless Touch ID unlock is already on, so it can still be turned off. Debug
  builds keep them: their key store needs no team.
- **Allow insecure HTTP captures** is under Browsers on every Mac copy: it
  governs the extension's save prompts. The AutoFill page no longer shows
  **Show inline suggestions**, which the Mac never used.

Until the native answer arrives the hidden items stay hidden. Signing the
app with a team identity brings them back; nothing else changes.

## How the build is put together

### App and helpers

- `macos/Runner/Release.entitlements` and `DebugProfile.entitlements`: sandbox,
  network, user-selected files, and `temporary-exception` paths for each
  browser's `NativeMessagingHosts/` folder (where the host manifest is
  written), `~/Library/Group Containers/group.com.nexxserve.nexxpass/`,
  `~/Library/Application Support/com.nexxserve.nexxpass/` and
  `~/Library/LaunchAgents/`.
- `macos/build_native_host.sh` builds `nexxpass_native_host` (universal) into
  `Contents/MacOS/`. It carries **no entitlements**. It verifies the calling
  browser: known browsers are pinned by bundle ID and Apple Team ID; any other
  Chromium browser is shown to the user with its name, bundle ID and Team ID
  and pinned on approval (trust on first use). Messages use an ephemeral
  X25519 + AES-GCM channel. Protocol: `docs/BROWSER_EXTENSION_INTEGRATION.md`.

### Credential provider extension

`macos/build_credential_provider.sh` builds
`Contents/PlugIns/NexxPassCredentialProvider.appex` with `swiftc` (no Xcode
target):

- `-parse-as-library -application-extension -Xlinker -e -Xlinker
  _NSExtensionMain`: without the extension entry point the bundle registers
  but is never called. Run directly, a correct build says "An XPC Service
  cannot be run directly".
- Universal (`arm64 x86_64`; `NEXXPASS_APPEX_ARCHS=arm64` for a faster local
  build).
- The checked-in entitlements hold only what any signature allows (sandbox,
  App Group). The AutoFill entitlement is added only when
  `NEXXPASS_APPEX_PROFILE=/path/to.provisionprofile` is set; the profile is
  embedded at the same time. A restricted entitlement without a profile gets
  the extension killed, so it is never added otherwise.
- The script refuses an extension without `app-sandbox`: an unsandboxed
  extension silently never appears in AutoFill & Passwords.
- With a real identity it signs with `--options runtime --timestamp`
  (needed for notarization), then registers with `pluginkit` and
  `lsregister`.

### Fill socket

The app listens on a Unix socket in the App Group container; the extension
connects to it to ask for credentials. Both ends call `FillPeer.check`
(`macos/Runner/FillPeer.swift`, compiled into both targets): the peer's audit
token (`LOCAL_PEERTOKEN`), its bundle path and, when signed, its Team ID must
match. A peer that fails is refused and logged.

### Touch ID unlock

- **Release**: the unlock key is stored in the data-protection Keychain with
  `biometryCurrentSet`. Opt-in factors are added with `.or`:
  - `.devicePasscode` when the PIN fallback is on;
  - `.watch` when **Settings › Security › Also allow Apple Watch** is on. This
    is for a Mac with its lid closed, where Touch ID is out of reach.

  If that access control cannot be created, the fallback never widens it:
  `.userPresence` (which includes the login password) only when the password
  fallback was chosen, `.watch` alone when only the Watch was, and otherwise
  enrolment fails. If the Keychain refuses the write, enrolment fails; the
  key is never stored without access control. An ad-hoc signed Release build
  therefore cannot enable Touch ID unlock. Enrolling again first deletes the
  old key from both the data-protection and the legacy keychain.
- **The prompt matches the key.** The factors are fixed into the access
  control at enrolment and recorded (not secret) in `UserDefaults`.
  - Touch ID or Watch → `deviceOwnerAuthenticationWithBiometricsOrWatch`
    (never the password).
  - Password fallback on → `deviceOwnerAuthentication`.
  - Touch ID only → `deviceOwnerAuthenticationWithBiometrics`.
  - A key from before factors were recorded gets the Touch ID-only prompt
    until it is enrolled again.

  The login password is never offered unless the fallback was enrolled, even
  when Touch ID and the Watch are both out of reach. The prompt then fails,
  and the vault opens with the master password instead.

  Changing the Watch option enrolls again: master password, then one
  approval. If that approval is cancelled, the vault's slot secret has
  already been replaced, so Touch ID unlock is turned off rather than left
  broken.
- **Debug**: ad-hoc builds change signature on every rebuild, which makes the
  legacy Keychain prompt for the login password, so Debug keeps the key in
  `UserDefaults`, gated by a Touch ID check at unlock. That copy is readable
  by any process running as the user: Debug builds are for development only.

## Known gaps

- Flutter warns that `nexxpass_core` (the Rust bridge plugin,
  `rust_builder/macos/nexxpass_core.podspec`) does not support Swift Package
  Manager yet. It builds through CocoaPods; the podspec will need an SPM
  package when Flutter stops accepting CocoaPods plugins.

## Turning on the licensed features

1. Sign the app and its helpers with your team identity
   (`CODE_SIGN_IDENTITY`, `DEVELOPMENT_TEAM`).
2. Uncomment `com.apple.security.application-groups` in
   `macos/Runner/Release.entitlements` and `DebugProfile.entitlements`.
3. Create a provisioning profile for the extension with the AutoFill
   Credential Provider capability and build with
   `NEXXPASS_APPEX_PROFILE=/path/to.provisionprofile`.
4. Enable NexxPass in System Settings → General → AutoFill & Passwords.
5. Package with `macos/build_dmg.sh`, then notarize the image with `xcrun notarytool` (not scripted yet).
