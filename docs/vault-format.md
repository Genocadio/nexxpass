# NexxPass Vault Format Specification

## Status
- **Status:** Implemented (Task 2 core)
- **Version:** 1 (Format Version `0x0001`)
- **Security audit:** NOT yet audited. The format may be revised before a
  production release; a versioned migration path is required (see §7).

## 1. Overview
The NexxPass vault is a single SQLite database (WAL mode) containing:
- **`vault_meta`**: Serialized binary header with KDF parameters and key slots wrapping the Data Encryption Key (DEK).
- **`manifest`**: Encrypted, authenticated index of all records with per-record version counters and ciphertext hashes.
- **`records`**: Authenticated encrypted records storing sensitive credentials.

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
| `1` | 1 | Slot Type (u8) | `0x01`=master-pw, `0x02`=Android Keystore (in use), `0x03`=recovery (reserved) |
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
    backing        TEXT NOT NULL         -- "software" | "hardware" | "strongbox" | "unknown"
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
- **Planned v2 (specified in `vault-architecture-design.md`, not yet
  implemented):** reduce attacker-visible metadata. Today an attacker holding a
  copy of the vault file can observe without decrypting: header magic,
  format/KDF/AEAD identifiers, KDF memory/iterations/lanes, salt, key-slot count
  + nonces + wrapped-DEK blobs, manifest version, and per-record UUIDs,
  ciphertext sizes, nonces, `record_version`, and `updated_at`. The v2 design:
  - Collapses most header KDF/AEAD fields into a single `crypto_profile` byte.
  - **Changes the key-slot wrapping AAD** to a function of the *stable header
    prefix + slot index* (instead of the full header). The current full-header
    AAD means adding a slot invalidates existing slots and master-password
    rotation invalidates non-master slots once those exist — latent today (only
    one slot), requiring the format change before adding device/recovery slots.
    v1 vaults keep the v1 slot-AAD rule and are migrated.
  - Moves per-record identity/timing data (`uuid`, `updated_at`,
    `record_version`) into padded AEAD record envelopes, and pads the manifest.
  - Keeps the honest Kerckhoffs scope: hiding *contents/patterns/counts* in use,
    not hiding that a vault exists. No plaintext secrets appear anywhere in the
    file.