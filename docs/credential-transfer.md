# Credential Transfer (CXP / CXF)

How NexxPass moves credentials to and from other password managers installed
on the same device, using Android's **Credentials Transfer API** — the
system-mediated peer-to-peer flow built on the **FIDO Credential Exchange
Format (CXF) 1.0**.

- Guide: <https://developer.android.com/identity/sign-in/credential-transfer>
- Spec: <https://fidoalliance.org/specs/cx/cxf-v1.0-ps-20250814.html>
- Library: `androidx.credentials.providerevents:providerevents:1.0.0-beta01`

The transfer is fully system-mediated: credentials travel between the two
providers through a framework-managed `FileProvider` cache URI (vaults can
exceed the 1 MB binder limit) with the user driving every step. Nothing
passes through Google's servers, and neither app needs storage permission.
NexxPass implements **both roles**.

> NB: the developer guide's dependency snippet
> (`androidx.credentials:providerevents`) does not resolve; the real Maven
> group is the double segment `androidx.credentials.providerevents`.

## Roles and entry points

| Role | Direction | Trigger | Key code |
| --- | --- | --- | --- |
| **Importer** | Into NexxPass | Import dialog → "From Another App" | `PlatformService.importFromProvider()` → `MainActivity.startCredentialTransferImport()` |
| **Exporter** | Out of NexxPass | Another provider's import flow selects NexxPass | `CredentialExportActivity` (declared in the manifest) |

### Importer

1. `ImportDataDialog` offers **From Another App** beside the file picker.
2. Kotlin runs `ProviderEventsManager.importCredentials(...)` — a suspend
   call answered through the async variant on the crypto executor — for the
   ten CXF types below plus the shared known-extension.
3. The system selector lists every installed provider with a registered
   export entry; the chosen one returns `ProviderImportCredentialsResponse`
   whose `responseJson` is the CXF document.
4. That JSON string crosses the platform channel unchanged and enters the
   **same scan → review → merge/insert pipeline** as a picked file
   (`scanImport` with `ImportFormat::cxf`; auto-detection also works).

Cancel maps to `null` (the dialog stays quiet), `NoExportOption` maps to a
readable "no other password manager offered an export" error, everything
else to a coded `PlatformException`.

### Exporter

1. At every app start (`_NexxPassAppState.initState`) Dart calls
   `PlatformService.registerCredentialExport()`, which registers a single
   `ExportEntry` with the system:
   - `id` — a 256-bit `SecureRandom` nonce persisted in Keystore-backed
     `EncryptedSharedPreferences` (`ExportRegistry`). It doubles as a
     session secret: the export activity refuses any request whose `credId`
     does not match, and third-party apps cannot guess it.
   - display strings from `strings.xml`, the launcher icon, and the same ten
     credential types the importer accepts.
   - `RegisterExportRequest.create(...)` bundles the framework's default
     WASM matcher, which intersects the peer's requested types with ours.
   - Best-effort: a refusal (unsupported OS tier, Keystore failure) only
     means the entry never appears; nothing else depends on it.
2. When the user picks NexxPass in a peer's selector, the system launches
   `CredentialExportActivity` (`androidx.identitycredentials.action.IMPORT_CREDENTIALS`,
   `content` scheme, `requireContentUriPermissionFromCaller="write"` so the
   OS blocks spoofed launches on API 34+).
3. The activity verifies the `credId` nonce, then shows a **confirmation
   dialog naming the destination package** (`callingAppInfo.packageName`).
   Cancel is a plain `RESULT_CANCELED` — the importer sees a user
   cancellation, never an error.
4. Only after confirmation does it unlock in place via `VaultUnlockCascade`
   (biometric → device credential → master-password dialog — the same
   cascade the passkey ceremonies use) and query the Rust core through the
   shared bridge isolate: `buildCxfExport` → `vault::cxf::build`.
5. `IntentHandler.setImportCredentialsResponse(...)` writes the CXF JSON
   into the framework's FileProvider URI and the activity returns
   `RESULT_OK`. Refusals use `setImportCredentialsException` (also
   `RESULT_OK` — the system reads the serialized exception from the intent
   extras; `RESULT_CANCELED` would degrade it to a generic cancellation).

The activity draws with `FLAG_SECURE` and the translucent theme, like the
passkey trampoline.

## The CXF codec (`rust/src/vault/cxf.rs`)

One module owns both directions, so the two can never drift: `parse()` turns
a CXF document into `ImportedRecord`s for the existing import pipeline, and
`build()` serializes decrypted `RecordPlaintext`s into a document.
`looks_like_cxf()` (exporter header + `accounts` + major version) runs
**before** the 1Password JSON probe in `detect_format` — both formats carry
a top-level `accounts` array, but only CXF has the exporter header.

### Supported item types (v1, both directions)

| CXF type | → NexxPass | NexxPass → CXF |
| --- | --- | --- |
| `basic-auth` | Login (with URIs, TOTP, notes) | Login records |
| `passkey` | Passkey record, or folded into its login | Login + standalone Passkey records |
| `totp` | Co-located fold, or standalone Authenticator | Any record's TOTP field, Authenticator records |
| `note` | Beside a credential → its `notes`; alone → SecureNote | SecureNote, or another record's notes |
| `credit-card` | Card | Card records |
| `address`, `person-name`, `identity-document`, `passport`, `drivers-license` | One merged Identity | Identity records |

**Out of scope (silently skipped on export, ignored on import per spec
§2.1.1):** SSH keys, Wi-Fi, databases, API credentials, custom fields,
password history, attachments.

### Composition rules

- A passkey or TOTP credential **co-located** with a `basic-auth` item folds
  into that login (passkey → `login.passkey`, TOTP → `totpSecret`); the
  item's username overrides nothing already present.
- A `note` beside any credential attaches to the first record's `notes`.
- Identity-flavoured types (`address`/`person-name`/`identity-document`/
  `passport`/`drivers-license`) co-located with each other merge into one
  Identity record; a card in the same item rides along as the identity's
  linked card.
- Standalone TOTP → Authenticator record; standalone passkey → Passkey
  record with `url = https://{rpId}` and empty username (parity with
  `register_passkey`).

### Deliberate, documented losses

- Identity email/company/gender: CXF v1 identity has no fields for them.
- Card physical/virtual distinction: CXF's `cardType` is a brand string.
- SecureNote auxiliary `notes`: `note` *is* the content field.
- `tax_id` vs `ssn`: indistinguishable in `identity-document`.
- Passkey sign counters: CXF carries none; imports land at 0,
  `discoverable: true`.
- Passkey-only items export with **no `scope`** (spec §3.3.12 — a scoped
  credential without matching `rpId` is invalid).

### Wire-format notes

- `EditableField` values accept both spec objects and bare strings; values
  are never trimmed (passwords keep leading/trailing spaces).
- TOTP: bare base32 when defaults and unlabelled, otherwise an `otpauth://`
  URI that preserves period/digits/algorithm plus the `issuer` label form
  (`Issuer:` with trailing colon when there is no account, and the `issuer`
  query parameter) so our own parser — and Google's Key Uri Format readers —
  round-trip it. Unknown algorithm or non-base32 secret → the credential is
  ignored, the rest of the item still imports (spec §3.3.16).
- Passkey `key` fields are `b64url(PKCS#8 DER)`; export builds them with
  `fido2::pkcs8_from_scalar`, import reuses `import_p256_scalar`. Item ids
  are the record UUID in base64url (stable across exports); the account id
  is a BLAKE3 of the exporter RP id.
- Unknown credential or field types are ignored, never fatal.

## Testing

- 15 Rust tests in `vault::cxf::tests` (parse shapes for every type, TOTP
  URI round-trip, composition, version rejection, trash/unsupported skip,
  `validate_record_payload` sweep, full build→parse round-trip) plus a
  `detect_format` collision guard in `importers.rs`.
- Flutter: the import dialog test drives a mocked platform channel through
  the full "From Another App" → scan → apply flow.
- **On-device (emulator, API 37)** — the full import chain is verified:
  "From Another App" → platform channel → `importCredentialsAsync` (the
  providerevents library really runs) → the system's exception ("no provider
  dependencies found…" on a GMS tier without the transfer framework) → error
  mapping → rendered verbatim in the dialog's warnings list. Export registration runs at every app start and degrades exactly as
  designed: `RegisterExportProviderConfigurationException` is logged and
  swallowed, the nonce prefs are created, nothing else changes. Auto-lock
  mid-dialog, format rejection of a non-importable file, and dialog
  navigation were also exercised incidentally.
- **Not yet verified on-device** — a successful transfer round-trip (a real
  selector listing a CXP-capable peer, `CredentialExportActivity` responding
  to a matched `credId`). That needs a device whose GMS tier ships the
  transfer framework plus an exporting peer (Bitwarden, 1Password, Google
  Password Manager).
