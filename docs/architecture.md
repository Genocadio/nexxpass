# NexxPass Architectural Overview

```text
┌────────────────────────────────────────────────────────────────────┐
│                       Flutter / Dart UI Layer                       │
│  Screens (onboarding, auth, vault, generator, settings) + GoRouter  │
│  Riverpod providers (feature-scoped) + Material 3 theme            │
│  Lifecycle observer (auto-lock)         AppLifecycleObserver        │
└───────────────┬──────────────────────────────────────────────┬──────┘
                │ FFI (flutter_rust_bridge)                     │ platform channels
┌───────────────▼──────────────────────────────────────────────▼──────┐
│                          Rust Core Layer                           │
│   ┌────────────────────────────────────────────────────────────┐   │
│   │  api::core  (create/unlock/lock vault, record CRUD,        │   │
│   │             change_master_password, generate/estimate,     │   │
│   │             core_version)  — small, intentional API        │   │
│   └───┬─────────────┬────────────────┬─────────────────────────┘   │
│   ┌───▼─────────┐ ┌─▼──────────────┐ ┌─▼───────────────────────┐   │
│   │ vault       │ │ database       │ │ generator               │   │
│   │  header.rs  │ │  SQLite (WAL)  │ │  password gen + zxcvbn  │   │
│   │  crypto.rs  │ │  vault_meta    │ │  strength estimates     │   │
│   │  records.rs │ │  records       │ │                         │   │
│   │  manifest.rs│ │  manifest      │ │                         │   │
│   └─────────────┘ └────────────────┘ └─────────────────────────┘   │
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
- **VaultService** abstracts Rust/vault operations so widget tests can inject a
  fake; production uses `RustVaultService`.

### Rust Core Responsibilities
- Argon2id key derivation; XChaCha20-Poly1305 AEAD encryption/decryption.
- Vault header format, key slots, and associated-data binding.
- Encrypted manifest integrity verification (rollback/deletion protection).
- SQLite storage (WAL), schema, and the change-master-password re-encryption flow.
- Secure session state (`VaultSession` with `Zeroizing` DEK), auto-cleared on lock.
- CSPRNG password generation and zxcvbn strength estimation.
- **None of the security-sensitive logic is reachable from Dart.**

## Data Flow
1. User enters a master password → bytes → `VaultService.createVault/unlockVault` → FFI → Rust derives KEK (Argon2id), unwraps DEK, verifies manifest.
2. List/add/edit/delete records → FFI → Rust authenticates, encrypts/decrypts, updates manifest atomically.
3. Only non-sensitive metadata (title, username, uuid, updated-at) crosses the FFI boundary for the list view; full secrets are fetched on demand and never logged.

## Testability
- Widget/unit tests use `FakeVaultService` (no FFI, no plugins); Rust logic is
  verified with `cargo test` (KATs + tamper/round-trip coverage); the real
  bridge is exercised by `integration_test` on a device.