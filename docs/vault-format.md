# NexxPass Vault Format Specification

## Status
- **Status:** Implemented — v1 (legacy read/migrate) and v2 (current write format)
- **Version:** 2 (Format Version `0x0002`); v1 (`0x0001`) still readable and migratable
- **Security audit:** NOT yet audited. The format may still be revised before a
  production release; versioned migration is in place (see §7 and §8).

## 1. Overview
The NexxPass vault is a single SQLite database (WAL mode) containing:
- **`vault_meta`**: Serialized binary header with KDF parameters and key slots wrapping the Data Encryption Key (DEK).
- **`manifest`**: Encrypted, authenticated index of all records with per-record version counters and ciphertext hashes.
- **`records`**: Authenticated encrypted records storing sensitive credentials.
- **`folders` / `attachments`** (v2): Sealed side-channel blobs — the folder
tree and attached files — each in its own padded AEAD envelope (§9).

All cryptographic operations execute strictly within the Rust core using
established, standardized primitives (`argon2`, `chacha20poly1305`, `blake3`).
No custom cryptography is used.

---

## 2. Key Hierarchy & Cryptographic Primitives

```text
Master Password (User Input)
       │
       ▼ (Argon2id: 64 MiB, 3 iterations, 4 lanes, 16-byte random salt)
Key Encryption Key (KEK, 32 bytes)
       │
       ▼ (XChaCha20-Poly1305 Unwrap, AAD = header with target slot ciphertext zeroed)
Data Encryption Key (DEK, 32 bytes CSPRNG OsRng)
       │
       ├─► Manifest Encryption (XChaCha20-Poly1305, AAD = full serialized header)
       │
       └─► Record Encryption (XChaCha20-Poly1305, AAD = blake3(header) || uuid_string || record_version_le_u32)
```

Defaults (as stored in the header): Argon2id memory `65536` KiB (64 MiB),
iterations `3`, parallelism `4`. These parameters are read from the header at
unlock time and are bound into the key-wrapping AAD, so downgrading them
causes unwrap authentication failure.

---

## 3. Binary Header Layout (`vault_meta.header`)

The header is serialized little-endian:

| Offset | Size | Field | Value / Description |
|---|---|---|---|
| `0` | 8 | Magic | `NEXXVLT\0` (`[0x4E, 0x45, 0x58, 0x58, 0x56, 0x4C, 0x54, 0x00]`) |
| `8` | 2 | Format Version (u16) | `0x0001` |
| `10` | 2 | KDF Identifier (u16) | `0x0001` = Argon2id |
| `12` | 4 | KDF Memory KiB (u32) | `65536` (64 MiB) |
| `16` | 4 | KDF Iterations (u32) | `3` |
| `20` | 4 | KDF Parallelism (u32) | `4` |
| `24` | 16 | KDF Salt | 16-byte CSPRNG salt |
| `40` | 2 | AEAD Identifier (u16) | `0x0001` = XChaCha20-Poly1305 |
| `42` | 1 | Slot Count (u8) | Number of key slots |
| `43` | 74·N | Key Slots | `74` bytes each |

### Key Slot (74 bytes)
| Offset | Size | Field | Description |
|---|---|---|---|
| `0` | 1 | Slot ID (u8) | Master-password slot uses `1`; biometric quick-unlock slot uses `2` |
| `1` | 1 | Slot Type (u8) | `0x01`=master-pw, `0x02`=Android Keystore (in use), `0x03`=recovery (reserved), `0x04`=master-pw + device Secret Key (§10) |
| `2` | 24 | Nonce | 24-byte XChaCha20-Poly1305 nonce |
| `26` | 48 | Wrapped DEK | 32-byte DEK ciphertext + 16-byte Poly1305 tag |

> **Biometric quick-unlock slot (slot type `0x02`, in use since Task 3).**
>
> Wrapping scheme — *identical byte layout and AAD rule to the master-password
> slot* (plain 74-byte `wrapped_dek` field), so:
> 1. `S` = 32-byte biometric secret (already reserved, non-reserved slot) is
>    sealed inside a **non-exportable, user-auth-gated** Android Keystore
>    AES-256-GCM key (`nexxpass_biometric`, StrongBox/TEE/software per device);
>    enrollment records the Keystore wrapping + backing in `biometric_meta`.
> 2. The Rust header therefore stores the *plain* 74-byte slot-2 row exactly as
>    it stores the slot-1 row — the Keystore seals `S`, and `S` is what makes
>    the wrapped-DEK field decryptable, with the identical AAD rule of §4.1
>    (full header with the target slot's wrapped-DEK zeroed).
> 3. Unlock = `loadBiometricKey().init(cipher)` → prompt → Rust `CryptoObject`
>    unwrap with `S` → same AEAD unwrap as a master-password unlock.
>
> **Format version stays at `1`** — slot type `0x02` was already reserved by
> the v1 byte layout, so activating it does not change the header layout or
> the format version. This is a deliberate **backwards-compatible activation
> of a reserved value**, not a format bump.

---

## 4. Associated Data (AAD) Binding Rules

1. **Key Slot DEK Wrap/Unwrap**
   - AAD = the full serialized header with the target slot's `wrapped_dek`
     zeroed. The same stable AAD is used at create and unlock.
   - Binds the wrapped DEK to all KDF parameters and the salt, preventing
     memory/iteration downgrade attacks.
2. **Manifest Encryption**
   - AAD = full header bytes as stored in the database.
3. **Record Encryption**
   - AAD = `BLAKE3(full_header_bytes) || uuid_string_bytes (full UTF-8 UUID) || record_version_le_u32`.
   - `uuid_string_bytes` is the ASCII text of the canonical UUID, not a binary
     encoding. Prevents record swapping across vaults, across UUIDs, and
     replay of old versions.

> This header-binding scheme is deliberately **conservative**: because every
> record's AAD incorporates `blake3(header)` (via the header-derived material),
> changing the header requires re-encrypting all records. The change-master-
> password flow does exactly that inside a single SQLite transaction.

---

## 5. SQLite Schema

```sql
CREATE TABLE vault_meta (
    id      INTEGER PRIMARY KEY CHECK (id = 1),
    header  BLOB NOT NULL
);

CREATE TABLE records (
    uuid            TEXT PRIMARY KEY,
    nonce           BLOB NOT NULL,        -- 24-byte XChaCha20-Poly1305 nonce
    ciphertext      BLOB NOT NULL,        -- encrypted record JSON (ct + 16-byte tag)
    record_version  INTEGER NOT NULL,
    updated_at      INTEGER NOT NULL      -- unix seconds
);

CREATE TABLE manifest (
    id                INTEGER PRIMARY KEY CHECK (id = 1),
    manifest_version  INTEGER NOT NULL,   -- monotonic; increments on every write
    nonce             BLOB NOT NULL,
    ciphertext        BLOB NOT NULL       -- encrypted manifest JSON
);

-- Single-row (id = 1) quick-unlock metadata. Holds the Android Keystore
-- wrapping of the biometric secret S (Task 3). Only ever stores non-secret
-- material: the Keystore alias (no key material), the 24-byte GCM nonce,
-- and the wrapped-secret BLOB. The wrapped secret is useless without the
-- non-exportable Keystore key sealed behind user-auth (StrongBox/TEE or
-- software, reported via keyBacking()).
CREATE TABLE biometric_meta (
    id             INTEGER PRIMARY KEY CHECK (id = 1),
    key_alias      TEXT NOT NULL,        -- Android Keystore alias ("com.nexxserve.nexxpass.biometric_v1")
    gcm_iv         BLOB NOT NULL,        -- 12-byte AES-GCM IV used to seal S
    wrapped_secret BLOB NOT NULL,        -- AES-GCM(AES-256-Keystore-key).seal(S): ct + 16-byte tag
    enrolled_at    INTEGER NOT NULL,     -- unix seconds
    backing        TEXT NOT NULL         -- "software" | "hardware" | "strongbox" | "device_credential" | "keychain" (macOS) | "unknown"
);
```

---

## 6. Manifest Structure & Integrity Verification

The manifest (encrypted before storage) is:
```json
{
  "manifest_version": 1,
  "entries": [
    {
      "uuid": "4f9d0c2e-...",
      "record_version": 1,
      "ciphertext_hash": "a1b2c3..."
    }
  ]
}
```

### Verification invariants at unlock
1. Every UUID in `records` MUST have a matching entry in `manifest.entries`, and vice versa.
2. Stored `record_version` MUST equal the manifest's entry version.
3. `BLAKE3(record.ciphertext)` MUST equal the manifest's `ciphertext_hash`.
4. Any mismatch (deleted row, phantom insert, version rollback, modified
   nonce/ciphertext) fails `unlock_vault` with an integrity error.

Because the manifest is itself authenticated with `AAD = header`, an attacker
cannot mutate it without the DEK, and the DEK cannot be recovered without the
master password.

---

## 7. Versioning, Migration & Future Compatibility

- A versioned format (`format_version` u16) with explicit rejection of
  unsupported versions (`UnsupportedFormatVersion`).
- Every write increments `manifest_version`; rollback/replay of old manifests
  is detectable.
- Records carry a per-record version counter for future field-level migration.
- **v2 (implemented, specified in §8; design in `vault-architecture-design.md`):**
  reduces attacker-visible metadata. Today an attacker holding a
  copy of the vault file can observe without decrypting: header magic,
  format/KDF/AEAD identifiers, KDF memory/iterations/lanes, salt, key-slot count
  + nonces + wrapped-DEK blobs, manifest version, and per-record UUIDs,
  ciphertext sizes, nonces, `record_version`, and `updated_at`. Under v2:
  - Most header KDF/AEAD fields collapse into a single `crypto_profile` byte.
  - **The key-slot wrapping AAD** is a function of the *stable header
    prefix + slot index* (instead of the full header). The v1 full-header AAD
    means adding a slot invalidates existing slots and master-password
    rotation invalidates non-master slots — which is why v1 master-password
    rotation drops biometric slot 2. Under v2, rotating the master password
    leaves other slots valid. v1 vaults keep the v1 slot-AAD rule and are
    migrated.
  - Per-record identity/timing data (`uuid`, `updated_at`,
    `record_version`) moves into padded AEAD record envelopes, and the manifest
    is padded with its version counter encrypted.
  - Honest Kerckhoffs scope is kept: hiding *contents/patterns/counts* in use,
    not hiding that a vault exists. No plaintext secrets appear anywhere in the
    file.

---

## 8. Format v2 — Concrete Specification (IMPLEMENTED)

> **Status:** Implemented and covered by tests. This section is the byte-level
> specification derived from `vault-architecture-design.md` §6. Decisions marked
> **[DECISION]** were signed off and are recorded in §8.10; deviations from the
> design sketch are called out explicitly.

### 8.1 Relationship to v1 (what stays, what changes)

| Area | v1 (current) | v2 (proposed) |
|---|---|---|
| Header KDF/AEAD fields | `kdf_id`, memory, iters, lanes, `aead_id` | single `crypto_profile` byte |
| Slot-wrap AAD | truncated header prefix incl. lower slots (higher slots dropped) | `config_prefix_v2 \|\| slot_index` — independent of **all** slot contents |
| Records columns | `uuid, nonce, ciphertext, record_version, updated_at` (plaintext) | `rid`, `envelope` (opaque) |
| Record identity/timing | plaintext columns | inside padded AEAD envelope |
| Manifest version | plaintext column | inside encrypted manifest; column dropped |
| Manifest size | ∝ entry count | padded to a ceiling |
| Record size | exact | size-bucketed |

v1 is **migration-only** (design D10): the reader supports v1 for unlocking and
migrating; no v2 software ever writes a v1 header or a v1 slot on an existing
v1 file. The current `change_master_password` behaviour of **dropping** the
biometric slot is a v1-only workaround and disappears in v2.

### 8.2 Header v2 layout

Little-endian. `magic` is kept at 8 bytes rather than the design sketch's 4 —
it remains the stable parser discriminator and the version field already
disambiguates; shortening it buys 4 bytes and adds churn. **[DECISION 1]**

| Offset | Size | Field | Value / Description |
|---|---|---|---|
| `0` | 8 | Magic | `NEXXVLT\0` (unchanged) |
| `8` | 2 | Format Version (u16) | `0x0002` |
| `10` | 1 | Crypto Profile (u8) | `0x01` = profile 1 (see §8.3) |
| `11` | 16 | KDF Salt | 16-byte CSPRNG salt |
| `27` | 1 | Reserved | MUST be `0x00`; parser rejects non-zero (forward-compat guard) |
| `28` | 1 | Slot Count (u8) | number of key slots |
| `29` | 74·N | Key Slots | byte layout **unchanged** from §3 |

- `HEADER_CONFIG_SIZE_V2 = 28` (offsets `0..28`, i.e. through `reserved`,
  excluding `slot_count` and all slots). This is the stable AAD binding for
  records and the manifest, and the base of the slot AAD.
- `HEADER_BASE_SIZE_V2 = 29`.
- Slot `slot_id`/`slot_type` semantics are unchanged (1 master, 2 Keystore,
  3 recovery).

### 8.3 Crypto profile registry (`crypto_profile`, design D9)

`crypto_profile` is an opaque byte resolved against a small compiled-in
registry. Adding a profile does **not** change the header layout.

| Profile | KDF | Params | AEAD |
|---|---|---|---|
| `0x01` | Argon2id (`Version::V0x13`) | memory 65536 KiB, iterations 3, lanes 4, output 32 B | XChaCha20-Poly1305 |

- Unknown profile → new error `UnsupportedCryptoProfile { found: u8 }`.
- Because the profile byte is inside the slot-AAD prefix, an attacker cannot
  downgrade the KDF parameters without invalidating every slot wrap.
- A future KDF-parameter change registers a new profile and re-wraps **all**
  slots in one guarded operation (design §2.2, §6.5). A vault whose v1 custom
  params do not match a registered profile cannot be migrated by this software
  and returns a clear error (all real vaults created by this app use the
  profile-1 params).

### 8.4 Slot AAD v2 (design D2) — the core fix

For slot index `i` (0-based):

```
slot_aad(i) = header_bytes[0..28]  ||  byte(i)
```

- Independent of every slot's contents (including the target slot).
- Still binds the wrap to profile + salt + format version.
- Adding, removing, re-wrapping, or reordering **any** slot leaves every other
  slot valid. In particular, `change_master_password` re-wraps only slot 1 and
  **keeps** biometric slot 2 valid (no more `biometric_meta` teardown).
- Slots are addressed by `slot_type` (lookup), not position; the index in the
  AAD is the slot's current position. Reordering is therefore detectable (an
  attacker cannot silently move a slot).

### 8.5 Records v2 — padded AEAD envelopes (design D7, Q7)

```sql
CREATE TABLE records (
    rid       INTEGER PRIMARY KEY AUTOINCREMENT,
    envelope  BLOB NOT NULL
);
```

`envelope = nonce[24] || AEAD_ct`, where:

```
plaintext = u32_le(json_len) || record_json || 0x00 padding
record_json = { uuid, title, username, password, url, notes, totp_secret,
                tags, created_at, updated_at, record_version,
                folder_uuid?, attachments?, trashed_at? }
aad = blake3(header_bytes[0..28]) || rid_le_u64
```

- `rid` is a stable per-record row id (autoincrement; never reused). Malformed
  `rid`/envelope is rejected.
- **Authenticator fields.** `totp_secret` is `null`, a bare RFC 4648 base32
  key, or a full `otpauth://totp/...` URI — issuer/label, period, digits and
  algorithm travel with the link, so a non-default setup round-trips exactly
  as pasted. A record whose `record_type` is `Authenticator` is a standalone
  2FA entry (title + key only, no username/password) and is never offered on
  any autofill form kind. Both additions post-date this spec's `record_json`
  listing (like `card`, `identity` and `uris`) and are additive for current
  readers — no migration. Forward-compat caveat: a build that predates the
  `Authenticator` variant cannot deserialize a record carrying it, the same
  caveat that applied when `Card` and `Identity` were introduced.
- **Organization fields (additive).** `folder_uuid` (folder membership, §9.1),
  `attachments` (references to sealed attachment blobs — file name, MIME type,
  size and creation time; the bytes live in the `attachments` table, §9.2) and
  `trashed_at` (soft-delete marker, §9.3) are optional and `#[serde(default)]`.
  The `card` and `identity` sub-objects likewise gained optional fields (card
  PIN, valid-from date, card type, billing address; date of birth, passport,
  driver's licence, tax ID, emergency contact). Older builds ignore the new
  fields, and current builds read older records unchanged — no format
  migration is involved.
- The length prefix makes padding reversible; trailing zeros are ignored after
  `json_len`.
- **Padding buckets:** `padded_len = max(512, round_up(4 + json_len, 256))`.
  Envelope sizes are therefore `24 + {512,768,1024,…} + 16`. Bucketing is ON
  for all v2 vaults (design Q7). **[DECISION 2]** (256-byte granularity and
  512-byte floor are tunable; 32-byte granularity would leak more.)
- `record_version` stays inside the encrypted JSON. Integrity does not depend on
  it (the manifest stores an envelope hash), but it is retained for future
  field-level migration.
- Decrypting a row with the wrong `rid` (i.e. reordered rows) fails the AEAD
  tag, so envelopes cannot be relocated between rows.

### 8.6 Manifest v2 — encrypted version + padded (design D8)

```sql
CREATE TABLE manifest (
    id         INTEGER PRIMARY KEY CHECK (id = 1),
    nonce      BLOB NOT NULL,
    ciphertext BLOB NOT NULL
);
```

```
plaintext = u32_le(json_len) || manifest_json || 0x00 padding
manifest_json = { manifest_version: u64,
                  entries: [ { rid: u64, envelope_hash: <hex blake3>,
                               attachments: [ { id: aid, envelope_hash } ] } ],
                  folders: [ { id: fid, envelope_hash } ] }
aad = blake3(header_bytes[0..28])
padded_len = max(4096, round_up(4 + json_len, 4096))
```

- The plaintext `manifest_version` **column is dropped**; the counter now lives
  only inside the encrypted manifest.
- Integrity verification at unlock replaces §6 verification for v2:
  1. Every `rid` in the manifest has a `records` row and the manifest
     `envelope_hash` equals `blake3(envelope)` → else `MissingRecord` /
     `CiphertextHashMismatch`.
  2. Every `records.rid` appears in the manifest → else `UnexpectedRecord`.
  3. Duplicate `rid` in the manifest → `UnexpectedRecord`.
  4. Every envelope decrypts (AAD binds `rid`); decryption failure is an
     integrity error, not a password error.
  5. Every folder in `manifest.folders` has a matching `folders` row whose
     `blake3(envelope)` matches the entry (and vice versa), and every
     attachment listed under a record's manifest entry has a matching
     `attachments` row (and vice versa). A missing row is `MissingRecord`, a
     hash mismatch `CiphertextHashMismatch`, and a duplicate or unreferenced
     row `UnexpectedRecord` — so deleting or substituting a folder/attachment
     row is detected at unlock, exactly like a tampered record.
- Rollback of a whole vault (older manifest + matching records) remains
  internally consistent. Fast-fail against that needs an **external** last-seen
  sequence pointer stored by the app *outside the vault file* (design D8):
  a plaintext table inside the same file is useless against whole-file rollback.
  Proposed: defer the external pointer to the sync/multi-device phase and
  document the residual gap. **[DECISION 3]**

### 8.7 Migration v1 → v2 (design §6.5, D10)

Implemented entry point: `migrate_vault_to_v2(db_path, master_password)` doing
everything in **one SQLite transaction**, with a pre-migration backup file
(`<vault>.v1.bak`) kept until success and removed on success. **[DECISION 4]**

Steps:
1. Open DB; require `format_version == 1` (else no-op / error).
2. Parse v1 header; derive KEK from `master_password`; unwrap the **master
   slot** with the v1 slot-AAD rule; decrypt v1 manifest and all records.
3. Build the v2 header: map v1 KDF params to `crypto_profile` (`0x01`); fresh
   v2 slot list. **The master slot is re-wrapped under the v2 slot AAD.**
4. **Non-master slots (biometric/keystore) are dropped** during automatic
   migration, because re-wrapping them requires the device key S, which Rust
   does not hold (it is sealed in the Keystore). The app prompts re-enrollment
   after migration. **[DECISION 5]** (Alternative: require the biometric secret
   to also be present during migration — rejected as more complex and no
   stronger.)
5. Re-encrypt every record into v2 envelopes and rewrite the manifest under v2
   rules; recreate the `records`/`manifest` tables.
6. Write the v2 header and a downgrade marker (e.g. `PRAGMA user_version = 2`);
   commit. Reader refuses to treat a marker-2 file as v1.
7. On any failure: roll back the transaction and leave the v1 file untouched.

**When it runs:** reader supports both versions for *read/unlock*. After a
successful master-password unlock, Rust attempts the v1 migration internally;
on failure, the v1 vault remains usable and a later master-password unlock
retries. Biometric-only v1 users must do one master unlock to upgrade.
**[DECISION 6]**

### 8.8 Errors & API

- New variant only: `UnsupportedCryptoProfile { found: u8 }`. All other
  password/AEAD failures stay `InvalidMasterPassword` (indistinguishable).
- No public bridge type changes are required except the new
  `migrate_vault_to_v2` function (FRB regeneration needed). If migration is
  folded into `unlock_vault` instead, **no** bridge change is needed.
- `list_records`/`fill_records_for_domain` now decrypt all envelopes to build
  the in-memory index (design §6.4). Acceptable for a personal vault.

### 8.9 Test plan for v2

Rust (`cargo test`):
- Header v2 round-trip; reserved-byte rejection; unknown-profile rejection.
- Slot-AAD KAT: `slot_aad(i)` is byte-identical regardless of other slots;
  enroll → rotate master password → **biometric slot still unlocks** (the
  headline fix); remove/re-add slots independently.
- Record envelope round-trip; padding bucket boundaries (each bucket;
  `json_len` just over a boundary); wrong-`rid` decryption fails.
- Manifest padding; version-counter increment; integrity failures
  (missing / unexpected / hash-mismatch / duplicate rid).
- v1 fixture: unlock under v1 rules; migrate; re-unlock under v2; records,
  manifest and tamper checks pass; interrupted migration leaves v1 intact.
- v1 biometric unlock still works without migration; after migration the app is
  told to re-enroll.
- Migration idempotence; wrong-password migration leaves the v1 vault untouched
  and writes no backup; tampered v1 record blocks migration; backup removed on
  success; post-migration CRUD round-trip.
- Existing tests continue to pass for both formats where applicable.

Results: `cargo test` — 61 passed (48 prior + 13 new v2/migration tests), 0
failed. `cargo clippy --all-targets --all-features -- -D warnings` and
`cargo fmt --check` clean.

Flutter/Android: unchanged this phase (bridge signatures stable except the new
migration call); run the existing unit + on-device integration suites.

### 8.10 Decisions (resolved)

| # | Decision | Resolution |
|---|---|---|
| 1 | Magic length v2 | keep 8-byte `NEXXVLT\0` |
| 2 | Record bucket granularity / floor | 256 B granularity, 512 B floor |
| 3 | External rollback pointer | defer to sync phase; residual whole-file-rollback gap documented |
| 4 | Migration API shape | keep `migrate_vault_to_v2`; invoke from Rust unlock for v1 |
| 5 | Non-master slots during migration | drop; require re-enrollment |
| 6 | When migration runs | automatic best-effort attempt during master-password unlock |

---

## 9. Organization Blobs — Folders, Attachments & Trash (additive to v2)

> **Status:** Implemented and covered by tests. This section specifies the
> folders/attachments side-channel and soft delete. It is **additive to the v2
> format** — the record envelope (§8.5) and header (§8.2) are unchanged, and no
> migration is needed; older v2 vaults simply have no blob rows until the
> feature is used.

Folders and attachments cannot ride inside the record envelope: folders are
vault-wide (listed in the manifest separately), attachments can be megabytes
(where per-record padding would waste space), and both need their own row ids
for CRUD. They therefore get their own tables and their own sealed envelopes,
but **the v2 manifest still covers them**, so a removed or substituted row is
a hard integrity failure at unlock — never silent loss.

### 9.1 Schema

```sql
CREATE TABLE folders (
    fid       INTEGER PRIMARY KEY AUTOINCREMENT,
    envelope  BLOB NOT NULL
);

CREATE TABLE attachments (
    aid       INTEGER PRIMARY KEY AUTOINCREMENT,
    envelope  BLOB NOT NULL
);
```

The tables are created inside `create_v2_schema`; v1 vaults do not have them
(see §9.6).

### 9.2 Envelope layout & AAD

```
envelope   = nonce(24) || AEAD_ct
aad        = blake3(header_bytes[0..28]) || domain_byte || id_le_u64
plaintext  = u32_le(meta_len) || meta_json || payload || 0x00 padding
```

- `id` is the row's `fid`/`aid`; binding it means a blob cannot be relocated to
  another row, and binding `blake3(header_config_bytes)` means it cannot be
  replayed into another vault.
- **Domain separation:** `domain_byte = 0x01` for folders, `0x02` for
  attachments. A folder ciphertext can never be replayed as an attachment or
  vice versa (and neither as a record, whose AAD has no domain byte).
- The length prefix frames the metadata JSON; trailing padding is zero bytes.

| Blob | `meta_json` | `payload` | Padding | Limit |
|---|---|---|---|---|
| Folder | `{ uuid, name, parent_uuid, created_at, updated_at }` | empty | 1 KiB buckets (`FOLDER_PAD_STEP`) | — |
| Attachment | `{ filename, mime, created_at }` | raw file bytes | 16 KiB buckets (`ATTACHMENT_PAD_STEP`) | `MAX_ATTACHMENT_BYTES` = 10 MiB, enforced in Rust |

- No folder name, file name, MIME type, path, or size ever appears in clear
  text: everything except each row's existence and its padded ciphertext size
  is encrypted.
- Small folders and files have their exact size hidden; a multi-megabyte
  attachment's size is only visible to a 16 KiB granularity. That residual leak
  is unavoidable for large payloads and is accepted (design Q7 scope: hide
  contents/patterns/counts, not the existence of a vault).
- Attachment bytes are zeroized after use on both the Rust and Dart sides.

### 9.3 Folder model

- A folder is `{ uuid, name, parent_uuid?, created_at, updated_at }`;
  `parent_uuid = null` is a root folder, so the tree is fully hierarchical
  (e.g. `Work/AWS`, `Personal/Finance`).
- Record membership lives **in the record's own encrypted payload**
  (`folder_uuid`) — moving a record between folders re-encrypts only that
  record.
- Deleting a folder re-parents its child folders **and** its records to the
  deleted folder's parent (root if it had none). Deleting a folder can never
  delete or orphan data.
- Moving a folder into its own subtree is rejected with `FolderCycle`. Folder
  ids are never reused.

### 9.4 Trash / soft delete

- Deletion sets `trashed_at` (unix seconds) inside the record payload and does
  not touch the `records` row: a trashed record remains a normal manifest entry
  and a normal envelope, so integrity verification is unchanged.
- `TRASH_RETENTION_SECONDS` = 30 days. `list_records`,
  `fill_records_for_domain`, `password_health` and `expiring_records` exclude
  trashed records, and the direct `fill_record_password`/`fill_record_card`
  calls refuse a trashed id with `RecordNotFound`; `list_trashed_records`
  returns them with their `trashed_at`.
- Restoring clears `trashed_at`. Permanent purge deletes the record row, its
  attachment rows and its manifest entries in one commit.
- `purge_expired_trash` is best-effort on every successful unlock (never blocks
  unlocking) and runs again from the Trash screen; it reports how many records
  it purged.

### 9.5 API & errors

- New bridge APIs: `list_folders`, `add_folder`, `update_folder`,
  `delete_folder`, `add_attachment`, `list_attachments`, `read_attachment`,
  `delete_attachment`, `trash_record`, `restore_record`,
  `list_trashed_records`, `purge_record`, `purge_expired_trash`,
  `expiring_records(days_ahead)`, plus the extended `Record`/`NewRecord`
  fields. Attachment metadata is mirrored on the record (`AttachmentInfo`) so
  the list/detail screens never decrypt file bytes.
- New error variants: `FolderNotFound`, `AttachmentNotFound`,
  `AttachmentTooLarge { limit }`, `FolderCycle`.

### 9.6 v1 compatibility

A v1 vault has no `folders`/`attachments` tables, so every organization API
first calls `require_v2` and returns a `StorageError` ("This vault uses the v1
format; unlock once to upgrade it.") until the vault is migrated. The migration
itself (§8.7) only produces the v2 schema; blobs are created from then on.
Record-level additions (`folder_uuid`, `attachments`, `trashed_at`, the
card/identity fields) are optional JSON, so a v1-migrated record reads fine.

### 9.7 Tests

`rust/src/tests/organization_tests.rs` (12 tests): extended card/identity
round-trips, folder tree nesting/move/cycle rejection, record membership and
folder-delete re-parenting, removed folder row detected at unlock, attachment
round-trip/delete/limit enforcement, removed attachment row detected at unlock,
trash/restore/permanent purge, editing a trashed record does not untrash it,
trash requires an unlocked vault, expiry reporting, and trashed records
leaving autofill, password health and expiry reminders.

Results: `cargo test` — 150 passed (138 prior + 12 organization), 0 failed;
`cargo clippy --all-targets --all-features -- -D warnings` and `cargo fmt
--check` clean.

---

## 10. Device Secret Key (opt-in, additive to v2)

An optional second secret mixed into the master password's key, so a copy of
the vault file cannot be opened by guessing the master password, however weak.
Inspired by 1Password's two-secret key derivation, but the secret never leaves
the device: each device's master password protects only its own vault, and
sync keys are separate (`zero-knowledge-sync-server-plan.md` §11).

### 10.1 Key derivation

The master-password slot gets slot type `0x04` instead of `0x01`:

```text
P   = Argon2id(master_password, kdf_salt)            (header params, as §2)
KEK = BLAKE3-derive_key("NexxPass 2026-12 master password + device secret key KEK",
                        P || device_key)              (32 bytes)
```

`device_key` is 32 random bytes (`OsRng`), generated by Rust. The slot AAD is
unchanged (§8.4), and nothing else in the header, records or manifest changes:
switching it on or off re-wraps only the master slot. The biometric slot
(`0x02`) is unaffected and still opens the vault without the device key.

The slot type only selects the derivation. Rewriting `0x04` to `0x01` makes
the KEK wrong, so the unwrap fails exactly like a wrong password: tampering
cannot remove the key.

### 10.2 Where the key lives

Never in the vault file, an export, a backup or sync:

- **macOS:** the data-protection Keychain (this device only) in team-signed
  builds; otherwise the login keychain, encrypted under the Mac login
  password, outside the app container (`MacOSDeviceKeyHandler.swift`). A key
  in the login keychain moves to the data-protection Keychain once that
  accepts writes. Builds without a developer team ask once for the login
  password after each rebuild.
- **Android:** its own `KeystorePrefs` file, sealed by the Keystore key
  (`DeviceKeyChannel.kt`), registered on the app engine and on the autofill /
  passkey background engine. A restored copy of that file cannot be opened on
  another device.

Dart (`DeviceKeyService`) reads it and hands it to Rust
(`provide_device_key`) before every master-password check: unlock,
re-verification, password change and biometric enrolment. Rust keeps it in
process memory (zeroized on replace).

### 10.3 Switching it on and off

- **On** (vault unlocked, master password): Rust generates the key, the
  platform stores it and Dart reads it back; only then does
  `enable_device_key` re-wrap the master slot. If any step fails, the stored
  key is deleted and the vault is unchanged. Turning it on while it is on is
  refused, so a stored key is never replaced silently.
- **Off** (vault unlocked, master password, current key): the master slot is
  re-wrapped as `0x01`, then the stored key is deleted.
- **Password change** keeps the device key.

### 10.4 Errors and recovery

With the slot at `0x04` and no key provided, every master-password path
returns `DeviceKeyMissing` *before* the throttle and Argon2id: it is not a
guess, so it neither counts as a failure nor costs a KDF round. A wrong key is
indistinguishable from a wrong password (`InvalidMasterPassword`).

If the device loses its key (system reinstall, keychain reset), the master
password alone cannot open that vault. Biometric unlock still can, if
enrolled; otherwise the data comes back through sync or the account recovery
export. The settings switch warns about this before turning the key on.

### 10.5 Tests

`rust/src/tests/device_key_tests.rs`: enabling needs an unlocked vault and the
right password; unlock needs both password and key (missing key is not
throttled, wrong key looks like a wrong password); downgrading the slot type
fails; enabling twice is refused; a password change keeps the key; turning it
off restores a plain master password; biometric unlock works without the key;
only 32-byte keys are accepted. `test/features/settings/device_key_setting_test.dart`
covers the switch, its warning and the master-password dialog.
