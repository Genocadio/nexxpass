# NexxPass Vault Record Types, Fields, Support Modes & Record Linking

This reference documents every record type stored in the encrypted Rust vault (`nexxpass_core`), the fields each type supports, which apps/extensions/monitors act on them, and how records link together.

---

## 1. Universal Fields (Available on Every Record)

Every vault item — regardless of `RecordType` — shares a common encrypted envelope:

| Field | Type / Values | Purpose |
|---|---|---|
| `uuid` | UUID v4 string | Stable cross-device sync & linking identifier |
| `title` | string | Display title in lists, Menu Bar, and AutoFill |
| `recordType` | `RecordType` enum (10 types below) | Controls UI layout, AutoFill eligibility, and monitoring |
| `folderUuid` | optional UUID | Links item to a vault `Folder` (`null` = root) |
| `tags` | `List<String>` | Free-form labels + search tokens |
| `favorite` | `bool` | Pins item to Favorites scope & Menu Bar priority |
| `archived` / `trashedAt` | `bool` / Unix seconds | Soft-delete to Trash or Archive (excluded from AutoFill & audits) |
| `notes` | optional string | Encrypted free-form notes (searchable) |
| `customFields` | `List<CustomField>` | User-defined extra fields (`text`, `secret`, `boolean`, `url`, `email`, `date`, `phone`, `number`, grouped by `section`); matched by name/placeholder during browser autofill |
| `securityQuestions` | `List<SecurityQuestion>` | Question + encrypted answer pairs |
| `passwordHistory` | `List<PasswordHistoryEntry>` | Automatic audit trail of previous passwords |
| `attachments` | `List<AttachmentInfo>` | Encrypted binary file blobs synced separately from record metadata |
| `linkedRecords` | `List<LinkedRecordRef>` | Explicit relationships to other vault items (`recordUuid`, `relation`, `externalRef`) |
| `createdAt` / `updatedAt` | Unix seconds | Preserved identically across devices for conflict-free sync |

---

## 2. Supported Record Types & Their Fields

### 2.1 Login (`RecordType.login`)
- **Fields (`LoginData`):**
  - `username`, `password`, `secondPassword` (for dual-password services)
  - `totp` (Base32 secret or `otpauth://` URI — generates live 6-digit codes)
  - `uris`: `List<RecordUri>` — multiple websites/apps per login, each with `matchMode`: `domain`, `host`, `exact`, `startsWith`, `never`, `regex`
  - `passwordChangedAt`: optional Unix timestamp
- **Works with:** macOS/Android/iOS apps, macOS Menu Bar, Chrome/Firefox Extension (click-to-fill username + password + inline TOTP + custom fields + save/update capture), Android & macOS OS AutoFill, Password Monitor (strength, reuse, >90-day age, missing 2FA), **Automatic `k-Anonymity` Breach Monitor**.

### 2.2 Passkey (`RecordType.passkey`)
- **Fields (`PasskeyData`):**
  - `credentialId`, `rpId`, `rpName`, `userId`, `userName`, `userDisplayName`
  - `privateKey` (P-256 scalar, encrypted at rest — never leaves vault except to sign)
  - `publicKeyCose` (CBOR COSE_Key), `signCount`, `discoverable`, `transports`
- **Works with:** macOS/Android/iOS apps, macOS Menu Bar, Chrome/Firefox Extension WebAuthn ceremonies (registration, authentication, conditional UI), OS Credential Provider (macOS/Android), E2EE Sync.

### 2.3 Authenticator / Standalone 2FA (`RecordType.authenticator`)
- **Fields:** `totpSecret` (Base32 or `otpauth://`), `uris` / domain association.
- **Works with:** Live 30 s countdown codes in Vault lists, macOS Menu Bar, Chrome/Firefox Extension (2FA field autofill + QR/Base32 setup capture), E2EE Sync.

### 2.4 Payment Card (`RecordType.card`)
- **Fields (`CardData`):**
  - `cardholderName`, `number`, `brand`, `expMonth`, `expYear`, `code` (CVV/CVC), `pin` (ATM PIN, stored separately from CVV)
  - `validFromMonth`, `validFromYear`, `cardType` (`physical`, `virtual`, `single_use`)
  - **Billing Address Link:** `billingIdentityUuid` (links to an `Identity` record) **or** inline `billingAddressLine1`, `billingAddressLine2`, `billingCity`, `billingRegion`, `billingPostalCode`, `billingCountry`
- **Works with:** macOS/Android/iOS apps, macOS Menu Bar, Chrome/Firefox Extension (card autofill + card form capture), Android Autofill, **Expiry Monitor** (flags cards expiring within 30 days or already expired), E2EE Sync.

### 2.5 Identity (`RecordType.identity`)
- **Fields (`IdentityData`):**
  - **Personal:** `prefix`, `fullName`, `givenName`, `middleName`, `familyName`, `dateOfBirth`, `gender`, `pronouns`, `company`
  - **Contact:** `email`, `emails` (multi), `phone`, `phones` (multi)
  - **Address:** `streetAddress`, `extendedAddress`, `addressLine3`, `fullAddress`, `locality`, `region`, `postalCode`, `country`
  - **Government / IDs:** `ssn`, `taxId`, `passportNumber`, `passportIssuingCountry`, `passportIssuingAuthority`, `passportIssueDate`, `passportExpiryDate`, `licenseNumber`, `licenseIssuingRegion`, `licenseIssueDate`, `licenseExpiryDate`
  - **Emergency Contact:** `emergencyContactName`, `emergencyContactRelationship`, `emergencyContactPhone`
  - **Card Link:** `linkedCardUuid` (links directly to a default Payment `Card` record)
- **Works with:** macOS/Android/iOS apps, Chrome/Firefox Extension (address & checkout autofill + form capture), Android Autofill (with noise-free skip list), **Expiry Monitor** (tracks passport & driver's license expiry within 30 days), E2EE Sync.

### 2.6 Secure Note (`RecordType.secureNote`)
- **Fields (`SecureNoteData`):** `body`, `format` (`plaintext` or `markdown`).
- **Works with:** macOS/Android/iOS apps, encrypted attachments, full-text search, E2EE Sync.

### 2.7 SSH Key (`RecordType.sshKey`)
- **Fields (`SshKeyData`):** `privateKey`, `publicKey`, `fingerprint`, `keyType`, `comment`, `passphrase`.
- **Works with:** macOS/Android/iOS apps, one-click copy, encrypted attachments, E2EE Sync.

### 2.8 Wi-Fi Network (`RecordType.wifi`)
- **Fields (`WifiData`):**
  - `ssid`, `security` (WPA2/WPA3/Enterprise/etc.), `password`, `hidden`
  - Enterprise EAP: `eapMethod`, `phase2Method`, `identity`, `anonymousIdentity`
  - **Certificate Attachment Links:** `caCertificateAttachmentUuid`, `clientCertificateAttachmentUuid`, `privateKeyAttachmentUuid`
- **Works with:** macOS/Android/iOS apps, Wi-Fi QR sharing/copy, encrypted certificate attachments, E2EE Sync.

### 2.9 Database (`RecordType.database`)
- **Fields (`DatabaseData`):** `engine` (Postgres, MySQL, MongoDB, etc.), `host`, `port`, `database`, `username`, `password`, `socketPath`, `sslMode`, `connectionString`, `options` (`List<CustomField>`).
- **Works with:** macOS/Android/iOS apps, one-click copy of connection string/credentials, E2EE Sync.

### 2.10 API Credential (`RecordType.apiCredential`)
- **Fields (`ApiCredentialData`):**
  - `authType`, `baseUrl`, `headerName`, `scheme`, `keyName`, `keyValue`
  - `username`, `password`, `token`, `clientId`, `clientSecret`, `refreshToken`, `scopes`, `audience`, `tokenUrl`, `expiresAt`
- **Works with:** macOS/Android/iOS apps, E2EE Sync.

### 2.11 Environment (`RecordType.environment`)
- **Fields (`EnvironmentData`):** `project`, `stage`, `protected`, `entries` (`List<EnvVar>`: `key`, `value`, `secret`, `note`, `disabled`).
- **Works with:** macOS/Android apps, `.env` paste/copy, the macOS `nxp` command, per-variable E2EE Sync merge. Never autofilled. See `docs/cli-env.md`.

---

## 3. Platform & Feature Support Matrix

| Record Type | Desktop & Mobile Vault | macOS Menu Bar | Browser Extension (Chrome / Firefox) | OS AutoFill (macOS / Android) | Password / Expiry / Breach Monitor | E2EE Delta Sync |
|---|---|---|---|---|---|---|
| **Login** | Full | Copy + TOTP | Fill + Save/Update + TOTP + Custom Fields | Full | Strength, Reuse, Age, 2FA, **Breach** | Yes |
| **Passkey** | Full | List / View | WebAuthn Register + Sign-in + Conditional UI | macOS / Android | — | Yes |
| **Authenticator (2FA)** | Full + Live Code | Live Code | 2FA Fill + QR/Base32 Capture | Android / macOS | — | Yes |
| **Card** | Full | Quick Copy | Card Fill + Save Capture | Android | **Expiry Monitor (30 d)** | Yes |
| **Identity** | Full | — | Address/Contact Fill + Save Capture | Android | **Passport & License Expiry (30 d)** | Yes |
| **Secure Note** | Full | — | — | — | — | Yes |
| **SSH Key** | Full | — | — | — | — | Yes |
| **Wi-Fi** | Full | — | — | — | — | Yes |
| **Database** | Full | — | — | — | — | Yes |
| **API Credential** | Full | — | — | — | — | Yes |
| **Environment** | Full | — | — | — | — | Yes (per variable) |

---

## 4. How Records Link Together

NexxPass supports **both typed direct links** (for domain-specific workflows) and **generic graph links** (`linkedRecords`):

```mermaid
flowchart LR
  Folder["Folder (folderUuid)"] --> Record["Any Vault Record"]
  Card["Card (billingIdentityUuid)"] <-->|"Billing address <-> Default card"| Identity["Identity (linkedCardUuid)"]
  Login["Login (totp / uris)"] -.->|"linkedRecords / same domain"| Passkey["Passkey (rpId)"]
  Login -.->|"linkedRecords / attached 2FA"| Auth["Authenticator (TOTP)"]
  Wifi["Wi-Fi (EAP)"] -->|"ca / client / key UUIDs"| Att["Encrypted Attachments"]
  Record -->|"linkedRecords (LinkedRecordRef)"| Other["Any Related Record"]
```

1. **Card ↔ Identity (Typed Bidirectional Link):**
   - `CardData.billingIdentityUuid` points to an `Identity` record so a card can reuse that identity's billing address instead of duplicating street/city/postal fields.
   - `IdentityData.linkedCardUuid` points to a default `Card` record associated with that identity (useful for checkout profiles).
2. **Wi-Fi Enterprise → Certificate Attachments (Typed Attachment Links):**
   - `WifiData` links directly to encrypted vault attachments via `caCertificateAttachmentUuid`, `clientCertificateAttachmentUuid`, and `privateKeyAttachmentUuid`.
3. **Login + 2FA / Passkey Association:**
   - A `Login` can embed `totp` directly, **or** attach a standalone `Authenticator` via browser capture (`Attach 2FA`) or `linkedRecords`.
   - `Passkey` records share `rpId` / domain matching with `Login` records so the browser extension offers both Passkey sign-in and password login together in one popover.
4. **Generic Cross-Record Links (`Record.linkedRecords`):**
   - Every record carries `List<LinkedRecordRef>` (`recordUuid`, `relation`, `externalRef`), allowing any item to reference any other item (e.g., linking an **SSH Key** to a **Database** or **Server**, a **Recovery Note** to a **Login**, or an **API Credential** to its parent **Login**).
5. **Folders (`Record.folderUuid` → `Folder`):**
   - Every item optionally belongs to a `Folder` (preserved across sync and used for filtering on macOS, Android, and iOS).
