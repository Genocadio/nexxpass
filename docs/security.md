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
   - Android Keystore is now in use for the device-bound biometric quick-unlock key slot (slot type 2, see §8). Other device-protected slots (e.g. recovery slot type 3) remain reserved for later evaluation.
   - Android AutofillService is registered (Task 4). Credential filling is gated on an unlocked vault session. Domain matching prevents cross-domain phishing. SaveRequest is rejected (NexxPass manages its own vault). Full credential filling from the AutofillService is not yet wired (placeholder only).

6. **Tamper Detection & Authenticity**:   - Full AEAD associated data binding covers format versions, KDF parameters, salts, and record UUIDs.
   - Manifest integrity checks detect row deletions, phantom record insertions, bit-flips, and version rollback attacks.

7. **Verified Cryptographic Primitives**:
   - Uses known-answer tests (Argon2id reference vectors; Wycheproof XChaCha20-Poly1305 / ChaCha20-Poly1305 vectors) exercised in the Rust test suite.
   - No custom cryptographic algorithms are used or invented.
   - Security-sensitive changes must be accompanied by tests.

8. **Biometric Quick Unlock (Device-Bound Convenience Slot)**:
   - **Key hierarchy** (implemented in Task 3):
     ```
     Biometric prompt (fingerprint / face)
              │
              ▼
     Keystore AES-256-GCM key (non-exportable, per-use auth)
              │
              ▼  unwraps
     Biometric secret S (32 bytes, random, generated at enrollment)
              │
              ▼  crosses into Rust
     Rust uses S as a KEK
              │
              ▼  XChaCha20-Poly1305 unwrap of key slot 2
     DEK (Data Encryption Key, held in Rust, never leaves Rust)
              │
              ▼
     Vault unlocks exactly as it does on the master password path
     ```
   - Biometric unlock is a **convenience short-cut only**. It is **not** a
     second factor and does **not** increase the strength of the vault: the
     vault is exactly as weak or strong as the master password. A biometric
     unlocks slot type 2; it never replaces or damps the master password.
   - **Why `S`, not the `DEK`, takes the JVM path**: the `DEK` remains in Rust
     memory for the whole session and is zeroized on `lock_vault()`. The
     biometric secret `S` is the only value that must transit to Android
     Keystore for sealing; every other secret (the `DEK`) is deliberately kept
     in Rust. `S` is not the vault's cryptographic core strength, so its brief
     JVM transit does not weaken the vault itself.
   - **Known limitation — S in JVM memory**: `S` transitively exists in JVM
     memory during the Keystore encrypt/decrypt operation. JVM byte arrays are
     not reliably zeroized by the garbage collector. This is documented as a
     known, accepted limitation: `S` is recoverable (it can be rotated without
     re-encrypting anything) and is far less sensitive than the `DEK`.
   - **Re-verification**: after the biometric has been used for quick unlocks,
     the master password is re-requested on an interval (configurable 7 / 14 /
     30 days, default 14) so that a stolen device does not become permanently
     unlocked. Also required on device reboot and on first use after install.
     See `requiresMasterPassword()` in Rust and `reverifyIntervalDays` in
     Settings.
   - **Keystore backing**: the Keystore key is created with StrongBox backing
     when the device reports `FEATURE_STRONGBOX_KEYSTORE`, falling back to
     TEE / software Keystore on `StrongBoxUnavailableException`. NexxPass
     reports the actual backing to the UI via `keyBacking()` and does not
     assume StrongBox is present. Backing varies by device.
   - **Invalidation**: if the device's biometric enrollment changes (new
     fingerprint added, all removed), `setInvalidatedByBiometricEnrollment`
     causes the Keystore key to be destroyed. NexxPass detects this via
     `KeyPermanentlyInvalidatedException`, tears down the enrollment (removes
     the Keystore key, the `biometric_meta` blob, and key slot 2 from the
     vault header), and informs the user clearly. It never silently
     re-enrolls.
   - This does not change any of the "not audited" statements above.
