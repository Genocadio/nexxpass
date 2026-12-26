//! Data types shared across the bridge.

use flutter_rust_bridge::frb;

/// Supported import formats exposed to Dart.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ImportFormat {
    AutoDetect,
    BitwardenJson,
    ChromeCsv,
    OnePassword1Pux,
    OnePasswordJson,
    NexxPassJson,
    /// FIDO Credential Exchange Format (CXF 1.0) — Android credential
    /// transfer documents; see `crate::vault::cxf`.
    Cxf,
}

/// Result summary of an import operation.
#[derive(Debug, Clone, Default)]
pub struct ImportResult {
    pub total_found: u32,
    pub imported_count: u32,
    /// Records folded into an existing twin rather than inserted.
    pub merged_count: u32,
    pub skipped_count: u32,
    pub errors: Vec<String>,
}

/// What a record holds, so the autofill layer knows which fields to offer it on.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum RecordType {
    #[default]
    Login,
    Card,
    Identity,
    /// A standalone 2FA entry — an authenticator key with no username or
    /// password. Appended last so existing variant indices stay stable.
    Authenticator,
    SecureNote,
    SshKey,
    Wifi,
    Database,
    ApiCredential,
    /// A passkey (WebAuthn/FIDO2) credential. Appended last so existing
    /// variant indices stay stable.
    Passkey,
    /// Environment variables for one project and stage.
    Environment,
}

/// One website/app a record is associated with, plus how to match it.
#[derive(Debug, Clone)]
pub struct RecordUri {
    pub uri: String,
    /// `"domain"`, `"host"`, `"exact"`, `"startsWith"`, `"never"`, `"regex"`.
    pub match_mode: String,
    pub pattern: String,
}

/// Credit-card details.
#[derive(Debug, Clone, Default)]
pub struct CardData {
    pub cardholder_name: String,
    pub number: String,
    pub exp_month: Option<i64>,
    pub exp_year: Option<i64>,
    pub code: String,
    pub brand: Option<String>,
    /// ATM / card PIN, stored separately from the CVV.
    pub pin: Option<String>,
    /// `valid_from` (issue) month and year; distinct from expiry.
    pub valid_from_month: Option<i64>,
    pub valid_from_year: Option<i64>,
    /// `"physical"`, `"virtual"`, `"single_use"` or unset.
    pub card_type: Option<String>,
    /// Identity record holding the billing address, if linked.
    pub billing_identity_uuid: Option<String>,
    /// Inline billing address (used when no identity is linked).
    pub billing_address_line1: Option<String>,
    pub billing_address_line2: Option<String>,
    pub billing_city: Option<String>,
    pub billing_region: Option<String>,
    pub billing_postal_code: Option<String>,
    pub billing_country: Option<String>,
}

/// One attachment's metadata (never its bytes).
#[derive(Debug, Clone, Default)]
pub struct AttachmentInfo {
    pub aid: i64,
    pub filename: String,
    pub mime: String,
    pub size: i64,
    pub created_at: i64,
}

/// Credential material for a login-shaped record.
#[derive(Debug, Clone, Default)]
pub struct LoginData {
    pub username: String,
    pub password: String,
    /// Bare base32 key or full `otpauth://` URI; `None` means no 2FA.
    pub totp: Option<String>,
    pub uris: Vec<RecordUri>,
    /// A second secret for services that need two passwords on one login.
    pub second_password: Option<String>,
    /// Unix seconds of the last password change as reported by an import
    /// source; `None` when unknown.
    pub password_changed_at: Option<i64>,
}

/// Visibility class for a custom field value: `"text"`, `"hidden"` or
/// `"boolean"`.
#[derive(Debug, Clone, Default)]
pub struct CustomField {
    pub name: String,
    pub value: String,
    /// `"text"`, `"secret"`, `"boolean"`, `"url"`, `"email"`, `"date"`,
    /// `"phone"` or `"number"`.
    pub field_type: String,
    pub section: Option<String>,
    pub sort_order: i64,
    pub source_type: Option<String>,
    pub raw_value_json: Option<String>,
}

/// A security question/answer pair stored on the record.
#[derive(Debug, Clone, Default)]
pub struct SecurityQuestion {
    pub question: String,
    pub answer: String,
}

/// One previous password retained for history display.
#[derive(Debug, Clone, Default)]
pub struct PasswordHistoryEntry {
    pub password: String,
    /// Unix seconds the old password stopped being current.
    pub changed_at: i64,
}

#[derive(Debug, Clone, Default)]
pub struct SecureNoteData {
    pub body: String,
    /// `"plaintext"` or `"markdown"`.
    pub format: String,
}

#[derive(Debug, Clone, Default)]
pub struct SshKeyData {
    pub private_key: String,
    pub public_key: Option<String>,
    pub fingerprint: Option<String>,
    pub key_type: Option<String>,
    pub comment: Option<String>,
    pub passphrase: Option<String>,
}

#[derive(Debug, Clone, Default)]
pub struct WifiData {
    pub ssid: String,
    pub security: String,
    pub password: Option<String>,
    pub hidden: bool,
    pub eap_method: Option<String>,
    pub phase2_method: Option<String>,
    pub identity: Option<String>,
    pub anonymous_identity: Option<String>,
    pub ca_certificate_attachment_uuid: Option<String>,
    pub client_certificate_attachment_uuid: Option<String>,
    pub private_key_attachment_uuid: Option<String>,
}

#[derive(Debug, Clone, Default)]
pub struct DatabaseData {
    pub engine: String,
    pub host: Option<String>,
    pub port: Option<i64>,
    pub database: Option<String>,
    pub username: Option<String>,
    pub password: Option<String>,
    pub socket_path: Option<String>,
    pub ssl_mode: Option<String>,
    pub connection_string: Option<String>,
    pub options: Vec<CustomField>,
}

#[derive(Debug, Clone, Default)]
pub struct ApiCredentialData {
    pub auth_type: String,
    pub base_url: Option<String>,
    pub header_name: Option<String>,
    pub scheme: Option<String>,
    pub key_name: Option<String>,
    pub key_value: Option<String>,
    pub username: Option<String>,
    pub password: Option<String>,
    pub token: Option<String>,
    pub client_id: Option<String>,
    pub client_secret: Option<String>,
    pub refresh_token: Option<String>,
    pub scopes: Vec<String>,
    pub audience: Option<String>,
    pub token_url: Option<String>,
    pub expires_at: Option<i64>,
}

/// Environment variables for one project and stage (`docs/cli-env.md`).
#[derive(Debug, Clone, Default)]
pub struct EnvironmentData {
    pub project: String,
    pub stage: String,
    /// Always ask before the CLI gets these; never remembered.
    pub protected: bool,
    pub entries: Vec<EnvVar>,
}

/// One environment variable.
#[derive(Debug, Clone, Default)]
pub struct EnvVar {
    pub key: String,
    pub value: String,
    pub secret: bool,
    pub note: String,
    pub disabled: bool,
}

/// A passkey (WebAuthn/FIDO2) credential.
///
/// The private key is a raw 32-byte P-256 scalar, base64url-encoded, sealed
/// inside the record envelope by the vault DEK. The public half is a
/// base64url COSE_Key (CBOR). Never leave the vault except to sign.
#[derive(Debug, Clone, Default)]
pub struct PasskeyData {
    /// base64url credential id (128-bit random).
    pub credential_id: String,
    /// Relying Party id (the domain this credential is scoped to).
    pub rp_id: String,
    pub rp_name: Option<String>,
    /// base64url user handle (`user.id` from the creation options).
    pub user_id: Option<String>,
    pub user_name: Option<String>,
    pub user_display_name: Option<String>,
    /// base64url 32-byte P-256 scalar.
    pub private_key: String,
    /// base64url CBOR COSE_Key (EC2/P-256/ES256) of the public half.
    pub public_key_cose: String,
    /// WebAuthn signature counter; incremented on every assertion.
    pub sign_count: i64,
    /// Whether this is a discoverable (resident) credential.
    pub discoverable: bool,
    /// Transports reported to Relying Parties (e.g. `["internal"]`).
    pub transports: Vec<String>,
}

#[derive(Debug, Clone, Default)]
pub struct LinkedRecordRef {
    pub record_uuid: Option<String>,
    pub relation: String,
    pub external_ref: Option<String>,
}

/// Personal details for a checkout or account form.
///
/// Every field is a `String` rather than an `Option` so the Flutter layer can
/// bind a text controller to it directly; an unset field is the empty string.
#[frb]
#[derive(Debug, Clone, Default)]
pub struct IdentityData {
    pub email: String,
    pub emails: Vec<String>,
    pub prefix: String,
    pub full_name: String,
    pub given_name: String,
    pub middle_name: String,
    pub family_name: String,
    pub street_address: String,
    pub extended_address: String,
    /// Street line 3 (Bitwarden `address3`).
    #[frb(default = "")]
    pub address_line3: String,
    pub full_address: String,
    pub locality: String,
    pub region: String,
    pub country: String,
    pub postal_code: String,
    pub phone: String,
    pub phones: Vec<String>,
    pub company: String,
    pub ssn: String,
    pub passport_number: String,
    pub license_number: String,
    pub linked_card_uuid: Option<String>,
    // Personal details — ISO-8601 `YYYY-MM-DD` strings for dates; `None` is
    // "unset", which is distinct from an empty value the user typed.
    pub date_of_birth: Option<String>,
    pub gender: Option<String>,
    pub pronouns: Option<String>,
    // Passport details.
    pub passport_issuing_country: Option<String>,
    pub passport_issuing_authority: Option<String>,
    pub passport_issue_date: Option<String>,
    pub passport_expiry_date: Option<String>,
    // Driver's licence details.
    pub license_issuing_region: Option<String>,
    pub license_issue_date: Option<String>,
    pub license_expiry_date: Option<String>,
    // Tax identification.
    pub tax_id: Option<String>,
    // Emergency contact.
    pub emergency_contact_name: Option<String>,
    pub emergency_contact_relationship: Option<String>,
    pub emergency_contact_phone: Option<String>,
}

/// A folder in the vault's encrypted hierarchy.
#[derive(Debug, Clone)]
pub struct Folder {
    pub uuid: String,
    pub name: String,
    pub favorite: bool,
    /// `None` for a top-level folder.
    pub parent_uuid: Option<String>,
    pub created_at: i64,
    pub updated_at: i64,
}

/// Something approaching its expiry date (a card, passport or licence).
#[derive(Debug, Clone)]
pub struct ExpiringItem {
    pub uuid: String,
    pub title: String,
    /// `"card"`, `"passport"` or `"license"`.
    pub kind: String,
    /// Which date is running out (`"expiry"`).
    pub field: String,
    /// ISO-8601 `YYYY-MM-DD` expiry, as derived from the record's fields.
    pub expires_on: String,
    /// Negative once expired; 0 means it expires today.
    pub days_left: i64,
}

/// A full password record as seen by the Flutter layer.
#[frb]
#[derive(Debug, Clone)]
pub struct Record {
    pub uuid: String,
    pub title: String,
    /// Deprecated flat login projections retained for older clients.
    pub username: String,
    pub password: String,
    pub url: Option<String>,
    pub totp_secret: Option<String>,
    pub uris: Vec<RecordUri>,
    pub notes: Option<String>,
    #[frb(default = "const []")]
    pub tags: Vec<String>,
    /// First-class favourite flag (replaces the old `fav` tag convention).
    #[frb(default = false)]
    pub favorite: bool,
    #[frb(default = false)]
    pub archived: bool,
    pub created_at: i64,
    pub updated_at: i64,
    pub record_type: RecordType,
    /// Credential material for `Login` / `Authenticator` records; `None` for
    /// bare notes-as-logins, cards and identities.
    pub login: Option<LoginData>,
    pub secure_note: Option<SecureNoteData>,
    pub card: Option<CardData>,
    pub identity: Option<IdentityData>,
    pub ssh_key: Option<SshKeyData>,
    pub wifi: Option<WifiData>,
    pub database: Option<DatabaseData>,
    pub api_credential: Option<ApiCredentialData>,
    pub environment: Option<EnvironmentData>,
    /// A passkey (WebAuthn/FIDO2) credential. May ride alongside a `login`
    /// payload or stand alone on a `Passkey`-type record.
    pub passkey: Option<PasskeyData>,
    /// User-defined fields, available on every record type.
    #[frb(default = "const []")]
    pub custom_fields: Vec<CustomField>,
    /// Security question/answer pairs, available on every record type.
    #[frb(default = "const []")]
    pub security_questions: Vec<SecurityQuestion>,
    /// Previous passwords, available on every record type.
    #[frb(default = "const []")]
    pub password_history: Vec<PasswordHistoryEntry>,
    #[frb(default = "const []")]
    pub linked_records: Vec<LinkedRecordRef>,
    /// Folder this record lives in; `None` means the vault root.
    pub folder_uuid: Option<String>,
    /// Attachment metadata. The bytes are fetched separately by `aid`, so a
    /// record read never pulls a multi-megabyte file with it.
    #[frb(default = "const []")]
    pub attachments: Vec<AttachmentInfo>,
    /// Unix seconds when the record was trashed, or `None` when live.
    pub trashed_at: Option<i64>,
}

/// Data required to create a new record.
///
/// [`Default`] is an empty login record, so callers only spell out the fields
/// they care about via `..Default::default()`.
#[frb]
#[derive(Debug, Clone)]
pub struct NewRecord {
    pub title: String,
    /// Deprecated flat login fields retained for source compatibility. New
    /// callers should populate `login`.
    pub username: String,
    pub password: String,
    pub url: Option<String>,
    pub totp_secret: Option<String>,
    pub uris: Vec<RecordUri>,
    pub notes: Option<String>,
    #[frb(default = "const []")]
    pub tags: Vec<String>,
    /// First-class favourite flag (replaces the old `fav` tag convention).
    #[frb(default = false)]
    pub favorite: bool,
    #[frb(default = false)]
    pub archived: bool,
    pub record_type: RecordType,
    /// Credential material for `Login` / `Authenticator` records; `None` for
    /// bare notes-as-logins, cards and identities.
    pub login: Option<LoginData>,
    pub secure_note: Option<SecureNoteData>,
    pub card: Option<CardData>,
    pub identity: Option<IdentityData>,
    pub ssh_key: Option<SshKeyData>,
    pub wifi: Option<WifiData>,
    pub database: Option<DatabaseData>,
    pub api_credential: Option<ApiCredentialData>,
    pub environment: Option<EnvironmentData>,
    /// A passkey (WebAuthn/FIDO2) credential. May ride alongside a `login`
    /// payload or stand alone on a `Passkey`-type record.
    pub passkey: Option<PasskeyData>,
    /// User-defined fields, available on every record type.
    #[frb(default = "const []")]
    pub custom_fields: Vec<CustomField>,
    /// Security question/answer pairs, available on every record type.
    #[frb(default = "const []")]
    pub security_questions: Vec<SecurityQuestion>,
    /// Previous passwords, available on every record type.
    #[frb(default = "const []")]
    pub password_history: Vec<PasswordHistoryEntry>,
    #[frb(default = "const []")]
    pub linked_records: Vec<LinkedRecordRef>,
    /// Folder this record lives in; `None` means the vault root.
    pub folder_uuid: Option<String>,
}

impl Default for NewRecord {
    fn default() -> Self {
        Self {
            title: String::new(),
            username: String::new(),
            password: String::new(),
            url: None,
            totp_secret: None,
            uris: Vec::new(),
            notes: None,
            tags: Vec::new(),
            favorite: false,
            archived: false,
            record_type: RecordType::Login,
            login: Some(LoginData::default()),
            secure_note: None,
            card: None,
            identity: None,
            ssh_key: None,
            wifi: None,
            database: None,
            api_credential: None,
            environment: None,
            passkey: None,
            custom_fields: Vec::new(),
            security_questions: Vec::new(),
            password_history: Vec::new(),
            linked_records: Vec::new(),
            folder_uuid: None,
        }
    }
}

pub const FAVORITE_TAG: &str = "fav";

pub(crate) fn effective_login(record: &NewRecord) -> Option<LoginData> {
    if !matches!(
        record.record_type,
        RecordType::Login | RecordType::Authenticator
    ) {
        return None;
    }
    let mut login = record.login.clone();
    if !record.username.is_empty()
        || !record.password.is_empty()
        || record.url.is_some()
        || record.totp_secret.is_some()
        || !record.uris.is_empty()
    {
        let mut value = login.unwrap_or_default();
        if !record.username.is_empty() {
            value.username = record.username.clone();
        }

        if !record.password.is_empty() {
            value.password = record.password.clone();
        }
        if !record.uris.is_empty() {
            value.uris = record.uris.clone();
        } else if let Some(package) = record
            .notes
            .as_deref()
            .and_then(|notes| notes.split_once("Captured from "))
            .map(|(_, package)| package.trim())
            .filter(|package| !package.is_empty())
        {
            value.uris = vec![RecordUri {
                uri: format!("androidapp://{package}"),
                match_mode: "exact".to_string(),
                pattern: String::new(),
            }];
        }
        if record.totp_secret.is_some() {
            value.totp = record.totp_secret.clone();
        }
        login = Some(value);
    }
    // A login-shaped record always carries a login payload, even an empty
    // one. `NewRecord::default()` already spells it that way and
    // `validate_record_payload` requires it, so a caller that builds the
    // struct field by field must not have to know it — the editor emits
    // `NewRecord(...)` with no `login:` argument, which the bridge defaults
    // to `null`, and without this a title-only login failed to save at all.
    Some(login.unwrap_or_default())
}

pub(crate) fn effective_login_from_record(record: &Record) -> Option<LoginData> {
    if !matches!(
        record.record_type,
        RecordType::Login | RecordType::Authenticator
    ) {
        return None;
    }
    // Start from the typed payload, then let the flat projections win as a
    // set — callers may have edited `record.password` (or cleared
    // `record.totp_secret`) without touching `record.login` (the flat fields
    // are deprecated but still writable). Round-trip callers mirror the flat
    // fields from `get_record`, so applying them wholesale cannot clobber a
    // value the caller did not touch.
    let mut value = record.login.clone().unwrap_or_default();
    let has_flat = !record.username.is_empty()
        || !record.password.is_empty()
        || record.url.is_some()
        || record.totp_secret.is_some()
        || !record.uris.is_empty();

    if has_flat {
        value.username = record.username.clone();
        value.password = record.password.clone();
        value.totp = record.totp_secret.clone();
    }
    if !record.uris.is_empty() {
        value.uris = record.uris.clone();
    } else if record.url.is_some() && value.uris.is_empty() {
        if let Some(u) = &record.url {
            value.uris = vec![RecordUri {
                uri: u.clone(),
                match_mode: "domain".to_string(),
                pattern: String::new(),
            }];
        }
    } else if value.uris.is_empty() {
        if let Some(package) = record
            .notes
            .as_deref()
            .and_then(|notes| notes.split_once("Captured from "))
            .map(|(_, package)| package.trim())
            .filter(|package| !package.is_empty())
        {
            value.uris = vec![RecordUri {
                uri: format!("androidapp://{package}"),
                match_mode: "exact".to_string(),
                pattern: String::new(),
            }];
        }
    }

    // Same rule as `effective_login`: login-shaped means payload present.
    Some(value)
}

/// Summary used for the list view (no sensitive fields).
#[frb]
#[derive(Debug, Clone)]
pub struct RecordListItem {
    pub uuid: String,
    pub title: String,
    pub username: String,
    pub updated_at: i64,
    /// `"login"`, `"card"`, `"identity"` or `"authenticator"`, so a list
    /// screen can tell them apart without decrypting anything.
    pub record_type: String,
    pub card_brand: Option<String>,

    /// Whether this record carries a 2FA key, so a list screen can show the
    /// 2FA badge (and the 2FA filter can match linked logins) without
    /// decrypting the secret itself — a boolean leaks nothing the list view
    /// does not already imply for an authenticator record.
    #[frb(default = false)]
    pub has_totp: bool,
    /// First-class favourite flag, projected so the list can sort/filter on
    /// it without a per-row read.
    #[frb(default = false)]
    pub favorite: bool,
    #[frb(default = false)]
    pub archived: bool,
    /// The record's primary site, projected from the already-decrypted
    /// plaintext (first URI of `login.uris`) so the list can match a search on
    /// it and pick the right favicon without a second per-row read.
    /// `androidapp://` URIs are never useful as a display URL, so they are
    /// skipped.
    pub primary_uri: Option<String>,
    /// Free-text notes and tags, projected so the list screen can search
    /// them like title and username. They are already decrypted while the
    /// list is built, so this widens nothing but Dart-side memory — and it
    /// stays a projection (no second read, no new crypto surface).
    #[frb(default = "const []")]
    pub tags: Vec<String>,
    pub notes: Option<String>,
    /// Folder this record lives in; `None` means the vault root. The list can
    /// therefore group and filter by folder without a per-row read.
    pub folder_uuid: Option<String>,
    /// How many attachments the record carries (a count, never a name).
    pub attachment_count: i32,
    /// Unix seconds when the record was trashed, or `None` while live.
    pub trashed_at: Option<i64>,
}

/// Password generator options from the Flutter layer.
#[derive(Debug, Clone)]
pub struct PasswordGeneratorOptions {
    pub length: i32,
    pub use_uppercase: bool,
    pub use_lowercase: bool,
    pub use_digits: bool,
    pub use_symbols: bool,
    pub exclude_ambiguous: bool,
}

/// Passphrase generator options from the Flutter layer.
///
/// `word_count` is clamped by the Rust core to a safe range; `separator` and
/// `capitalize` are presentation-only and do not change the entropy.
#[derive(Debug, Clone)]
pub struct PassphraseGeneratorOptions {
    pub word_count: i32,
    pub separator: String,
    pub include_number: bool,
    pub capitalize: bool,
}

/// Password strength estimate.
#[derive(Debug, Clone)]
pub struct PasswordStrengthReport {
    pub score: i32,
    pub crack_time_display: String,
    pub feedback: Option<String>,
}
