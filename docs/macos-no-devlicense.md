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
| Notarized distribution | Developer ID signing, hardened runtime, timestamp | Gatekeeper warns on other Macs; fine for local use |
| `com.apple.security.application-groups` on the app | Needs a team prefix | Left commented out in `macos/Runner/*.entitlements`; the app reaches the group container through a temporary-exception path instead (below) |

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
  `biometryCurrentSet` (or `.devicePasscode` when the PIN fallback is on, or
  `.userPresence` if those cannot be created). If the Keychain refuses the
  write, enrolment fails; the key is never stored without access control.
  An ad-hoc signed Release build therefore cannot enable Touch ID unlock.
- **Debug**: ad-hoc builds change signature on every rebuild, which makes the
  legacy Keychain prompt for the login password, so Debug keeps the key in
  `UserDefaults`, gated by a Touch ID check at unlock. That copy is readable
  by any process running as the user: Debug builds are for development only.

## Known gaps

- `isActive` on the autofill channel always answers `true`; it should ask
  `ASCredentialIdentityStore.shared.getState`.
- The Touch ID enrolment result is labelled `secure_enclave`, but the key is
  a Keychain item, not a Secure Enclave key.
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
