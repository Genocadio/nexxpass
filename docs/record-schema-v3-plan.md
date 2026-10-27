# NexxPass Record Schema v3 — Restructure & Standardization Plan

**Status:** Proposed · **Scope decisions:** grouped `login` sub-object · fresh start (no legacy migration) · schema + bridge + UI + existing importers · first-class secure note, SSH key, Wi-Fi, database, API credential and passkey types

**Goal:** provide a typed, encrypted storage model for the common password-manager item families, including passkeys: `Login | SecureNote | Card | Identity | Authenticator | SshKey | Wifi | Database | ApiCredential | Passkey`. Preserve the common field model (favorite, folders, tags, timestamps, typed custom fields, security questions and password history) while giving non-login items dedicated data structs. Passkey private keys remain inside the encrypted record payload. This is a storage and in-app behavior goal, not a claim of lossless import/export compatibility with every vendor-specific field or hardware-bound credential.

---

## 1. Current structure

### 1.1 Storage (unchanged by this plan)

Single SQLite file, format v2 (`docs/vault-format.md`):

| Table | Contents |
|---|---|
| `vault_meta` | Header: Argon2id params, salt, key slots wrapping the DEK (password + biometric) |
| `records` | `rid` + opaque padded AEAD envelope per record (`nonce(24) ‖ XChaCha20-Poly1305(JSON)`) |
| `manifest` | Encrypted index (rid + envelope/folder/attachment hashes) — tamper/rollback detection |
| `folders`, `attachments` | Sealed side-channel blobs, manifest-covered |

The restructure changes **only the decrypted record JSON payload**. Envelope mechanics, AAD binding, padding buckets, manifest and header stay identical — **no vault-format-version bump**. The payload has its own explicit schema version and validates that the selected record type has the matching data object; future payload changes must define their compatibility/migration behavior rather than relying on `serde(default)` alone.

### 1.2 Record payload today (`rust/src/vault/records.rs:265`)

```
RecordPlaintext {
  uuid, title,
  username, password, url?, notes?, totp_secret?,     ← login fields FLAT at root
  tags: Vec<String>,                                   ← favourite = magic tag "fav"
  created_at, updated_at,                              ← importers overwrite with import time
  record_type: Login | Card | Identity | Authenticator,
  card?: CardData,                                     ← already global-complete (PIN, valid-from, type, billing)
  identity?: IdentityData,                             ← already richer than competitors
  uris: Vec<RecordUri>,                                ← at root; match modes map 1:1 to Bitwarden
  folder_uuid?, attachments, trashed_at?
}
```

Nested: `CardData` (16 fields), `IdentityData` (37 fields), `RecordUri { uri, match_mode, pattern }`, `AttachmentRef`.

### 1.3 Bridge & UI

- `rust/src/api/core.rs` mirrors every field into FRB types `Record` / `NewRecord` / `RecordListItem` (username/password/url/totpSecret/uris at root); Dart classes generated in `lib/core/rust/api/core.dart`.
- Six **whole-`Record` round-trip sites** rebuild every field: `record_edit_screen.dart:1181,1268`, `record_detail_screen.dart:314`, `vault_home_screen.dart:108`, `autofill_bridge.dart:617`, `test/helpers/vault_service_fake.dart:111,194,589`.
- Favourites: `FAVORITE_TAG = "fav"` (`core.rs:2361`) + Dart `favoriteTag` (`vault_provider.dart:22`).

### 1.4 Importers today (`rust/src/vault/importers.rs`)

Support Bitwarden JSON, 1Password .1pux/JSON, universal CSV. At commit (`core.rs:3662`) they hardcode `folder_uuid: None`, `created_at = now`, `tags = []`, and **discard** custom fields, security questions, password history, favourites, timestamps, folders; Bitwarden SSH-key items are silently skipped (`importers.rs:436`). Proton Pass: not supported (misdetected as .1pux).

### 1.5 Dead / legacy paths

`CAPTURED_FROM_PREFIX` notes hack (+ `captured_package`, `without_capture_note`, note-branch of `package_match_score`), root `url` field, `effective_uris()` legacy promotion, `RecordSummary`, `CardFieldValue` (bridge-ignored).

---

## 2. Gap matrix — what competitors store that NexxPass cannot

| Data | Bitwarden | 1Password | Proton Pass | Dashlane | NexxPass today |
|---|---|---|---|---|---|
| Custom fields (typed, sectioned) | `fields[]` | `sections[].fields` | `extraData` | custom fields | ❌ none |
| Security questions | Q/A field pairs | question sections | `security-question` extraData | native Q/A | ❌ none |
| Password history | `passwordHistory[]` | `details.passwordHistory` | — | native | ❌ none |
| Favourite flag | `favorite` | `favIndex` | pinned | native | ⚠️ magic tag `fav` |
| Item timestamps | `creationDate`/`revisionDate` | `createdAt`/`updatedAt` | `creationTimeInt`/`modificationTimeInt` | native | ⚠️ fields exist, importers overwrite |
| Folders / vault grouping | `folders[]` + `folderId` | vault name | vault/shareId | folders | ⚠️ model exists, importers hardcode None |
| Tags | — | `tags[]` | — | categories | ⚠️ model exists, 1P importer drops |
| Second password | custom field | designated "second password" | — | second secret | ❌ none |
| Password revision date | `passwordRevisionDate` | — | — | — | ❌ none |
| Third address line | `address3` | — | — | address line 3 | ❌ none (have 2 lines) |
| Archived state | — | `state:"archived"` | state | archived | ❌ none |
| SSH keys | `sshKey` cipher | SSH category | SSH item | — | ❌ silently dropped |
| Secure notes | note item | Secure Note | note item | secure note | ⚠️ body is currently generic `notes` |
| Wi-Fi networks | custom/item fields | Wi-Fi | Wi-Fi | — | ❌ no typed network model |
| Database credentials | custom fields | database item | database item | — | ❌ no typed connection model |
| API credentials / tokens | custom fields | API credential item | API key / token items | — | ❌ no typed credential model |
| Aliases | — | — | alias items | — | ❌ no dedicated alias kind |
| Passkeys | `fido2Credentials` | not exported in 1PUX | passkeys | passkeys | ✅ first-class `PasskeyData`; import only when export includes software-exportable private-key material |

The new typed kinds cover the common fields for these item families. They do not claim to model every vendor-specific variant. Aliases remain representable as logins with custom fields until a dedicated alias type is justified.

---

## 3. Target schema v3

### 3.1 Root `RecordPlaintext`

| Field | Type | Status | Precedent |
|---|---|---|---|
| `uuid`, `title`, `notes?`, `tags` | as today | keep | — |
| **`schema_version`** | **u16 (NEW, required)** | decrypted payload schema; independent of vault container version | — |
| `record_type` | enum, **lowercase wire** (`"login"`) | keep + normalize | BW `type` |
| **`favorite`** | **bool (NEW)** | replaces `fav` tag | BW `favorite`, 1P `favIndex>0` |
| **`archived`** | **bool (NEW)** | distinct from trash; archived items remain restorable | 1P `state:"archived"` |
| `created_at`, `updated_at` | i64 | keep; **importers must populate from source** | BW/1P dates |
| `folder_uuid?`, `attachments`, `trashed_at?` | as today | keep; importers populate | BW `folderId` |
| **`login?`** | **`LoginData` (NEW)** | grouping move | BW `cipher.login`, 1P `loginFields`, Proton `data.content` |
| **`secure_note?`** | **`SecureNoteData` (NEW)** | dedicated note body/format | BW notes, 1P Secure Note |
| `card?` | `CardData` | **unchanged** (already a superset) | — |
| `identity?` | `IdentityData` | keep **+ `address_line3`** | BW `address3` |
| **`ssh_key?`** | **`SshKeyData` (NEW)** | key material + metadata | BW `sshKey`, 1P SSH Key |
| **`wifi?`** | **`WifiData` (NEW)** | personal and enterprise network credentials | Wi-Fi items |
| **`database?`** | **`DatabaseData` (NEW)** | typed connection parameters | database items |
| **`api_credential?`** | **`ApiCredentialData` (NEW)** | API-key, bearer and OAuth client credentials | API credential items |
| **`passkey?`** | **`PasskeyData`** | private key and WebAuthn credential metadata; may accompany a login or stand alone | WebAuthn/FIDO2 |
| **`custom_fields`** | **`Vec<CustomField>` (NEW)** | shared, all types | BW `fields[]`, 1P sections, Proton `extraData` |
| **`security_questions`** | **`Vec<SecurityQuestion>` (NEW)** | first-class, root-level | Dashlane native, 1P/Proton/BW field pairs |
| **`password_history`** | **`Vec<PasswordHistoryEntry>` (NEW)** | shared | BW/1P/Dashlane |
| **`linked_records`** | **`Vec<LinkedRecordRef>` (NEW)** | explicit record-to-record relation; unresolved references retained | linked items |

Exactly one primary type-specific payload is present and must agree with `record_type` (`Authenticator` uses `login` as specified below). `passkey` is an allowed credential payload on a `Login` record or the required payload on a standalone `Passkey` record; no other record type may carry it. Type-specific structs are optional at the Rust serialization boundary only to support bridge construction; CRUD validates these invariants before writing and after decrypting. Shared root fields (`notes`, attachments, tags, timestamps, favorite, archived) remain available where meaningful. Archiving does not set `trashed_at`; if an archived item is later trashed, preserve `archived` so restoring from Trash returns it to the archive.

### 3.2 `LoginData` (new home for the flat fields + additions)

| Field | Type | Note |
|---|---|---|
| `username`, `password` | String | moved from root |
| `totp` | Option\<String\> | **renamed** from `totp_secret`; bare base32 or full otpauth URI unchanged |
| `uris` | Vec\<RecordUri\> | moved from root; match modes unchanged |
| **`second_password`** | Option\<String\> | 1P designation / Dashlane second secret |
| **`password_changed_at`** | Option\<i64\> | BW `passwordRevisionDate` |

`Authenticator` records = `login: Some(LoginData { totp, …empty })` — one TOTP location, matching Bitwarden; type marker still excludes them from autofill.

### 3.3 Additional typed item structs

```
SecureNoteData        { body: String, format: PlainText | Markdown }
SshKeyData            { private_key: String, public_key: Option<String>, fingerprint: Option<String>,
                        key_type: Option<String>, comment: Option<String>, passphrase: Option<String> }
WifiData              { ssid: String, security: String, password: Option<String>, hidden: bool,
                        eap_method: Option<String>, phase2_method: Option<String>,
                        identity: Option<String>, anonymous_identity: Option<String>,
                        ca_certificate_attachment_uuid: Option<String>,
                        client_certificate_attachment_uuid: Option<String>,
                        private_key_attachment_uuid: Option<String> }
DatabaseData          { engine: String, host: Option<String>, port: Option<u16>,
                        database: Option<String>, username: Option<String>, password: Option<String>,
                        socket_path: Option<String>, ssl_mode: Option<String>,
                        connection_string: Option<String>, options: Vec<CustomField> }
ApiCredentialData     { auth_type: String, base_url: Option<String>, header_name: Option<String>,
                        scheme: Option<String>, key_name: Option<String>, key_value: Option<String>,
                        username: Option<String>, password: Option<String>, token: Option<String>,
                        client_id: Option<String>, client_secret: Option<String>,
                        refresh_token: Option<String>, scopes: Vec<String>, audience: Option<String>,
                        token_url: Option<String>, expires_at: Option<i64> }
PasskeyData           { credential_id: String, rp_id: String, rp_name: Option<String>,
                        user_id: Option<String>, user_name: Option<String>, user_display_name: Option<String>,
                        private_key: String, public_key_cose: String, sign_count: i64,
                        discoverable: bool, transports: Vec<String> }
CustomField           { name: String, value: CustomFieldValue, section: Option<String>,
                        sort_order: u32, source_type: Option<String>,
                        raw_value_json: Option<String> }
CustomFieldValue      = Text(String) | Secret(String) | Boolean(bool) | Url(String) |
                        Email(String) | Date(String) | Phone(String) | Number(String)
SecurityQuestion      { question: String, answer: String }
PasswordHistoryEntry  { password: String, changed_at: i64 }
LinkedRecordRef       { record_uuid: String, relation: String }
```

`CustomFieldValue` is a tagged union: booleans remain booleans, secrets are distinguishable for masking/reveal/copy policy, and URL/email/date/phone/number values retain their semantic type. `section` and `sort_order` preserve grouping and order. Preserve unknown source type identifiers in `source_type`; if values cannot be interpreted, keep a bounded opaque JSON payload alongside the field rather than silently coercing them to text. Any opaque payload is still inside the encrypted record envelope and must have size limits and secret-lifetime handling. Bitwarden linked fields that refer to organization-owned ciphers cannot be resolved as ordinary fields; preserve their source type/reference as unresolved metadata rather than claiming they are linked successfully.

`WifiData.security`, `DatabaseData.engine`, and `ApiCredentialData.auth_type` are stable lowercase identifiers rather than closed enums, so new/vendor-specific values can be retained without making old clients fail to deserialize. Recognized values drive validation and UI. Certificate/private-key material uses existing per-record encrypted attachments, referenced by attachment UUID; never put file bytes in a field or log connection strings/tokens.

All fields—including identifiers, endpoints, SSIDs, notes and titles—remain inside the encrypted record payload. Secret values (SSH private key/passphrase, Wi-Fi PSK/EAP identity credentials, database passwords/connection strings, API keys/tokens/client secrets, hidden custom-field values, question answers and password history) must use the existing Rust zeroization discipline and masked UI defaults. Do not autofill any new item type as a login, card or identity.

Passkey `private_key` is the base64url-encoded 32-byte P-256 scalar and `public_key_cose` is the base64url-encoded COSE_Key. Both stay inside the encrypted record envelope; zeroize the private scalar on drop and expose it only to the assertion-signing path. Preserve credential ID, RP ID, user handle/name, discoverability, sign counter, and transports on save, import, sync, and restore. A provider export that omits private-key material cannot create a usable passkey and must be reported as unsupported rather than silently imported as a working credential. 1Password 1PUX does not export passkeys; its transfer flow is outside schema import fidelity.

### 3.4 Rename / delete ledger

| Action | Old → New |
|---|---|
| Move + rename | root `totp_secret` → `login.totp` |
| Move | root `username`/`password`/`uris` → `login.*` |
| Delete | root `url` (project `uris[0]` where a single URL is needed) |
| Delete | capture-note hack: `CAPTURED_FROM_PREFIX`, `captured_package()`, `without_capture_note()`, `effective_uris()` promotion, `package_match_score` note branch (real `androidapp://` URIs already exist) |
| Promote | `fav` tag → `favorite: bool` (`FAVORITE_TAG`, `is_favorite()`, Dart `favoriteTag` all go) |
| Keep | `autofill` provenance tag |
| Normalize | serde enums → lowercase (`"login"`, `"hidden"`, `"domain"`), matching the bridge vocabulary |
| Delete dead | `RecordSummary`, `CardFieldValue` |
| Add | `SecureNote`, `SshKey`, `Wifi`, `Database`, `ApiCredential`, and `Passkey` record types and matching encrypted payloads |
| Add | sectioned/ordered typed custom fields and `LinkedRecordRef` |

### 3.5 Fresh-start and payload-version consequences

No serde aliases, no fold-in readers, no migration transaction for the pre-release schema break (fresh-start decision). Missing/unsupported `schema_version`, or a type/payload mismatch, must fail with a clear actionable error rather than a generic crypto/deserialization failure. This does not make future schema changes migration-free: each later payload version must specify read/write compatibility or an explicit migration before shipping. `docs/vault-format.md` §8.5 `record_json` listing is rewritten (also fixes its stale `record_version` entry).

### 3.6 Type semantics and shared-field conventions

- **SSH key** → `SshKey` + `SshKeyData`; private key/passphrase are always masked and never autofill-offered
- **Passkey** → standalone `Passkey` or `Login.passkey`; private key is always encrypted and never shown in ordinary detail views; assertion signing is the only plaintext use
- **Secure note** → `SecureNote` + `SecureNoteData.body`; root `notes` stays optional ancillary context, not a substitute for the body
- **Wi-Fi** → `Wifi` + `WifiData`; support open/WEP/WPA personal and enterprise fields; certificates/private keys use encrypted attachments
- **Database** → `Database` + `DatabaseData`; structured connection values are primary, with `connection_string` retained for source/vendor-specific formats and treated as secret
- **API credential** → `ApiCredential` + `ApiCredentialData`; support API key, bearer token, basic and OAuth client-credential shapes without requiring every optional field; preserve unknown `auth_type`
- **Proton alias** (future importer) → `Login`, username = alias address, mailboxes in custom fields
- **Bank account** (future) → typed custom fields until a dedicated model is scoped
- **Archived item** → root `archived: bool` with archive/restore behavior; never encode archive as trash or rely on a tag
- **Linked item** → `LinkedRecordRef` to a NexxPass UUID when resolvable; preserve unresolved external references, do not invent a local target

---

## 4. Phases

### Phase 0 — Prep
- Save this doc; open a working branch.
- Baseline: `cargo test`, `flutter test` green.

### Phase 1 — Rust storage model (`rust/src/vault/records.rs`)
- Add `LoginData`, `SecureNoteData`, `SshKeyData`, `WifiData`, `DatabaseData`, `ApiCredentialData`, typed `CustomFieldValue`, `SecurityQuestion`, `PasswordHistoryEntry`, and `LinkedRecordRef`; preserve and validate the existing `PasskeyData` payload and its Login/Passkey attachment rules; rework `RecordPlaintext` per §3.1–3.3; add `IdentityData.address_line3`; lowercase serde identifiers.
- Add encrypted payload `schema_version` and strict type/payload validation. Keep the vault container format v2; reject unsupported payload versions with an explicit error. Fresh-start policy means no pre-release migration in this task, not permission to omit versioning for future changes.
- Delete §3.4 ledger items (capture-note machinery, dead code).
- Clearer deserialization error for legacy payloads (§3.5).
- **Exit:** `cargo build` — compiler enumerates every downstream touch-point; `cargo test` failures are the Phase 2/3 checklist.

### Phase 2 — Rust API core (`rust/src/api/core.rs`)
- Bridge mirror structs for every typed payload and custom-field union; preserve `PasskeyData` on `Record`/`NewRecord`; update `Record`, `NewRecord` (−root username/password/url/totpSecret/uris, +typed payloads/favorite/archived/customFields/securityQuestions/passwordHistory/linkedRecords); `RecordListItem`: `url?` → `primaryUri?`, +`favorite`/`archived`.
- Conversions: `to/from_stored_login`, identity +`address_line3`, card untouched; rework `record_from_plaintext`.
- CRUD `add_record`/`update_record` carry all new fields and reject mismatched type/payload combinations; list projections and search never expose secret subfields.
- Autofill/health: `fill_record_password` → `login.password`; URI scoring → `login.uris`; domain-fill sort uses `favorite`; delete `FAVORITE_TAG`/`is_favorite`.
- Import commit path (`import_vault_records`): pass through `favorite`, `folder_uuid`, source timestamps, tags, and the three new vectors (v1 and v2 branches).
- **Exit:** `cargo test` green except importer tests (Phase 3) — clippy/fmt clean.

### Phase 3 — Importers (`rust/src/vault/importers.rs`)
`ImportedRecord` mirrors the new schema. Per format, map supported source values into the typed payloads and preserve unrecognized fields using the §3.3 fallback; importer fidelity limits remain explicit:
- **Bitwarden JSON:** `folders[]` → folders (+`folderId` mapping) · `favorite` · `creationDate`/`revisionDate` timestamps · `fields[]` → typed/sectioned custom_fields · SQ heuristic (`/question/i` field + adjacent answer → `security_questions`) · `passwordHistory` (ISO→unix) · `sshKey` items → `SshKey` · identity `address3` · notes type → `SecureNote` · `login.fido2Credentials` → usable `PasskeyData` only when private-key material is present and valid.
- **1Password 1PUX/JSON:** vault→folder · `favIndex`→favorite · archived→`archived: true` · `tags[]` · `createdAt`/`updatedAt` · designations username/password/one-time password/second password → `login.*` · sections → custom_fields with value-type, section and order preservation · question-shaped sections → `security_questions` · `passwordHistory` · Secure Note / SSH Key / Wi-Fi / Database / API Credential categories map to their corresponding typed data where source fields are known.
- **Universal CSV:** TOTP header fix (`login_totp`, `One-time password`, `otpauth`) · `folder` and `favorite` columns.
- Fixture tests per format asserting the new fields.
- **Exit:** `cargo test` fully green.

### Phase 4 — Bridge regeneration
- `flutter_rust_bridge_codegen generate`; commit generated `frb_generated.*` + `lib/core/rust/api/core.dart`.
- **Exit:** `flutter analyze` clean on generated code.

### Phase 5 — Flutter UI & services
- `test/helpers/vault_service_fake.dart` rebuilt first (projections: `_toListItem`, `_withOrg`, `_firstWebUri`, favourite sort) — highest silent-breakage risk.
- `record_edit_screen.dart`: type-specific editors for Login, Secure Note, Card, Identity, Authenticator, SSH Key, Wi-Fi, Database and API Credential; preserve existing passkey editing/attachment flows for Login and standalone Passkey records; typed/sectioned/reorderable **Custom fields** editor and **Security questions** editor; `_save`/`_saveLink` build and validate the primary payload plus any allowed attached passkey.
- `record_detail_screen.dart`: favourite bool round-trip; type-specific read-only detail views; custom fields (secret masked+reveal), Q/A (masked answers), password history (read-only + copy), SSH key/network/database/API secret copy controls with clipboard clearing.
- `vault_home_screen.dart` folder-migration round-trip + favourite dock filter + archived view; `vault_provider.dart` favorite/archive filters via first-class bools; `autofill_bridge.dart` capture/conflict paths carry `login` + append custom fields + `address_line3`.
- **Checklist:** all six whole-`Record` round-trip sites (§1.3) carry every new field — add a "new fields survive save" assertion per site. Type selectors, autofill, password health and search must not accidentally treat new types as logins.
- Kotlin autofill: **no change** (consumes CardSecrets/IdentitySecrets/password strings).
- **Exit:** `flutter test` green; manual smoke: create each record type, add custom field + SQ + reveal/mask behaviour, register and use a passkey, and verify passkey data survives save/reopen.

### Phase 6 — Tests
- Rust: round-trips and validation for every type-specific payload, including login-attached and standalone passkeys; secret redaction/projection tests; typed and opaque custom fields; section/order; linked/unresolved refs; payload-version rejection; importer fixtures for typed items and exported passkeys; passkey registration/assertion tests prove sync serialization preserves credential ID, RP ID, key material, counter and transports; delete capture-note tests; autofill tests prove non-login types are excluded.
- Flutter: per-type editor/detail and save/reload tests; custom-field add/remove/reorder/section/type; archive/restore; SQ add/reveal; masking and clipboard-clear tests for each secret-bearing item; invalid type/payload rejection.
- **Exit:** full matrix green: `cargo test` · `cargo clippy --all-targets --all-features -- -D warnings` · `cargo fmt --check` · `flutter test`.

### Phase 7 — Docs & cleanup
- Rewrite `docs/vault-format.md` §8.5 `record_json` (fix stale `record_version`, document payload schema version and type invariants); update `docs/status.md`, README feature table; document §3.6 conventions, security handling and the Bitwarden-encrypted-JSON limitation.

### Phase 8 — On-device verification
- `flutter build apk --debug`; smoke: create/edit/reopen one of every item kind; SSH private key, Wi-Fi PSK, database password and API token stay masked and copy/clear correctly; new kinds never appear as autofill candidates; favorite/archive toggles work; archive restore is independent of trash/expiry.
- Follow-up (out of scope, schema-ready): Proton Pass importer, Dashlane CSV importer, `.1pux files/` + Bitwarden zip attachment import, vault export.

---

## 5. Risks

| Risk | Mitigation |
|---|---|
| Six whole-`Record` Dart round-trips silently drop new fields | Explicit checklist (§1.3) + per-site save assertions (Phase 5/6) |
| `vault_service_fake.dart` drifts from real projections | Rebuild it first, keep it minimal |
| BW security-question heuristic is name-dependent | Narrow `/question/i` match; fall back to plain custom fields — never guess |
| Fresh start bricks any old prototype vault | Clear "legacy pre-v3 schema — recreate vault" error (Phase 1); accepted by decision |
| Lowercase serde enums touch every JSON comparison | Single normalization in Phase 1; tests catch stragglers |
| Type-specific fields are accidentally exposed through list/search/autofill projections | Keep list summaries metadata-only; add secret-redaction and non-login autofill tests |
| Vendor-specific custom fields cannot be represented by known value variants | Retain source type and bounded opaque value; preserve section/order; do not silently coerce |
| Wi-Fi enterprise certificate and database/API vendor options vary widely | Use attachment references and open string identifiers/options; document that unknown values are retained, not necessarily interpreted |

## 6. Non-goals
Proton/Dashlane importers (schema holds their data; importers are follow-ups) · Bitwarden encrypted-JSON decryption · attachment-file import from exports · vault export · full fidelity for every vendor-specific category/field · org-only fields (`collectionIds`, `reprompt`, org-owned linked ciphers). Sync transports all encrypted record kinds, including passkeys, without interpreting them. Linked NexxPass records are supported; external/org links may remain unresolved.
