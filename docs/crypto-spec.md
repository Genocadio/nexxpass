# NexxPass Zero-Knowledge Sync — Cryptographic Specification (Protocol v1)

**Status:** Draft v1 — normative for `docs/zero-knowledge-sync-server-plan.md` Phase 0.
**Revision:** 2026-10-21 — initial version. 2026-10-22 — §15 error table
completed (six server-plan-required codes); §17 restructured into the four
account-lifecycle message formats (lock, migration, deletion, cancellation)
with the migration endpoint specified; §19.7 marked illustrative; §19.10
receipt fields made explicit.
**Scope:** every cryptographic and wire encoding used by the NexxPass sync
protocol: identity and account-ID derivation, device keys, key wraps,
encrypted item blobs, request signing, idempotency hashing, sync-session
tokens, pairing, and error encodings. Server *behavior* (locking, GC,
rotation state machine) is specified in the server plan and is out of scope
here.
**Prerequisite for:** signed request verification, key-wrap validation, and
encrypted-blob validation on the server (server plan §2). Cross-language test
vectors live in `docs/vectors/protocol-v1.json`; every vector in §19 is
reproduced there verbatim.

Normative language: **MUST**, **MUST NOT**, **SHOULD**, **MAY** as in RFC 2119.
All byte strings are exact; "hex" means lowercase hex unless stated otherwise.

---

## 1. Threat model and design rules

The server is an authenticated store for opaque ciphertext. It MUST NOT
receive vault keys, recovery seeds, device private keys, or plaintext
records. This spec follows four rules:

1. **Kerckhoffs:** every algorithm, parameter, and encoding here is public.
   Secrecy rests only on private keys and the recovery phrase.
2. **Sign raw bytes, never re-serializations.** Request signatures (§11) and
   idempotency hashes (§12) are computed over received bytes or fixed-width
   binary preimages — never over re-encoded JSON — so a proxy, a JSON
   library's key ordering, or whitespace can never change what was signed.
3. **Bind everything that matters into AEAD associated data.** Wraps (§9) and
   item blobs (§10) bind account ID, recipient, item UUID, version, and key
   version, so ciphertext cannot be relocated, replayed, or downgraded across
   accounts, devices, items, versions, or key versions.
4. **Explicit versioning.** Every derivation and wire structure carries a
   version byte or domain-separation string. Unknown versions are rejected,
   never guessed.

Explicit non-goals for v1 (documented in server plan §13): the server can
withhold, roll back, or fork history; there is no transparency log. Clients
persist high-watermarks and detect observed rollback.

## 2. Primitives registry

| Purpose | Algorithm | Reference |
|---|---|---|
| Hash (wire formats) | SHA-256 | FIPS 180-4 |
| MAC (server tokens) | HMAC-SHA-256 | RFC 2104 |
| KDF | HKDF-SHA-256 | RFC 5869 |
| Hash (client-local identity derivations) | BLAKE3, unkeyed, 32-byte output | BLAKE3 |
| Signature | Ed25519 | RFC 8032 |
| Key agreement | X25519 | RFC 7748 |
| AEAD (wraps and item blobs) | XChaCha20-Poly1305 | draft-irtf-cfrg-xchacha |
| CSPRNG | OS CSPRNG (`OsRng` / `SecureRandom`) | — |

Rationale for the BLAKE3/SHA-256 split: BLAKE3 is already the app's
client-local hash (vault format, manifests) and is used only in
client-computed identity derivations; SHA-256/HMAC-SHA-256 are used in every
format the server must recompute, keeping server dependencies minimal and
ubiquitous. Both are available in every target language (Rust, Dart, server
stack).

Implementation requirements:

- Ed25519 verification MUST use RFC 8032 verification with the library's
  default rejection of non-canonical signatures; sign with pure Ed25519
  (no prehash/ed25519ph).
- X25519 implementations MUST apply RFC 7748 clamping to secret scalars.
  A receiver MUST reject an all-zero shared secret (low-order public key).
- HKDF-SHA-256 uses the RFC 5869 extract-then-expand with SHA-256; where this
  spec writes `HKDF(salt, ikm, info, len)` the output is `expand` with `info`
  concatenated exactly as written.

## 3. Encodings and canonical forms

| Name | Encoding |
|---|---|
| `b64u` | RFC 4648 §5 base64url, **unpadded** (22 chars for 16 bytes, 43 for 32, 86 for 64). Canonical input MUST NOT contain `=`, `+`, `/`, or whitespace; non-canonical input is rejected, never re-encoded. |
| `hex` | Lowercase hex, fixed even length. |
| UUID text | RFC 4122 lowercase hyphenated (`xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx`). Anything else (uppercase, braces, no hyphens, wrong length) is rejected. Binary form is the 16 bytes in network order. Clients MUST generate version-4 random UUIDs; the server enforces only canonical text form and 16-byte parsing. |
| Integers (wire) | JSON numbers: integers in `[0, 2^53-1]` only. Fractional, negative, exponential, or larger values are rejected with `invalid_input`. |
| Integers (binary preimages) | Big-endian unless the field name says `_le`. |
| Strings (labels) | UTF-8, no NUL, NFC-normalized by the client before sending. |

JSON body rules (all `/v1/` request bodies):

- Encoding MUST be UTF-8, `Content-Type: application/json`.
- Object keys MUST be unique. Parsers MUST reject duplicate keys (RFC 8259
  ambiguity) with `malformed_request`.
- Trailing bytes after the top-level value are rejected.
- The signature (§11) covers the raw bytes as received; parsers MUST NOT
  re-serialize before verification, and no re-encoding proxy may sit in front
  of the API (server plan §2.2.1).

## 4. Key hierarchy overview

```text
Recovery phrase (24-word Crockford string, client-generated, shown once)
   └─ entropy(32) ──HKDF──► identity_seed(32)
         ├─HKDF "…IdentityEd25519/v1"─► identity Ed25519 seed → identity signing key
         └─HKDF "…IdentityX25519/v1" ─► identity X25519 scalar → identity agreement key
                                            ▲
                                            │ receives recovery key wraps

Account seed (32 CSPRNG bytes, registration only, then zeroized)
   └─BLAKE3 "…AccountID/v1"──► account_id(32)   [opaque server handle]

Per key version v (v = 1, 2, 3, …): sync key K_v (32 CSPRNG bytes, client-side)
   ├─ encrypts item blobs (§10)          — never leaves the client in the clear
   ├─ wrapped for recovery (identity X25519)  ─► recovery wrap (§9)
   └─ wrapped for each device X25519           ─► device wraps (§9)

Device (per device, fresh CSPRNG at registration/pairing):
   ├─ device Ed25519  — signs API requests (§11)
   └─ device X25519   — receives device key wraps
```

The server stores only: `account_id`, public keys, opaque wrap bytes, opaque
blob bytes, key versions, and the wire structures of §11–§14.

## 5. Recovery phrase

The recovery kit (client-generated, displayed once) contains exactly:

1. the **recovery phrase** (this section), and
2. the **account ID** — `b64u(account_id)` (§6). The account ID is a public
   handle; it is included because recovery must locate the account with zero
   devices present (server plan §13.4).

Phrase encoding:

- `entropy` = 32 bytes from the OS CSPRNG.
- `checksum` = `be16(BLAKE3("NexxPass/RecoveryPhrase/v1" || entropy)[0..2])`.
- `data` = `entropy(32) || checksum(2)` = 34 bytes = 272 bits.
- Encode `data` MSB-first in 5-bit groups with the **Crockford base32**
  alphabet `0123456789ABCDEFGHJKMNPQRSTVWXYZ` → 55 characters (the final
  group carries 3 zero padding bits, which MUST be zero on decode).
- Display form: the 55 characters split into 11 groups of 5 joined by `-`.

Parsing (client-side, before derivation):

- Accept the string case-insensitively; accept `-`, space, and newline as
  separators anywhere. Map `I`→`1`, `L`→`1`, `O`→`0` on input. Reject `U` and
  any character outside the alphabet. Reassemble to 55 canonical characters.
- Reject if padding bits are non-zero or the checksum does not verify.
  Decoding failure and checksum failure MUST be reported as one uniform
  error (do not reveal which check failed).

`identity_seed = HKDF(salt="NexxPass/IdentitySeed/v1", ikm=entropy, info="", len=32)`

The phrase is the root of identity, so phrase exposure is identity exposure:
it requires the identity-migration flow (server plan §11/§17), not key
rotation.

## 6. Identity keys and account ID

```
identity_ed25519_seed = HKDF(salt="NexxPass/IdentityEd25519/v1", ikm=identity_seed, info="", len=32)
identity_x25519_scalar = HKDF(salt="NexxPass/IdentityX25519/v1", ikm=identity_seed, info="", len=32)
```

The Ed25519 public key signs account-scoped identity operations (registration,
recovery reads, recovery device registration, identity migration). The X25519
public key is the only recipient of **recovery wraps**. Both public keys are
32 raw bytes, `b64u` on the wire.

Account ID:

- `account_seed` = 32 CSPRNG bytes, generated by the first client at
  registration, used only to derive the account ID, then zeroized (it is not
  part of the recovery kit).
- `account_id = BLAKE3("NexxPass/AccountID/v1" || account_seed)` — exactly 32
  bytes.

Rules:

- The server treats `account_id` as an opaque 32-byte primary key. It MUST NOT
  be able to derive it, and uniqueness is its only server-checkable property.
- `account_id` is **independent of the identity key**, so identity migration
  (§17) can replace identity keys without changing the account handle.
- The identity keys are bound to the account through the AEAD bindings of
  §9/§10 and through the server's stored (account → identity public keys)
  association, not through the account-ID derivation.
- Account IDs are pseudonymous metadata; they appear in telemetry (server
  plan §8).

Versioning: the `/v1` domain strings above are part of the derivation. A
future `…/v2` derivation defines a new protocol major version; clients MUST
NOT silently derive with a different domain string.

## 7. Device keys

At registration or pairing a client generates, locally:

- `device_id` — client-generated version-4 UUID (16 bytes, network order).
- `device_ed25519_seed` — 32 CSPRNG bytes. Signs every device-authenticated
  request (§11).
- `device_x25519_scalar` — 32 CSPRNG bytes. Sole recipient of this device's
  key wraps.
- `device_label` — user-visible label, 1–100 bytes UTF-8, no NUL.

`device_pub_digest = SHA-256(device_id_16 || device_ed25519_pub_32 || device_x25519_pub_32)`

The server stores the digest in the pairing challenge (§14) and the public
keys after approval.

Encoding and validation (server):

- Public keys are exactly 32 raw bytes, transported as `b64u`. Wrong length
  or non-canonical `b64u` → `invalid_input`.
- The server MAY reject obviously invalid encodings but MUST NOT claim to
  validate key *contents* beyond what the signature/verification step
  enforces.

Lifecycle: device keys are created once and never rotated in place. A device
whose keys may be compromised is **revoked** (server plan §6), its wraps are
deleted, and a replacement device goes through pairing or recovery
registration with fresh keys. A revoked `device_id` is never re-registered;
clients mint a new UUID.

## 8. Sync keys and key versions

- A **sync key** `K_v` (32 bytes, CSPRNG) exists per key version `v` (u32,
  starting at 1). It encrypts item blobs (§10). It is generated client-side —
  at registration (`v = 1`) or by the rotation owner at rotation start
  (server plan §11) — and never transmitted in the clear.
- The server stores only key *versions* and opaque *wraps*. It cannot verify
  that a wrap or blob is well-formed under any `K_v`; it validates lengths,
  version bytes, and recipient sets only.
- Rotation client rules (normative details in server plan §11; crypto
  obligations here):
  - The rotation owner generates `K_target`, wraps it for the recovery
    recipient and for **every active device**, and uploads the wraps as
    `pending`.
  - The sweep re-encrypts every live item as a conditional put with
    `key_version = target`. Because the blob AAD binds `key_version` (§10),
    ciphertext made under an old key can never validate as target-version
    ciphertext, and target ciphertext can never be replayed into an old
    version slot.
  - After a device has committed completion locally and re-synced everything
    at the target version, it SHOULD zeroize old sync keys and delete
    old-key wraps it controls (best-effort; see server plan §11).

The mobile app's master password is a local unlock secret; it is not sent to
the sync service and is not the shared sync key. Changing only a device's local
master-password slot does not change server ciphertext or another device's
unlock state. The server-plan `master_password_change` mode is a client-driven
combination of shared sync-key rotation and local password re-wraps. The server
coordinates a write freeze and records signed device acknowledgements, but
cannot verify password knowledge, equality of passwords across devices, or
local plaintext migration. Clients MUST NOT upload a password, password hash,
or password-derived verifier as part of this flow.

## 9. Key wrap format

One format for every wrap — recovery and device — differing only in the
recipient binding. A wrap conveys exactly one sync key `K_v` to one recipient.

```
wrap = 0x01 || epk(32) || nonce(24) || ct(48)      → 105 bytes
```

- `0x01` — wrap format version byte. Unknown versions MUST be rejected.
- `epk` — ephemeral X25519 public key, fresh per wrap.
- `nonce` — 24 random bytes (per-wrap CSPRNG).
- `ct` — XChaCha20-Poly1305 ciphertext+tag of `K_v` (32 + 16 = 48 bytes).

Derivation:

```
shared  = X25519(ephemeral_scalar, recipient_x25519_pub)    # reject all-zero
wrap_key = HKDF(salt = account_id_32,
                ikm = shared,
                info = "NexxPass/WrapKey/v1" || u32be(key_version) || recipient_binding,
                len = 32)

aad     = "NexxPass/Wrap/v1" || account_id_32 || u32be(key_version) || recipient_binding

ct      = XChaCha20-Poly1305_seal(wrap_key, nonce, plaintext = K_v, aad)
```

`recipient_binding`:

| Recipient | Bytes |
|---|---|
| recovery | `0x00` (1 byte) |
| device | `0x01 || device_id_16` (17 bytes) |

Recipient X25519 public keys:

- **recovery** — the account's identity X25519 public key (§6).
- **device** — the recipient device's X25519 public key (§7).

Properties: the AAD binds the wrap to account, key version, and recipient, so
a wrap captured for one account/version/recipient can never validate for
another. Forward secrecy of the wrap transport comes from the ephemeral key.

Server-side validation (recipient-set rules, server plan Phase 2):

- Wrap bytes MUST be exactly 105 with version byte `0x01`; anything else →
  `invalid_input`. The server MUST NOT inspect further.
- Required wrap sets: registration and recovery device registration require
  active wraps for `{recovery, <new device>}` at the active key version;
  rotation start requires pending wraps for `{recovery} ∪ {every active
  device}` at the target version; a pairing approval requires the wrap for
  the approved device at the active key version (pairing MUST NOT straddle a
  rotation — server plan §6.1).

Recovery flow (zero devices): `GET /accounts/recovery` (identity-signed)
returns the recovery wraps; the client unwraps with
`X25519(identity_scalar, epk)` + the recovery AAD, obtaining `K_v`, then
re-wraps for its new device key (§14) and registers via identity-signed
`POST /devices`.

## 10. Encrypted item blob

A blob is the opaque ciphertext of one item state at one item version and key
version. Tombstones carry no blob.

```
envelope  = nonce(24) || ct(padded_len + 16)

plaintext = u32le(json_len) || json_bytes || 0x00 padding
padded_len = max(512, round_up(4 + json_len, 256))

aad       = "NexxPass/SyncBlob/v1" || account_id_32 || item_uuid_16
            || u32be(new_item_version) || u32be(key_version)

ct = XChaCha20-Poly1305_seal(K_key_version, nonce, plaintext, aad)
```

- `json_bytes` is the UTF-8 serialization of the encrypted record payload per
  `docs/record-schema-v3-plan.md` (schema v3 `RecordPlaintext`), including
  first-class `Passkey` records: passkey private-key material travels inside
  this blob like any other field. The sync layer is opaque to record kinds
  and transports every record in full snapshots and incremental pulls
  (server plan §1).
- `new_item_version` is the item version **after** the mutation (server plan
  §9: an accepted mutation increments the version exactly once). For a put
  with `base_version = n`, the client encrypts under `new_item_version = n+1`.
- Padding buckets match the local vault format (`docs/vault-format.md` §8.5)
  so ciphertext length reveals only a 256-byte bucket with a 512-byte floor.

Sizes (normative):

| Limit | Value | Enforced by |
|---|---|---|
| Decoded envelope, minimum (v1) | 552 bytes (24 + 512 + 16) | client (server MUST NOT accept below the profile minimum) |
| Decoded envelope, maximum | 65 536 bytes (64 KiB) | server and client |
| `blob` on the wire | unpadded `b64u` of the envelope; size limits apply after decoding | server and client |

Client validation after decrypting a blob: the AEAD tag MUST verify under the
AAD computed from the item's own UUID, the expected new version, and the
expected key version; `json_len` MUST equal `plaintext.len() - padding`;
trailing padding MUST be all zero. Any failure is an integrity error.

Relocation/replay properties: moving the envelope to another item, account,
version, or key version changes the AAD and fails authentication. Replaying a
client's old ciphertext at a higher `base_version` fails because the AAD
binds the *new* version, not the base version.

### 10.1 Encrypted attachment envelopes

Sync attachment envelopes use XChaCha20-Poly1305 under `K_key_version`.
New uploads pad the raw file bytes with zeroes to a 16 KiB bucket (minimum
16 KiB) before encryption. The logical file size is bound into the AAD, so
receivers authenticate the exact size and verify that the remaining padding is
zero. Receivers also accept legacy exact-size plaintext envelopes; new clients
therefore remain compatible with attachments uploaded before padding was
enabled.

```
envelope = nonce(24) || XChaCha20-Poly1305_ciphertext_and_tag
aad = "NexxPass/SyncAttachment/v1" || account_id_32 || record_uuid_16
      || attachment_uuid_16 || u32be(key_version)
      || u32be(filename_len) || filename_utf8
      || u32be(mime_len) || mime_utf8 || u64be(logical_size)
      || i64be(created_at)
```

Only the encrypted envelope is stored by the sync service. The envelope length
reveals the file size rounded to a 16 KiB bucket.

## 11. Request authentication

### 11.1 Headers

Every request to `/v1/…` MUST carry:

| Header | Value |
|---|---|
| `X-NexxPass-Protocol` | `1`. Unknown, missing, or malformed → `unsupported_protocol_version`, no side effects. Breaking changes ship under `/v2/` (server plan §2.2.3). |
| `X-NexxPass-Timestamp` | Unix seconds, decimal ASCII, no sign/leading zeros/whitespace. |
| `X-NexxPass-Nonce` | `b64u` of 16 CSPRNG bytes — exactly 22 characters. |
| `X-NexxPass-Signature` | `b64u` of the 64-byte Ed25519 signature (§11.2). |

Account-scoped requests additionally carry:

| Header | Value |
|---|---|
| `X-NexxPass-Account` | `b64u(account_id)` — exactly 43 characters. Omitted only on `POST /v1/accounts` (the body carries it; the account does not exist yet). |
| `X-NexxPass-Key` | `device` or `identity` — which principal signs this request. |
| `X-NexxPass-Device` | Canonical UUID text of the device. Required iff `X-NexxPass-Key: device`. |
| `X-NexxPass-Countersign` | OPTIONAL. `b64u` of a 64-byte Ed25519 countersignature; carried only by `POST /v1/accounts/migrate` (§17.2), where the old identity key signs `"NPSIdMig1" || account_id || HEX(SHA256(body))`. Outside the canonical string like the lookup headers; verified against its own preimage. |

The three lookup headers are not inside the signed string; they are bound
implicitly: verification selects the key from exactly those headers, so
changing any of them makes the signature fail under the claimed principal.
Device and identity keys are per-account and freshly generated (§6, §7), so a
key can never authenticate against a different account or device.

Unauthenticated `POST /v1/pairings` (§14) carries only
`X-NexxPass-Protocol` and is IP/device-key rate limited.

### 11.2 Canonical signature string

```
CANONICAL = "NPSSv1" || "\n" || METHOD || "\n" || PATH || "\n" || CANONICAL_QUERY
            || "\n" || TIMESTAMP || "\n" || NONCE || "\n" || HEX(SHA256(raw_body_bytes))
```

Exactly seven LF-separated (`0x0A`) fields; no CR, no trailing newline.
Signature = pure Ed25519 over the ASCII bytes of `CANONICAL` with the key
selected by `X-NexxPass-Key`.

Field rules:

- **METHOD** — uppercase ASCII (`GET`, `POST`, `DELETE`).
- **PATH** — the request path exactly as sent on the wire, canonicalized per
  RFC 3986: unreserved characters (`A–Z a–z 0–9 - . _ ~`) literal; every
  other byte percent-encoded with **uppercase** hex; no percent-encoded
  unreserved characters, no dot segments, no empty or doubled segments, no
  trailing slash. The server MUST reject non-canonical paths with
  `malformed_request` and MUST verify over the bytes as received.
- **CANONICAL_QUERY** — for `/v1` the query MUST be empty (no endpoint takes
  query parameters); the field is then zero characters between its two LFs.
  The canonicalization rule for future versions: percent-encode keys and
  values per PATH rules (space = `%20`), serialize every parameter as
  `key=value` (a bare `?flag` MUST be sent `flag=` — no empty-value
  ambiguity), sort pairs ascending by encoded-key bytes with ties broken by
  encoded-value bytes, join with `&`.
- **TIMESTAMP** — as sent in the header. The server MUST reject
  `|now − timestamp| > 300 s` with `timestamp_out_of_range`. Retries reuse
  the body bytes verbatim and mint a fresh timestamp and nonce.
- **NONCE** — as sent in the header.
- **Body digest** — `SHA-256` over the raw body bytes **as received, before
  any parsing**; lowercase hex, 64 characters. A request with no body hashes
  the empty string (`e3b0c442…b855`). `Content-Length`, chunked framing, and
  headers are not covered.

### 11.3 Nonce consumption and principal

The nonce is consumed atomically (insert-if-absent) **before** the request is
handled, keyed by principal:

- device-signed: `(account_id, device_id)`;
- identity-signed: `(account_id, "identity" as 8-byte ASCII)`;
- registration: the identity Ed25519 public key bytes.

Retention 48 h ≫ the ±300 s window, so a nonce stays rejectable long after
its timestamp could still be valid (server plan §2.2.4). A duplicate nonce →
`replay_detected`. Verification order (server plan §5): timestamp window →
signature → principal/account binding → body digest → nonce consumption →
revocation state.

## 12. Idempotency operation hash

The operation hash binds a mutation's identity and payload into a
retry-safe idempotency key. It is a fixed-width binary preimage — JSON
ordering and whitespace can never affect it (server plan §2.2.2):

```
op_hash = SHA-256( "NPSOp1" || account_id_32 || op_tag_1 || item_uuid_16
                   || u64be(base_version) || u32be(key_version) || payload_digest_32 )
```

| Field | Value |
|---|---|
| `op_tag_1` | `0x01` = put, `0x02` = delete |
| `item_uuid_16` | item UUID in RFC 4122/network byte order |
| `base_version` | u64, as sent in the body (`0` for create) |
| `key_version` (put) | u32, as sent in the body — the version the ciphertext is encrypted under |
| `key_version` (delete) | `u32be(0)` — a delete body omits `key_version`, and idempotency MUST NOT depend on a field the server ignores |
| `payload_digest_32` (put) | `SHA-256(decoded_blob_bytes)` — the decoded ciphertext, **not** the `b64u` text |
| `payload_digest_32` (delete) | 32 zero bytes |

Client and server each compute `op_hash` from the same fields; the server
stores it with the immutable result under `(account_id, operation_id)`
(server plan §9). Same `operation_id` + same hash → replay returns the stored
result; same `operation_id` + different hash → `422 operation_id_reused`.
`operation_id` is a client-generated version-4 UUID.

## 13. Sync-session tokens and page receipts

Server-issued, opaque, integrity-protected with the server's versioned
metadata-integrity HMAC keyring (never a vault-data key; server plan §3).
Tokens bind the session, so a client cannot edit one to choose another
watermark or skip to an unissued page.

### 13.1 Continuation token (non-final pull pages)

```
token_body = tkv_1 || epoch_u64be || session_id_16 || page_number_u32be
             || high_watermark_u64be || next_cursor_u64be || expiry_unix_u64be
mac_input  = token_body || account_id_32 || device_id_16
mac        = HMAC-SHA-256(token_key[tkv], mac_input)[0..16]
token      = b64u(token_body || mac)          # 53-byte body, 69 bytes total → 92 chars
```

### 13.2 Page receipt (acknowledgement artifact)

```
receipt_body = rv_1 || session_id_16 || page_number_u32be || terminal_seq_u64be
mac_input    = receipt_body || account_id_32 || device_id_16
mac          = HMAC-SHA-256(token_key[tkv], mac_input)[0..16]
receipt      = b64u(receipt_body || mac)      # 29-byte body, 45 bytes total → 60 chars
```

Rules:

- `tkv`/`rv` select the HMAC key from the keyring; keyring rotation keeps old
  keys until every token signed with them has expired (≤ 24 h, server plan
  §13.1).
- `epoch` is the deployment epoch (server plan §13.3). A token minted under a
  previous epoch MUST be rejected; clients then discard staged state and
  request full reconciliation.
- `account_id` and `device_id` are MAC inputs but not stored in the clear —
  the server recovers them from the session row and verifies the MAC. This
  binds tokens to account **and** device without enlarging the wire form.
- `page_number` is strictly sequential per session; a token for a page beyond
  the next unissued page MUST be rejected. Neither tokens nor receipts are
  checkpoints (server plan §7).
- Session lifetime ≤ 24 h; expired sessions require a new pull.

## 14. Device pairing

Crypto-relevant steps of server plan §6.1:

1. **Challenge** — the new device sends an unsigned `POST /v1/pairings`:

   ```json
   { "target_account_id": "b64u(32)", "device_id": "uuid",
     "device_ed25519_pub": "b64u(32)", "device_x25519_pub": "b64u(32)",
     "device_label": "label",
     "invite_id": "uuid (optional)", "invite_proof": "b64u(32) (with invite_id, step 6)" }
   ```

   The server stores the target account, a random `pairing_id` (version-4
   UUID, 16 bytes), `device_pub_digest` (§7), creation/expiry (5 min), and
   `pending` status. No device is registered yet; no secret is stored.

2. **Verification code** — both devices independently compute:

   ```
   h    = SHA-256("NexxPass/PairCode/v1" || pairing_id_16 || account_id_32
                  || device_id_16 || device_ed25519_pub_32 || device_x25519_pub_32)
   code = (u64be(h[0..8]) mod 1_000_000), displayed as exactly 6 digits
   ```

   The user compares the codes. The code is a user-confirmation aid only; the
   signature and challenge binding authorize the pairing.

   **Display.** Apps show one value from the code, not all six digits:
   `v = code mod 100`, as an emoji (`PairingCode.emoji[v]`,
   `lib/widgets/pairing_code.dart`) when `⌊code / 100⌋` is odd and as the
   number `v` (0–99, no padding) when it is even, so every device shows the
   same form. The approving device offers that value among three of the same
   form, plus "None of these", and tapping the right one is the approval. A
   value is 1 in 100, so the check stops a pairing the user did not start or
   a wrong device being picked; like the full code, it is not a defence
   against a server that grinds proposed keys, which the signature and
   challenge binding cover.

3. **Approval** — the existing device signs (§11) a `POST
   /v1/pairings/{pairing_id}/approve` whose JSON body binds, besides the
   pairing ID and the proposed keys, the `account_id`, the challenge `expiry`,
   the `active_key_version`, and the per-device wrap (§9) encrypted to the
   proposed X25519 key. During `master_password_change` the body also binds
   `target_key_version` and a wrap for that version to the same proposed key;
   the new device then joins the rotation participant set. During other
   rotation modes pairing is rejected. Because the body digest is signed
   (§11.2), every one of those fields is under signature.

4. **Commit** — in one account-locked transaction the server verifies: the
   approval signature, `device_pub_digest` match, target-account match,
   expiry, one-use status, unused device ID, wrap length/version, wrap
   recipient set, and rotation state. The new device starts at sequence zero
   with no completed sync; its wraps give it `K_active` and, during the
   master-password-change mode, `K_target`.

5. **Relay to the new device** — the approving device also sends the new
   device what it needs to join (`account_id`, `key_version`, the wrap, the
   account identity key) through `POST /v1/pairings/relay`. The server only
   stores and returns it, but it relays it and knows the new device's public
   keys, so the payload must be keyed to something the server never sees:

   - Each pairing QR carries a **pairing secret**, `ps` = b64u(32 CSPRNG
     bytes): the new device's `pair-request` QR (the approving device scans
     it) or the approving device's `pair-invite` QR (the new device scans
     it). The secret travels only through the camera; it is never sent to
     the server, and a new QR gets a new one.
   - `key = SHA-256("NexxPass/DirectPairing/v2" || X25519(eph, device_x25519)
     || ps)`, AES-256-GCM with
     `AAD = "NexxPass/PairingRelay/v2" || pairing_id_16 || device_id_16`.
     Wire form: `x25519s.{pairing_id}.{b64u eph}.{b64u nonce}.{b64u tag}.{b64u ct}`.
   - The new device accepts only a payload that opens with the secret of a
     QR it showed or scanned; nothing in the payload can relax a check. It
     refuses the older unkeyed form (`x25519.`, keyed to the ECDH alone) and
     asks for the other device to be updated; an approving device refuses a
     `pair-request` QR without `ps` the same way.

   Without this, a hostile server could write its own payload (an account
   and sync key it knows) to a new device and read what that device syncs.

6. **Invite proof** — when the new device answers a `pair-invite` QR, the
   approving device learns the proposed keys from the server
   (`GET /v1/pairings/pending/{invite_id}`), and the one-in-100 code of step
   2 does not stop a server that grinds keys. So the challenge also carries
   `invite_proof = HMAC-SHA256(ps, "NexxPass/PairInvite/v1" || invite_id_16
   || account_id_32 || device_id_16 || device_ed25519_pub_32 ||
   device_x25519_pub_32)`; the server stores it opaquely and returns it with
   the pending request. The approving device recomputes it and offers only
   requests whose proof matches (constant-time compare); others are dropped
   with an "update NexxPass on the new device" hint. In the `pair-request`
   direction the approving device read the keys from the QR itself, so no
   proof is needed.

Replays, expired challenges, changed keys, wrong-account approvals, and
reused challenges are rejected. Pairing during routine or compromise rotation
is rejected (server plan §11). In `master_password_change`, the approver signs
both active and target versions exactly, and the target wrap is required, so an
approval cannot smuggle an unbound pending-version wrap.

## 15. Error response encoding

Every non-2xx response is exactly:

```json
{"error":{"code":"resync_required","message":"checkpoint is below the retained history floor","request_id":"3c1b9a7e-2f4d-4e3a-9b8c-7d6e5f4a3b2c"}}
```

- `code` — stable, machine-readable (the table below). Codes are append-only
  within a protocol version; clients MUST tolerate unknown codes.
- `message` — English, non-sensitive, not contract; MUST NOT echo request
  bodies, key material, or existence information.
- `request_id` — server-generated version-4 UUID for support correlation.
- `retry_after_s` — integer, present iff the HTTP status is 429/503.
- Field order here is normative for the byte-exact vector (§19.10); clients
  MUST NOT depend on JSON object key order on the wire.

Authentication failures MUST be uniform: a bad signature against a
nonexistent account and a bad signature against a real one return the same
`invalid_signature` body (server plan §5).

| `code` | HTTP | Meaning |
|---|---|---|
| `malformed_request` | 400 | Non-canonical path/query/b64u/UUID/JSON; duplicate keys |
| `invalid_input` | 400 | Well-formed but invalid values (sizes, key sets, versions) |
| `unsupported_protocol_version` | 400 | Missing/malformed/unknown `X-NexxPass-Protocol` |
| `invalid_signature` | 401 | Signature verification failed (uniform) |
| `timestamp_out_of_range` | 401 | Outside ±300 s |
| `replay_detected` | 401 | Nonce already consumed |
| `device_revoked` | 403 | Device revoked (holder of the device key may see this) |
| `identity_locked` | 403 | Account is `identity_locked`; every identity-signed request is rejected (server plan §11.1) |
| `account_suspended` | 403 | Account suspended by abuse controls; only the identity-signed restore is served (server plan §13.2) |
| `account_deletion_pending` | 403 | Account is in its deletion grace period; only `/accounts/me` and cancellation are served (server plan §13.2) |
| `recovery_required` | 403 | Account is gated pending restore/repair after a rollback event (server plan §13.3) |
| `not_found` | 404 | Account/device/item — uniform, non-enumerable |
| `conflict` | 409 | Account/device already exists; general state conflict |
| `account_id_retired` | 409 | Account ID was hard-purged and can never be re-registered (server plan §4, §13.2) |
| `pairing_challenge_invalid` | 409 | Pairing challenge unknown, expired, consumed, bound to another account, or submitted with changed public keys (server plan §6.1) |
| `item_deleted` | 409 | Edit or delete of a tombstoned item |
| `item_gone` | 409 | `base_version > 0` for an unknown, purged item |
| `base_version_conflict` | 409 | Conditional mutation rejected |
| `rotation_in_progress` | 409 | Operation forbidden during rotation |
| `resync_required` | 410 | Cursor below `max(tombstone_floor_seq, change_floor_seq)` |
| `request_too_large` | 413 | Body or blob over limit |
| `operation_id_reused` | 422 | Same `operation_id`, different operation hash (§12) |
| `unsupported_key_version` | 422 | Key version not accepted for current rotation state |
| `rate_limited` | 429 | Rate limit; `retry_after_s` required |
| `quota_exceeded` | 429 | Account quota (devices, records, bytes, snapshots) |
| `service_unavailable` | 503 | Temporary failure or lock timeout; `retry_after_s` required |

`POST /v1/sync/batch` returns HTTP 200 with per-operation results; codes in
this table apply per operation inside the batch response.

## 16. Limits (summary, normative)

| Limit | Value |
|---|---|
| Request body | 1 MiB |
| Batch operations | 100 (no duplicate `item_id`, no duplicate `operation_id` in one batch) |
| Decoded blob | ≤ 64 KiB; profile-v1 minimum 552 bytes |
| Timestamp window | ±300 s |
| Nonce retention | 48 h |
| Wrap length | exactly 105 bytes |
| Account ID / public keys on wire | `b64u`, 43 chars |
| Nonce on wire | `b64u`, 22 chars |
| Sync-session lifetime | ≤ 24 h |
| Pairing challenge lifetime | 5 min |
| Device label | 1–100 bytes UTF-8 |
| Key version / base version | integers `[0, 2^53-1]` on the wire |

Quota values themselves (devices, records, total ciphertext, concurrent
snapshots) are server configuration published before client integration
(server plan §13).

## 17. Account lifecycle messages

Recovery-phrase compromise is identity compromise (server plan §11, §13.4).
Key rotation cannot restore secrecy of historical ciphertext wrapped to the
old recovery recipient; only replacing the identity keys does. This section
defines the exact request bodies of the four account-lifecycle messages
required by server plan §2 item 9 (lock, identity migration, deletion,
deletion cancellation). All four are ordinary `/v1/` signed requests (§11).

### 17.1 Identity lock — `POST /v1/accounts/lock`

- Device-signed (§11), account-scoped.
- **Zero-length body** (no bytes); the body digest is the empty-string digest
  `e3b0c442…b855` (§11.2).
- Success sets `status = identity_locked`; every identity-signed request is
  then rejected with `identity_locked` (§15). Device-signed requests continue
  to work.
- The lock is cleared only by a successful identity migration (§17.2); it is
  otherwise one-way (server plan §11.1, §12).

### 17.2 Identity migration — `POST /v1/accounts/migrate`

In-place replacement of the account's identity keys on the **same account
ID** (server plan §11.1). Items, item versions, sequences, device keys, and
device wraps are untouched; because the blob AAD binds the unchanged account
ID (§10), no ciphertext is ever re-encrypted by migration.

Request body:

```json
{
  "identity_ed25519_pub": "b64u(32)",
  "identity_x25519_pub": "b64u(32)",
  "derivation_version": 1,
  "recovery_wraps": [
    { "key_version": 1, "wrap": "b64u(105)" }
  ]
}
```

- `identity_*_pub` — the NEW identity public keys derived from the new
  recovery phrase (§5, §6).
- `derivation_version` — the version of the derivation that produced them
  (§6); stored with the keys, unknown versions rejected with `invalid_input`.
- `recovery_wraps` — MUST contain exactly one entry whose `key_version` equals
  the account's active key version, carrying a §9 recovery wrap (105 bytes,
  version byte `0x01`) encrypted to `identity_x25519_pub`. Migration is
  rejected while a rotation is in progress (`rotation_in_progress`), so a
  pending-version wrap is never required. The server stores the entry with
  recipient `recovery` and MUST NOT inspect the wrap (§9): a wrap produced for
  any other recipient is a client-side lockout the server cannot detect.
- `X-NexxPass-Countersign` (a header, **not** a body field) — OPTIONAL
  `b64u` of a 64-byte detached Ed25519 signature by the **current (old)**
  identity key over:

  ```
  "NPSIdMig1" || account_id_32 || HEX(SHA256(raw_body_bytes))
  ```

  It is carried in a header precisely because the preimage contains the body
  digest: placed in the body it would have to cover itself (§11.2). If present
  it MUST verify against the stored identity public key, else the request fails
  with `invalid_signature`. If absent, the request is accepted on the active
  device signature alone — a device that joined via pairing never holds
  identity keys (§14), so requiring a countersignature would lock such devices
  out of migration. Like the other lookup headers, it sits outside the device
  signature's canonical string; its own domain-separated preimage binds it to
  the account and body.

Server transaction (account row locked, server plan §5, §12):

1. verify the device signature and device active state; require account
   status ∈ {`active`, `identity_locked`}; reject `account_deletion_pending`
   and `account_suspended`;
2. reject `rotation_in_progress`;
3. validate encodings and the exactly-one-wrap rule at the active key version;
4. verify the `X-NexxPass-Countersign` header when present;
5. replace the stored identity public keys and derivation version, delete
   every `recovery`-recipient wrap, insert the new wrap, set `active` if the
   status was `identity_locked` (migration is the sole transition out of
   `identity_locked` — server plan §12), and append `identity_migrated` to
   `account_events`, all in one transaction.

Effects after commit:

- the old identity public keys are no longer stored: identity-signed requests
  must be signed by the NEW key, and the old phrase can no longer read
  recovery wraps (they are re-encrypted to the new identity key);
- device-signed sync is unaffected throughout; no resync is triggered;
- devices still holding the superseded identity private key keep it locally;
  it no longer verifies against the server, and only identity-signed
  operations (recovery reads, recovery registration) become unavailable to
  them — they are derived solely from the new recovery phrase (server plan
  §11.1 documents the client obligations);
- Residual risk (documented, not mitigable in v1): an attacker holding the
  compromised phrase may complete migration first; devices SHOULD warn on any
  identity change observed via `/accounts/me` or the `identity_migrated`
  event (server plan §4).

### 17.3 Account deletion — `DELETE /v1/accounts`

- Identity-signed (§11) when the account is `active`; device-signed when the
  account is `identity_locked` — the phrase may be the attacker's (server plan
  §11.1, §13.2).
- **Zero-length body**; body digest = empty-string digest (§11.2).
- Sets `deletion_pending` and `deletion_requested_at` (server plan §13.2).

### 17.4 Deletion cancellation — `POST /v1/accounts/deletion/cancel`

- Active-device-signed, or identity-signed unless `identity_locked` (server
  plan §6).
- **Zero-length body**; body digest = empty-string digest (§11.2).
- Clears `deletion_pending` within the 30-day grace period (server plan
  §13.2).

## 18. Versioning and evolution

- HTTP paths are versioned (`/v1/…`); the protocol header carries the
  integer `1`. Unknown versions fail closed with `unsupported_protocol_version`.
- Format version bytes exist in: wraps (`0x01`). Domain strings
  (`NPSSv1`, `NPSOp1`, `NexxPass/…/v1`) are the versions of their derivations.
  Adding an algorithm or changing any preimage means a new domain string and
  a new protocol major version — never a silent change under `v1`.
- Key versions (`u32`) are an account-local monotonic allocator owned by the
  server (server plan §11); allocated versions are never reused.

## 19. Test vectors

All vectors are reproduced in `docs/vectors/protocol-v1.json` and were
generated with the client's own primitive stack (Rust: `blake3`, `hkdf` +
`sha2`, `ed25519-dalek`, `x25519-dalek`, `chacha20poly1305`). Inputs are fixed;
hex is lowercase; `b64u` is unpadded.

Fixed inputs:

| Input | Value (hex / text) |
|---|---|
| recovery entropy | `000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f` |
| account seed | `202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f` |
| device Ed25519 seed | `404142434445464748494a4b4c4d4e4f505152535455565758595a5b5c5d5e5f` |
| device X25519 scalar | `606162636465666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f` |
| sync key `K_1` | `808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f` |
| wrap ephemeral scalar | `a0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebf` |
| wrap nonce | `00` ×24 (24 zero bytes) |
| blob nonce | `c0c1c2c3c4c5c6c7c8c9cacbcccdcecfd0d1d2d3d4d5d6d7` |
| token HMAC key | `e0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbfcfdfeff` |
| signature nonce | `d8d9dadbdcdddedfe0e1e2e3e4e5e6e7` |
| `device_id` | `1f2e3d4c-5b6a-4978-8394-a5b6c7d8e9f0` |
| `item_id` | `0a1b2c3d-4e5f-4607-8899-aabbccddeeff` |
| `operation_id` | `6ba7b810-9dad-41d1-80b4-00c04fd430c8` |
| `session_id` | `0f1e2d3c-4b5a-4697-8819-2a3b4c5d6e7f` |
| `pairing_id` | `9a8b7c6d-5e4f-4321-9012-3456789abcde` |

### 19.1 Recovery phrase and identity (§5, §6)

| Output | Value |
|---|---|
| checksum | `a67b` |
| phrase (flat) | `000G40R40M30E209185GR38E1W8124GK2GAHC5RR34D1P70X3RFTCYR` |
| phrase (display) | `000G4-0R40M-30E20-9185G-R38E1-W8124-GK2GA-HC5RR-34D1P-70X3R-FTCYR` |
| `identity_seed` | `4d4417d667b178ba897f0261823ae8601219b7fe70aaad00f24285717a959a2a` |
| `identity_ed25519_seed` | `fa1e9536a3bb1f2e0de0696aaea9197bbcc75d75831a3f98b1231ece673ef7b8` |
| `identity_ed25519_pub` | `0c85bb383a5042904f86e7fbdea50e368f787148f73c873c9adbe63b37c6680f` (`DIW7ODpQQpBPhuf73qUONo94cUj3PIc8mtvmOzfGaA8`) |
| `identity_x25519_scalar` | `f1eebed7ac7a0f3afbf166f9da47dac85d913c57e5e8aceffaf7b31ed2decc54` |
| `identity_x25519_pub` | `c91a3f9f804968438d1252a3272d5c1b0886c9b0e7401a086095a7354207a316` (`yRo_n4BJaEONElKjJy1cGwiGybDnQBoIYJWnNUIHoxY`) |

### 19.2 Account ID (§6)

| Output | Value |
|---|---|
| `account_id` | `a91437c31ae621041752d833d9ad92adfd848c98d19d796885221d40144c4aba` (`qRQ3wxrmIQQXUtgz2a2Srf2EjJjRnXlohSIdQBRMSro`) |

### 19.3 Device keys and digest (§7)

| Output | Value |
|---|---|
| `device_ed25519_pub` | `2543b92ff1095511476adc8369db6ddc933665a11978dda1404ee1066ca9559d` |
| `device_x25519_pub` | `675dd574ed7789310b3d2e7681f3790b466c773b1521fecf36577958371ea52f` (`Z13VdO13iTELPS52gfN5C0ZsdzsVIf7PNld5WDcepS8`) |
| `device_pub_digest` | `683a7f7ca89ed047c5324912f345c5416d2e55b02d7d3c79b6daef5762a0bc80` |

### 19.4 Pairing verification code (§14)

| Output | Value |
|---|---|
| code | `799256` |

### 19.5 Device wrap, `K_1` → device (§9)

| Output | Value |
|---|---|
| shared secret | `7d2b27728737a71d60a72c053181712f882e3acd11938cd5062cfb6ace23ba40` |
| `wrap_key` | `29d301c35810c56b4ba77a73d6016c92dbddae63b0182a874dff5e4a184b0822` |
| AAD | `4e657878506173732f577261702f7631` ‖ account_id ‖ `00000001` ‖ `01` ‖ device_id¹⁶ |
| wrap (hex) | `01605a725d2a4adfeeb1a29e17edd621c1b7593ee8cdbc44ac6c4ab6e2f805d23c` ‖ 24×`00` ‖ `47b17c9d20a8b9b2e88bf13999ef230f389b320f0d8e37898b7ea4364bcdd861bf45b7cbd88a90c4f53a375b52b652cd` |
| wrap (`b64u`) | `AWBacl0qSt_usaKeF-3WIcG3WT7ozbxErGxKtuL4BdI8AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAR7F8nSCoubLoi_E5me8jDzibMg8NjjeJi36kNkvN2GG_RbfL2IqQxPU6N1tStlLN` |

### 19.6 Recovery wrap, `K_1` → identity (§9)

| Output | Value |
|---|---|
| `wrap_key` | `b677b4af5946c363c110eeadfca92a1a8efad7e3a473ccf042b5230f828792e4` |
| AAD | `4e657878506173732f577261702f7631` ‖ account_id ‖ `00000001` ‖ `00` |
| wrap (`b64u`) | `AWBacl0qSt_usaKeF-3WIcG3WT7ozbxErGxKtuL4BdI8AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIGQmaOCMkssSVwYrmF8Em5Uc6IHn8QEnl9O1ccv4k8z3NokHz9d7GVjNEvYeG16I` |

### 19.7 Item blob (§10)

Plaintext JSON (101 bytes):
`{"schema":3,"record_type":"login","title":"Example","login":{"username":"demo","password":"hunter2"}}`

This JSON is fixed test input chosen at draft time — **illustrative only**,
not a schema-conformant payload. Real payloads are schema-v3
`RecordPlaintext` per `docs/record-schema-v3-plan.md` (the payload field is
`schema_version`), and the sync layer never parses the plaintext (§1).

| Output | Value |
|---|---|
| `json_len` / `padded_len` | `101` / `512` |
| AAD | `4e657878506173732f53796e63426c6f622f7631` ‖ account_id ‖ item_uuid¹⁶ ‖ `00000001` ‖ `00000001` |
| envelope length | `552` bytes |
| envelope (`b64u`) | `wMHCw8TFxsfIycrLzM3Oz9DR0tPU1dbXkRuMHlOUpHfeh2qR65zAXLisbXymZFp1vMXico9SS3o3NDzILuoxnuwG45vro5ZVERyp5qaGJSoPavdemkqvlGGR_iGoH4mb5IyOGLZ4SdO9YVh5CBzY2tv-B-x_o3Xqra3B9r1iKP_Y7D_g-CWkxTyMXXMWo-_GfCZi8iTtmxWYQGSakRGq5LxIyZTcVyIvujTHqzlP-NuidHXB37biS0e88QrvuVzUeJvJxPzZSJDfrpmf-rkfPyGfyegBZtmC09zRN6LAs3o_PLXkvpW8FsFhX4iX9QEfN01gkQcPtEl9rjYPusSVgzk3qvYBddd00cZ1C9kw35ChstC4MdVSqeOpjgcZI2n6ofx7mf1rVFS2nDudaWWtkFyT-6L_yevmDwcn___g-RV2q0gobG8Xn91WYOZzjzRfBAqdu-OijJ8KIOFzgWS86X6AV3H0xHlX_TqN_oVgAigqy9XibyURQJu8YXCbVTGeB9P-ARaOQhns59KJoI3XA09zVQTaW5g_CjHpzibBuK1wilgi_JRE8pi7Yy-ySAyqAdCGBNt_h5uUSfFwdkxnIIdWt-c1UJ5OfbIxQT6qZksvy3l6iDq4afC9AznU1hhbavLI5aJ-t_dgvEHIuxWm_HBMjrla2WH-d7tw3UKf7QSwqipJ75TStnk7AlAFkaJv6nmBb2duZh0wOejraXLOeKHorS8iwAx5` |

### 19.8 Operation hashes (§12)

Put (`base_version = 0`, `key_version = 1`, payload = §19.7 envelope):

| Output | Value |
|---|---|
| preimage (hex) | `4e50534f7031` ‖ account_id ‖ `01` ‖ item_uuid¹⁶ ‖ `0000000000000000` ‖ `00000001` ‖ `2136f24e02f521a8941025ecd7623b28fded4d8f86a38df8919b64f8e92a4b24` |
| `op_hash` | `29f82706c746db7658f95ec5d3612193a5d39eca53c6e33488aa12667f5ed71d` |

Delete (`base_version = 1`):

| Output | Value |
|---|---|
| preimage (hex) | `4e50534f7031` ‖ account_id ‖ `02` ‖ item_uuid¹⁶ ‖ `0000000000000001` ‖ `00000000` ‖ 32×`00` |
| `op_hash` | `1993ca0176ea58e65f8381902f18d2a6c04af67934462af82c9c2c30430966a1` |

### 19.9 Request signature (§11)

`POST /v1/sync/batch`, empty query, timestamp `1760000000`, nonce
`2Nna29zd3t_g4eLj5OXm5w`, body = one put operation wrapping the §19.7
envelope:

```json
{"operations":[{"operation_id":"6ba7b810-9dad-41d1-80b4-00c04fd430c8","op":"put","item_id":"0a1b2c3d-4e5f-4607-8899-aabbccddeeff","base_version":0,"key_version":1,"blob":"wMHCw8TFxsfIycrLzM3Oz9DR0tPU1db…Ax5"}]}
```

| Output | Value |
|---|---|
| body SHA-256 | `97299dcd72526dab80e0fbc46242a7e61d707d7dea892d9a3d9a26ebdb1ded08` |
| canonical string | `NPSSv1\nPOST\n/v1/sync/batch\n\n1760000000\n2Nna29zd3t_g4eLj5OXm5w\n97299dcd72526dab80e0fbc46242a7e61d707d7dea892d9a3d9a26ebdb1ded08` (LF = `0x0A`, nothing else) |
| signature (device Ed25519) | `a5ad42eb87d93ad19cd97603b62728568b70a628102dd5bc6db8424833245bb3cbe0c4558ef0e9ab14deddffb515cf27d510d9c5501177e3538c200b921c5e0c` (`pa1C64fZOtGc2XYDticoVotwpigQLdW8bbhCSDMkW7PL4MRVjvDpqxTe3f-1Fc8n1RDZxVARd-NTjCALkhxeDA`) |

The full body (with the complete `blob` value) is in
`docs/vectors/protocol-v1.json` under `signature.body`.

### 19.10 Token, receipt, error body (§13, §15)

Deployment epoch `7`, page `2`, `H = 1234`, next cursor `999`, expiry
`1760003600`:

| Output | Value |
|---|---|
| token (`b64u`) | `AQAAAAAAAAAHDx4tPEtaRpeIGSo7TF1ufwAAAAIAAAAAAAAE0gAAAAAAAAPnAAAAAGjnhhDMxKU1KTy9YmECW32hM_zd` |
| receipt (`b64u`) | `AQ8eLTxLWkaXiBkqO0xdbn8AAAACAAAAAAAAA-edOXgy4KdvY1y-bSup1bGs` |
| receipt body (hex) | `010f1e2d3c4b5a469788192a3b4c5d6e7f0000000200000000000003e7` |
| error body (exact bytes) | `{"error":{"code":"resync_required","message":"checkpoint is below the retained history floor","request_id":"3c1b9a7e-2f4d-4e3a-9b8c-7d6e5f4a3b2c"}}` |

Receipt fields: `rv = 0x01`, `page_number = 2`, `terminal_seq = 999` (equal
to the token's `next_cursor`); `body_hex`, `mac_input_hex`, and `terminal_seq`
are recorded in `docs/vectors/protocol-v1.json`. The token and the receipt
are independent fixed test inputs — they are not asserted to describe one
coherent session state.

## 20. Conformance

Every implementation (Rust client core, Dart layer, server) MUST pass, per
protocol version:

1. the §19 vectors byte-for-byte (phrase parse, derivations, account ID,
   digests, wrap seal/unseal, blob seal/unseal, both op hashes, signature
   verify, token/receipt MAC verify, code);
2. negative vectors: altered account ID / recipient / key version in any AAD
   context must fail authentication; non-canonical `b64u`, UUID, path, and
   query encodings must reject with the §15 codes;
3. canonicalization fuzz: duplicate JSON keys, oversized integers, unicode
   edge cases — identical error codes across implementations (server plan
   §15).

A vector mismatch is a failed test to resolve against **this** document, not
a reason to silently override it (server plan §2.1).
