# NexxPass Architectural Overview

```text
┌────────────────────────────────────────────────────────────────────┐
│                       Flutter / Dart UI Layer                       │
│  Screens (onboarding, auth, vault, generator, settings, autofill)   │
│  Riverpod providers (feature-scoped) + Material 3 theme            │
│  Lifecycle observer (auto-lock)         AppLifecycleObserver        │
│  autofill_bridge.dart (autofillMain entrypoint + /autofill channel)│
└───────────────┬──────────────────────────────────────────────┬──────┘
                │ FFI (flutter_rust_bridge)                     │ MethodChannel
                │                                              │  /platform: FLAG_SECURE,
                │                                              │   sensitive clipboard
┌───────────────▼──────────────────────┐  ┌─────────────────────▼────┐
│        Rust Core Layer              │  │  Kotlin Platform Layer   │
│   ┌──────────────────────────────┐  │  │  MainActivity.kt         │
│   │  api::*     (create/unlock/  │  │  │  ┌───────────────────┐  │
│   │  lock vault, record CRUD,    │  │  │  │ Biometric handler │  │
│   │  biometric slot, generate,   │  │  │  │  BiometricPrompt  │  │
│   │  autofill domain match,      │  │  │  │  Android Keystore │  │
│   │  core_version)               │  │  │  │  StrongBox/TEE    │  │
│   └───┬──────────┬───────────┬───┘  │  │  └───────────────────┘  │
│   ┌───▼────┐ ┌───▼────┐ ┌───▼────┐ │  │  /autofill_host channel │
│   │ vault  │ │  db    │ │generator│ │  │  NexxPassAutofillService│
│   │ header │ │SQLite  │ │password │ │  │  ┌───────────────────┐  │
│   │ crypto │ │ records│ │  gen    │ │  │  │ AssistStructure   │  │
│   │ records│ │manifest│ │zxcvbn  │ │  │  │ Field detection   │  │
│   │manifest│ │bio_meta│ │        │ │  │  │ Dataset builder   │  │
│   └────────┘ └────────┘ └────────┘ │  │  └───────────────────┘  │
│   Crypto: Argon2id, XChaCha20-Poly1305, BLAKE3, OsRng, Zeroizing  │
└────────────────────────────────────────────────────────────────────┘
```

Flutter talks to Rust exclusively through `flutter_rust_bridge`; no hand-written
FFI. Android-only platform behavior uses small `MethodChannel`s:
`com.nexxserve.nexxpass/platform` (FLAG_SECURE, sensitive clipboard),
`com.nexxserve.nexxpass/biometric` (Keystore quick unlock), and
`com.nexxserve.nexxpass/autofill_host` (AutofillService status/toggle/settings)
plus the cross-isolate `com.nexxserve.nexxpass/autofill` bridge channel served
by the Dart autofill main entrypoint.

## Module Layout

Large entrypoints are thin coordinators over focused files (see CLAUDE.md §3):

- **Rust API** (`rust/src/api/`): one module per domain (`vault`, `records`,
  `record_cache`, `folders`, `attachments`, `trash`, `organization`,
  `biometric`, `passwords`, `autofill`, `match_ranks`, `fido2`, `usage`,
  `ssh_agent`, `sync*`, `import*`, `export`, shared `types`). FRB generates one Dart file
  per module under `lib/core/rust/api/`; Dart imports them all through
  `lib/core/rust_api.dart`. Importers live in `rust/src/vault/importers/`,
  the CXF codec in `rust/src/vault/cxf/`, and SQLite access in
  `rust/src/database/` (schema, vault rows, metadata, sync outbox, sync state).
- **macOS** (`macos/Runner/`): `MainFlutterWindow.swift` owns the window only
  and registers `MacOSPlatformChannelHandler`, `MacOSAutofillHandler`,
  `MacOSBiometricHandler`, `MacOSSshAgent` (the `~/.nxp-ssh.sock` agent socket,
  see `docs/ssh-agent.md`), `MacOSCliAgent` (`~/.nxp-cli.sock` for the `nxp`
  command, see `docs/cli-env.md`; both run on `MacOSSocketAgent`), `MacOSMenuBarAgent` (+ `MacOSMenuBarViews`, `MacOSMenuBarStyle`,
  `MacOSQuickAccessViewController` and its extensions) and
  `MacOSBackgroundAndLoginManager`.
- **Android** (`android/.../nexxpass/`): `MainActivity` wires channels to
  `BiometricChannelHandler`, `ClipboardChannelHandler`,
  `PlatformSecurityHelper` and `transfer/CredentialTransferBridge`;
  `autofill/NexxPassAutofillService` is a shell over the parser, value
  extractor, engine manager, dataset builders and save coordinator.
- **Flutter**: `RustVaultService` is composed from private mixins in
  `lib/services/vault/`; the browser extension bridge keeps its handlers
  and IPC crypto in `lib/services/browser_extension/`; `SyncEngine` keeps
  its pipeline in `part` files under `lib/services/sync/`; the vault home, record edit and record detail screens
  keep their sections in `part` files under
  `lib/features/vault/widgets/{home,edit,detail}/`; the sync settings screen,
  import dialog and link-account screen likewise use
  `lib/features/settings/widgets/{sync,import}/` and
  `lib/features/onboarding/widgets/link/`.

## Layer Separation

### Flutter / Dart Responsibilities
- Presentation and Material 3 UI widgets; navigation via `go_router`.
- Feature-scoped Riverpod state (auth, vault, search, settings, generator).
- Lifecycle handling: reports activity, background and device lock to Rust, which owns the auto-lock deadline (`AppLifecycleObserver`, `rust/src/vault/lock_policy.rs`).
- Clipboard management with auto-clearing timers (sensitive-marked on Android).
- Window protection (`FLAG_SECURE`) toggling via platform channel.
- Calling Rust APIs and mapping errors to user-presentable messages
  (`VaultService` abstraction).
- **Kotlin platform channel** (`com.nexxserve.nexxpass/biometric`): quick-unlock
  state (enrolled/available/backing), biometric enroll/unlock/destroy, and
  re-verification plumbing — kept as a thin, secret-free seam; sealed-biometric
  material lives in Android Keystore, never in Dart (see security.md §8).
- **VaultService** abstracts Rust/vault operations so widget tests can inject a
  fake; production uses `RustVaultService`.

### Rust Core Responsibilities
- Argon2id key derivation; XChaCha20-Poly1305 AEAD encryption/decryption.
- Vault header format, key slots, and associated-data binding.
- Encrypted manifest integrity verification (rollback/deletion protection).
- SQLite storage (WAL), schema, and the change-master-password re-encryption flow.
- Secure session state (`VaultSession` with `Zeroizing` DEK), auto-cleared on lock.
- CSPRNG password generation and zxcvbn strength estimation.
- Autofill domain matching (`fill_records_for_domain`, `fill_record_password`).
- **None of the security-sensitive logic is reachable from Dart.**

## Data Flow
1. User enters a master password → bytes → `VaultService.createVault/unlockVault` → FFI → Rust derives KEK (Argon2id), unwraps DEK, verifies manifest.
2. List/add/edit/delete records → FFI → Rust authenticates, encrypts/decrypts, updates manifest atomically.
3. Only non-sensitive metadata (title, username, uuid, updated-at) crosses the FFI boundary for the list view; full secrets are fetched on demand and never logged.
4. Autofill: the Android framework invokes `NexxPassAutofillService` (a thin shell over `AutofillStructureParser`, `AutofillValueExtractor`, `AutofillEngineManager`, the `Autofill*DatasetBuilder`s, `AutofillSaveInfoBuilder` and `AutofillSaveCoordinator` in `android/.../autofill/`) → it parses the `AssistStructure` into username/password field IDs and extracts the page domain → it queries the vault through the Dart autofill bridge (cached main engine, or a background `autofillMain` engine, both sharing the process-wide Rust session) → Rust source-title/domain matching narrows records to that domain → the service builds one `Dataset` per matching record (username + decrypted password) and hands the list to the system autofill popup. When the vault is locked the service returns an "Unlock NexxPass and fill" authentication response carrying no credentials.
5. Platform host channel (`autofill_host`, registered in `MainActivity`, which wires the `platform` and `biometric` channels to `PlatformSecurityHelper`, `ClipboardChannelHandler`, `BiometricChannelHandler` and `transfer/CredentialTransferBridge`) exposes service status (`isActive`, `isFillEnabled`), the fill toggle (`setFillEnabled`, persisted natively), and `openSettings` to the Flutter Autofill settings screen.

## Testability
- Widget/unit tests use `FakeVaultService` (no FFI, no plugins); Rust logic is
  verified with `cargo test` (KATs + tamper/round-trip coverage); the real
  bridge and UI are exercised by `integration_test` on a device/emulator:
  `app_test.dart` (bridge round-trip + branding) and `app_flow_test.dart`
  (onboarding → create vault → vault home, driving the real form and Rust KDF).