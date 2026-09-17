# NexxPass Vault Format Specification (Version 1)

## Status
- **Status:** Implemented (Task 2)
- **Version:** 1 (Format Version `0x0001`)

## 1. Overview
The NexxPass vault is a single SQLite database containing:
- **`vault_meta`**: Serialized binary header containing format parameters and key slots wrapping the Data Encryption Key (DEK).
- **`manifest`**: Encrypted index containing SHA-256 / BLAKE3 hashes and versions of all valid records.
- **`records`**: Authenticated encrypted records storing sensitive credentials.

All cryptographic operations are executed strictly within the Rust core using audited, standardized primitives (`argon2`, `chacha20poly1305`, `blake3`).

---

## 2. Key Hierarchy & Cryptographic Primitives

```text
Master Password (User Input)
       │
       ▼ (Argon2id KDF: 64 MiB, 3 iterations, 4 lanes, 16-byte random salt)
Key Encryption Key (KEK, 32 bytes)
       │
       ▼ (XChaCha20-Poly1305 Unwrap, AAD = Header with zeroed slot ciphertext)
Data Encryption Key (DEK, 32 bytes CSPRNG OsRng)
       │
       ├─► Manifest Encryption (XChaCha20-Poly1305, AAD = Serialized Header)
       │
       └─► Record Encryption (XChaCha20-Poly1305, AAD = blake3(header) || record_uuid || record_version_le_u32)
```

---

## 3. Binary Header Layout (`vault_meta.header_bytes`)

The header starts at offset 0 and is serialized in little-endian format:

| Offset | Field | Type | Value / Description |
|---|---|---|---|
| `0..8` | Magic Bytes | `[u8; 8]` | `NEXXPASS` (`[0x4E, 0x45, 0x58, 0x58, 0x50, 0x41, 0x53, 0x53]`) |
| `8..10` | Format Version | `u16` (LE) | `0x0001` (Version 1) |
| `10..12` | KDF Identifier | `u16` (LE) | `0x0001` (Argon2id) |
| `12..16` | KDF Memory (`kib`) | `u32` (LE) | `65536` (64 MiB) |
| `16..20` | KDF Iterations | `u32` (LE) | `3` |
| `20..24` | KDF Parallelism | `u32` (LE) | `4` lanes |
| `24..40` | KDF Salt | `[u8; 16]` | 16-byte CSPRNG salt |
| `40..42` | AEAD Identifier | `u16` (LE) | `0x0001` (XChaCha20-Poly1305) |
| `42` | Key Slot Count | `u8` | Number of key slots (e.g. `1`) |
| `43..N` | Key Slots | `[KeySlot]` | 74 bytes per slot |

### Key Slot Layout (74 bytes per slot)
| Offset | Field | Type | Description |
|---|---|---|---|
| `0` | Slot ID | `u8` | Sequential identifier (e.g., `1`) |
| `1` | Slot Type | `u8` | `0x01` = Master Password, `0x02` = Biometric (Reserved) |
| `2..26` | Nonce | `[u8; 24]` | 24-byte random nonce |
| `26..74` | Wrapped DEK | `[u8; 48]` | 32-byte encrypted DEK + 16-byte Poly1305 tag |

---

## 4. Associated Data (AAD) Binding Rules

1. **Key Slot DEK Wrap/Unwrap**:
   - AAD = Full header serialized with the target slot's `wrapped_dek` zeroed out.
   - Binds the wrapped DEK to all KDF parameters and salt, preventing memory/iteration downgrade attacks.
2. **Manifest Encryption**:
   - AAD = Full header bytes as stored in database.
3. **Record Encryption**:
   - AAD = `BLAKE3(full_header_bytes) || UUID_bytes (16 bytes) || record_version (u32 LE, 4 bytes)`
   - Prevents record swapping across vaults, across UUIDs, and replay of old versions.

---

## 5. Manifest Structure & Integrity Verification

The manifest is JSON-serialized inside an encrypted envelope:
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

### Verification Invariants on Unlock:
1. Every record in `records` table MUST have an entry in `manifest.entries` with matching `uuid`.
2. Every entry in `manifest.entries` MUST have a corresponding row in `records`.
3. The stored `record_version` in `records` MUST match the manifest's `record_version`.
4. `BLAKE3(record.ciphertext)` MUST match `entry.ciphertext_hash`.
