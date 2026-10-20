# Credential Transfer (CXP / CXF)

How NexxPass moves credentials to and from other password managers installed
on the same device, using Android's **Credentials Transfer API** — the
system-mediated peer-to-peer flow built on the **FIDO Credential Exchange
Format (CXF) 1.0**.

- Guide: <https://developer.android.com/identity/sign-in/credential-transfer>
- Spec: <https://fidoalliance.org/specs/cx/cxf-v1.0-ps-20250814.html>
- Library: `androidx.credentials.providerevents:providerevents:1.0.0-beta01`
  **plus** `androidx.credentials.providerevents:providerevents-play-services:1.0.0-beta01`

The transfer is fully system-mediated: credentials travel between the two
providers through a framework-managed `FileProvider` cache URI (vaults can
exceed the 1 MB binder limit) with the user driving every step. Nothing
passes through Google's servers, and neither app needs storage permission.
NexxPass implements **both roles**.

> NB: the developer guide's dependency snippet
> (`androidx.credentials:providerevents`) does not resolve; the real Maven
> group is the double segment `androidx.credentials.providerevents`.

> **Both artifacts are required.** `providerevents` is interfaces only:
> every call goes through `ProviderEventsApiProviderFactory.getBestAvailableProvider`,
> which reads the app's *merged manifest* for a service carrying the
> `androidx.credentials.providerevents.PROVIDER_EVENTS_API_PROVIDER_KEY`
> meta-data and reflectively instantiates the class it names. Only the
> `providerevents-play-services` artifact contributes that service. Without
> it the factory returns null and every API fails on **every** device with a
> provider-configuration exception — `importCredentialsAsync no provider
> dependencies found…` for imports, `RegisterExportProviderConfigurationException`
> for registration. Both errors are the same client-side condition, not a
> device/GMS tier problem.
>
> NB: that class is loaded **by name via reflection** and the artifact ships
> no consumer keep rules — if release minification (`minifyEnabled`) is ever
> turned on, keep `androidx.credentials.providerevents.playservices.**`
> or CXP will regress to the same null-provider failure.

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
   (`scanImport` with `ImportFormat::cxf`; auto-detection also works). The
   duplicate pairing falls back from the exact title+username+URL key to
   title+username and username+URL, so a CXF credential whose rpId or display
   name differs from the stored record's URL/title still pairs with its twin
   and updates it instead of importing a second copy.

Cancel maps to `null` (the dialog stays quiet), `NoExportOption` maps to a
readable "no other password manager offered an export" error, everything
else to a coded `PlatformException`.

### Exporter

1. At every app start (`_NexxPassAppState.initState`) Dart calls
   `PlatformService.registerCredentialExport()`, which registers a single
   `ExportEntry` with the system:
   - `id` — a fresh 256-bit `SecureRandom` nonce **minted per registration**
     (`ExportRegistry.newEntryId`) and persisted to Keystore-backed
     `EncryptedSharedPreferences` **only after the system accepted the
     entry** (`persistEntryId`), so the stored value always matches what the
     selector holds. It doubles as a session secret: the export activity
     refuses any request whose `credId` does not match, and third-party apps
     cannot guess it.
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
4. It then requires the user to prove themselves through `VaultUnlockCascade`:
   a **full unlock** (biometric → device credential → master-password
   dialog) when the vault is locked, or the identity-only step
   (`verifyOnly = true` — biometric/device check, or a master-password
   re-verify when the device has no lock) when the vault is already
   unlocked — the same confirmation the file-export path applies. Only
   then does it query the Rust core through the shared bridge isolate:
   `buildCxfExport` → `vault::cxf::build`.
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

- 14 Rust tests in `vault::cxf::tests` (parse shapes for every type, TOTP
  URI round-trip, composition, version rejection, trash/unsupported skip,
  `validate_record_payload` sweep, full build→parse round-trip) plus a
  `detect_format` collision guard in `importers.rs`.
- Flutter: the import dialog test drives a mocked platform channel through
  the full "From Another App" → scan → apply flow.
- **On-device (real device — Samsung, API 37, GMS 26.41.30)** — after adding
  the `providerevents-play-services` implementation artifact:
  - Export registration **succeeds**: `credential export registered` at every
    foreground app start (nonce minted, registered, persisted on success —
    including right after an upgrade reinstall, proving rotation across
    process death). Samsung's background freezer can kill a cold start that
    happens entirely behind the lock screen before Dart reaches the
    registration call; the entry from the last foreground session simply
    stays registered and the persisted nonce stays in step with it.
  - **Import works end-to-end on-device**: "From Another App" → system
    selector (`CredentialSelectorActivity`) lists **Google Password Manager**
    with the signed-in account → selecting it and continuing returns a CXF
    document into the review screen. Google PM's own
    `ExportCredentialsActivity` asks for the device screen lock when it wants
    re-authentication, but under a recent unlock it handed the export over
    without a re-prompt — the fingerprint step, when it appears, is the
    user's to perform. The completed transfer (524 records) paired **all
    524 as duplicates** against the 1077-record vault — fallback pairing
    matching Google's titles/rpIds to the stored records — and
    "Update all remaining duplicates" merged every one
    (`imported 0, merged 524, skipped 0`) with the vault count unchanged.
  - The import dialog opens as a **compact choice prompt** (~340 dp tall:
    title + "Choose Export File" + "From Another App" + Cancel) and never
    opens the platform file picker on its own.
- **On-device (emulator — Pixel_10_Pro, API 37)** — the same build registers
  successfully here too (the emulator's earlier refusal was the missing
  implementation artifact, not a GMS tier limit), and the import selector
  behaves as designed when no export-capable peer exists: the GMS selector
  launches, finds nothing, and the dialog shows the friendly
  "No other password manager offered an export." while the compact prompt
  stays intact. Both device tiers now agree with the design.
- **On-device (pre-fix state, for the record)** — before the implementation
  artifact was added, both devices failed identically client-side: the
  import chain and error mapping were verified (selector unavailable →
  dialog error path), and registration logged
  `RegisterExportProviderConfigurationException`. Auto-lock mid-dialog,
  format rejection, and dialog navigation were also exercised incidentally.
- **Not yet verified on-device** — `CredentialExportActivity` responding to a
  matched `credId`: it needs a *peer importer* (Google PM's import screen,
  KeePassDX, Psono) pulling from NexxPass. The export side is otherwise
  pinned: registration logs `credential export registered` on every foreground
  start, and the activity's nonce check plus two-tier unlock gate are covered
  by the code paths above.
