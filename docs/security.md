# NexxPass Security Principles & Implementation

> **Status:** Development. NexxPass is **not** yet audited and must not yet be
> presented as "secure". These principles govern every change; verification is
> a continuous requirement.

## Core Principles

1. **Rust-First Cryptography**:
   - All cryptographic key derivation (Argon2id), encryption/decryption (XChaCha20-Poly1305), random generation (`rand::rngs::OsRng`), and hashing (BLAKE3) are implemented strictly in Rust.
   - Dart/Flutter is treated solely as a UI and navigation shell; no keys or cryptographic material are handled in Dart.

2. **Master Password Protection**:
   - The master password is never stored — it is derived into a KEK and discarded.
   - There is no password recovery, reset, or "forgot password" flow: losing the master password means permanent data loss.
   - In Dart, master password bytes are transferred across FFI as `Uint8List` and immediately wiped (`fillRange(0, length, 0)`) in `finally` blocks.
   - In Rust, password buffers and derived keys (`KEK`, `DEK`) are wrapped in `zeroize::Zeroizing` to guarantee memory wipe on drop.

3. **Memory Safety & Dart Limitations**:
   - **Known Dart Limitation**: Dart garbage-collected Strings and intermediate memory buffers cannot be deterministically zeroized by user code. NexxPass minimizes String lifetime for sensitive data and shifts processing to byte buffers immediately.
   - Rust manages the `DEK` in memory protected by a `Mutex<Option<VaultSession>>`, zeroing the key on `lock_vault()` and on process exit (auto-lock on background).

4. **No Secret Logging**:
   - Master passwords, vault contents, and keys are never logged, sent to analytics, or included in crash reports.
   - Debug logging is limited to non-sensitive diagnostics (e.g., error type names).

5. **Android Platform Hardening**:
   - `FLAG_SECURE` is applied by default on the `MainActivity` window to block screenshots, recordings, and app-switcher previews; it can be toggled from Settings (persisted via a Flutter provider, applied at launch).
   - `android:allowBackup="false"` and data-extraction rules prevent adb/cloud backup extraction of the vault database.
   - Clipboard copies are marked sensitive via `ClipDescription.EXTRA_IS_SENSITIVE` (Android 13+) and auto-cleared after a configurable timeout (minimum 10s).
   - Android Keystore will be evaluated for device-protected key slots (reserved slot type 2) in a later task.

6. **Tamper Detection & Authenticity**:
   - Full AEAD associated data binding covers format versions, KDF parameters, salts, and record UUIDs.
   - Manifest integrity checks detect row deletions, phantom record insertions, bit-flips, and version rollback attacks.

7. **Verified Cryptographic Primitives**:
   - Uses published known-answer tests (Argon2id reference vectors; Wycheproof XChaCha20-Poly1305 / ChaCha20-Poly1305 vectors) exercised in the Rust test suite.
   - No custom cryptographic algorithms are used or invented.
   - Security-sensitive changes must be accompanied by tests.
