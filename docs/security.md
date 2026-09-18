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
   - **Android AutofillService (Task 4)** acts as a **read-only vault viewer**:
     - Filling is gated on an **unlocked vault session** (`is_unlocked()`); when locked, the popup shows only an "Unlock NexxPass and fill" authentication response and **no credentials** are exposed.
     - The service reaches the Rust bridge through a Dart isolate (the cached main engine, or a background `autofillMain` engine); both share the same process-wide Rust session, so the DEK never leaves Rust.
     - **Domain matching is the anti-phishing control**: records only ever match the page's URL domain (case-insensitive, subdomain-aware, Rust-side). A phishing site on a different domain receives no matching suggestions. Native apps without a URL fall back to all vault records (visible only to the user in the system popup).
     - Passwords are decrypted **per-record, only when a response that presents them is built**, never all at once, and are best-effort zeroed from Kotlin afterwards. The returned ciphertext/bytes never go to third parties.
     - SaveRequest is rejected. The AssistStructure is never logged.
     - Known platform limitation: the AssistFramework `FillResponse` dataset API requires concrete values at response build time, so passwords must be decrypted before the popup selection (not on exact-tap); a future per-dataset authentication refinement is tracked in status.md.

6. **Tamper Detection & Authenticity**:
   - Full AEAD associated data binding covers the format version, KDF parameters, salt, and record identity. v1 binds the record UUID + version; v2 binds the stable row id (`rid`) and keeps the version inside the encrypted envelope.
   - Vaults written by this build use **format v2**: padded record envelopes (size buckets to reduce metadata leakage), a padded manifest whose rollback counter lives inside the AEAD-protected payload, and an explicit `crypto_profile` byte with a compiled-in registry (unknown profiles are refused rather than downgraded).
   - Manifest integrity checks detect row deletions, phantom record insertions, bit-flips, envelope relocation, and version rollback. A whole-file rollback (older manifest *and* matching records) still requires an external last-seen pointer, deferred to the sync phase and documented in `vault-format.md` §8.6.
   - **Format migration**: `migrate_vault_to_v2` verifies the v1 manifest and every record *before* rewriting, performs the rewrite in a single transaction with a pre-migration backup, and `VACUUM`s afterwards to scrub freed v1 pages. Non-master key slots are dropped (their device-bound secret is not available to Rust) and must be re-enrolled.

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
