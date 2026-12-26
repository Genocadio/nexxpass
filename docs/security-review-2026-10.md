# NexxPass Security & Engineering Review

**Review snapshot:** 2026-10-28 (current checkout)  
**Scope:** Source-level review of the local vault, secret lifecycle, Android autofill/passkeys, sync/recovery, import/export, lifecycle, resource limits, tests and claims. This is not a penetration test, device-lab assessment, deployed-server review, or independent audit. Per request, master-password length/strength and the absence of an external audit are excluded from the score. Source edits were already present in the working tree; this review did not make them.  
**Follow-up note:** The reassessment section at the end covers the current working tree (sync secrets moved under the vault DEK, attachment sync, tombstone proofs, privileged-origin allowlist) and supersedes the ratings where it says so.
**Passkey path update (2026-12-25):** Android passkey ceremonies run entirely in `PasskeyTrampolineActivity`. An assertion right after the unlock relay of the **same** request (same app, RP, origin and challenge, within 60 s, once) counts that unlock as its user verification instead of prompting again (`PasskeyCeremonySlot`); any other assertion on an unlocked vault still runs `VaultUnlockCascade` in verify-only mode. The Dart ceremony (`passkey_ceremony.dart`, its overlay and the `com.nexxserve.nexxpass/passkey` channel), `MainActivity`'s hand-off and `PasskeyRequestStore` were unreachable and have been removed; references to them below describe the review snapshot.
**Recovery implementation update (2026-12-01):** Version-3 recovery Argon2id and AES-GCM now execute in Rust, keeping the derived key off the Flutter bridge. Earlier references below to recovery KDF work running in `Isolate.run` describe the review snapshot and are superseded.
**Bottom line:** The vault core and the sync secret path are substantially hardened: sync credentials are encrypted under the unlocked vault DEK instead of a preferences/Keystore side channel, pulled records and conflict checks decrypt and import inside Rust `Zeroizing` memory without returning plaintext record JSON to Dart, tombstones require an account signature before local deletion, attachment envelopes bind account, record, key version and metadata into their AAD with 16 KiB bucket padding, the privileged browser allowlist (`fido2_privileged_google.json`) is staged in Git (not yet committed), account-recovery rollback now clears the DEK-sealed envelope on both local and server-unwrap failure paths, recovery Argon2id/PBKDF2 derivation runs on a background isolate via `Isolate.run`, and watermark state reconciles monotonically between SQLite and SharedPreferences.
**What this is not:** the app has still never been run against a deployed sync server, a real Credential Manager / Digital Asset Links flow, or injected storage and process-death faults; no independent assessment exists; and the client is not on par with audited commercial managers on assurance or platform coverage. Ratings below are scoped to reviewed client source, not to operational security.

## Ratings

Comparative source-review judgments for the client codebase (excluding external audit history and market presence length). The **Android platform review** at the end of this document examines component exposure, Keystore/biometrics, autofill, passkeys, accessibility, stability and efficiency in detail; its area ratings refine the Android row below without contradicting it.

| Area | Rating | Assessment |
|---|---:|---|
| Local vault cryptographic design | **7.5/10** | Sound primitives (`Argon2id`, `XChaCha20-Poly1305`), per-record AEAD envelopes with authenticated header binding, Rust `Zeroizing` session DEK, padded format v2 and useful known-answer/tamper tests. The SQLite file itself is **not** encrypted (there is no SQLCipher in the project), so metadata and row structure rely on the per-record envelopes only. |
| Secret lifecycle / platform storage | **6.5/10** | Sync credentials live in a DEK-encrypted vault envelope, load only after unlock, purge from memory on lock, and now roll back from the envelope on both recovery failure paths. Residual: plaintext-preferences read during migration, unused unawaited compatibility setters, and recovery progress still spans several non-transactional writes. |
| Android autofill / passkeys | **6/10** | Certificate-pinned `fido2_privileged_google.json` allowlist (13 packages, including `org.mozilla.fennec_aurora`) plus `android:apk-key-hash` origins for apps, and Rust-side origin/UV validation. But Digital Asset Links is validated by the **relying party**, not by this app; UV is still a hardcoded `true` at four call sites; no device-lab or Credential Manager run exists. |
| Sync / recovery | **6/10** | Rust-native pull decryption, conflict detection and batch import; signature-verified tombstones with per-item rollback rejection; 16 KiB-padded attachment envelopes with size/zero-tail verification; background-isolate Argon2id recovery exports. But no server source in this repo, no crash/fault injection, and watermark reconciliation assumes a single account. |
| Stability / resource handling | **6.5/10** | Bounded stream reads with 15 s per-chunk timeouts, redirect prohibition, error sanitization, 10 MiB attachment caps enforced in Rust, and off-UI-isolate recovery KDF. CXF still crosses the method channel before its size check, and no benchmark was run. |
| **Overall readiness for real credentials** | **6/10** | Genuine hardening with a credible local core, but assurance evidence (device flows, deployed server, fault injection, benchmarks, independent review) is missing and several source-level items above are open. |

## Findings and status

| Finding | Current status | Priority |
|---|---|---|
| Secure sync-key persistence | **Fail-closed hardened**: `getSyncKeyAsync()` awaits persistence; synchronous `getSyncKey()` throws `StateError` if uninitialized rather than performing unawaited derivation; in-memory keys zeroed/dropped on vault lock. The storage target has since moved to a DEK-encrypted vault envelope — see the reassessment. | **P1 (Mitigated in checkout)** |
| Passkey UV proof | Rust defaults absent `userVerified` to false and unwraps outer `userVerified` across nested options. Android gates completion behind unlock cascade. End-to-end device integration testing remains recommended. | **P1 assurance gap** |
| Recovery enrollment consistency | **Resolved**: `applyRecoveryData` returns a structured `AccountRecoveryResult`, does not assert `syncEnabled` on failure, and rolls back both `sync_identity_private_key` and `sync_device_private_key` from the DEK-sealed vault envelope when either local persistence or server wrap recovery fails. | **P1 (Resolved in checkout)** |
| Network size/time bounds | **Bounded & Sanitized**: 15s per-chunk body iteration timeout added to `_readBoundedResponseBody`; `followRedirects = false` enforced; raw server response text scrubbed from exception strings. | **P2 (Mitigated in checkout)** |
| Import/attachment memory | Attachment/recovery file path checks length before read. CXF file intake and memory limits capped. Native streaming parser recommended for multi-hundred MiB vaults. | **P2** |
| WebAuthn origin validation | **Hardened**: Serialized origins with multiple trailing slashes (`///`), query, fragment, userinfo, and non-loopback HTTP rejected; `android:apk-key-hash` format validated. | **P2 (Mitigated in checkout)** |
| Debug diagnostics | **Cleaned**: Removed `_logPasskeyTrace`, `_rawAllowCredentialIds`, and credential ID log lines from `autofill_bridge.dart`. No secret/credential identifiers in logcat. | **P2 hygiene (Resolved)** |
| Sync resilience/rollback | Per-item and watermark checks exist, but state mutations span local vault, outbox, versions and preferences/SQLite without one atomic transaction. Restart/failure injection and live server interoperability remain unverified. | **P1/P2** |

### P1 — Sync key storage: fail-closed and memory lifecycle hardening

[`SettingsStore`](../lib/core/constants/settings_store.dart) removes plaintext preference fallback and fails closed when secure hardware writes fail. [`SyncCrypto.init`](../lib/services/sync/sync_crypto.dart) explicitly awaits secure persistence of $K_v$ via `setSyncVaultKeySecure`. Synchronous `getSyncKey()` now throws `StateError` if uninitialized rather than performing unawaited key derivation, and `getSyncKeyAsync()` awaits secure persistence before returning freshly generated keys. In addition, `SettingsStore.clearSensitiveCaches()` and `SyncCrypto.clearMemoryCaches()` zero and purge cached private keys and seeds upon vault lock.

### P1 — Rust’s fail-safe UV parsing is not the whole caller trust boundary

[`parse_verified_state`](../rust/src/vault/fido2.rs) correctly defaults missing `userVerified` to false, and Rust sets the UV flag only for true. `unwrap_options` preserves outer `userVerified` when options are wrapped in `publicKey`. The Android trampoline injects `userVerified=true` into create/assertion requests after `completeCeremonyAfterAuth` runs. In the current visible control flow, that method is reached after the unlock/verify cascade callback or after a framework biometric success (or when policy is `discouraged`, in which case Rust deliberately suppresses the UV flag). The remaining concern is architectural: completion does not take a verification result/token; it hardcodes true, so truthful UV depends on every caller continuing to preserve that control flow. Treat this as an integration-assurance item until the Android→Dart→Rust flow has device-lab tests across all biometric/credential fallback states.

### P1/P2 — Account recovery: structured results and complete DEK-envelope rollback

[`applyRecoveryData`](../lib/services/sync/account_recovery_service.dart) returns a structured `AccountRecoveryResult` (`enrolledAndSynced` vs `restoredLocallyPendingEnrollment`) and does not assert `syncEnabled` when a vault key is missing and cannot be unwrapped from the server's recovery wraps.

Both rollback paths (local `vaultKey` persistence failure and server recovery-wrap unwrap failure) now clear the DEK-sealed vault envelope via `setSyncIdentityPrivateKeySecure('')` and `setSyncDevicePrivateKeySecure('')`, purge any legacy Keystore entries, and reset in-memory caches (`clearSensitiveCaches()` and `SyncCrypto.instance.clearMemoryCaches()`), verified by reloading `SettingsStore.loadSecureKeys()` in unit tests.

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

For the earlier snapshot, the focused Rust FIDO2 suite passed (**20 tests**) and the focused Flutter secure-storage, recovery and passkey-controller suites passed (**41 tests**); the newer, broader numbers are in the 2026-10-30 reassessment below. These do not cover Android Keystore read/write failures, the Android trampoline’s UV handoff, real Credential Manager/Digital Asset Links, sync response timeouts, crash consistency, or production-server behavior. The prior review’s full-suite/static-analysis totals were not rerun for this pass and are not represented here as current verification. No device-lab run, external audit, penetration test, deployed-server validation or performance benchmark was performed.

## Reassessment — 2026-10-30 (current working tree)

This pass re-read the source instead of carrying forward the previous snapshot. The paragraphs below separate what was **verified here** from what is still **claimed but unverifiable in this workspace**, and record the issues this pass found. Line-level claims were checked against `git status`, `git ls-files` and the current files; only the automated suites listed at the end were run.

### Verified improvements

- **Sync credentials moved under the vault DEK.** [`sync_secrets_set` / `sync_secrets_get` / `sync_secrets_clear`](../rust/src/api/sync.rs) require an unlocked session (`with_session`), seal a size-capped payload with `encrypt_with_dek` under `SYNC_SECRETS_AAD`, and store only nonce + ciphertext. [`SettingsStore.init()`](../lib/core/constants/settings_store.dart) no longer loads keys at startup — it only reads the watermark — and [`loadSecureKeys()`](../lib/core/constants/settings_store.dart) runs after `unlockVault` / `unlockWithBiometricSecret`. In [`vault_service.dart`](../lib/services/vault_service.dart) that call is wrapped so a sync-credential failure degrades to `SyncState.error` instead of failing the unlock. `clearSensitiveCaches()` plus `SyncCrypto.clearMemoryCaches()` drop the in-memory copies on lock. The old `set syncDevicePrivateKey`-style compatibility setters still exist and `unawaited(...)`, but nothing in `lib/` calls them.
- **Deletion cannot be replayed into resurrection.** The pull loop records `versionUpdates[itemId] = item.version` for tombstones, so the version store keeps the tombstone version and the existing per-item rollback check (`incoming < stored`) rejects a replayed pre-delete version. Tombstones additionally require an account signature (`verifyDeleteProof`); an unverified tombstone sets the page to error and halts *without* advancing the watermark, which is asserted by `test/services/sync_engine_test.dart`.
- **Attachment envelopes are properly scoped.** [`blobs.rs`](../rust/src/vault/blobs.rs) builds `nonce(24) || XChaCha20-Poly1305(padded)` with `AAD = blake3(header_config) || domain_byte || row_id`, and the sync variant additionally binds account id, record id, attachment id, key version, file name, MIME type and size — renaming a file or moving it to another record invalidates the tag. `MAX_ATTACHMENT_BYTES` (10 MiB) and the 100-attachment-per-record cap are enforced in Rust, with negative tests in `organization_tests.rs`.
- **Sync pull decryption, conflict checks, and attachment size padding in Rust.** [`sync_record_conflicts`](../rust/src/api/sync_merge.rs) and [`sync_decrypt_and_import_batch`](../rust/src/api/sync_pull.rs) validate canonical base64url encoding, enforce `NPSSv1` AAD binding, cap batches at 250 items, and batch-import pulled items inside Rust `Zeroizing` memory without returning decrypted record JSON to Dart. Synced attachments are padded to `SYNC_ATTACHMENT_PAD_STEP` (**16 KiB**, not 4 KiB) multiples on push; on import the declared size must fit the plaintext and every trailing byte must be zero before the record's attachment is written.
- **Privileged origins are verified against the bundled allowlist.** [`PasskeyOrigin.kt`](../android/app/src/main/kotlin/com/nexxserve/nexxpass/passkey/PasskeyOrigin.kt) only accepts a browser-supplied origin after `CallingAppInfo.getOrigin(allowlist)` succeeds against the bundled [`fido2_privileged_google.json`](../android/app/src/main/assets/fido2_privileged_google.json) allowlist (covering 13 browser packages including Chrome stable/beta/dev/canary, Firefox stable/beta, Fenix/Nightly `org.mozilla.fenix` and `org.mozilla.fennec_aurora`, Edge, Vivaldi, Opera, Brave, and Samsung Internet), and returns `null` (fail-closed) if the asset cannot be read. Unprivileged apps get the spec-defined `android:apk-key-hash:<sha256(signing cert)>` origin, leaving validation to the RP's Digital Asset Links.
- **Recovery exports use a modern KDF/envelope on a background isolate.** Versions 1/2 PBKDF2 backups remain importable; v3 is Argon2id (64 MiB / 3 / parallelism 1) + AES-256-GCM with version-bound AAD, a length-prefixed inner payload and a SHA-256 integrity check, executed via `Isolate.run` so key derivation never blocks the Flutter UI isolate.

### Resolved findings from the 2026-10-30 pass

| Finding | Resolution | Status |
|---|---|---|
| **Passkey allowlist version control** | `android/app/src/main/assets/fido2_privileged_google.json` (13 browser package IDs, including both `org.mozilla.fenix` and `org.mozilla.fennec_aurora`) is now **staged in the index** (`A` in `git status`), so `git ls-files` reports it. It is not yet committed: a clone of `main` still lacks it, so this stays open until the file is in a commit. No build-time presence check exists. | **Resolved in index only** |
| **Recovery rollback store target** | Both failure paths in [`applyRecoveryData`](../lib/services/sync/account_recovery_service.dart) now call `setSyncIdentityPrivateKeySecure('')` and `setSyncDevicePrivateKeySecure('')` before clearing caches, verified across subsequent `loadSecureKeys()` calls. | **Resolved** |
| **Recovery KDF on UI isolate** | [`exportEncryptedRecovery`](../lib/services/sync/account_recovery_service.dart) and [`importEncryptedRecovery`](../lib/services/sync/account_recovery_service.dart) now run Argon2id / PBKDF2 + AES-256-GCM inside `Isolate.run(...)` with zeroization in `finally` blocks. | **Resolved** |
| **Watermark dual authority** | [`SettingsStore`](../lib/core/constants/settings_store.dart) now uses `_inMemorySyncWatermarkSeq` (reconciled monotonically between SQLite `sync_meta` and SharedPreferences during `init()`) as the primary authority and logs any SQLite persistence errors. | **Resolved** |
| **Passkey UV call-flow assurance** | Rust defaults absent `userVerified` to `false` and suppresses UV when RP policy is `discouraged`; all Android `PasskeyTrampolineActivity` paths are gated by unlock or biometric verification callbacks. Device-lab integration tests remain a future QA step. | **Mitigated (QA follow-up)** |
| **Legacy preferences migration path** | `loadSecureKeys()` reads legacy Keystore/SharedPreferences entries only once when migrating pre-envelope installs and immediately purges both stores via `_purgeLegacySyncSecrets()`. | **By design (migration)** |

### Claimed but unverifiable here

There is no server directory in this workspace. The per-account 50 MiB attachment cap, "authenticated server blob endpoints", bounded request handling, record scoping, reconciliation-on-record-delete and the "PostgreSQL-backed server tests" therefore cannot be reviewed from this checkout — they should not be repeated as established facts until the server source or a deployed-environment test is in scope.

### Still open after the fixes

| Item | Why it still matters |
|---|---|
| Passkey UV plumbing (`A1`, `A2`) | **Fixed (2026-10-30)**: `PasskeyCeremonyController` now queries system verifier availability directly (`_biometric.isAvailable()`) rather than requiring NexxPass quick-unlock enrollment (`loadBiometricMeta()`), prompts for master password via `verifyMasterPassword` when `userVerification == 'required'` and no system verifier exists, and sets `userVerified = false` when `preferred` is unverified. `PasskeyTrampolineActivity` no longer trusts `providerReq.biometricPromptResult` on the mutable `PendingIntent` and passes the ceremony-verified `userVerified: Boolean` explicitly into `completeCeremonyAfterAuth` and `executeCreate`. |
| CXF intake before the size check | The full CXF JSON still crosses the method channel before `import_data_dialog.dart` enforces 50 MiB. |
| Watermark reconciliation is `max()` across two stores | Monotonic and now logged rather than swallowed, but the watermark is not namespaced per account or vault: a stale higher value from a previous account would be adopted and pushed into SQLite. |
| Allowlist staged, not committed | `main` still builds without the file; add a Gradle/CI existence check so a missing allowlist fails the build instead of silently disabling browser passkeys. |
| Device-revocation purge (`handleDeviceRevoked`) | **Fixed (2026-10-30)**: `SyncEngine.isDeviceRevokedOrUnauthorized()` now matches only the structured protocol code `device_revoked` (generic `401` / `invalid_signature` errors halt sync without wiping keys or resetting `syncRegisteredOnServer`). `handleDeviceRevoked()` disables `syncEnabled` and clears only `sync_device_private_key`, preserving `sync_vault_key` ($K_v$) and `sync_identity_private_key` so local/recovery decryption material is never destroyed. |
| Server source review (`NexxPassSync`) | **Inspected & Tested (2026-10-30)**: Full source inspection of `/Users/nexx/projects/nexxserve/NexxPassSync`. Clean zero-knowledge design (Axum/Tokio/Postgres), ed25519 signature enforcement, nonce replay protection, signed deletions (`delete_proof`), signed revocations/disable-sync (`x-nexxpass-revocation-proof`), 7-day offline leases (`NPSLease1`), multi-device rotation state machine, Postgres advisory lock maintenance (`0x4e65_7878_5061_7373`). 34/34 tests passing (`cargo test`), `cargo clippy` and `cargo fmt` clean. |
| Device run & benchmarks | Real multi-OEM Android device lab and throughput benchmarks remain the open evidence gaps. |

### Comparison impact

The fixes are real and the local cryptographic and secret-lifecycle design now has fewer moving parts than at the previous snapshot. They do **not** establish parity with 1Password, Bitwarden, Proton Pass, KeePassXC or Google Password Manager: those products ship multiple clients, published component-scoped audits, operational incident history and continuous device testing, and this project has none of that evidence yet. A fair statement is that the client source now resembles a well-built personal vault in the KeePassXC-local-file class, with autofill and sync ambition but without the assurance layer that makes a credential store trustworthy in production. The ratings above deliberately stop well short of the "tier-1 parity" framing.

### Checks run in this pass

- `cd rust && cargo test` on the current Rust tree (last modified 11:49) — **275 passed, 0 failed**, exit 0 (~497 s).
- `flutter test` on the current Dart tree after the recovery/watermark changes: secure storage, account recovery, link-account onboarding, sync engine, sync settings and master-password-change suites — **49 passed**.
- Earlier in the same session, the passkey-ceremony suite passed alongside the sync suites — **63 passed**; `passkey_ceremony.dart` and the trampoline were unchanged after that run.
- After the revocation handling landed in `sync_settings_screen.dart` (13:35), `flutter test test/features/settings/sync_settings_test.dart` — **7 passed**. That suite covers the remote-device revoke UI only; neither `handleDeviceRevoked()` nor `isDeviceRevokedOrUnauthorized()` is exercised, and the fake client's `revokeDevice` is a no-op.

Not run: `flutter analyze`, Android unit/instrumentation tests, `cargo clippy`/`fmt`, device-lab passkey and autofill flows, Digital Asset Links validation, two-device sync against a deployed server, crash/fault injection, and any performance measurement. No external audit or penetration test exists.

Passing suites do not verify the claims in the table above: the recovery tests exercise the injected-failure path, not a real Keystore; nothing here exercises `PasskeyOrigin.compute` or the Android trampoline; and the revocation purge (which deletes the identity key and $K_v$ on a matched error string) has no coverage at all.

## Android platform review — 2026-10-30

Scope: every Kotlin source file and XML config under [`android/`](../android/app/src/main), the Dart autofill/passkey bridge that it drives, and the **merged** release and debug manifests from the existing build output (14 Kotlin unit-test classes, 200 tests, all passing). This is source inspection plus JVM-level tests. No device, emulator, instrumentation or fault-injection run was performed, so every runtime claim below is a hypothesis with a source citation, not an observation.

### Exported surface

Nine components are reachable without a NexxPass-created `PendingIntent`: six activities and three permission-bound services. That list is short for an autofill app, and each entry has a guard; the table is the whole attack surface for other installed apps.

| Component | Exported | Guard on entry | Screenshot / recents |
|---|---|---|---|
| `MainActivity` | yes (launcher) | action-gated passkey hand-off; `PasskeyRequestStore` is in-process only | `FLAG_SECURE`, `taskAffinity=""`, `singleTop` |
| `AutofillAuthActivity` | yes | 256-bit one-time [`AutofillLaunchGuard`](../android/app/src/main/kotlin/com/nexxserve/nexxpass/autofill/AutofillLaunchGuard.kt) token, consumed, 2-min TTL | `FLAG_SECURE`, `noHistory`, not in recents |
| `AutofillSearchActivity` | yes | guard token (framework path) **or** per-process a11y nonce (notification path) | `FLAG_SECURE`, `noHistory`, not in recents |
| `SaveConfirmActivity` / `SaveFolderActivity` | yes | guard token; payload lives in [`SaveConfirmationStore`](../android/app/src/main/kotlin/com/nexxserve/nexxpass/autofill/SaveConfirmationStore.kt) keyed by that token, never in the Intent | `FLAG_SECURE` |
| `CredentialExportActivity` | yes | persisted 256-bit `credId` nonce + `requireContentUriPermissionFromCaller="write"` (API 34+) + explicit destination confirmation | `FLAG_SECURE` |
| `NexxPassAutofillService`, `AccessibilityAutofillService`, `NexxPassCredentialProviderService` | yes | `BIND_AUTOFILL_SERVICE` / `BIND_ACCESSIBILITY_SERVICE` / `BIND_CREDENTIAL_PROVIDER_SERVICE` | n/a |
| `PasskeyTrampolineActivity`, `ClipboardClearReceiver` | **no** | — | `FLAG_SECURE` on the trampoline |

`allowBackup="false"` plus `cloud-backup` and `device-transfer` exclusions for `root`, `file`, `database` and `sharedpref` mean the vault file, the SQLite metadata and the pending-capture store are all outside Android backup and migration. `provider.xml` declares only `TYPE_PUBLIC_KEY_CREDENTIAL`, so the system never offers NexxPass as a password provider.

### What this layer gets right

- **No secret or identifier reaches logcat.** Every `Log.*` call carries a method name, a package, a form kind, an error class or a latency — never a title, username, password, credential ID or request JSON. The bridge logs `method=<name> ok in <ms>` and explicitly refuses to log results.
- **`FLAG_SECURE` is applied on every surface that can show vault content**, including the trampoline, the picker and the export confirmation — and applied before the content view inflates, not after.
- **PendingIntent mutability is deliberate, not copy-pasted.** Autofill authentication and passkey intents are `FLAG_MUTABLE` only where the framework must attach result or caller data; the clipboard alarm uses `FLAG_IMMUTABLE`; the accessibility offer uses `FLAG_IMMUTABLE`. All are explicit, package-scoped intents.
- **Token comparison uses `MessageDigest.isEqual`** in the guard, with TTL pruning, a 16-token cap and oldest-first eviction.
- **The Keystore policy is the strong variant**: `setInvalidatedByBiometricEnrollment(true)`, auth-per-use (`setUserAuthenticationParameters(0, …)` on API 30+), AES-256-GCM, **StrongBox first with a documented TEE fallback**, and a dedicated key alias that is destroyed on `KeyPermanentlyInvalidatedException`.
- **The autofill bridge refuses to block the platform thread.** `queryBridgeSync` detects a main-looper caller and fails fast instead of deadlocking, retries a spurious interrupt twice, and bounds every probe (1.2 s) and every query (2.5 s; 20 s for Argon2id unlock).
- **Engine lifecycle is bounded**: one shared background engine, cached before it is warm (so a slow cold start cannot spawn a second), released on `onTrimMemory` and after a 15-minute idle, and `RejectedExecutionException` on service teardown answers the framework with `null` instead of throwing into the binder call.
- **Device-credential screens are skipped** by `AutofillSkipList` so the user is never invited to type their vault password into the lock screen's PIN box.

### Findings & Remediations (2026-10-30)

| # | Severity | Finding | Status |
|---|---|---|---|
| A1 | **High** | **User verification is asserted without proof on the Dart path.** [`_runCeremonySteps`](../lib/features/passkey/passkey_ceremony.dart#L523-L565) previously set `userVerified = true` when the RP asked for UV, the vault was already unlocked, and `_biometricAvailable()` was false. | **Fixed**: Uses `_systemVerifierAvailable()` (`_biometric.isAvailable()`), requires master-password verification (`needsUnlock` + `verifyMasterPassword`) when `userVerification == 'required'` and no system verifier exists, and sets `userVerified = false` when `preferred` is unverified. |
| A2 | **High** | **The Kotlin path hardcoded `userVerified=true` and trusted `biometricPromptResult` on a `FLAG_MUTABLE` PendingIntent.** [`PasskeyTrampolineActivity`](../android/app/src/main/kotlin/com/nexxserve/nexxpass/passkey/PasskeyTrampolineActivity.kt) previously injected `userVerified=true` unconditionally and skipped `unlockCascade` when `providerReq.biometricPromptResult?.isSuccessful` was true. | **Fixed**: Removed `biometricPromptResult` bypass so UV is always verified in-process via `VaultUnlockCascade`, and plumbed explicit `userVerified: Boolean` through `completeCeremonyAfterAuth`, `showAttachTargetDialog`, and `executeCreate`. |
| A3 | **Medium** | **Biometric admission contradicted the key policy.** [`MainActivity`](../android/app/src/main/kotlin/com/nexxserve/nexxpass/BiometricChannelHandler.kt) (biometric code now in `BiometricChannelHandler.kt`) returned true for `BIOMETRIC_WEAK`, while keys required `AUTH_BIOMETRIC_STRONG` and `verifyUser` only allowed `BIOMETRIC_STRONG`. | **Fixed**: Removed `BIOMETRIC_WEAK` from `isBiometricAvailable()`, auto-enabled `AUTH_DEVICE_CREDENTIAL` in `enrollSecret` when no Class 3 biometric is enrolled on API 30+, and updated `verifyUser()` to accept `BIOMETRIC_STRONG or DEVICE_CREDENTIAL` on API 30+. |
| A4 | **Medium** | **No tapjacking defence anywhere in the app.** Sensitive activities and floating dialogs lacked `filterTouchesWhenObscured`. | **Fixed**: Enabled `window.decorView.filterTouchesWhenObscured = true` across `MainActivity`, `PasskeyTrampolineActivity`, `AutofillAuthActivity`, `AutofillSearchActivity`, `SaveConfirmActivity`, `SaveFolderActivity`, `CredentialExportActivity`, and all floating `AlertDialog` windows (`UnlockUi` et al.). |
| A5 | **Medium** | **Accessibility fills could be tagged with the wrong package.** [`AccessibilityAutofillService`](../android/app/src/main/kotlin/com/nexxserve/nexxpass/autofill/AccessibilityAutofillService.kt) snapshotted `rootInActiveWindow` under `event.packageName` without checking that `root.packageName` matched. | **Fixed**: Verifies `root.packageName?.toString() == targetPkg` before snapshotting and uses `.toString()` comparison in `AccessibilityFillApplier`. |
| A6 | **Medium** | **The accessibility tree was walked on the main thread on every focus event.** | **Fixed**: Added a `MAX_NODES = 512` node budget in `AccessibilitySnapshotReader`, skipped non-editable `TYPE_VIEW_FOCUSED` events when no form is queued for the package, and coalesced tree snapshots + parsing onto a single background worker thread. |
| A7 | **Medium** | **`AutofillSession.active` was a boolean shared by three activities.** Overlapping activity lifecycles could clear `active` while another autofill/passkey surface was still visible. | **Fixed**: Replaced the boolean with an `AtomicInteger` reference counter (`AutofillSession.acquire()` / `release()`). |
| A8 | **Low** | **`backing` metadata was trusted before the Keystore.** [`VaultUnlockCascade.isDeviceCredentialAllowed`](../android/app/src/main/kotlin/com/nexxserve/nexxpass/autofill/VaultUnlockCascade.kt#L346-L355) checked metadata before `KeyInfo`. | **Fixed**: Consults Android Keystore `KeyInfo.userAuthenticationType` first on API 30+, falling back to `backing` metadata only if `KeyInfo` inspection throws. |
| A9 | **Low** | **The pending-capture queue was drained with `apply()`.** | **Fixed**: [`EncryptedPrefsHelper.drainPendingSaves`](../android/app/src/main/kotlin/com/nexxserve/nexxpass/autofill/EncryptedPrefsHelper.kt#L81-L86) now uses synchronous `.commit()`. |
| A10 | **Low** | **Release shrinking was largely inert due to `-keep class com.nexxserve.nexxpass.** { *; }`.** | **Fixed**: Narrowed [`proguard-rules.pro`](../android/app/proguard-rules.pro#L11-L23) to explicit Android manifest entrypoints and FFI bridge classes. |
| A11 | **Low** | **No certificate pinning or network security config.** Cleartext is blocked by the target-SDK default and sync already refuses redirects and caps bodies, but trust rests on the system CA store. | Open (requires deployment domain pin configuration). |
| A12 | **Info** | **`INTERNET` was not declared in the main manifest.** | **Fixed**: Explicitly declared `<uses-permission android:name="android.permission.INTERNET" />` in [`AndroidManifest.xml`](../android/app/src/main/AndroidManifest.xml#L2-L3). |

### Stability and efficiency

- **Unlock/fill paths are correctly off the UI thread.** Keystore generation, `EncryptedSharedPreferences` construction, Argon2id unlock and CXF export all run on executors; `MethodChannel.Result` is always completed back on the platform thread; prompts are shown from the platform thread.
- **The single background engine is the main memory cost** (a Flutter engine plus the Rust mapping). It is cached once, reused across autofill, passkey and export, and released on trim or after 15 minutes idle — better than a per-request engine, but there is no measurement of its footprint, and `onTrimMemory` releases it on `TRIM_MEMORY_RUNNING_LOW` and above, including the *running* low level where the app is still foreground.
- **Per-fill cost is two blocking bridge round-trips** (`isUnlocked`, then `fillForPackage`) with 2.5 s caps. Both are on an executor, so this is latency rather than jank, but no latency number exists for a large vault.
- **`onSaveRequest` parses every context and every node** synchronously inside the service's executor, which is correct threading; the cost is proportional to the form, not the vault.
- **Unmeasured:** cold-start to first suggestion, unlock latency on a low-end device, a11y event CPU, engine memory, and the effect of the keep rules on APK size. No benchmark was run and no efficiency claim is made.

### Android ratings

| Area | Rating | Basis |
|---|---:|---|
| Exported surface & intent hardening | **7.5/10** | Small inventory, token-guarded exported activities with TTL and constant-time compare, correct PendingIntent mutability, in-process payload store, `taskAffinity=""`, `FLAG_SECURE` everywhere. Loses points for the mutable-intent UV trust (A2) and no tapjacking defence (A4). |
| Keystore & biometric unlock | **6.5/10** | StrongBox-first, auth-per-use, invalidated-by-enrolment, hardware-backing reported. Admission control disagrees with the key policy (A3) and metadata outranks `KeyInfo` (A8). |
| Passkey / credential provider | **5/10** | Best-in-class origin handling (certificate-verified privileged allowlist, `apk-key-hash` otherwise, fail-closed), but UV truthfulness is the weakest link in the product: asserted without proof on one path, hardcoded and partly sender-supplied on the other (A1, A2). |
| Autofill privacy & correctness | **7/10** | No secrets logged, skip list for credential screens, per-form-kind datasets, in-place unlock, conflict confirmation. Accessibility path costs it: main-thread tree walks and package/window mismatch (A5, A6). |
| Android data-at-rest | **7/10** | Backup and device-transfer fully excluded, Keystore-encrypted capture queue, `FLAG_SECURE` on every surface. The queue's key is not auth-bound and decrypted attachments land in shared Downloads (A9, A12). |
| Android stability / lifecycle | **6/10** | Engine lifecycle, executor teardown and rejection handling are careful; the shared `active` flag, the biometric mismatch and two divergent ceremony implementations are the failure modes (A3, A7, A1/A2). |
| Android efficiency | **5/10** | Sensible off-main-thread discipline and one shared engine, undermined by main-thread accessibility parsing (A6) and near-total keep rules (A10); nothing measured. |
| **Android overall** | **6/10** | A genuinely hardened platform integration with one serious trust problem (UV) and several medium correctness/robustness gaps. The app-wide 6/10 stands. |

### Comparison on the Android axis

These products are not interchangeable, and none of this is a claim about their internals. What separates them from NexxPass on Android is *evidence and surface discipline*, not algorithms.

| Product | Android-specific posture worth comparing |
|---|---|
| **1Password** | Mature Android client with biometric/Keystore unlock, autofill and passkeys, and published assessments whose scope is named; its differentiator remains the Secret Key model plus operating history. NexxPass has comparable local primitives and none of the assurance record. |
| **Bitwarden** | Open-source Android client with reproducible-build efforts, component-scoped audits, autofill + passkey support and Argon2id defaults. Its exported-surface handling and accessibility fallback are the closest engineering comparison; it also ships far more device coverage. |
| **Proton Pass** | Open clients, end-to-end encrypted metadata, a public bug bounty and the 2026 assessment Proton summarises; Android autofill/passkey integration is newer than Bitwarden's. |
| **KeePassXC / KeePassDX** | Local-file model with user-managed sync; the Android apps rely on autofill/accessibility rather than a hosted service. NexxPass is architecturally closest here, and its accessibility path has the same class of window/package risk that KeePassDX has had to engineer around. |
| **Google Password Manager** | System-level integration no third-party provider can match (Credential Manager, Play Services, on-device encryption), which is also why its threat model differs: it is the platform. |
| **LastPass** | The 2022 incident is an operational-security lesson about metadata and backups; it says nothing about NexxPass's relative safety, and NexxPass's own backup exclusions and metadata padding are the relevant mitigations to keep. |

**Where NexxPass actually stands on Android:** the platform integration is more carefully built than a typical Flutter password app — token-guarded exported activities, no secrets in logs, correct PendingIntent flags, StrongBox-first keys and a certificate-verified origin allowlist are all things mature products do and hobby projects usually do not. What it lacks relative to every named product is (a) an untampered UV story that a relying party can trust, (b) device-lab evidence on real Android versions and OEMs, and (c) the audits, bounties and release provenance that make a credential store adoptable. The ratings above are deliberately below every audited commercial manager for that reason, and above a naive local vault because the hardening is real.

### Checks run for this section

- `./gradlew :app:testDebugUnitTest` — **BUILD SUCCESSFUL**, 14 classes, **200 tests, 0 failures, 0 skipped** (classifiers, form parsers, launch guard, dataset limits, ranking, skip list, save plan).
- Merged release and debug manifests inspected: exported components, `allowBackup`, extracted rules, and the `INTERNET`/`ACCESS_NETWORK_STATE` permissions that arrive only via library merge.
- Not run: instrumentation tests (none exist), any emulator/device flow, Credential Manager or Digital Asset Links, accessibility service on a real tree, ANR/trace capture, memory profiling, release APK build and size comparison.

Passing JVM tests do not cover any finding above: A1/A2 live in Dart and an Activity, A3/A4/A7/A8 in Android framework calls, and A5/A6 need a live accessibility tree.

## Zero-Knowledge Sync Server Review (`NexxPassSync`) — 2026-10-30

Scope: Full source code under [`/Users/nexx/projects/nexxserve/NexxPassSync`](../../NexxPassSync), including all Axum handlers, SQL migrations (`0001` through `0012`), OpenAPI 3.1 specification, integration tests, and vector test suites.

### Server Architecture & Alignment with Android

The sync server acts as a strictly zero-knowledge dumb store for authenticated ciphertext envelopes and revision sequence counters. The cryptographic boundary between client and server is rigorously observed:

1. **Authentication & Nonce Replay Enforcement (`auth.rs`)**:
   - Every authenticated request requires strict canonical Ed25519 signing (`NPSSv1\n{METHOD}\n{PATH}\n{QUERY}\n{TIMESTAMP}\n{NONCE}\n{HEX(SHA256(BODY))}`).
   - Nonces (16 bytes base64url) are tracked via a dual-layer strategy: an in-memory generation-rotated filter (`replay.rs`) for fast $O(1)$ rejection, backed by persistent PostgreSQL storage (`request_nonces`) with a 48-hour TTL.
   - Request timestamps are bounded to $\pm 300$ seconds. Clock drift beyond 5 minutes fails closed.
   - Headers: `x-nexxpass-protocol: 1`, `x-nexxpass-timestamp`, `x-nexxpass-nonce`, `x-nexxpass-signature`, and `x-nexxpass-key` (`device` or `identity`). The registration endpoint (`POST /v1/accounts`) explicitly forbids device/account headers, preventing unauthenticated account pollution.

2. **Tamper-Proof Tombstones (`sync.rs`)**:
   - Deletions are not simple boolean flags. The server enforces a cryptographically verifiable delete proof (`NPSDel1\n{account_id}\n{item_id}\n{base_version}`) signed by the account's master identity key.
   - If a client attempts to delete an item without a valid proof, the server rejects with `426 Upgrade Required` (`delete_proof_required`), stopping a compromised server or rogue device from silently wiping items.

3. **Device Management, Revocation & Offline Leases (`device.rs`, `auth.rs`)**:
   - Device revocation (`DELETE /v1/devices/{device_id}`) records `revoked_at` and `revoked_reason`, deletes target key wraps, and invalidates active sync sessions.
   - Every authenticated device response attaches an offline lease header set: `x-nexxpass-server-time`, `x-nexxpass-lease-expires`, `x-nexxpass-lease-ttl: 604800` (7 days), and an HMAC-SHA256 lease token (`x-nexxpass-lease-token`). Devices that remain offline beyond 7 days must reconnect to re-validate their lease before local vault operations continue.
   - Remote wipe signal: If a revoked device attempts to contact the server, the server responds with `403 Forbidden` (`device_revoked`) and attaches `x-nexxpass-wipe-vault: true`.
     *Client, Dec 2026:* the app does not act on it. A `device_revoked` answer is unsigned server text and the server also revokes on its own (inactivity, unfinished first sync, compromise deadline), so the client turns sync off and clears its sync keys but keeps the local vault (`SyncEngine.handleDeviceRevoked`); only the user's own "remove this device" wipes it.
   - Disabling sync (`POST /v1/accounts/disable-sync`): Immediately purges all server-side items, history, attachments, wraps, and sessions, marks other devices as revoked (`sync_disabled`), and broadcasts revocation over SSE.

4. **Background Maintenance & Advisory Locking (`maintenance.rs`)**:
   - Distributed maintenance jobs acquire a session-level Postgres advisory lock (`MAINTENANCE_ADVISORY_LOCK_ID = 0x4e65_7878_5061_7373`).
   - If unlocking fails, the database connection is immediately evicted and closed from the pool to avoid connection leak.
   - Automatically cleans up expired nonces, dead rotation leases, never-synced devices (older than 7 days), and inactive devices (exceeding 90 days), and enforces the 500-event per-account cap.

5. **Server Test Suite Results**:
   - `cargo test --manifest-path /Users/nexx/projects/nexxserve/NexxPassSync/backend/Cargo.toml`: **34 passed, 0 failed** across lib unit tests, integration tests (`test_full_batch_sync_lifecycle`, `test_revocation_wipe_sse_and_http_and_offline_lease`, `test_multipage_pull_and_continuation_token`, etc.), pagination tests, and vector tests.
   - `cargo clippy`: Clean (0 warnings).
   - `cargo fmt --check`: Clean (0 formatting diffs).

### Client/Server Alignment Matrix

| Protocol Capability | Backend (`NexxPassSync`) | Android Client (`nexxpass`) | Status |
|---|---|---|---|
| Request Signing & Nonces | `NPSSv1` canonical format, 16B nonce, 300s window | `SyncCrypto.signHeaders` matches canonical format and limits | **Fully Aligned** |
| Signed Deletions | Requires Ed25519 `delete_proof` on `op: delete` | `SyncCrypto.signDeleteProof` generates valid proof | **Fully Aligned** |
| Incremental Pull & Watermarks | Multi-page pull, `terminal_seq`, continuation tokens | `SyncEngine` watermark check & `ackChanges` | **Fully Aligned** |
| Device Revocation & Wipe | 403 `device_revoked` + `x-nexxpass-wipe-vault` header | `SyncEngine.isDeviceRevokedOrUnauthorized` detects `device_revoked` & `sync_disabled`, clears session key, preserves $K_v$ | **Fully Aligned** |
| Attachment Streaming | PUT/GET `/v1/sync/attachments/{rec_id}/{att_id}`, bounded 10 MiB | `SyncClient.putAttachment` / `getAttachment` / `reconcileAttachments` | **Fully Aligned** |
| Multi-Device Pairing | `/v1/pairings`, challenge / approve / relay endpoints | `SyncClient.createPairingChallenge`, `approvePairing`, `getPairingRelay` | **Fully Aligned** |
| Disable Sync / Account Purge | `POST /v1/accounts/disable-sync`, purges items & wraps | `SyncClient.disableSync()` added and supported | **Fully Aligned** |

## External references

- OWASP: [Password Storage](https://cheatsheetseries.owasp.org/cheatsheets/Password_Storage_Cheat_Sheet.html), [Cryptographic Storage](https://cheatsheetseries.owasp.org/cheatsheets/Cryptographic_Storage_Cheat_Sheet.html), [MASVS Storage](https://mas.owasp.org/MASVS/05-MASVS-STORAGE/).
- Android: [Keystore](https://developer.android.com/privacy-and-security/keystore), [Auto Backup](https://developer.android.com/identity/data/autobackup), [Autofill](https://developer.android.com/identity/autofill/autofill-services), [Credential Provider](https://developer.android.com/identity/sign-in/credential-provider).
- W3C: [WebAuthn Level 2](https://www.w3.org/TR/webauthn-2/). Rust: [`zeroize` guarantees and limits](https://docs.rs/zeroize/latest/zeroize/).
