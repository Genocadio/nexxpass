# NexxPass Architectural Overview

```text
┌────────────────────────────────────────────────────────┐
│                   Flutter / Dart UI                    │
│   (Screens, GoRouter, Riverpod State, Presentation)    │
└───────────────────────────┬────────────────────────────┘
                            │ FFI (flutter_rust_bridge)
┌───────────────────────────▼────────────────────────────┐
│                    Rust Core Layer                     │
│  ┌──────────────────────────────────────────────────┐  │
│  │                    API Core                      │  │
│  │   (create_vault, unlock_vault, lock_vault,       │  │
│  │    add_record, update_record, delete_record)     │  │
│  └────────┬──────────────────────┬──────────────────┘  │
│           │                      │                     │
│  ┌────────▼──────────┐  ┌────────▼──────────────────┐  │
│  │   Crypto Engine   │  │       Storage Engine      │  │
│  │  - Argon2id       │  │  - SQLite (WAL Mode)      │  │
│  │  - XChaCha20-P1305│  │  - vault_meta table       │  │
│  │  - BLAKE3 / RNG   │  │  - manifest table         │  │
│  │  - Zeroize Drop   │  │  - records table          │  │
│  └───────────────────┘  └───────────────────────────┘  │
└────────────────────────────────────────────────────────┘
```

## Layer Separation

### Flutter / Dart Responsibilities:
- Presentation and Material 3 UI widgets
- Routing (`go_router`) and application lifecycle
- Clipboard management with auto-clearing timers
- Platform window protection (`FLAG_SECURE`)
- Zeroizing user input byte arrays immediately after FFI invocation

### Rust Core Responsibilities:
- Argon2id key derivation from user password and stored header params
- XChaCha20-Poly1305 AEAD authenticated encryption and decryption
- Secure in-memory session management (`VaultSession` with `Zeroizing` DEK)
- SQLite database interaction, WAL journal mode, and schema migrations
- Manifest encryption and integrity validation
- Cryptographically secure password generation (`rand::rngs::OsRng`)
