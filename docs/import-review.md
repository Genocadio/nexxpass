# Import System Review — Bugs, Errors & Drawbacks

Reviewed: `rust/src/vault/importers.rs` (1850 lines, +632 uncommitted vs HEAD),
`rust/src/api/core.rs` import path, `lib/features/settings/widgets/import_data_dialog.dart`.

> The importers now live in `rust/src/vault/importers/` (`mod.rs` for format
> detection, `common.rs`, `bitwarden.rs`, `universal_csv.rs`, `nexxpass.rs`,
> `onepassword/`), and `rust/src/api/core.rs` is split into domain modules
> (`import.rs`, `import_merge.rs`, `import_apply.rs`, …). Line numbers below
> refer to the single files as they were reviewed.

All 1Password claims verified against the official spec at
`support.1password.com/1pux-format/` (fetched 2026-10-08).
All Bitwarden claims verified against `bitwarden.com/help/export-your-data/`
and the Bitwarden Rust SDK exporter source.

Passkeys/FIDO2 credentials are excluded from this review per scope decision.

**Status legend:** ✅ FIXED · 🔴 OPEN · 🟡 PARTIAL · ⚪ WONTFIX (by design)

---

## 1. Architecture Overview

```
Flutter UI (import_data_dialog.dart)
  → VaultService.importVaultRecords()
    → rust.import_vault_records()          [core.rs:4375]
      → importers::parse_import_payload()   [importers.rs:191]
        → detect_format()                   [importers.rs:220]
        → parse_bitwarden_json()            [importers.rs:281]
        → parse_universal_csv()             [importers.rs:742]
        → parse_1password_1pux()            [importers.rs:884]
        → parse_1password_json()            [importers.rs:904]
      → RecordPlaintext construction        [core.rs:4469-4497]
      → encrypt_record_v2() + manifest      [core.rs:4500-4517]
```

**Schema:** `RecordPlaintext` (`records.rs:486`) supports 9 record types plus
`custom_fields`, `security_questions`, `password_history`, `linked_records`,
`tags`, `favorite`, `archived`, `folder_uuid`, `attachments`, `trashed_at`.

**Ingestion path:** `core.rs:4469-4497` faithfully copies every
`ImportedRecord` field into the stored payload. The schema and ingestion are
not the bottleneck — the parsers are.

---

## 2. Fixed Bugs (resolved in current working tree)

The following were open in a prior revision and have since been fixed.
Line references are to the current 1850-line file.

### ✅ BUG-01: 1Password .1pux container mismatch

**Was:** Parser searched for `export.json`; real 1PUX archives contain `export.data`.
**Fixed at:** `importers.rs:893` — now reads `export.data` (with `ends_with("/export.data")`
fallback for nested paths). Test at line 1792 creates a structurally accurate archive.

### ✅ BUG-02: 1Password category key mismatch

**Was:** Read `item.get("category")`; real 1PUX uses `categoryUuid` with numeric codes.
**Fixed at:** `importers.rs:939-958` — reads `category` OR `categoryUuid`, maps numeric
codes: `"002"`→CREDIT_CARD, `"003"`→SECURE_NOTE, `"004"`→IDENTITY, `"102"`→DATABASE,
`"109"`→WIFI, `"110"`→DATABASE (Server), `"112"`→API_CREDENTIAL, `"114"`→SSH_KEY,
`"001"`/`"005"`/`"111"`→LOGIN, `"100"`–`"108"`/`"113"`/`"115"`→SECURE_NOTE,
unknown→SECURE_NOTE. String categories retained as fallback for non-1PUX JSON.

### ✅ BUG-03: 1Password card/identity fields read from wrong location

**Was:** Read `details.fields[]`; real 1PUX uses `details.sections[].fields[]`.
**Fixed at:** `importers.rs:154-169` — `one_password_fields()` helper flattens
`sections[].fields[]` and also appends legacy `details.fields[]`. Used by all
type-specific arms via `let fields = one_password_fields(details)` (line 1007).

### ✅ BUG-04: 1Password typed-value objects

**Was:** `.get("value").as_str()` returned `None` on `{"concealed": "..."}` objects.
**Fixed at:** `importers.rs:130-152` — `typed_value_text()` helper unwraps:
plain strings, `string`, `concealed`, `totp`, `url`, `phone`, `creditCardNumber`,
`creditCardType`, `email_address`, and `monthYear` (i64→string). Used by
`field_text` (line 183), `loginFields` (line 1165), card (line 1279), identity
(line 1364), and the LOGIN fallback fields loop (lines 1185, 1191, 1195).

### ✅ BUG-05: 1Password URLs key mismatch

**Was:** Read `URLs[].u`; real 1PUX uses `urls[].url`.
**Fixed at:** `importers.rs:980-1001` — reads `urls` OR `URLs`, `url` OR `u`.

### ✅ BUG-06: `field_text` cannot read typed values

**Was:** Used `.as_str()` directly.
**Fixed at:** `importers.rs:183` — now calls `typed_value_text`.

### ✅ BUG-07: Bitwarden item types 5–8 silently dropped

**Was:** `_ => {}` discarded SSH Key, Bank Account, Driver License, Passport.
**Fixed at:** `importers.rs:660-729` —
- Type 5 (SSH Key) → `RecordType::SshKey` with `SshKeyData` (lines 660-698)
- Types 6/7/8 (Bank/License/Passport) → `RecordType::SecureNote` with full JSON
  body preserved in `secure_note.body` (lines 700-716)
- Unknown types → `RecordType::SecureNote` with full JSON body (lines 717-729)

**Drawback:** Types 6-8 lose their structured fields (bank account number,
routing number, license class, passport expiry, etc.) — they're dumped as raw
JSON in a note body rather than mapped to `IdentityData`. See REMAINING-01.

### ✅ BUG-08: Bitwarden folders never imported

**Was:** `folder_name` never assigned; folder-creation code in core.rs was dead.
**Fixed at:** `importers.rs:300-314` — builds `folder_id → name` HashMap from
root `folders[]`. Lines 335-339: looks up `folderId` on each item. Lines 731-734:
applies `folder_name` to all records in the batch. The ingestion path in
`core.rs:4408-4459` is now reachable.

**Drawback:** 1Password vault names are still not mapped to folders. See REMAINING-03.

### ✅ BUG-09: Favorites never imported

**Was:** Never read from either source.
**Fixed at:**
- Bitwarden: `importers.rs:331-334` reads `favorite` bool, applied at line 732
- 1Password: `importers.rs:1010-1014` reads `favIndex > 0`, applied at line 1466

### ✅ BUG-11: 1Password tags never imported

**Was:** `overview.tags[]` never read.
**Fixed at:** `importers.rs:1020-1029` reads `overview.tags[]`, applied at line 1468.
Tested at line 1841 (`test_parse_realistic_1password_category_and_typed_fields`).

### ✅ BUG-13: 1Password archived state never imported

**Was:** `state: "archived"` never read.
**Fixed at:** `importers.rs:1015-1019` reads `state`, applied at line 1467.

### ✅ BUG-14: 1Password LOGIN branch drops custom fields

**Was:** LOGIN arm was the only 1P arm without `json_custom_fields()`.
**Fixed at:** `importers.rs:1258` — `custom_fields: json_custom_fields(&fields, "1password")`.

### ✅ BUG-15: `json_custom_fields` fails on Bitwarden integer type field

**Was:** `.as_str()` on integer `type: 1` returned `None`; Hidden fields became Text.
**Fixed at:** `importers.rs:91, 113` — `field_type_int = field.get("type").and_then(|v| v.as_u64())`,
checked against `Some(1)` for Secret.

### ✅ BUG-16: `json_custom_fields` fails on Bitwarden boolean string values

**Was:** `raw.as_bool()` on string `"true"` returned `None`; booleans became Text.
**Fixed at:** `importers.rs:92-97` — when `field_type_int == Some(2)`, tries
`raw.as_bool().or_else(|| raw.as_str().and_then(|s| s.parse().ok()))`.

### ✅ BUG-17: Any ZIP misdetected as 1Password 1PUX

**Was:** Any `PK\x03\x04` magic → `OnePassword1Pux`.
**Fixed at:** `importers.rs:222-238` — opens the ZIP and inspects entries for
`export.data` or `export.attributes`. Non-1PUX ZIPs get a clear error:
"This ZIP archive is not a supported 1Password export. Proton Pass and
Bitwarden ZIP exports are not supported yet."

### ✅ BUG-18: Proton Pass JSON misdetected as 1Password JSON

**Was:** JSON with `vaults` key and no `items` → `OnePasswordJson`.
**Fixed at:** `importers.rs:245-247` — now checks `vaults.as_array()` (1P uses
an array; Proton uses a dict keyed by shareId). Proton JSON no longer matches.

### ✅ BUG-19: Bitwarden encrypted exports give confusing error

**Was:** Detected as BW JSON, then failed with "must contain an 'items' array".
**Fixed at:** `importers.rs:285-290` — early check for `encrypted: true`,
returns "Encrypted Bitwarden exports are not supported. Export unencrypted
JSON and try again."

### ✅ BUG-24: No payload size limit

**Was:** Any payload size accepted.
**Fixed at:** `importers.rs:198-201` — 100 MB limit with clear error message.

### ✅ New test: realistic 1PUX structure

`test_parse_realistic_1password_category_and_typed_fields` (line 1810) exercises
`categoryUuid: "002"`, `favIndex`, `urls[].url`, `tags[]`, `sections[].fields[]`
with typed values (`{"string": "..."}`, `{"creditCardNumber": "..."}`,
`{"concealed": "..."}`, `{"monthYear": 202812}`). Verifies card fields, favorite,
tags, and URIs are all correctly imported.

---

## 3. Remaining Open Bugs

### 🔴 REMAINING-01: Bitwarden types 6-8 lose structured fields

**File:** `importers.rs:700-716`
**Severity:** Medium

Bank Account (6), Driver License (7), and Passport (8) are imported as
`SecureNote` with the full JSON dumped into the body. The structured fields
are not mapped to `IdentityData` even though the schema has slots for them:

| BW field | nexxpass IdentityData field |
|---|---|
| `driversLicense.licenseNumber` | `license_number` |
| `driversLicense.issuingState` | `license_issuing_region` |
| `driversLicense.dateOfBirth` | `date_of_birth` |
| `driversLicense.expirationDate` | `license_expiry_date` |
| `passport.passportNumber` | `passport_number` |
| `passport.issuingCountry` | `passport_issuing_country` |
| `passport.dateOfBirth` | `date_of_birth` |
| `passport.expirationDate` | `passport_expiry_date` |
| `bankAccount.nameOnAccount` | `full_name` / `given_name`+`family_name` |
| `bankAccount.accountNumber` | custom_fields (secret) |
| `bankAccount.routingNumber` | custom_fields (secret) |
| `bankAccount.iban` | custom_fields (secret) |
| `bankAccount.swiftCode` | custom_fields (secret) |

The raw JSON in the note body preserves the data (nothing is lost), but it's
not queryable, not autofillable, and not structured for the user.

**Fix:** Add arms for types 6/7/8 that build `IdentityData` and populate
sensitive fields as `CustomFieldValue::Secret`.

---

### 🔴 REMAINING-02: Timestamps never imported (both sources)

**File:** all parsers
**Severity:** Medium

- Bitwarden: `creationDate`, `revisionDate` (ISO 8601 ms, e.g. `"2024-01-30T14:09:33.753Z"`)
- 1Password: `createdAt`, `updatedAt` (Unix seconds)

`ImportedRecord.created_at`/`updated_at` (lines 43-44) are always `None`.
`core.rs:4478-4479` falls back to `now`. All imported records get the import
time as their creation date.

**Fix:** Add an ISO-8601→Unix-seconds parser for BW dates. 1P dates are
already Unix seconds (direct assignment).

---

### 🔴 REMAINING-03: 1Password vault names not mapped to folders

**File:** `importers.rs:909-932`
**Severity:** Medium

The 1P parser iterates `accounts[].vaults[].items[]` but discards the vault
`attrs.name`. Bitwarden folder mapping was added (BUG-08 fix) but the 1P
equivalent is missing.

**Fix:** During vault iteration, capture `vault["attrs"]["name"]` and set
`folder_name` on each item from that vault.

---

### 🔴 REMAINING-04: Password history never imported (both sources)

**File:** all parsers
**Severity:** High — previous passwords lost

Both sources export password history:
- Bitwarden: `passwordHistory: [{ "password": "...", "lastUsedDate": "ISO" }]`
- 1Password: `details.passwordHistory: [{ "value": "...", "time": Unix s }]`

`ImportedRecord.password_history` (line 53) is always empty.
`PasswordHistoryEntry { password, changed_at }` (`records.rs:464`) is ready.

**Fix:** Parse both formats. BW needs ISO→Unix conversion.

---

### 🔴 REMAINING-05: Bitwarden archived state never imported

**File:** `importers.rs:341-730`
**Severity:** Low

Bitwarden exports `archivedDate` (ISO, non-null means archived). The BW parser
reads `favorite` and `folder_name` but not `archivedDate`. `ImportedRecord.archived`
is always `false` for BW imports. (1P `state` is handled — BUG-13 fix.)

---

### 🔴 REMAINING-06: Bitwarden tags never imported

**File:** `importers.rs:341-730`
**Severity:** Low

Bitwarden JSON exports don't include tags (folders only), so this is a
non-issue for standard BW exports. However, some third-party BW-compatible
tools do include a `tags` array. Currently ignored.

---

### 🔴 REMAINING-07: 1Password IDENTITY arm drops extended fields

**File:** `importers.rs:1341-1446`
**Severity:** Medium

The IDENTITY arm reads only: firstname, initial, lastname, title, street,
city, state, zip, country, company, email, phone. It does **not** read:
- `ssn` → `identity.ssn` (schema field exists)
- `passportNumber` → `identity.passport_number` (schema field exists)
- `licenseNumber` → `identity.license_number` (schema field exists)
- `birthdate` → `identity.date_of_birth` (schema field exists)
- `gender` → `identity.gender` (schema field exists)
- Any other identity fields → should go to `custom_fields`

Compare with the Bitwarden identity arm (lines 507-658) which **does** read
ssn, passportNumber, and licenseNumber.

**Fix:** Extend the match arms. Also add `custom_fields: json_custom_fields(...)` —
the IDENTITY arm is currently missing it (uses `..Default::default()` at line 1445).

---

### 🔴 REMAINING-08: 1Password LOGIN sections TOTP extraction uses `as_str()`

**File:** `importers.rs:1224-1237`
**Severity:** Low — partially redundant

The LOGIN arm has a second TOTP extraction loop over `details.sections[]`
(lines 1208-1242) that still uses `.as_str()` directly instead of
`typed_value_text`. However, this loop is largely redundant because:
1. The `fields` variable (from `one_password_fields`) already includes
   section fields, and the first loop (lines 1175-1206) processes them with
   `typed_value_text`.
2. The first loop's TOTP check (`id == "totp"`) is case-sensitive, while the
   second loop's check (`id.to_lowercase().contains("one-time")`) is
   case-insensitive.

The second loop's `.as_str()` branch (line 1227) fails on typed values, but
the fallback `.get("totp")` branch (lines 1230-1237) catches the typed case.
Net effect: TOTP is found, but the code is confusing and the first loop
could miss case-variant IDs.

**Fix:** Remove the second loop entirely; make the first loop's ID check
case-insensitive.

---

### 🔴 REMAINING-09: 1Password Document items (category 006) unhandled

**File:** `importers.rs:939-958`
**Severity:** Medium

Category `006` (Document) is not listed in the category matcher and falls to
the `_ => "SECURE_NOTE"` default (line 957). Document items have
`details.documentAttributes`:
```json
{ "fileName": "My movie.mp4", "documentId": "o2xjvw...", "decryptedSize": 3605932 }
```
The file content is in the 1PUX ZIP's `files/` directory, named
`<documentId>___<fileName>`. Neither the metadata nor the file bytes are
extracted. The item imports as a bare LOGIN with only its title.

**Fix:** Map category `006` to a dedicated handler. Import as `SecureNote`
with the filename in the title. Extract the file from `files/` as an attachment
(requires threading the ZIP archive through the parser and populating
`ImportedRecord` with attachment data — currently the `ImportedRecord` struct
has no attachment field).

---

### 🔴 REMAINING-10: Attachments never extracted from any source

**File:** `importers.rs` (all parsers), `core.rs:4495`
**Severity:** Medium

- **1PUX:** `files/` directory never read. `parse_1password_1pux` only extracts
  `export.data`.
- **Bitwarden ZIP:** Not supported at all (ZIP detection rejects non-1PUX).
- **Proton Pass:** No importer.

`core.rs:4495` sets `attachments: Vec::new()`. `ImportedRecord` has no
attachment field. The schema supports attachments (`AttachmentRef` at
`records.rs:213`, 10 MiB limit in `blobs.rs`).

**Fix requires:** Add `attachments: Vec<(filename, mime, Vec<u8>)>` to
`ImportedRecord`, extract files during parse, and extend `import_vault_records`
to store attachment blobs.

---

### 🔴 REMAINING-11: No Proton Pass importer

**File:** `importers.rs` (no parser), `import_data_dialog.dart:303` (UI text)
**Severity:** High — entire password manager unsupported

The UI text at line 303 lists "Bitwarden, 1Password, Chrome, CSV, JSON, or
1PUX" — Proton Pass is not mentioned. Format detection no longer misroutes
Proton files (BUG-17/18 fixes), but there's no parser to handle them.

**Proton Pass format:**
```
ZIP
├── Proton Pass/data.json     (or data.pgp for encrypted variant)
└── Proton Pass/files/        (attachments, never encrypted)
```

`data.json` structure:
```json
{
  "version": "1.40.2",
  "encrypted": false,
  "vaults": {
    "<shareId>": {
      "name": "Personal",
      "items": [ ... ]
    }
  }
}
```

Item types and mappings to nexxpass schema:

| Proton type | nexxpass type | Notes |
|---|---|---|
| `login` | Login | username, password, totpUri, urls[], autofillUrls[].mode 0-6 |
| `creditCard` | Card | cardholderName, number, verificationNumber (CVV), expirationDate "YYYY-MM", pin, cardType enum 0-4 |
| `note` | SecureNote | body in `metadata.note` |
| `identity` | Identity | 37 flat keys; many map directly |
| `sshKey` | SshKey | privateKey, publicKey |
| `wifi` | Wifi | ssid, password, security enum 0-4 (Unspecified/WPA/WPA2/WPA3/WEP) |
| `custom` | SecureNote + custom_fields | sections[].sectionFields[] |
| `alias` | **No schema equivalent** | Could import as Login with alias email as username |

**What would still be lost:**
- `alias` as a first-class concept (disposable email addresses)
- Identity social handles (`xHandle`, `linkedin`, `reddit`, `facebook`,
  `yahoo`, `instagram`) — workaround: custom fields
- `extraSections[]` on identity — workaround: custom fields
- PGP-encrypted variant (`data.pgp`) — needs passphrase decryption
- Attachment files — needs ZIP extraction + blob storage
- `state: 2` (trashed) items — should be filtered or marked trashed

---

### 🔴 REMAINING-12: No per-item error reporting

**File:** `importers.rs` (all parsers), `core.rs:4580-4584`
**Severity:** Medium

When a record has unexpected structure (e.g., missing `login` object on a
type-1 BW item), the parser silently produces a record with empty fields.
No error is added to `ImportResult.errors`. The user sees "Successfully
imported N records" with no indication that some records are empty or malformed.

Additionally, `core.rs:4580-4584` always sets:
```rust
imported_count: total_found,
skipped_count: 0,
errors: Vec::new(),
```

Items that fall to fallback arms (BW types 6-8, 1P unknown categories) are
still counted as imported. The UI shows success even when data was degraded.

**Fix:** Track per-item warnings in the parsers. Return actual counts.
At minimum, warn when a record has empty title AND empty username AND
empty password (likely a parsing failure).

---

### 🔴 REMAINING-13: Import dialog has no format selection

**File:** `import_data_dialog.dart:95`
**Severity:** Low

```dart
final result = await VaultService.instance.importVaultRecords(
  payload: payloadBytes,
  format: rust.ImportFormat.autoDetect,   // always auto-detect
);
```

The UI always uses `autoDetect`. When detection fails, the user cannot
manually override. The `ImportFormat` enum supports explicit selection.

**Fix:** Add a format dropdown (Auto / Bitwarden / 1Password / CSV).

---

### ✅ REMAINING-14: Import preview and deduplication (resolved)

**File:** `import_data_dialog.dart`, `core.rs` (`scan_import` / `apply_import`)
**Fixed in:** duplicate-review pass

Import no longer writes blindly. It is now a two-step transaction:

1. **`scan_import(payload, format)`** — dry-run. Parses the export, indexes
   the unlocked vault, and returns one `ImportCandidate` per record carrying
   the vault twin it collides with (`ExistingImportMatch`: uuid, title,
   username, url, `created_at`/`updated_at`).
2. **`apply_import(payload, format, plan)`** — honours a per-record
   `ImportPlanEntry { index, action, merge_uuid }` where `action` is
   `Insert`, `Skip` or `Merge`. `import_vault_records` is now just
   `apply_import(.., vec![])`.

**Duplicate key** = `record_type | title | username | url`, each part
case-folded and trimmed, URL trailing-slashes stripped
(`import_dedupe_key`). The record type is part of the key so a Card never
matches a Login that shares a title; a Card with no login username matches
on its cardholder name / identity name instead (`canonical_username`).

**Merge** folds the incoming record into the existing one (`merge_plaintext`):
newest `updated_at` wins *field by field*, and an empty value (`""`, `null`,
`false`, `0`, `[]`) never erases a populated one. `tags` and `uris` union.
`uuid`, `created_at`, `record_type`, `folder_uuid`, `trashed_at` and
`attachments` are pinned to the existing record; `updated_at` moves to the
newest; `favorite` unions; `archived` stays as it was.

**UI** (`import_data_dialog.dart`): after picking a file the dialog scans; if
`duplicateCount == 0` it applies straight away, otherwise it walks one
duplicate at a time — *"Duplicate N of M"* with an *Already in your vault* vs
*From this export* pair showing both `Updated …` dates, **Merge** / **Skip**
buttons, and a **Skip all remaining duplicates** checkbox that turns the rest
into skips. Resolving the last duplicate applies immediately. The summary now
reports `found / imported / merged / skipped`.

Still missing (separate items): a full preview of *new* records before
writing, and undo.

### ✅ REMAINING-15: Destination folder for imported records (resolved)

**Was:** an import either invented folders named after the export (Bitwarden
`folders[]`) or dropped everything at the vault root — never the folder the
user actually wanted.

**Fixed at:** `rust/src/api/core.rs` — `apply_import(payload, format, plan,
folder_uuid, group_by_export_folder)`. `import_vault_records` keeps passing
`(None, true)`, so the legacy path is unchanged.

**Behaviour:**

| Vault folders | Destination | What happens |
|---|---|---|
| none | `None` | Records land at the root; the home screen files them into the default folder later. |
| exactly one | that folder | Picked automatically — nobody is asked. |
| more than one | — | The dialog asks *Choose where these records land* before anything is written. |

With `group_by_export_folder == false` the destination wins for every
**inserted** record and the export's folder names are **not** invented (they
are the source of accidental junk folders). With `true` the export's own
grouping is honoured instead — see REMAINING-16. Merged records keep the
folder they already had either way, and a destination uuid the vault does not
hold falls back to the export's own names rather than stranding records in a
folder that no longer exists.

**UI** (`import_data_dialog.dart`): the choice sits between the scan and the
duplicate review, preselecting *Personal* (else the alphabetically first
path). With `duplicateCount == 0` the flow goes scan → *Continue* → written in
one step; with duplicates it goes scan → *Continue* → merge/skip review →
written.
---

### ✅ REMAINING-16: Export folder grouping offered, not assumed (resolved)

**Was:** an export that groups its records (today: Bitwarden JSON `folders[]`
/ `folderId`, surfaced as `ImportScan.folderNames`) either had those names
silently ignored, or was left to invent folders the user never asked for.

**Fixed at:** `rust/src/api/core.rs` — `ImportScan.folder_names`, plus the
5th parameter of `apply_import(..., group_by_export_folder)`:

| `group_by_export_folder` | Destination | What happens |
|---|---|---|
| `true` | fallback for unfiled records | Existing export folders are reused, missing ones are created, and only records the export did not file go to `folder_uuid`. |
| `false` | every inserted record | No folder is invented; the whole batch lands in `folder_uuid`. |

`group_by_export_folder == true` with an unknown `folder_uuid` falls back to
export grouping rather than stranding the batch at the root.

**UI:** whenever the scan reports folder names *and* the vault has at least
one folder to file into, the dialog shows a *Choose how these records are
filed* step **before anything is written** — two modes, *Create folders to
match the export* (preselected) and *Merge everything into one folder* —
above the usual folder list, whose heading follows the mode (*Records the
export did not file go to* / *Everything goes to*). A flat export, or a vault
with nothing to choose between, keeps the original single question from
REMAINING-15.

**Coverage:** `rust/src/tests/import_fixture_tests.rs`
(`test_apply_import_can_match_the_exports_folders`) and four widget tests in
`test/features/settings/settings_import_test.dart`.

---

## 4. Drawbacks & Design Limitations

### DRAWBACK-01: BW types 6-8 imported as raw-JSON notes

Even with the BUG-07 fix, Bank Account / Driver License / Passport items
arrive as `SecureNote` with the entire BW item JSON in the body. Data is
preserved but not structured. See REMAINING-01.

### DRAWBACK-02: 1P unknown categories silently become SecureNote

All unmapped 1PUX categories (Document 006, Software License, Membership,
Reward Program, Outdoor License, SSN, Medical Record, Crypto Wallet) map to
`"SECURE_NOTE"` via the `_ =>` default (line 957). Their section fields become
`custom_fields`, which is reasonable, but the user sees a "Secure Note" for
what was a "Membership Card" or "Passport" in 1Password. No warning is issued.

Note: the `_ =>` match arm at line 1448 (which creates a bare Login) is
**dead code** — the category normalizer at lines 939-958 already maps every
possible input to a known string, so the match at line 1031 never reaches
its own `_ =>` arm.

### DRAWBACK-03: `typed_value_text` doesn't handle all 1PUX value types

The helper (lines 130-152) handles: `string`, `concealed`, `totp`, `url`,
`phone`, `creditCardNumber`, `creditCardType`, `email_address`, `monthYear`.

It does **not** handle:
- `date` (Unix seconds i64) — no `date` key in the loop
- `address` (object: `{street, city, country, zip, state}`) — nested object
- `gender` (string, but not in the key list)
- `sshKey` (object: `{privateKey, metadata}`) — nested object
- `reference` (string, not in key list)

These would silently return `None` from `field_text`. Impact is low because
most of these don't appear in the field IDs the parser looks up, but the
SSH_KEY arm could miss `{"sshKey": {"privateKey": "..."}}` values.

### DRAWBACK-04: BW folder names with `/` create flat folders

Bitwarden encodes folder hierarchy in the name (`"parent/child"`). The BW
parser stores the full name as-is. `core.rs:4443-4449` creates a
`FolderPlaintext` with `parent_uuid: None`, so `"parent/child"` becomes a
single flat folder named "parent/child" rather than a nested structure.

### DRAWBACK-05: No attachment support in ImportedRecord

`ImportedRecord` has no field for attachment data. Even if a parser extracted
files from a 1PUX or BW ZIP, there's nowhere to put them. The ingestion path
at `core.rs:4495` hardcodes `attachments: Vec::new()`.

### DRAWBACK-06: Chrome CSV parser is minimal

`parse_universal_csv` (lines 742-880) handles only: title, url, username,
password, notes, totp. It does not handle:
- Bitwarden CSV format (different headers: `folder`, `favorite`, `reprompt`)
- Multiple URLs per row (BW CSV uses `login_uri` with comma-separated URIs)
- Safari CSV format
- Firefox CSV format
- Custom fields as extra columns

### DRAWBACK-07: Import is not transactional per-item

`import_vault_records` (`core.rs:4375-4586`) inserts all records in a single
SQLite transaction. If any record fails `validate_record_payload` (line 4498),
the entire import rolls back. A single malformed item prevents importing
thousands of valid items. The error message doesn't identify which item failed.

---

## 5. Test Coverage Analysis

### Current tests (6 total, all in `importers.rs`):

| Test | Line | Covers | Gaps |
|---|---|---|---|
| `test_parse_bitwarden_json` | 1481 | Types 1-4 happy path, URI match modes | Types 5-8, folders, favorite, timestamps, custom fields, encrypted exports, password history |
| `test_parse_universal_csv` | 1598 | Basic CSV: name/url/user/pass/note/totp | Edge cases, different header names, BW CSV format |
| `test_parse_1password_json` | 1624 | String categories, flat `details.fields[]`, plain-string values | `categoryUuid`, sections, typed values, urls[], tags |
| `test_parse_1password_typed_credentials` | 1694 | SECURE_NOTE, API_KEY, SSH_KEY, DATABASE, WIFI with string categories | Real 1PUX structure |
| `test_parse_1password_1pux_zip` | 1768 | ZIP with `export.data`, auto-detect | `files/` extraction, `export.attributes` |
| `test_parse_realistic_1password_category_and_typed_fields` | 1810 | `categoryUuid: "002"`, `favIndex`, `urls[].url`, `tags[]`, `sections[].fields[]` with typed values | Other categoryUuid codes, multi-item, password history |

### Missing test scenarios:

1. **Bitwarden folders** — `folders[]` array + `folderId` on items; verify
   `folder_name` is set.
2. **Bitwarden custom fields** — all types (text=0, hidden=1, boolean=2,
   linked=3); verify Hidden→Secret, Boolean→Boolean.
3. **Bitwarden types 5-8** — SSH key, bank account, driver license, passport;
   verify record types and field mapping.
4. **Bitwarden favorite/archived** — verify flags are set.
5. **Bitwarden encrypted export** — verify clear error message.
6. **1Password `categoryUuid` for all codes** — at minimum 001-006 and 100-114.
7. **1Password password history** — `details.passwordHistory[]`.
8. **1Password favIndex=0** — verify favorite is false.
9. **1Password `state: "archived"`** — verify archived is true.
10. **1Password vault names** — verify folder mapping (once REMAINING-03 is fixed).
11. **1Password IDENTITY extended fields** — ssn, passport, license, birthdate.
12. **1Password Document items** — `documentAttributes` handling.
13. **Format detection** — Proton Pass ZIP (should error, not misroute),
    BW encrypted JSON, CSV with various headers.
14. **Empty/corrupt payloads** — empty file, invalid JSON, truncated ZIP,
    >100 MB payload.
15. **Large imports** — 10k+ items (memory and performance).
16. **`typed_value_text` edge cases** — `date`, `address`, `sshKey`,
    `gender`, `reference` value types.

---

## 6. Schema Gaps (no source field can fill these)

These require schema changes (with `#[serde(default)]` for backward compat):

| Concept | Source | Notes |
|---|---|---|
| Passkeys / FIDO2 | BW `fido2Credentials`, Proton `passkeys[]` | Excluded from this review per scope |
| Master-password reprompt | BW `reprompt` | Security behaviour flag; no schema field |
| Disposable email aliases | Proton `alias` / `aliasEmail` | Would need `RecordType::Alias` |
| Item icons | 1P `overview.icons` | Cosmetic |
| Input traits | 1P `inputTraits` | UX metadata (keyboard, autocorrect) |
| URI checksum | BW `uriChecksum` | Internal consistency check |
| Attachment blob refs on ImportedRecord | All sources | `ImportedRecord` has no attachments field |

---

## 7. Summary Table

| ID | Severity | Status | Component | Summary |
|---|---|---|---|---|
| BUG-01 | P0 | ✅ FIXED | 1P 1PUX | Container reads `export.data` |
| BUG-02 | P0 | ✅ FIXED | 1P JSON | Reads `categoryUuid` with numeric code mapping |
| BUG-03 | P0 | ✅ FIXED | 1P JSON | `one_password_fields()` reads `sections[].fields[]` |
| BUG-04 | P0 | ✅ FIXED | 1P JSON | `typed_value_text()` unwraps typed values |
| BUG-05 | P0 | ✅ FIXED | 1P JSON | Reads `urls[].url` with fallback |
| BUG-06 | P0 | ✅ FIXED | 1P JSON | `field_text` uses `typed_value_text` |
| BUG-07 | P1 | ✅ FIXED | BW JSON | Types 5-8 handled (5→SshKey, 6-8→SecureNote) |
| BUG-08 | P1 | ✅ FIXED | BW JSON | Folder mapping via `folderId`→name |
| BUG-09 | P1 | ✅ FIXED | All | `favorite` set from BW `favorite` / 1P `favIndex` |
| BUG-11 | P1 | ✅ FIXED | 1P | `tags` from `overview.tags[]` |
| BUG-13 | P1 | ✅ FIXED | 1P | `archived` from `state: "archived"` |
| BUG-14 | P1 | ✅ FIXED | 1P | LOGIN branch has `custom_fields` |
| BUG-15 | P1 | ✅ FIXED | BW | Integer `type` field handled (`as_u64`) |
| BUG-16 | P1 | ✅ FIXED | BW | Boolean string values handled |
| BUG-17 | P2 | ✅ FIXED | Detection | ZIP inspected for `export.data`/`export.attributes` |
| BUG-18 | P2 | ✅ FIXED | Detection | `vaults.as_array()` check (Proton uses dict) |
| BUG-19 | P2 | ✅ FIXED | Detection | Clear error for BW encrypted exports |
| BUG-24 | P2 | ✅ FIXED | Robustness | 100 MB payload limit |
| REM-01 | P1 | 🔴 OPEN | BW | Types 6-8 lose structured fields (raw JSON in note) |
| REM-02 | P1 | 🔴 OPEN | All | Timestamps never imported |
| REM-03 | P1 | 🔴 OPEN | 1P | Vault names not mapped to folders |
| REM-04 | P1 | 🔴 OPEN | All | Password history never imported |
| REM-05 | P2 | 🔴 OPEN | BW | `archivedDate` never imported |
| REM-07 | P1 | 🔴 OPEN | 1P | IDENTITY arm drops ssn/passport/license/birthdate/gender + missing custom_fields |
| REM-08 | P2 | 🔴 OPEN | 1P | LOGIN sections TOTP loop uses `as_str()` (redundant) |
| REM-09 | P2 | 🔴 OPEN | 1P | Document items (006) unhandled |
| REM-10 | P2 | 🔴 OPEN | All | Attachments never extracted; no ImportedRecord field |
| REM-11 | P2 | 🔴 OPEN | Feature | No Proton Pass importer |
| REM-12 | P2 | 🔴 OPEN | UX | No per-item error reporting; skipped_count always 0 |
| REM-13 | P2 | 🔴 OPEN | UX | No manual format selection in UI |
| REM-14 | P2 | ✅ FIXED | UX | Scan → per-duplicate merge/skip review |
| REM-15 | P2 | ✅ FIXED | UX | Destination folder chosen before the write |
| REM-16 | P2 | ✅ FIXED | UX | Export folder grouping offered, not assumed |
| DR-01 | — | ⚪ DESIGN | BW | Types 6-8 as raw-JSON notes (data preserved, not structured) |
| DR-02 | — | ⚪ DESIGN | 1P | Unknown categories → SecureNote (data in custom_fields) |
| DR-03 | — | ⚪ DESIGN | 1P | `typed_value_text` misses date/address/sshKey/gender/reference |
| DR-04 | — | ⚪ DESIGN | BW | `/`-separated folder names create flat folders |
| DR-05 | — | ⚪ DESIGN | All | No attachment field on ImportedRecord |
| DR-06 | — | ⚪ DESIGN | CSV | Minimal column support; no BW/Safari/Firefox CSV formats |
| DR-07 | — | ⚪ DESIGN | Ingestion | Single transaction; one bad item rolls back entire import |

---

## 8. Recommended Fix Priority

1. **REMINING-07** (1P IDENTITY extended fields) — easy win; schema fields
   exist, BW parser already reads them, 1P parser just needs the same
   match arms + `custom_fields`.
2. **REMAINING-02** (timestamps) — add ISO-8601 parser for BW dates; direct
   assignment for 1P Unix seconds.
3. **REMAINING-04** (password history) — parse both formats; schema ready.
4. **REMAINING-03** (1P vault → folder) — mirror the BW folder mapping.
5. **REMAINING-01** (BW types 6-8 structured) — map to IdentityData + custom_fields.
6. **REMAINING-05** (BW archivedDate) — simple field read.
7. **REMAINING-08** (TP TOTP loop cleanup) — remove redundant loop, make
   first loop case-insensitive.
8. **REMAINING-12** (per-item errors + accurate counts) — track warnings in
   parsers, return real `skipped_count`.
9. **REMAINING-11** (Proton Pass importer) — largest feature; ZIP reader
   already exists for 1PUX.
10. **REMAINING-13** (UI: format selection, preview of new records) — UX.
    REMAINING-14 (dedup) is now done.
11. **REMAINING-09/10** (attachments, Document items) — requires ImportedRecord
    schema change.
12. **Add missing tests** (Section 5).
