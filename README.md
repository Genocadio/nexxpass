# NexxPass

A cross-platform password manager built with Flutter/Dart UI and a Rust security core.

**Package:** `com.nexxserve.nexxpass`
**Target platform:** Android (iOS/desktop out of scope for now)

> ⚠️ **NexxPass is not yet audited or production-ready.** It is a development
> prototype. Do not use it to store real passwords until a security audit is
> completed.

## Architecture

```
┌─────────────────────────────────────────────────────────────────┐
│                    Flutter / Dart UI Layer                       │
│  Screens + GoRouter + Riverpod + Material 3 + Lifecycle Observer│
│  autofill_bridge.dart (autofillMain + /autofill channel)        │
└───────────────┬─────────────────────────────────────┬───────────┘
                │ FFI (flutter_rust_bridge)            │ MethodChannel
                │                                     │  /platform, /biometric,
                │                                     │   /autofill_host
┌───────────────▼──────────────┐  ┌───────────────────▼─────────┐
│       Rust Core Layer        │  │    Kotlin Platform Layer     │
│  Vault, Crypto, Database,    │  │  MainActivity.kt             │
│  Generator, Biometric slot,  │  │  AutofillService.kt          │
│  Autofill domain matching    │  │  BiometricPrompt + Keystore  │
│  Argon2id + XChaCha20-Poly1305│  │  FLAG_SECURE + Clipboard    │
└──────────────────────────────┘  └─────────────────────────────┘
```

## Current Status

See [`docs/status.md`](docs/status.md) for a detailed matrix of what works,
what's supported, and what's not yet implemented.

| Feature                                                                                                             | Status                                                                                                                                            |
|---------------------------------------------------------------------------------------------------------------------|---------------------------------------------------------------------------------------------------------------------------------------------------|
| Vault creation with master password                                                                                 | ✅ Working                                                                                                                                        |
| Vault unlock with master password                                                                                   | ✅ Working                                                                                                                                        |
| Record CRUD (add/edit/delete)                                                                                       | ✅ Working                                                                                                                                        |
| Card & identity records (PIN, valid-from, type, billing address; DOB, passport, licence, tax ID, emergency contact) | ✅ Working                                                                                                                                        |
| Additional record types (secure note, Wi-Fi, SSH key, database, API credential)                                     | ✅ Working (each with its own detail read view; secrets masked)                                                                                   |
| Encrypted attachments (photos, keys, PDFs ≤ 10 MiB)                                                                 | ✅ Working (v2 vaults)                                                                                                                            |
| Folders / categories (hierarchical)                                                                                 | ✅ Working                                                                                                                                        |
| Favourites (starred records; the starred folder is the capture default)                                             | ✅ Working                                                                                                                                        |
| Trash / recently deleted (30-day retention)                                                                         | ✅ Working                                                                                                                                        |
| Expiry reminders (card / passport / licence, 30 days)                                                               | ✅ Working                                                                                                                                        |
| Password generator                                                                                                  | ✅ Working                                                                                                                                        |
| Password strength estimation                                                                                        | ✅ Working                                                                                                                                        |
| Auto-lock on background/inactivity                                                                                  | ✅ Working                                                                                                                                        |
| Clipboard auto-clear                                                                                                | ✅ Working                                                                                                                                        |
| FLAG_SECURE (screenshot blocking)                                                                                   | ✅ Working                                                                                                                                        |
| Biometric unlock (Keystore)                                                                                         | ✅ Working                                                                                                                                        |
| Master password re-verification                                                                                     | ✅ Working                                                                                                                                        |
| Change master password                                                                                              | ✅ Working                                                                                                                                        |
| Android Autofill Service                                                                                            | ✅ Fills real credentials (native apps + Chrome); no-match responses offer "Search NexxPass" + "Generate password"; autosave verified on emulator |
| Accessibility fill fallback (apps with no virtual views)                                                            | ✅ Working (off by default; user always picks from the vault)                                                                                     |
| Passkeys (WebAuthn / FIDO2)                                                                                         | ⚠️ Android 14+ native and allowlisted browser origins; browser ceremonies are not yet device-validated end-to-end; unlisted builds fail closed   |
| Unlock-attempt throttling                                                                                           | ✅ Working (exponential backoff before any KDF)                                                                                                   |
| Import (Bitwarden, 1Password, CSV, NexxPass)                                                                        | ✅ Working (two-phase plan → apply, merges twins)                                                                                                 |
| Export (encrypted `.nxp` + unencrypted JSON)                                                                        | ✅ Working (master password re-required)                                                                                                          |
| Password health (weak / reused / no-2FA)                                                                            | ✅ Working (the audit never returns a password)                                                                                                   |
| Vault sync (Zero-Knowledge Sync Protocol v1)                                                                        | ✅ Working (opt-in; encrypted records and attachments, pairing relay, outbox queue, HTTPS-only)                     |
| Account recovery & encrypted backup                                                                                 | ✅ Working (new Format v3 uses Argon2id + AES-256-GCM; v1/v2 PBKDF2 backups remain importable)                     |
| iOS / Desktop                                                                                                       | ❌ Not implemented                                                                                                                                |
| Autofill browser integration                                                                                        | ⚠️ Via the Android framework (domain matching, compat url-bars); Chrome needs its *use another service* opt-in                                    |

## Getting Started

### Prerequisites

- Flutter 3.47+ with Android SDK
- Rust toolchain (stable)
- Android emulator or device (API 26+)

### Setup

```bash
# Install Flutter dependencies
flutter pub get

# Build the Rust core
cd rust && cargo build && cd ..

# Generate the Flutter-Rust bridge
flutter_rust_bridge_codegen generate
# NOTE: codegen rewrites lib/core/rust/api/core.dart from scratch and drops
# the hand-patches that keep optional fields optional. Re-apply them if
# `flutter analyze` reports `missing_required_argument` on a generated
# constructor: Folder.favorite, IdentityData.addressLine3, NewRecord/Record
# (tags, favorite, archived, customFields, securityQuestions, passwordHistory,
# linkedRecords) and RecordListItem (hasTotp, favorite, archived, tags, the
# `url` alias param + `get url`).

# Run tests
flutter test
cd rust && cargo test && cd ..

# Build APK
flutter build apk --debug
```

Release APKs require a real signing keystore configured in the ignored
`android/key.properties` file. Release builds fail when the keystore or any
required signing property is missing; the debug key is never used for release.

### Project Structure

```
lib/
├── main.dart                          # Entry point
├── app/
│   ├── app.dart                       # Root widget + lifecycle
│   ├── router.dart                    # GoRouter configuration
│   ├── theme.dart                     # Material 3 theme
│   └── lifecycle_observer.dart        # Auto-lock on background
├── core/
│   ├── constants/                     # App-wide constants
│   ├── errors/                        # Vault error types
│   └── rust/                          # FRB-generated bridge
├── features/
│   ├── authentication/                # Create vault + unlock screens
│   ├── autofill/                      # Autofill bridge, settings, conflict dialogs
│   ├── biometric/                     # Biometric unlock service + providers
│   ├── onboarding/                    # Welcome screen
│   ├── passkey/                       # WebAuthn ceremony engine + overlay
│   ├── password_generator/            # Password generator screen
│   ├── password_health/               # Weak / reused / no-2FA analytics screen
│   ├── settings/                      # Settings, import + export dialogs
│   └── vault/                         # Vault home, record detail/edit
├── services/
│   ├── vault_service.dart             # Abstract vault service (Rust bridge)
│   ├── clipboard_service.dart         # Auto-clearing clipboard
│   └── platform_service.dart          # FLAG_SECURE + sensitive clipboard
└── widgets/                           # Shared widgets

rust/src/
├── api/core.rs                        # Public API (FFI boundary)
├── vault/                             # Header, crypto, records, manifest,
│                                      #   throttle (unlock backoff), fido2 (passkeys)
├── database/                          # SQLite storage layer (records, folders,
│                                      #   attachments, app_meta)
├── generator/                         # Password generation + strength
├── errors.rs                          # Error types
└── tests/                             # 219 tests (crypto KATs, tamper, biometric,
                                       #   throttle, autofill, passkeys, importers,
                                       #   v2 format, migration)

android/app/src/main/kotlin/.../
├── MainActivity.kt                    # Platform channels + BiometricPrompt
├── autofill/
│   ├── NexxPassAutofillService.kt     # Android AutofillService (fill, save, unlock row)
│   ├── AutofillSearchActivity.kt      # "Search NexxPass" vault picker from the fill popup
│   ├── AutofillAuthActivity.kt        # Unlock → rebuild the fill response
│   ├── AccessibilityAutofillService.kt # Opt-in fallback for apps exposing no virtual views
│   └── LoginFormParser.kt             # Form-scoped username/password field selection
└── passkey/
    ├── NexxPassCredentialProviderService.kt # Passkeys (Android 14+ credential provider)
    ├── PasskeyOrigin.kt               # Origin computed once, from CallingAppInfo
    └── PasskeyTrampolineActivity.kt   # Framework pick → MainActivity → Flutter
```

## Security

See [`docs/security.md`](docs/security.md) for full security principles.

**Key properties:**
- Local vault encryption and key hierarchy run in Rust (Argon2id, XChaCha20-Poly1305, BLAKE3)
- Master password is never stored; DEK never leaves Rust
- Sync credentials are encrypted under the vault DEK at rest and loaded only after unlock; record encryption for sync runs in Rust
- Attachment sync uses stable random IDs and Rust-side AEAD; sync plaintext file bytes do not cross the Rust/Dart boundary
- The sync server stores only attachment ciphertext (10 MiB/file, 50 MiB/account); file sizes and random record/attachment IDs remain visible
- Sync pull decryption/JSON import and parts of NPSSv1 signing still run in Dart; Dart-side plaintext cannot be deterministically zeroized
- Biometric unlock uses a separate Keystore-wrapped secret (not the DEK)
- All records are encrypted at rest (including titles and URLs)
- Padded record envelopes + encrypted padded manifest reduce metadata leakage (format v2); v1 vaults migrate via a verified, transactional upgrade
- Manifest detects deletion, rollback, and tampering
- Auto-lock clears the DEK from memory on background

**Not yet:**
- Not audited by a third party
- No iOS or desktop support

## Testing

| Layer                   | Count | Command                                          |
|-------------------------|-------|--------------------------------------------------|
| Rust unit + integration | 219   | `cd rust && cargo test`                          |
| Flutter widget          | 294   | `flutter test`                                   |
| Android unit            | 188   | `cd android && ./gradlew :app:testDebugUnitTest` |
| Integration (device)    | 3     | `flutter test integration_test -d <device>`      |

Run all:
```bash
flutter test && cd rust && cargo test
```

> ✅ `cargo fmt --check` and `cargo clippy --all-targets --all-features -- -D warnings`
> pass cleanly with 0 warnings on `main`. `flutter analyze`, `flutter test`, `cargo test`,
> and the Android unit tests all pass. Per-gate detail lives in
> [`docs/status.md`](docs/status.md).

## Documentation

| Document                                                                 | Description                               |
|--------------------------------------------------------------------------|-------------------------------------------|
| [`docs/architecture.md`](docs/architecture.md)                           | System architecture and layer separation  |
| [`docs/security.md`](docs/security.md)                                   | Security principles and implementation    |
| [`docs/vault-format.md`](docs/vault-format.md)                           | Vault binary format specification         |
| [`docs/threat-model.md`](docs/threat-model.md)                           | Threat model and mitigations              |
| [`docs/vault-architecture-design.md`](docs/vault-architecture-design.md) | Vault format v2 design (v2 is implemented) |
| [`docs/status.md`](docs/status.md)                                       | Current feature status matrix             |
| [`docs/android-performance-plan.md`](docs/android-performance-plan.md)   | Android speed, jank & stability plan      |
| `AGENTS.md`                                                              | Task 1: Architecture setup                |
| `AGENTS2.md`                                                             | Task 2: Vault format + cryptographic core |
| `AGENTS-task3-biometric.md`                                              | Task 3: Biometric unlock                  |
| `AGENTS-task4-autofill.md`                                               | Task 4: Android Autofill Service          |

## License

MIT License. See [LICENSE](LICENSE).
