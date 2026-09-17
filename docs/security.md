# NexxPass Security Principles & Implementation

## Core Principles

1. **Rust-First Cryptography**:
   - All cryptographic key derivation (Argon2id), encryption/decryption (XChaCha20-Poly1305), random generation (`rand::rngs::OsRng`), and hashing (BLAKE3) are implemented strictly in Rust.
   - Dart/Flutter is treated solely as a UI and navigation shell.

2. **Master Password Protection**:
   - The master password is never written to disk, databases, preferences, or logs.
   - In Dart, master password bytes are transferred across FFI as `Uint8List` and immediately wiped (`fillRange(0, length, 0)`) in `finally` blocks.
   - In Rust, password buffers and derived keys (`KEK`, `DEK`) are wrapped in `zeroize::Zeroizing` / `secrecy::Secret` to guarantee memory wipe on drop.

3. **Memory Safety & Dart Limitations**:
   - **Known Dart Limitation**: Dart garbage-collected Strings and intermediate memory buffers cannot be deterministically zeroized by user code. NexxPass minimizes String lifetime for sensitive data and shifts processing to byte buffers immediately.
   - Rust manages the `DEK` in static memory protected by a `Mutex<Option<VaultSession>>`, automatically zeroing the key when `lock_vault()` is invoked or on process exit.

4. **Android Platform Hardening**:
   - `FLAG_SECURE` is enforced on the `MainActivity` window to prevent screenshot capture, screen recording, and cached snapshots in the recent apps switcher.
   - `android:allowBackup="false"` and `data-extraction-rules` prevent adb / cloud backup extraction of the vault database.
   - Clipboard auto-clear is implemented with user-configurable timeouts (minimum 10s).

5. **Tamper Detection & Authenticity**:
   - Full AEAD associated data binding covers format versions, KDF parameters, salts, and record UUIDs.
   - Manifest integrity checks detect row deletions, phantom record insertions, bit-flips, and version rollback attacks.
