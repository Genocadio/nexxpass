# NexxPass Architectural Overview

```text
┌────────────────────────────────────────────────────────────────────┐
│                       Flutter / Dart UI Layer                       │
│  Screens (onboarding, auth, vault, generator, settings) + GoRouter  │
│  Riverpod providers (feature-scoped) + Material 3 theme            │
│  Lifecycle observer (auto-lock)         AppLifecycleObserver        │
└───────────────┬──────────────────────────────────────────────┬──────┘
                │ FFI (flutter_rust_bridge)                     │ MethodChannel
                │                                              │  /platform: FLAG_SECURE,
                │                                              │   sensitive clipboard
┌───────────────▼──────────────────────┐  ┌─────────────────────▼────┐
│        Rust Core Layer              │  │  Kotlin Platform Layer   │
│   ┌──────────────────────────────┐  │  │  MainActivity.kt         │
│   │  api::core  (create/unlock/  │  │  │  ┌───────────────────┐  │
│   │  lock vault, record CRUD,    │  │  │  │ /biometric channel│  │
│   │  biometric slot, generate,   │  │  │  │  BiometricPrompt  │  │
│   │  autofill domain match,      │  │  │  │  Android Keystore │  │
│   │  core_version)               │  │  │  │  StrongBox/TEE    │  │
│   └───┬──────────┬───────────┬───┘  │  │  └───────────────────┘  │
│   ┌───▼────┐ ┌───▼────┐ ┌───▼────┐ │  │  AutofillService.kt     │
│   │ vault  │ │  db    │ │generator│ │  │  ┌───────────────────┐  │
│   │ header │ │SQLite  │ │password │ │  │  │ AssistStructure   │  │
│   │ crypto │ │ records│ │  gen    │ │  │  │ Field detection   │  │
│   │ records│ │manifest│ │zxcvbn  │ │  │  │ Dataset builder   │  │
│   │manifest│ │bio_meta│ │        │ │  │  └───────────────────┘  │
│   └────────┘ └────────┘ └────────┘ │  └─────────────────────────┘
│   Crypto: Argon2id, XChaCha20-Poly1305, BLAKE3, OsRng, Zeroizing  │
└────────────────────────────────────────────────────────────────────┘
```

Flutter talks to Rust exclusively through `flutter_rust_bridge`; no hand-written
FFI. Android-only platform behavior (FLAG_SECURE, sensitive clipboard) uses two
small `MethodChannel`s on `com.nexxserve.nexxpass/platform`.

## Layer Separation

### Flutter / Dart Responsibilities
- Presentation and Material 3 UI widgets; navigation via `go_router`.
- Feature-scoped Riverpod state (auth, vault, search, settings, generator).
- Lifecycle handling: auto-lock on background/inactivity (`AppLifecycleObserver`).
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
4. Autofill: Android framework → `NexxPassAutofillService` → parses `AssistStructure` → queries vault for matching records → presents datasets in the autofill popup.

## Testability
- Widget/unit tests use `FakeVaultService` (no FFI, no plugins); Rust logic is
  verified with `cargo test` (KATs + tamper/round-trip coverage); the real
  bridge is exercised by `integration_test` on a device.