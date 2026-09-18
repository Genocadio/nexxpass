# NexxPass Vault/Key Architecture — Design & Review

**Status:** Design phase — all design decisions resolved (§7). **No cryptographic
implementation was changed by this document** — this is the review + design step
taken *before* extending any crypto surfaces (AGENTS2 guidance).

**Scope:** (1) Android Keystore key slot, (2) recovery mechanism, (3) format v2
metadata reduction.

---

## 0. Decisions (TL;DR)

| # | Decision | Rationale |
|---|---|---|
| D1 | Additive **factor slots** all wrap the same DEK (master password, device key, recovery code). | Matches existing slot headers (`slot_type` 1/2/3 already reserved); no key hierarchy rewrite. |
| D2 | **Fix slot-wrap AAD**: bind each slot's DEK wrap to the *stable header prefix + slot index*, not the full header. | Current full-header AAD makes slots mutually invalidating — adding slot 2 breaks slot 1, and master-password rotation breaks other slots (see §2.1). This is a **v1→v2 behavioral change** with a back-compat rule. |
| D3 | Recovery code = 256-bit random secret, shown once as a BIP-39 24-word phrase, stored only by the user. No KDF (full entropy → used directly as wrap key). | Stronger than any user-chosen password; **confirmed** — BIP-39 wins on human-factors, familiarity, and checksum error detection. |
| D4 | Device key (DK) in the Android Keystore wraps the DEK *via* the bridge; DK is treated like the master password (transient, Zeroized). The DEK itself never crosses FFI. | The Keystore key cannot leave the Keystore, and the DEK must not leave Rust — a short-lived per-device DK is the minimal bridge secret. |
| D5 | v2 hides *usage patterns* (counts, sizes, timestamps, contents) — not the fact that a vault exists (Kerckhoffs). Metadata reduction is bounded and honest. | Obfuscating "is a vault" is unhelpful; attackers identify ciphertext statistically. Focus on hiding counts/timing/sizes. |
| D6 | v2 keeps a small unencrypted `crypto_profile_id` instead of individual KDF/AEAD parameter fields. | Shrinks metadata while keeping unlock bootstrap cheap and parameter-downgrade attacks impossible (profile + AAD binding). |
| D7 | v2 stores records as padded AEAD **envelopes** (no plaintext uuid/updated_at/version columns; size-bucketed padding ON by default; decoy rows OFF by default, opt-in). | Removes per-record timing, count, and size metadata leaks while shipping a sane default cost profile. |
| D8 | **Rollback detection:** encrypted monotonic sequence counter + decrypt-time verification. Optional **fast-fail** last-seen version pointer is stored outside the blob at the DB level — **never in the unencrypted header** — to preserve metadata privacy. | Whole-vault replay stays detectable without leaking more metadata into the header. |
| D9 | **KDF profile registry:** a single `crypto_profile` byte resolves a fixed {kdf_id, params, aead_id} tuple from a small, extensible registry; new profiles are added without changing the header layout. | Cryptographic agility without breaking file structure; slot-AAD binding makes param downgrade impossible. |
| D10 | **v1 vaults are migration-only** — no in-place v1 slot-AAD patching or dual-rule writes on v1 files. | Minimizes legacy code and attack surface; single, well-tested migration path. |
| D11 | **Single-device assumption** for the Keystore slot in v2. Model stays multi-slot-capable (multiple type-2 slots, distinct `slot_id`, each wrapping the same DEK) so future multi-device sharing adds slots, not a format change. | Ships a robust single-device path first; reserves layout structure for multi-device later. |

Non-goals for this phase: cloud recovery/account sync, hardware (FIDO) second
factors, exporting vaults.

---

## 1. Current Architecture — Review

### 1.1 What exists (from code, `rust/src/`)
- **Storage:** single SQLite DB (WAL), tables `vault_meta`(header BLOB),
  `records`(uuid PK, nonce, ciphertext, record_version, updated_at),
  `manifest`(manifest_version, nonce, ciphertext).
- **Key hierarchy:** master password → Argon2id(header params, salt) → KEK →
  XChaCha20-Poly1305 → DEK. DEK (32 B) encrypts the manifest
  (AAD = full header) and every record (AAD = `blake3(header)||uuid||version`).
- **Header (v1):** `magic=NEXXVLT\0`, `format_version=1`, `kdf_id=1`,
  `kdf_memory_kib=65536`, `kdf_iterations=3`, `kdf_parallelism=4`,
  `kdf_salt[16]`, `aead_id=1`, `slot_count`, slots of 74 B
  (`slot_id, slot_type, nonce[24], wrapped_dek[48]`).
- **Slots:** `slot_type` 1 master-password (used), 2 Android Keystore and
  3 recovery (reserved, unused).
- **Session:** `VaultSession { dek: Zeroizing<[u8;32]>, db_path }` in a process
  global `Mutex<Option<…>>`; DEK never crosses FFI.
- **Rotation:** `change_master_password` re-wraps only the master slot, re-encrypts
  every record (record AAD changes with the header), refreshes manifest hashes,
  all in one SQLite transaction; DEK unchanged so an open session stays valid.

### 1.2 Strengths (confirmed)
- DEK confined to Rust, `Zeroizing` everywhere; master password wiped in Dart and Rust.
- Records fully encrypted (title/username/URL too); list view only crosses FFI with
  non-sensitive fields.
- Manifest + per-record AAD give deletion/rollback/bit-flip detection (tested).
- `change_master_password` atomicity and crash-safety design are sound.
- Argon2id + XChaCha20-Poly1305 binding to header defeats parameter downgrade.

### 1.3 Review finding (critical for multi-slot) — the slot-AAD trap
`header_aad_for_slot` zeroes only **the target slot's** `wrapped_dek` and uses the
full serialized header — including **every other slot's** bytes — as AAD.

Consequences if we naively add slots today:
1. **Adding slot 2 changes the header** → slot 1's wrap AAD (full header incl. the
   new slot) no longer matches the AAD used at create time → **master-password
   unlock breaks** unless the master slot is re-wrapped simultaneously.
2. **`change_master_password`** (needed by any rotation) re-wraps only the master
   slot → existing keystore/recovery slots become undecryptable afterward.

So the *only workable multi-factor model* requires the slot-wrap AAD to be a
**function of stable header fields + slot index**, independent of other slots'
contents (D2). Today there is exactly one slot, so **this is latent, not an
exploitable flaw** — but it must be fixed *in the format*, which is why the
design lands in a v2 header.

Needed compatibility rule: existing v1 vaults keep using the v1 slot-AAD rule;
slots created by v2 software on a v1 vault would be ambiguous. Therefore the
binary can present itself as the newer format (with a compatibility shim for
reading v1), and v1 vaults get migrated (§6) rather than patched in place.

### 1.4 Other review notes
- **Session survives rotation** (`change_master_password` keeps the DEK and the
  header is reloaded per operation) — good; multi-slot designs must preserve this.
- **`manifest_version` is stored as a plaintext column** — it is metadata; see
  §6 for v2 treatment.
- **Timestamps (`updated_at`) are plaintext in `records`** — a real usage-pattern
  leak, removed in v2.
- Slots use XChaCha nonces of 24 B; a 12- or 16-B GCM nonce would only need 12/16
  B, but the field is fixed at 24 B — fine for both current and Keystore use.

---

## 2. Design: Additive Factor Slots

### 2.1 Unified model
Every credential factor (master password, device key, recovery code) results in a
**wrapped copy of the same DEK**, stored in one 74-B slot:

```
DEK (32 B, generated once per vault)
  ├─ slot type 1  wrapped under KEK_mp   = Argon2id(master password, header)
  ├─ slot type 2  wrapped under DK       = 256-bit device key (Keystore-protected)
  └─ slot type 3  wrapped under KEK_rc   = recovery code (256-bit, user-held)
```
Unlock succeeds if **any** slot unwraps to a valid DEK. All slots are optional;
a vault can have any non-empty subset of {1,2,3}.

### 2.2 Fixed slot-wrap AAD (D2)
For a slot with 0-based index `i` and header serialized as `H`:

```
slot_aad(i) = H[0..42]  ||  byte(i)
            = magic || format_version || kdf_id || params || salt || aead_id || i
```
- Independent of all slot contents (including the target slot's nonce/ciphertext).
- Still binds the wrapped DEK to the KDF params + salt + AEAD id (no downgrade).
- Adding/removing/cloning slots never invalidates other slots.
- Master-password rotation (same prefix, new DH… nothing changes) keeps
  keystore/recovery slots valid.
- Rare prefix changes (e.g., a future KDF-param upgrade) require re-wrapping
  **all** slots — a guarded, rare operation (see §6.5).

> If `format_version` changes (v1→v2), it is part of the prefix, so v1 and v2
> slots use different AADs by construction. Back-compat: v1-unlock keeps the v1
> full-header rule; migration merely decrypts with the old rule and re-creates
> slots with the new rule.

---

## 3. Android Keystore Key Slot (slot type 2)

### 3.1 Trust model
- The Android Keystore (hardware/TEE-backed where available) holds a key that
  **never leaves** the Keystore; it only wraps/ unwraps a per-vault **device key
  (DK)**, 256-bit, random.
- DK is the secret that crosses FFI at enrollment/unlock — same trust boundary as
  the master password (transient, Zeroized, wiped in `finally` in Dart).
- The DEK itself still never leaves Rust.
- **Single-device assumption (D11):** v2 ships one Keystore slot. The slot
  layout is replicated per device (multiple type-2 slots, unique `slot_id`, each
  wrapping the same DEK), so multi-device sync simply *adds* slots later — no
  format/header change.

### 3.2 Layered wrapping
```
Rust:   slot2.wrapped_dek = XChaCha20-Poly1305(key = DK, msg = DEK, aad = slot_aad(2))
Kotlin: keystore_file_blob = AES-GCM(key = KeystoreAlias, msg = DK, aad = b"nexxpass/ks/v2")
```
- `keystore_file_blob` (GCM nonce||ct) is stored **Android-side**
  (`noBackupFilesDir/keystore_slot.bin`, excluded from backup), not in the Rust DB,
  because it is a device/OS-specific artifact, not part of cross-platform vault
  semantics. The DB's slot 2 contains the Rust-managed DEK wrap only.
- At unlock: Kotlin unwraps DK from the blob with the Keystore key → DK bytes →
  FFI → Rust→ unwraps slot 2 → DEK.

### 3.3 Keystore configuration (Android, design)
- `KeyGenParameterSpec` **AES/GCM/NoPadding**, `PURPOSE_ENCRYPT|DECRYPT`,
  256-bit random.
- Default `setUserAuthenticationRequired(true)` + a short
  `setUserAuthenticationValidityDurationSeconds` (e.g., 5 s) so unlocking via
  this slot requires a screen credential/biometric.
- `setInvalidatedByBiometricEnrollment(true)` (so removing biometrics disables
  the slot); document that this is a deliberate availability-vs-security trade.
- Both options (with/without user-auth) exposed in Settings as a later feature.

### 3.4 Flows
**Enroll** (vault already unlocked with master password):
1. UI consent → Kotlin pre-creates the Keystore alias (fails cleanly if TEE
   unavailable/derived).
2. Rust: `enable_device_slot_v2()` → generate DK (OsRng), wrap DEK into slot 2
   (AAD = `slot_aad(2)`), commit header + manifest-version bump **atomically**.
3. Kotlin: `AES-GCM(KeystoreAlias, DK)` → persist blob.
4. If step 3 fails, Rust `disable_device_slot_v2()` removes slot 2 (also atomic)
   and the feature is reported unavailable — the vault is left consistent.

**Unlock with device:**
1. Kotlin unwraps DK from blob using the Keystore key (triggers biometric if
   configured).
2. DK → FFI → `unlock_vault_dek_slot_v2(dk_bytes)`:
   read header, find slot type 2, `slot_aad(2)`, unwrap → DEK.
3. Verify manifest (same as master unlock), open session, wipe DK.

**Disable:** `disable_device_slot_v2()` removes slot 2 (atomic). Leave the blob
for re-enrollment? No — delete blob to avoid stale state.

### 3.5 Failure handling
- **Keystore key invalidated** (biometric re-enroll, factory reset, re-sign):
  device unlock fails → fall back to master/recovery. On next successful master
  unlock, detect stale slot 2 and prompt to re-enroll.
- **Blob missing/corrupt:** same fallback; do not block master unlock.
- **Recovery-adjacent:** locking is unchanged; auto-lock on background still
  clears the DEK.
- Never switch to "no password" mode: slot 2 supplements slot 1; it never
  replaces the requirement that at least one factor exists.

### 3.6 API surface (design-only; no code yet)
- `enable_device_slot_v2() -> Result<(), NexxError>`
- `disable_device_slot_v2() -> Result<(), NexxError>`
- `unlock_vault_device_slot_v2(device_key: Vec<u8>) -> Result<(), NexxError>`
- `device_slot_enabled() -> bool`
All under `rust_input: crate::api`; `Vec<u8>` surfaces as `Uint8List` (current
bridge behavior).

Initial threat-model effects: "Stolen device (locked)" improves (hardware-key + 
optional biometric gate for slot 2); "Malicious app" unchanged (runtime
compromise still reads memory when unlocked).

---

## 4. Recovery Mechanism (slot type 3)

### 4.1 Recovery code
- `R ← OsRng` 32 bytes (256-bit). Encode as a **BIP-39 24-word phrase**
  (standard wordlist, checksummed → typo detection, offline-usable).
- Because R is uniform and high-entropy, it is used **directly** as the slot-3
  wrap key (no Argon2id — a KDF would add nothing and cost nothing here, but is
  unnecessary; note this decision and the reasoning in code comments).
- Code is never stored by the app; shown **once** on a dedicated screen
  (FLAG_SECURE active), user writes it to paper/offline storage.

### 4.2 Enrollment / confirm / revoke
- Enrollment requires an unlocked session (master or device factor).
- **Confirm step:** user re-enters the phrase; NexxPass attempts a dry-run
  unwrap of a temporary slot-3 wrap *in memory* (no DB write) → only on success
  commit slot 3. Prevents a mistyped code from being persisted as the slot.
- `revoke_recovery_slot_v2()` removes slot 3 (atomic).
- Rotation policy: if a code is ever suspected of exposure, revoke it and issue a
  fresh one; after **using** the code to unlock, prompt the user to set a new
  master password and rotate the code.

### 4.3 Unlock flow
`unlock_vault_recovery_v2(phrase: String)`:
- Normalize phrase (lowercase, collapse spaces, validate BIP-39 checksum →
  early "wrong code" without any crypto cost).
- Derive 32-B key = R (word list → BIP-39 entropy bytes, take first 32 bytes).
- Find slot type 3 → `slot_aad(3)` → unwrap DEK → verify manifest → session.
- **Throttling:** ~2^256 keys makes guessing moot; a short linear backoff (e.g.,
  1 s + 4 s after N consecutive failures) covers typos without a persisted
  counter (document why persist is unnecessary — offline brute force does not
  apply to a random key).

### 4.4 What recovery does NOT provide
- No cloud account recovery, no remote password reset, no "forgot" path.
- Losing both master password and code = permanent data loss (unchanged UX).
- Recovery does not weaken at-rest security: the code is as strong as the vault
  itself; threat-model row "Stolen device" unchanged in kind, master-password
  strength requirement now complemented by an optional non-human factor.

### 4.5 API surface (design-only)
- `generate_recovery_code_v2() -> Result<RecoveryCode, NexxError>` (contains the
  phrase + a confirmation token used by step 2)
- `confirm_recovery_code_v2(command: RecoveryCodeCommand) -> Result<(), NexxError>`
- `revoke_recovery_code_v2() -> Result<(), NexxError>`
- `unlock_vault_recovery_v2(phrase: String) -> Result<(), NexxError>`

---

## 5. Recovery support in threat/review board
Rows in `docs/threat-model.md` marked "not implemented yet" (Sync, Browser/
autofill) stay that way; the "Offline password guessing" row gains: non-master
factors are uniform-random (no guessing). "Backup exposure": the Android
keystore blob lives in `noBackupFilesDir` so it is excluded from backup; slot
blobs contain no DEK.

---

## 6. Format v2 — Metadata Reduction

### 6.1 Honest threat statement (D5)
An attacker who obtains a copy of the vault DB *already knows* it is a structured,
encrypted record store. Obfuscating `NEXXVLT\0` or table names buys nothing. **The
v2 goal is to hide what the vault *contains/patterns**: the number of records,
their sizes, edit timestamps, and any per-record identifiers** — while keeping a
minimal, cheap unlock bootstrap.

### 6.2 Metadata inventory (v1 today)
| Data | Visible? | Relevance |
|---|---|---|
| magic, format_version, kdf_id, kdf params, aead_id | Yes (header) | Identifies software/params — low sensitivity; profile (D6) trims it |
| kdf_salt | Yes | Needed at unlock; not sensitive |
| slot_count, slot_id/type, nonces, wrapped_dek blobs | Yes | Reveals factor setup {master?, device?, recovery?} |
| manifest_version | Yes (column) | Write counter — usage pattern |
| per-record uuid, nonce, ciphertext, record_version, updated_at | Yes | **Count, size→length correlation, edit timing per account** |
| schema/table names | Yes | Identifies app |

### 6.3 v2 header (candidate)
```
0    magic′        [4 B]      (remain short; value TBD, kept constant per version)
4    format_version u16        = 2
6    crypto_profile u8         opaque ID → {kdf_id, params, aead_id} from an
                               extensible registry (D9); adding a profile needs
                               no layout change; bound into slot_aad(i)
7    kdf_salt       [16 B]
23   reserved       [1 B]      (future proofing; zero-fill validated)
24   slot_count     u8
25   slots          (74 B × N)  unchanged layout; AAD per §2.2
```
- Parametric downgrade remains impossible: the profile is inside `slot_aad(i)`.
- Migration of params later = register new profile + re-wrap all slots (§6.5).
- `magic′` shortening is cosmetic; it stays a stable discriminator for the parser.

### 6.4 v2 records & manifest (candidate)
**Records become AEAD envelopes** (D7):
```
records(rid INTEGER PRIMARY KEY AUTOINCREMENT, envelope BLOB)
envelope = AEAD( key=DEK, msg = pad( json{uuid,title,username,password,url,notes,
            totp, tags, created_at, updated_at, version} ), aad = blake3(header) || rid_le_u64 )
```
- No plaintext uuid/updated_at/version/nonce columns → count still visible as row
  count, but nothing per-account is readable or linkable, and timing is hidden.
- **Size bucketing (D7):** pad every envelope to a fixed minimum (e.g., 512 B,
  multiples of 32 B) — **ON by default**. It is a core v2 pillar (Kerckhoffs
  scope) and the perf/storage cost is negligible for a personal vault.
- **Decoy rows (D7/D2):** optional random envelopes (contents random; ignored by
  list) to raise the effective count floor. **OFF by default for v2.0** — an
  advanced toggle for high-threat-model users, since default-on ships storage
  and processing overhead most users don't need.
- **List view:** decrypt all envelopes on open (build in-memory index). Fine for a
  local personal vault (hundreds of records); revisit if scale demands an
  encrypted secondary index later.
- **Manifest:** keep (uuid → {version, hash}) but encode entries **fixed-size and
  pad the ciphertext to a ceiling** so manifest size stops correlating with count.
  `manifest_version` moves inside the encrypted manifest (no plaintext column);
- **Rollback detection (D8):** a monotonic sequence counter lives *inside* the
  encrypted manifest and is checked on every unlock (decrypt-time detection of a
  rolled-back snapshot). For fast-fail without decrypting, the app may keep a
  **minimal external pointer** (e.g., last-seen manifest sequence) in app-local
  storage **at the DB level — never in the unencrypted header** — so header
  metadata stays minimal/privacy-preserving.
  pre-decrypt rollback detection now relies on... **open question** (see §7 — may
  accept that whole-file rollback is only detectable post-decrypt or by the user).

### 6.5 Migration path (v1 → v2)
- Reader supports both formats; `format_version` gates parsing. Unlock uses the
  slot-AAD rule **of that version**.
- **v1 is migration-only (D10):** existing v1 files are read with the v1 slot-AAD
  rule and migrated; there is no in-place v1 slot patching or dual-rule writing
  against v1 files. This keeps one well-tested migration path and shrinks legacy
  code/attack surface.
- `migrate_vault_to_v2()` (design): require unlocked session; decrypt all records
  + manifest with v1 rules; build v2 envelope rows; write v2 header; bump
  manifest; **single transaction**, then a post-commit marker (`PRAGMA
  user_version` or a `meta` row) — reader refuses downgrade.
- Keep a pre-migration copy (`vault.bak`) for one session; delete on success.
- Migration must be covered by tests: v1 fixture unlock, migrate, re-unlock under
  v2, tamper checks still pass, crash-safety (interrupt between steps → reader
  state consistent because the transaction is atomic and version-gated).

### 6.6 Expected metadata delta (v2)
| Area | v1 | v2 |
|---|---|---|
| Header | full KDF/AEAD fields | `crypto_profile` |
| Records | uuid/updated_at/timestamps plaintext | encrypted envelope, padded |
| Record count | exact via rows | exact rows + optional decoys |
| Manifest size | ∝ record count | padded to ceiling |
| manifest_version | plaintext column | encrypted |

---

## 7. Decision Log (all resolved)

| # | Topic | Decision |
|---|---|---|
| Q1 | Rollback detection | Decrypt-time detection using a **monotonic sequence counter inside the encrypted manifest**. Fast-fail via a minimal **external last-seen pointer at the DB level** when worth it — **never in the unencrypted header** (metadata privacy). |
| Q2 | Decoy records | **OFF by default (opt-in)** for v2.0; default-on would add storage/processing overhead for most users. Advanced toggle for high-threat-model users. |
| Q3 | Recovery encoding | **BIP-39 24-word phrase.** Human-factors ergonomics, familiarity, checksum error recognition beat raw base-32 for offline recovery. |
| Q4 | KDF profile set | **Extensible registry byte** (`crypto_profile` → tuple) for cryptographic agility without future layout changes; single Argon2id profile initially. |
| Q5 | Keystore slot count | **Single-device assumption for v2.0**; type-2 layout is per-device-slot replicable (multiple slots, same DEK), reserving the structure for future multi-device sharing. |
| Q6 | v1 vaults | **Migration-only.** No in-place v1 slot-AAD patching; one tested migration path keeps legacy code and attack surface minimal. |
| Q7 | Record padding | **ON by default.** Padding record lengths is a core metadata-reduction pillar; cost is negligible for a personal vault. |

No further open questions block the design. Implementation begins only when a
phase's review gate is accepted.

---

## 8. Phased Implementation Plan (order; no crypto code in this task)

- **Phase 0 — this review/design + decision log.** ✅

Note: decisions were signed off (see `vault-format.md` §8.10) and Phases 1 and 4
were implemented together in one migration (single v1→v2) to avoid two schema
migrations for existing users. Phases 2 and 3 remain.
- **Phase 1 — v2 header + fixed slot AAD + dual-version reader + migration.** ✅
  Implemented: `crypto_profile` registry, `slot_aad = config || index`, dual
  reader, transactional verified `migrate_vault_to_v2`. The change-master-password
  round-trip now verifies biometric slot 2 survives rotation under v2.
- **Phase 2 — recovery slot (trusted, Rust-only).** Pending. Core + UX (enroll/
  confirm/revoke/recover). Threat row updated.
- **Phase 3 — Android Keystore slot.** Keystore slot type 2 already exists for
  biometric unlock; multi-device slot replication / stale-slot fallback UX still
  pending.
- **Phase 4 — v2 record envelopes + manifest padding + decoys.** ✅ Padded record
  envelopes, padded/encrypted manifest version, and integrity tests implemented.
  Decoy records remain opt-in and unimplemented (Q2).
- Each phase ends with: `cargo test`+clippy, flutter tests, on-device
  integration test, threat-model entry update, and a review gate. Nothing ships
  "unreviewed" or without the matching test.

---

## 9. Test plan sketch (all phases)
Rust:
- KATs for slot-AAD construction (stable prefix), recovery-code normalization
  (BIP-39), Keystore-blob AES-GCM (Wycheproof AES-GCM vectors).
- Multi-slot round-trip: unlock by each factor; rotation preserves other slots;
  revocation removes slot atomically; slot-2 stale-blob fallback.
- v1→v2 migration: fixtures, crash inject, tamper after migration.
Flutter:
- FakeVaultService extended for recovery + device slots (no FFI).
- Screen tests: show-once recovery, confirm mismatch rejected, revoke flow.
Android (integration):
- Keystore available/not, biometric-cancelled, invalidated-key fallback.
- Real bridge end-to-end with the emulator (`integration_test`).

---

*This document is a design baseline. It deliberately does not implement any
cryptography; implementation begins only after this review is accepted and the
Open Questions in §7 are resolved.*