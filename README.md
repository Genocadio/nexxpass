# NexxPass

A password manager with a Rust security core, a Flutter app for Android and
macOS, a browser extension for Chromium browsers and Firefox, and an optional
zero-knowledge sync server ([NexxPassSync](../NexxPassSync)).

**Package:** `com.nexxserve.nexxpass`

> ⚠️ **Not yet audited or production-ready.** NexxPass is a development
> prototype. Do not store real passwords in it until a security audit is
> completed.

## Platforms

| Platform | What it does |
|---|---|
| Android (API 26+) | Full app; AutofillService with an opt-in accessibility fallback; passkeys through the Android 14+ credential provider; StrongBox-first biometric unlock; background sync via WorkManager |
| macOS | Full app with menu bar quick access, Touch ID, browser native messaging host, an opt-in SSH agent for Terminal and Git ([details](docs/ssh-agent.md)) and an opt-in `nxp` command for per-project environment variables ([details](docs/cli-env.md)); native AutoFill needs a paid Apple Developer account ([details](docs/macos-no-devlicense.md)) |
| Browser extension | Chrome, Edge, Brave, Chromium, Vivaldi, Firefox 142+: fill, save, suggest, passkeys; talks to the desktop app ([guide](docs/BROWSER_EXTENSION_INTEGRATION.md)) |
| Sync server | Zero-knowledge, end-to-end encrypted sync with signed requests, live updates and key rotation ([plan](docs/zero-knowledge-sync-server-plan.md)) |

iOS, Windows and Linux are not supported yet.

## Architecture

```
┌──────────────────────────────────────────────────────────────┐
│ Flutter / Dart UI  (Riverpod, GoRouter, Material 3)          │
│ lib/services/sync: sync engine, live events, key rotation    │
└───────┬──────────────────────────────┬───────────────────────┘
        │ FFI (flutter_rust_bridge)    │ MethodChannels
┌───────▼──────────────────┐  ┌────────▼──────────────────────────┐
│ Rust core (rust/src)     │  │ Platform layers                   │
│ Argon2id, XChaCha20-     │  │ Android: autofill, passkeys,      │
│ Poly1305, BLAKE3 manifest│  │   Keystore, WorkManager           │
│ FIDO2 + PRF, sync merge, │  │ macOS: Touch ID, menu bar, native │
│ importers, CXF           │  │   host, credential provider       │
└──────────────────────────┘  └───────────────────────────────────┘
        Browser extension ⇄ native host ⇄ app (Unix socket)
        App ⇄ NexxPassSync (NPSSv1 signed requests, HTTPS)
```

The key that encrypts the vault never leaves Rust. Ownership boundaries and
the file layout are described in [`CLAUDE.md`](CLAUDE.md) §2 and
[`docs/architecture.md`](docs/architecture.md).

## Getting started

### Prerequisites

- Flutter 3.47+ (with the Android SDK, and Xcode for macOS)
- Rust stable and `flutter_rust_bridge_codegen` 2.13.0
- Node.js and npm for the browser extension

### Build and run

```bash
flutter pub get
flutter run -d macos            # or an Android device / emulator
flutter build apk --debug
```

The Rust core is compiled by Cargokit during the Flutter build. Debug builds
optimise the Rust dependencies (`rust/Cargo.toml`), so unlocking is fast even
in development.

After changing anything in `rust/src/api/`, regenerate the bindings:

```bash
flutter_rust_bridge_codegen generate
```

Never edit `lib/core/rust/frb_generated*` or the generated API by hand.
Default values for Dart constructor parameters are declared in Rust with
`#[frb(default = ...)]` so regeneration keeps them.

Release APKs need a signing keystore in the git-ignored
`android/key.properties`; release builds fail without it and never fall back
to the debug key.

### Checks

Every change must pass the verification gate in [`CLAUDE.md`](CLAUDE.md) §7:
Rust (`cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`,
`cargo test`), Flutter (`flutter analyze`, `flutter test`), Android
(`./gradlew :app:testDebugUnitTest`), the extension (`npm test`,
`npm run typecheck`, `npm run test:e2e`), the macOS helper builds, and the
sync server when sync code changes.

An optional end-to-end test runs the sync client against a real server:

```bash
NEXXPASS_E2E_SERVER=http://127.0.0.1:18787 flutter test test/e2e/
```

## Security

See [`docs/security.md`](docs/security.md) and
[`docs/threat-model.md`](docs/threat-model.md).

- Vault encryption runs in Rust: Argon2id key derivation, XChaCha20-Poly1305
  records, a BLAKE3 manifest that detects deletion, rollback and tampering,
  padded envelopes to reduce metadata leakage.
- The master password is never stored; the vault key never crosses the FFI
  boundary and is dropped from memory on lock.
- Biometric unlock uses a separate secret wrapped by the Android Keystore or
  the macOS Keychain, never the vault key. Release builds refuse to enable it
  when the platform cannot protect the secret (macOS Debug builds keep it in
  `UserDefaults`; see the macOS doc).
- Sync is end-to-end encrypted: the server stores only ciphertext and
  metadata (sizes, random IDs). Every request is signed per device; there are
  no bearer tokens.

Not yet: a third-party audit.

## Documentation

| Document | Contents |
|---|---|
| [`CLAUDE.md`](CLAUDE.md) | Engineering rules, ownership map, invariants, verification gate |
| [`docs/status.md`](docs/status.md) | Feature status and test coverage |
| [`docs/architecture.md`](docs/architecture.md) | Layers and file layout |
| [`docs/security.md`](docs/security.md), [`docs/threat-model.md`](docs/threat-model.md) | Security principles and threat model |
| [`docs/crypto-spec.md`](docs/crypto-spec.md), [`docs/vault-format.md`](docs/vault-format.md) | Cryptography and the on-disk format |
| [`docs/zero-knowledge-sync-server-plan.md`](docs/zero-knowledge-sync-server-plan.md) | Sync protocol (kept aligned with the server repo) |
| [`docs/BROWSER_EXTENSION_INTEGRATION.md`](docs/BROWSER_EXTENSION_INTEGRATION.md) | Extension, native messaging, development setup |
| [`docs/macos-no-devlicense.md`](docs/macos-no-devlicense.md) | macOS signing, entitlements, what needs a paid account |
| [`docs/autofill-review.md`](docs/autofill-review.md) | Android autofill and passkeys |
| [`docs/credential-transfer.md`](docs/credential-transfer.md) | Credential exchange (CXP/CXF) |
| [`docs/ssh-agent.md`](docs/ssh-agent.md) | macOS SSH agent, Git signing |
| [`docs/cli-env.md`](docs/cli-env.md) | Environments (`.env` per project and stage) and the macOS `nxp` command |

## License

MIT. See [LICENSE](LICENSE).
