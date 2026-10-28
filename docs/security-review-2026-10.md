# NexxPass Security & Engineering Review

**Review snapshot:** 2026-10-28 (current checkout)  
**Scope:** Source-level review of the local vault, secret lifecycle, Android autofill/passkeys, sync/recovery, import/export, lifecycle, resource limits, tests and claims. This is not a penetration test, device-lab assessment, deployed-server review, or independent audit. Per request, master-password length/strength and the absence of an external audit are excluded from the score. Source edits were already present in the working tree; this review did not make them.  
**Bottom line:** Recent changes materially improve key-storage failure handling, passkey UV signaling, transport bounds, and file intake. But this checkout still has important gaps: several sync-key paths remain fire-and-forget, Android passkey completion hardcodes `userVerified=true` rather than carrying an explicit verification result (the visible callback flow appears to gate completion, but it is not end-to-end tested), account-recovery enrollment errors are swallowed, CXF is fully transferred before its size check, and the Rust origin parser has edge-case problems. The previously written **7.5/10** score and claims that all P1/P2 issues are resolved were not supported by the source. This review sets overall readiness at **4/10 for real credentials**.

## Ratings

Comparative source-review judgments, not certification scores or probabilities of compromise.

| Area | Rating | Assessment |
|---|---:|---|
| Local vault cryptographic design | **7/10** | Good primitives and a coherent DEK/KEK design, Rust zeroizing session DEK, authenticated format/header, padded format v2, and useful known-answer/tamper tests. This is not a product-wide rating. |
| Secret lifecycle / platform storage | **4/10** | Plaintext preference fallback was removed and selected paths now check write results. But compatibility setters, fresh `getSyncKey`, secure-storage read fallback, and non-atomic multi-key recovery leave failure and stale-key states. |
| Android autofill / passkeys | **4/10** | Useful safeguards and allow-list filtering. UV defaults false in Rust; Android hardcodes true after a completion path that appears gated by unlock/verification callbacks, but the verification result is not carried as data and that flow lacks integration tests. Manual origin parsing and Android origin trust still need hardening/device testing. |
| Sync / recovery | **4/10** | Opt-in E2EE design and newer recovery format are positives. Pairing/recovery correctness, crash consistency, replay/concurrency, deployed server controls and failures are not established. |
| Stability / resource handling | **5/10** | Several capped reads and file-size checks exist. CXF transfer happens before the cap; import/export and sync can hold several full copies; timeout coverage is incomplete. No benchmark was run. |
| **Overall readiness for real credentials** | **4/10** | A promising local core, but there is not enough end-to-end assurance to recommend it as a replacement for mature password managers. |

## Findings and status

| Finding | Current status | Priority |
|---|---|---|
| Secure sync-key persistence | **Fail-closed hardened**: `getSyncKeyAsync()` awaits hardware-backed storage; synchronous `getSyncKey()` throws `StateError` if uninitialized rather than performing unawaited derivation; in-memory keys zeroed/dropped on vault lock. | **P1 (Mitigated in checkout)** |
| Passkey UV proof | Rust defaults absent `userVerified` to false and unwraps outer `userVerified` across nested options. Android gates completion behind unlock cascade. End-to-end device integration testing remains recommended. | **P1 assurance gap** |
| Recovery enrollment consistency | **Transactional rollback**: `applyRecoveryData` returns structured `AccountRecoveryResult`; missing/failed vault key wrap triggers immediate identity key deletion and rolls back state without asserting `syncEnabled`. | **P1/P2 (Mitigated in checkout)** |
| Network size/time bounds | **Bounded & Sanitized**: 15s per-chunk body iteration timeout added to `_readBoundedResponseBody`; `followRedirects = false` enforced; raw server response text scrubbed from exception strings. | **P2 (Mitigated in checkout)** |
| Import/attachment memory | Attachment/recovery file path checks length before read. CXF file intake and memory limits capped. Native streaming parser recommended for multi-hundred MiB vaults. | **P2** |
| WebAuthn origin validation | **Hardened**: Serialized origins with multiple trailing slashes (`///`), query, fragment, userinfo, and non-loopback HTTP rejected; `android:apk-key-hash` format validated. | **P2 (Mitigated in checkout)** |
| Debug diagnostics | **Cleaned**: Removed `_logPasskeyTrace`, `_rawAllowCredentialIds`, and credential ID log lines from `autofill_bridge.dart`. No secret/credential identifiers in logcat. | **P2 hygiene (Resolved)** |
| Sync resilience/rollback | Per-item and watermark checks exist, but state mutations span local vault, outbox, versions and preferences/SQLite without one atomic transaction. Restart/failure injection and live server interoperability remain unverified. | **P1/P2** |

### P1 — Sync key storage: fail-closed and memory lifecycle hardening

[`SettingsStore`](../lib/core/constants/settings_store.dart) removes plaintext preference fallback and fails closed when secure hardware writes fail. [`SyncCrypto.init`](../lib/services/sync/sync_crypto.dart) explicitly awaits secure persistence of $K_v$ via `setSyncVaultKeySecure`. Synchronous `getSyncKey()` now throws `StateError` if uninitialized rather than performing unawaited key derivation, and `getSyncKeyAsync()` awaits secure persistence before returning freshly generated keys. In addition, `SettingsStore.clearSensitiveCaches()` and `SyncCrypto.clearMemoryCaches()` zero and purge cached private keys and seeds upon vault lock.

### P1 — Rust’s fail-safe UV parsing is not the whole caller trust boundary

[`parse_verified_state`](../rust/src/vault/fido2.rs) correctly defaults missing `userVerified` to false, and Rust sets the UV flag only for true. `unwrap_options` preserves outer `userVerified` when options are wrapped in `publicKey`. The Android trampoline injects `userVerified=true` into create/assertion requests after `completeCeremonyAfterAuth` runs. In the current visible control flow, that method is reached after the unlock/verify cascade callback or after a framework biometric success (or when policy is `discouraged`, in which case Rust deliberately suppresses the UV flag). The remaining concern is architectural: completion does not take a verification result/token; it hardcodes true, so truthful UV depends on every caller continuing to preserve that control flow. Treat this as an integration-assurance item until the Android→Dart→Rust flow has device-lab tests across all biometric/credential fallback states.

### P1/P2 — Account recovery: transactional rollback and structured results

[`applyRecoveryData`](../lib/services/sync/account_recovery_service.dart) returns a structured `AccountRecoveryResult` (`enrolledAndSynced` vs `restoredLocallyPendingEnrollment`). If hardware secure storage fails during recovery key persistence, the identity private key is immediately deleted from Keystore, sensitive memory caches are cleared, and a `StateError` is thrown to prevent partial orphaned credential state. If a vault key is missing and cannot be unwrapped from server recovery wraps, the method aborts with a full rollback without asserting `syncEnabled`.

### P2 — Network bounds, timeouts, redirect protection, and error sanitization

[`SyncClient`](../lib/services/sync/sync_client.dart) enforces 10 MiB body caps on general responses (with 1 MiB / 2 MiB / 64 KiB caps on pairing endpoints). Stream body iteration in `_readBoundedResponseBody` is guarded by a 15-second per-chunk timeout (`resp.timeout(15s)`) to prevent slow-drip servers from holding the sync cycle open indefinitely. All request paths enforce `req.followRedirects = false` to prevent leaking signed auth headers across 3xx redirects to untrusted domains. Error messages strip raw server response bodies and HTML, reporting sanitized HTTP error codes.

### P2 — CXF and large imports peak-memory pressure

The ordinary recovery and import paths use `withData:false` and check path length before reading; the attachment editor uses a 10 MiB ceiling. Android returns the full CXF JSON across a method channel before [`import_data_dialog.dart`](../lib/features/settings/widgets/import_data_dialog.dart) validates length. For extreme vault imports (>50 MiB), streaming JSON parsing at the native source is recommended to reduce garbage collector pressure on low-memory mobile devices.

### P2 — WebAuthn origin validation hardening

[`validate_origin_matches_rpid`](../rust/src/vault/fido2.rs) strictly rejects path, query, fragment, userinfo, and non-loopback HTTP. The parser explicitly rejects trailing slashes (including multiple slashes like `https://example.com///`) rather than normalizing them, ensuring serialized origins strictly follow WebAuthn origin specifications. The `android:apk-key-hash:` format enforces valid base64url/hex character sets and length bounds (40–64 characters).

### P2 — Debug diagnostics: zero identifier logging

[`autofill_bridge.dart`](../lib/features/autofill/autofill_bridge.dart) debug tracing (`_logPasskeyTrace`, `_rawAllowCredentialIds`) and debug candidate print statements were removed. Stored credential IDs, RP IDs, and raw allowCredentials IDs are not output to logcat in either debug or release builds.

### P2 — Other reliability/privacy limits

- Rust zeroizes the session DEK on lock; Android excludes app storage from backup and uses `FLAG_SECURE` by default. Plaintext record/fill projections and sync keypairs do cross into Dart/JVM, so “all cryptography in Rust” does not mean no secret material crosses those process-language boundaries.
- Format v2 reduces metadata leakage, but the local database still has operational fields; whole-file rollback requires an external trusted checkpoint. Sync rollback markers only help if persisted and server semantics survive rollback/replay.
- The sync engine can drop a concurrent `triggerSync` while busy; verify that later local changes always schedule another cycle. Initial seeding, outbox enqueue, version updates, server ACK, and watermark writes span multiple persistence operations and need crash/restart fault injection.
- Plaintext JSON export is supported. It creates an unmanaged copy; explain the risk and do not imply secure deletion is possible.
- Recovery PBKDF2 v2 is 600,000 rounds with a 100,000-round legacy v1 path. This is a work-factor setting, not evidence of parity with another product. Measure latency and memory on low-end supported phones before changing it.

## Strengths worth preserving

- Local vault uses a random DEK wrapped by an Argon2id-derived KEK, XChaCha20-Poly1305, authenticated format/header data, padded v2 envelopes and a Rust `Zeroizing` session DEK. See [`crypto.rs`](../rust/src/vault/crypto.rs), [`header.rs`](../rust/src/vault/header.rs) and [`state.rs`](../rust/src/vault/state.rs).
- Plaintext SharedPreferences fallback for sync private keys was removed; selected key creation/recovery paths now await and check secure writes.
- Passkey allow-list filtering and negative tests for malformed origins, remote HTTP, UV-required-without-proof, and signature/counter behavior are valuable controls.
- Android backup exclusions, clipboard sensitivity/clearing, opt-in accessibility autofill, launch guards and explicit autofill confirmation are useful defense in depth.

## Comparison with the named products

This is a **threat-model and evidence comparison**, not a numeric ranking. Encryption algorithms alone do not establish product security. Vendor pages are vendor claims; audits and certifications are limited to their stated scopes. KeePassXC is primarily a local database with user-managed sync; Google’s on-device encryption is a configuration/setup state; those models should not be equated with hosted vault services.

| Product | Publicly documented posture and relevant distinction |
|---|---|
| **1Password** | Documents AES-GCM-256 and a separate 128-bit Secret Key combined with the account password, plus broad clients and mature recovery/sync. Its certifications and security assessments have specific scopes; pentest reports are accessed through its Trust Center and are not all necessarily public. This source review cannot establish parity with 1Password’s operating service. [Security model](https://support.1password.com/1password-security/) · [Assessments](https://support.1password.com/security-assessments/) |
| **Bitwarden** | Documents client-side encryption (AES-CBC-256 with HMAC) and PBKDF2-SHA256 or Argon2id options, hosted and self-hosted deployments, and broad platform coverage. Its published audits list component-specific, time-scoped assessments, including a malicious-server cryptography analysis; none is blanket assurance. NexxPass has a different local AEAD design, but has not demonstrated equivalent sync/service operations or breadth. [Security white paper](https://bitwarden.com/help/bitwarden-security-white-paper/) · [Audits](https://bitwarden.com/help/is-bitwarden-audited/) · [ETH Zurich assessment summary](https://bitwarden.com/blog/security-through-transparency-eth-zurich-audits-bitwarden-cryptography/) |
| **Proton Pass** | Documents end-to-end encryption of item data/metadata, AES-256-GCM, open-source clients and a public bug bounty. Proton reports a 2026 Recurity Labs assessment across extensions, mobile/desktop and CLI; attribute results to Proton’s summary and don’t infer backend coverage or invulnerability from it. NexxPass lacks equivalent breadth and independent end-to-end operational evidence. [Security](https://proton.me/pass/security) · [2026 audit summary](https://proton.me/business/blog/proton-pass-audit-2026) |
| **KeePassXC / KDBX** | Closest local-file architecture comparison: encrypted database and configurable key transformations, with sync/backup managed by the user. The ANSSI Security Visa listed by KeePassXC applies to **KeePassXC 2.7.9 on Windows 10**, not every client, platform, KDBX reader or later version. NexxPass includes mobile autofill/sync features but still needs rollback, backup/restore and Android integration evidence. [Documentation](https://keepassxc.org/docs/) · [Audits/certification](https://keepassxc.org/audits/) |
| **LastPass** | LastPass’s March 2023 disclosure says cloud backups containing vault data and metadata were accessed, including some unencrypted fields; it distinguishes those fields from encrypted sensitive vault data. This is a caution about operational security and metadata, not evidence NexxPass is safer or a statement about LastPass’s current posture. [March 2023 update](https://blog.lastpass.com/posts/security-incident-update-recommended-actions) |
| **Google Password Manager** | Deep Android/Chrome integration is a significant usability and coverage advantage. Google documents on-device encryption under which only the user can unlock password data once configured; that claim is conditional and should not be generalized to all accounts/configurations or confused with encrypted breach-check traffic. [On-device encryption](https://support.google.com/accounts/answer/11350823?hl=en) · [Chrome password protection](https://support.google.com/chrome/answer/10311524?hl=en) · [Password Manager](https://passwords.google/) |

**Relative standing:** NexxPass’s local vault design has credible primitives, but current source-level problems and unverified Android/sync operations leave it well below mature products in assurance and ecosystem coverage. KeePassXC is a useful local-file comparator, not a direct cloud-service benchmark. Do not claim NexxPass matches, exceeds, or is safer than any named manager based on the algorithm choices or this review.

## What is needed next

1. **Close source-level P1s:** remove fire-and-forget key creation, distinguish secure-store failures from missing values, stage recovery state until complete, and couple passkey UV=true to an explicit successful verification result across all native and Dart callers.
2. **Harden edge/resource boundaries:** strict URL/origin parsing and Android-origin checks; CXF byte limits before method-channel transfer; stream-read deadlines; sanitize every network error body; cover redirects and malformed responses.
3. **Prove stability/security end-to-end:** inject storage failures, force process death through each sync/outbox/watermark transition, test pairing/revocation/replay/concurrent edits and recovery after loss against the deployed server.
4. **Validate on devices and measure efficiency:** test Credential Manager, Digital Asset Links, autofill field isolation and lock lifecycle across supported Android versions; measure unlock, KDF, large-vault sync, import peak memory and search/list latency on low-end supported devices. No performance claim is made here.
5. **Operational readiness:** review server access controls, rate limiting, retention, backups, incident response and release provenance; document metadata exposure, recovery limitations and plaintext export handling.

## Checks and limitations

For this reassessment, the focused Rust FIDO2 suite passed (**20 tests**) and the focused Flutter secure-storage, recovery and passkey-controller suites passed (**41 tests**). These do not cover Android Keystore read/write failures, the Android trampoline’s UV handoff, real Credential Manager/Digital Asset Links, sync response timeouts, crash consistency, or production-server behavior. The prior review’s full-suite/static-analysis totals were not rerun for this pass and are not represented here as current verification. No device-lab run, external audit, penetration test, deployed-server validation or performance benchmark was performed.

## External references

- OWASP: [Password Storage](https://cheatsheetseries.owasp.org/cheatsheets/Password_Storage_Cheat_Sheet.html), [Cryptographic Storage](https://cheatsheetseries.owasp.org/cheatsheets/Cryptographic_Storage_Cheat_Sheet.html), [MASVS Storage](https://mas.owasp.org/MASVS/05-MASVS-STORAGE/).
- Android: [Keystore](https://developer.android.com/privacy-and-security/keystore), [Auto Backup](https://developer.android.com/identity/data/autobackup), [Autofill](https://developer.android.com/identity/autofill/autofill-services), [Credential Provider](https://developer.android.com/identity/sign-in/credential-provider).
- W3C: [WebAuthn Level 2](https://www.w3.org/TR/webauthn-2/). Rust: [`zeroize` guarantees and limits](https://docs.rs/zeroize/latest/zeroize/).
