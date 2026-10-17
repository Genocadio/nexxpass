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
   - **Clipboard Protection & Auto-Clear**:
     - Clipboard copies are marked sensitive via `ClipDescription.EXTRA_IS_SENSITIVE` (Android 13+) and `android.content.extra.IS_SENSITIVE` (Samsung One UI, API 26+).
     - Auto-clear employs a defense-in-depth model: an in-process `Handler` on the main looper for instant clearance while the app is active, paired with an OS-level `AlarmManager.setExactAndAllowWhileIdle` alarm routed to an unexported `ClipboardClearReceiver`. This ensures sensitive clipboard entries are cleanly wiped even if Android's low-memory killer (`lmkd`) terminates the app process while backgrounded.
   - Android Keystore is now in use for the device-bound biometric quick-unlock key slot (slot type 2, see §8). Other device-protected slots (e.g. recovery slot type 3) remain reserved for later evaluation.
   - **Android AutofillService (Task 4)** acts as a **read-only vault viewer**:
     - Filling is gated on an **unlocked vault session** (`is_unlocked()`); when locked, the popup shows only an "Unlock NexxPass and fill" authentication response and **no credentials** are exposed.
     - The service reaches the Rust bridge through a Dart isolate (the cached main engine, or a background `autofillMain` engine); both share the same process-wide Rust session, so the DEK never leaves Rust.
     - **Domain matching is the anti-phishing control**: records only ever match the page's URL domain (case-insensitive, subdomain-aware, Rust-side). A phishing site on a different domain receives no matching suggestions. Native apps without a URL fall back to all vault records (visible only to the user in the system popup).
     - Passwords are decrypted **per-record, only when a response that presents them is built**, never all at once, and are best-effort zeroed from Kotlin afterwards. The returned ciphertext/bytes never go to third parties.
     - SaveRequest is rejected. The AssistStructure is never logged.
     - **Accepted Architectural Risk (Android IPC Constraint)**: Android's `AutofillService` `FillResponse` framework contract requires concrete plaintext values for candidate inline chips and dropdown suggestions at response creation time. To balance inline autofill usability against IPC exposure in `system_server`, NexxPass caps candidate datasets at a maximum of **3 rows** (an 85% exposure reduction from the framework default). All additional vault records remain inaccessible to `system_server` until explicitly selected via an authenticated "Search NexxPass" intent.
   - **Passkeys / WebAuthn User Verification (UV) Policy**:
     - Origin matching is strictly validated in Rust against RP IDs per WebAuthn §5.2.2.
     - For requests specifying `userVerification: "discouraged"`, `FLAG_UV` is explicitly cleared (`0x00`).
     - For `preferred` or `required`, fresh verification via `BiometricPrompt` is requested whenever biometric hardware is available. If biometric hardware is absent, an active unlocked session bounded by the app's auto-lock window satisfies UV, matching the local-first password manager convention. (Residual trade-off: on devices lacking biometric sensors, physical access during an active auto-lock window can approve a passkey ceremony without a re-authentication prompt).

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

9. **Unlock-Attempt Throttling (Online Guessing)**:
   - **Scope, stated plainly**: this defends the *online* path — guesses
     submitted through the app's own verification API while the vault is locked.
     It does **not** defend an attacker who copies the vault file and guesses
     offline; that case rests on Argon2id cost and master-password entropy
     (see §2 and `threat-model.md`).
   - **One counter, every path**: `unlock_vault`, `verify_master_password`,
     `change_master_password`, `enroll_biometric_slot` and
     `migrate_vault_to_v2` all verify the master password, so all five go
     through a single throttled helper. A path that skipped it would be the way
     around the whole control.
   - **Backoff shape**: after `free_attempts` consecutive failures (default 3)
     the wait is `base × 2^(n-1)` seconds, saturating at `max_delay_secs`
     (default 1 s doubling to a 300 s ceiling). A successful verification clears
     both the counter and any open window.
   - **Ordered before the KDF**: the gate runs *before* `derive_kek`, so a
     throttled caller cannot make the app spend 64 MiB and a full Argon2id round
     per request. Without that ordering the throttle would be a denial-of-service
     amplifier rather than a defence.
   - **Fail closed**: if the failure/backoff state cannot be persisted, the error
     is surfaced rather than swallowed — silently dropping it would leave the
     throttle switched off exactly when the app is under stress.
   - **Tunable, but not by an attacker**: the policy is stored per-vault in
     `app_meta` and can only be changed from an unlocked session
     (`set_unlock_policy`); otherwise anyone able to drive the UI at a locked
     vault could raise `free_attempts` and switch the control off. Values are
     clamped in Rust (`UnlockPolicy::normalized`) — a zero delay is not
     representable and the ceiling is capped at 24 h. `unlock_policy()` and
     `unlock_throttle_state()` *are* readable while locked (they hold no secrets)
     so the unlock screen can show an honest countdown instead of reporting a
     wrong password for an attempt that never ran.
   - **Biometric unlock is intentionally exempt**: `S` is 32 `OsRng` bytes, so
     there is no guessing space for a backoff to slow down, and obtaining `S`
     already requires a Keystore-gated biometric prompt that the platform
     throttles itself. The two counters are independent in both directions — a
     vault throttled against password guessing still opens by biometric, and a
     wrong `S` never advances the master-password counter.
   - **Known limitation**: the counter cannot live inside the encrypted manifest
     (reading it requires the DEK that an unlock attempt is trying to obtain), so
     it sits in the plaintext `app_meta` row and is not covered by manifest
     tamper detection. An attacker able to *write* the vault file can zero it;
     such an attacker can equally copy the file and guess offline, where this
     control is irrelevant by construction. See `vault::throttle` module docs.
   - A vault created before this control existed gains its columns through an
     idempotent `ALTER TABLE` on first open and starts with the default policy
     and a clean counter.
