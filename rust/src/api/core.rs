//! Public API exposed across the flutter_rust_bridge.
//!
//! NEVER expose across this boundary:
//!   - DEK or KEK in any form
//!   - Argon2id output
//!   - Raw vault header
//!   - SQLite connection
//!   - Any nonce
//!   - Any raw pointer
//!   - Any "debug" or "dump" function
//!
//! [`enroll_biometric_slot`] is the ONLY function in the codebase that returns
//! key-adjacent material (the biometric secret S) across the bridge. It does so
//! exactly once; Kotlin wraps S and never returns it.

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use flutter_rust_bridge::frb;
use rand::rngs::OsRng;
use rand::RngCore;
use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};
use zeroize::{Zeroize, Zeroizing};

use crate::database::{self, BiometricMetaRow, RawRecord};
use crate::errors::NexxError;
use crate::generator::{self, PasswordOptions as GenOpts};
use crate::vault::blobs::{self, AttachmentMeta, MAX_ATTACHMENT_BYTES};
use crate::vault::crypto::{
    decrypt_with_dek, derive_kek, encrypt_with_dek, generate_dek, generate_nonce_into, unwrap_dek,
    wrap_dek_with_nonce,
};
use crate::vault::header::{
    header_aad_for_slot, VaultHeader, AEAD_ID_XCHACHA20_POLY1305, CRYPTO_PROFILE_ARGON2ID_V1,
    DEFAULT_KDF_ITERATIONS, DEFAULT_KDF_MEMORY_KIB, DEFAULT_KDF_PARALLELISM, FORMAT_VERSION_V2,
    KDF_ID_ARGON2ID, SLOT_TYPE_ANDROID_KEYSTORE, SLOT_TYPE_MASTER_PASSWORD,
};
use crate::vault::importers::ImportedRecord;
use crate::vault::manifest::{
    decrypt_manifest, decrypt_manifest_v2, encrypt_manifest, encrypt_manifest_v2, verify_manifest,
    verify_manifest_v2_with_attachment_hashes, Manifest, ManifestBlobEntry, ManifestEntry,
    ManifestEntryV2, ManifestV2,
};
use crate::vault::records as stored;
use crate::vault::records::{
    decrypt_record, decrypt_record_v2, encrypt_record, encrypt_record_v2, RecordPlaintext,
};
use crate::vault::state::{self, SessionOrigin, VaultSession};
use crate::vault::throttle;

macro_rules! debug_eprintln {
    ($($arg:tt)*) => {
        if cfg!(debug_assertions) {
            eprintln!($($arg)*);
        }
    };
}

// ── Shared data types exposed to Dart ────────────────────────────────────────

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

fn effective_login(record: &NewRecord) -> Option<LoginData> {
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

fn effective_login_from_record(record: &Record) -> Option<LoginData> {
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

// ── Record <-> stored plaintext conversion ───────────────────────────────────

fn parse_uri_match_mode(raw: &str) -> stored::UriMatchMode {
    use stored::UriMatchMode;
    match raw.trim().to_ascii_lowercase().as_str() {
        "host" => UriMatchMode::Host,
        "exact" => UriMatchMode::Exact,
        "startswith" => UriMatchMode::StartsWith,
        "never" => UriMatchMode::Never,
        "regex" => UriMatchMode::Regex,
        _ => UriMatchMode::Domain,
    }
}

fn uri_match_mode_name(m: stored::UriMatchMode) -> &'static str {
    use stored::UriMatchMode;
    match m {
        UriMatchMode::Domain => "domain",
        UriMatchMode::Host => "host",
        UriMatchMode::Exact => "exact",
        UriMatchMode::StartsWith => "startsWith",
        UriMatchMode::Never => "never",
        UriMatchMode::Regex => "regex",
    }
}

fn to_stored_uris(uris: &[RecordUri]) -> Vec<stored::RecordUri> {
    uris.iter()
        // A `regex` entry carries its pattern instead of a URI, so an entry
        // with an empty `uri` is still meaningful when it has a pattern.
        .filter(|u| !u.uri.trim().is_empty() || !u.pattern.trim().is_empty())
        .map(|u| stored::RecordUri {
            uri: u.uri.trim().to_string(),
            match_mode: parse_uri_match_mode(&u.match_mode),
            pattern: u.pattern.clone(),
        })
        .collect()
}

fn from_stored_uris(uris: &[stored::RecordUri]) -> Vec<RecordUri> {
    uris.iter()
        .map(|u| RecordUri {
            uri: u.uri.clone(),
            match_mode: uri_match_mode_name(u.match_mode).to_string(),
            pattern: u.pattern.clone(),
        })
        .collect()
}

fn to_stored_login(login: &Option<LoginData>) -> Option<stored::LoginData> {
    login.as_ref().map(|l| stored::LoginData {
        username: l.username.clone(),
        password: l.password.clone(),
        totp: l.totp.clone().filter(|t| !t.trim().is_empty()),
        uris: to_stored_uris(&l.uris),
        second_password: l.second_password.clone().filter(|p| !p.is_empty()),
        password_changed_at: l.password_changed_at,
    })
}

fn from_stored_login(login: &Option<stored::LoginData>) -> Option<LoginData> {
    login.as_ref().map(|l| LoginData {
        username: l.username.clone(),
        password: l.password.clone(),
        totp: l.totp.clone(),
        uris: from_stored_uris(&l.uris),
        second_password: l.second_password.clone(),
        password_changed_at: l.password_changed_at,
    })
}

fn to_stored_custom_fields(fields: &[CustomField]) -> Vec<stored::CustomField> {
    fields
        .iter()
        .filter(|f| !f.name.trim().is_empty() || !f.value.trim().is_empty())
        .map(|f| stored::CustomField {
            name: f.name.clone(),
            value: match f.field_type.trim().to_ascii_lowercase().as_str() {
                "secret" | "hidden" => stored::CustomFieldValue::Secret(f.value.clone()),
                "boolean" => {
                    stored::CustomFieldValue::Boolean(f.value.trim().eq_ignore_ascii_case("true"))
                }
                "url" => stored::CustomFieldValue::Url(f.value.clone()),
                "email" => stored::CustomFieldValue::Email(f.value.clone()),
                "date" => stored::CustomFieldValue::Date(f.value.clone()),
                "phone" => stored::CustomFieldValue::Phone(f.value.clone()),
                "number" => stored::CustomFieldValue::Number(f.value.clone()),
                _ => stored::CustomFieldValue::Text(f.value.clone()),
            },
            section: f.section.clone(),
            sort_order: f.sort_order.max(0) as u32,
            source_type: f.source_type.clone(),
            raw_value_json: f.raw_value_json.clone(),
        })
        .collect()
}

fn from_stored_custom_fields(fields: &[stored::CustomField]) -> Vec<CustomField> {
    fields
        .iter()
        .map(|f| {
            let (value, field_type) = match &f.value {
                stored::CustomFieldValue::Text(v) => (v.clone(), "text"),
                stored::CustomFieldValue::Secret(v) => (v.clone(), "secret"),
                stored::CustomFieldValue::Boolean(v) => (v.to_string(), "boolean"),
                stored::CustomFieldValue::Url(v) => (v.clone(), "url"),
                stored::CustomFieldValue::Email(v) => (v.clone(), "email"),
                stored::CustomFieldValue::Date(v) => (v.clone(), "date"),
                stored::CustomFieldValue::Phone(v) => (v.clone(), "phone"),
                stored::CustomFieldValue::Number(v) => (v.clone(), "number"),
            };
            CustomField {
                name: f.name.clone(),
                value,
                field_type: field_type.to_string(),
                section: f.section.clone(),
                sort_order: f.sort_order as i64,
                source_type: f.source_type.clone(),
                raw_value_json: f.raw_value_json.clone(),
            }
        })
        .collect()
}

fn to_stored_secure_note(data: &Option<SecureNoteData>) -> Option<stored::SecureNoteData> {
    data.as_ref().map(|d| stored::SecureNoteData {
        body: d.body.clone(),
        format: if d.format.eq_ignore_ascii_case("markdown") {
            stored::SecureNoteFormat::Markdown
        } else {
            stored::SecureNoteFormat::PlainText
        },
    })
}

fn from_stored_secure_note(data: &Option<stored::SecureNoteData>) -> Option<SecureNoteData> {
    data.as_ref().map(|d| SecureNoteData {
        body: d.body.clone(),
        format: match d.format {
            stored::SecureNoteFormat::PlainText => "plaintext",
            stored::SecureNoteFormat::Markdown => "markdown",
        }
        .to_string(),
    })
}

fn to_stored_ssh_key(data: &Option<SshKeyData>) -> Option<stored::SshKeyData> {
    data.as_ref().map(|d| stored::SshKeyData {
        private_key: d.private_key.clone(),
        public_key: d.public_key.clone(),
        fingerprint: d.fingerprint.clone(),
        key_type: d.key_type.clone(),
        comment: d.comment.clone(),
        passphrase: d.passphrase.clone(),
    })
}

fn from_stored_ssh_key(data: &Option<stored::SshKeyData>) -> Option<SshKeyData> {
    data.as_ref().map(|d| SshKeyData {
        private_key: d.private_key.clone(),
        public_key: d.public_key.clone(),
        fingerprint: d.fingerprint.clone(),
        key_type: d.key_type.clone(),
        comment: d.comment.clone(),
        passphrase: d.passphrase.clone(),
    })
}

fn to_stored_wifi(data: &Option<WifiData>) -> Option<stored::WifiData> {
    data.as_ref().map(|d| stored::WifiData {
        ssid: d.ssid.clone(),
        security: d.security.clone(),
        password: d.password.clone(),
        hidden: d.hidden,
        eap_method: d.eap_method.clone(),
        phase2_method: d.phase2_method.clone(),
        identity: d.identity.clone(),
        anonymous_identity: d.anonymous_identity.clone(),
        ca_certificate_attachment_uuid: d.ca_certificate_attachment_uuid.clone(),
        client_certificate_attachment_uuid: d.client_certificate_attachment_uuid.clone(),
        private_key_attachment_uuid: d.private_key_attachment_uuid.clone(),
    })
}

fn from_stored_wifi(data: &Option<stored::WifiData>) -> Option<WifiData> {
    data.as_ref().map(|d| WifiData {
        ssid: d.ssid.clone(),
        security: d.security.clone(),
        password: d.password.clone(),
        hidden: d.hidden,
        eap_method: d.eap_method.clone(),
        phase2_method: d.phase2_method.clone(),
        identity: d.identity.clone(),
        anonymous_identity: d.anonymous_identity.clone(),
        ca_certificate_attachment_uuid: d.ca_certificate_attachment_uuid.clone(),
        client_certificate_attachment_uuid: d.client_certificate_attachment_uuid.clone(),
        private_key_attachment_uuid: d.private_key_attachment_uuid.clone(),
    })
}

fn to_stored_database(data: &Option<DatabaseData>) -> Option<stored::DatabaseData> {
    data.as_ref().map(|d| stored::DatabaseData {
        engine: d.engine.clone(),
        host: d.host.clone(),
        port: d.port.and_then(|v| u16::try_from(v).ok()),
        database: d.database.clone(),
        username: d.username.clone(),
        password: d.password.clone(),
        socket_path: d.socket_path.clone(),
        ssl_mode: d.ssl_mode.clone(),
        connection_string: d.connection_string.clone(),
        options: to_stored_custom_fields(&d.options),
    })
}

fn from_stored_database(data: &Option<stored::DatabaseData>) -> Option<DatabaseData> {
    data.as_ref().map(|d| DatabaseData {
        engine: d.engine.clone(),
        host: d.host.clone(),
        port: d.port.map(i64::from),
        database: d.database.clone(),
        username: d.username.clone(),
        password: d.password.clone(),
        socket_path: d.socket_path.clone(),
        ssl_mode: d.ssl_mode.clone(),
        connection_string: d.connection_string.clone(),
        options: from_stored_custom_fields(&d.options),
    })
}

fn to_stored_api_credential(data: &Option<ApiCredentialData>) -> Option<stored::ApiCredentialData> {
    data.as_ref().map(|d| stored::ApiCredentialData {
        auth_type: d.auth_type.clone(),
        base_url: d.base_url.clone(),
        header_name: d.header_name.clone(),
        scheme: d.scheme.clone(),
        key_name: d.key_name.clone(),
        key_value: d.key_value.clone(),
        username: d.username.clone(),
        password: d.password.clone(),
        token: d.token.clone(),
        client_id: d.client_id.clone(),
        client_secret: d.client_secret.clone(),
        refresh_token: d.refresh_token.clone(),
        scopes: d.scopes.clone(),
        audience: d.audience.clone(),
        token_url: d.token_url.clone(),
        expires_at: d.expires_at,
    })
}

fn from_stored_api_credential(
    data: &Option<stored::ApiCredentialData>,
) -> Option<ApiCredentialData> {
    data.as_ref().map(|d| ApiCredentialData {
        auth_type: d.auth_type.clone(),
        base_url: d.base_url.clone(),
        header_name: d.header_name.clone(),
        scheme: d.scheme.clone(),
        key_name: d.key_name.clone(),
        key_value: d.key_value.clone(),
        username: d.username.clone(),
        password: d.password.clone(),
        token: d.token.clone(),
        client_id: d.client_id.clone(),
        client_secret: d.client_secret.clone(),
        refresh_token: d.refresh_token.clone(),
        scopes: d.scopes.clone(),
        audience: d.audience.clone(),
        token_url: d.token_url.clone(),
        expires_at: d.expires_at,
    })
}

fn to_stored_passkey(data: &Option<PasskeyData>) -> Option<stored::PasskeyData> {
    data.as_ref().map(|d| stored::PasskeyData {
        credential_id: d.credential_id.clone(),
        rp_id: d.rp_id.clone(),
        rp_name: d.rp_name.clone(),
        user_id: d.user_id.clone(),
        user_name: d.user_name.clone(),
        user_display_name: d.user_display_name.clone(),
        private_key: d.private_key.clone(),
        public_key_cose: d.public_key_cose.clone(),
        sign_count: d.sign_count,
        discoverable: d.discoverable,
        transports: if d.transports.is_empty() {
            vec!["internal".to_string()]
        } else {
            d.transports.clone()
        },
        // Not in the app-facing projection; update_record carries the
        // stored ones over (PasskeyData::keep_prf_secrets_from).
        prf_cred_with_uv: None,
        prf_cred_without_uv: None,
    })
}

fn from_stored_passkey(data: &Option<stored::PasskeyData>) -> Option<PasskeyData> {
    data.as_ref().map(|d| PasskeyData {
        credential_id: d.credential_id.clone(),
        rp_id: d.rp_id.clone(),
        rp_name: d.rp_name.clone(),
        user_id: d.user_id.clone(),
        user_name: d.user_name.clone(),
        user_display_name: d.user_display_name.clone(),
        private_key: d.private_key.clone(),
        public_key_cose: d.public_key_cose.clone(),
        sign_count: d.sign_count,
        discoverable: d.discoverable,
        transports: d.transports.clone(),
    })
}

fn to_stored_linked_records(items: &[LinkedRecordRef]) -> Vec<stored::LinkedRecordRef> {
    items
        .iter()
        .map(|i| stored::LinkedRecordRef {
            record_uuid: i.record_uuid.clone(),
            relation: i.relation.clone(),
            external_ref: i.external_ref.clone(),
        })
        .collect()
}

fn from_stored_linked_records(items: &[stored::LinkedRecordRef]) -> Vec<LinkedRecordRef> {
    items
        .iter()
        .map(|i| LinkedRecordRef {
            record_uuid: i.record_uuid.clone(),
            relation: i.relation.clone(),
            external_ref: i.external_ref.clone(),
        })
        .collect()
}

fn stored_record_type(record_type: RecordType) -> stored::RecordType {
    match record_type {
        RecordType::Login => stored::RecordType::Login,
        RecordType::Card => stored::RecordType::Card,
        RecordType::Identity => stored::RecordType::Identity,
        RecordType::Authenticator => stored::RecordType::Authenticator,
        RecordType::SecureNote => stored::RecordType::SecureNote,
        RecordType::SshKey => stored::RecordType::SshKey,
        RecordType::Wifi => stored::RecordType::Wifi,
        RecordType::Database => stored::RecordType::Database,
        RecordType::ApiCredential => stored::RecordType::ApiCredential,
        RecordType::Passkey => stored::RecordType::Passkey,
    }
}

pub(crate) fn validate_record_payload(record: &RecordPlaintext) -> Result<(), NexxError> {
    if record.schema_version != stored::RECORD_SCHEMA_VERSION {
        let msg = format!(
            "Unsupported record schema version {} (supported: {})",
            record.schema_version,
            stored::RECORD_SCHEMA_VERSION
        );
        debug_eprintln!("[import] schema mismatch: {msg} title={:?}", record.title);
        return Err(NexxError::InvalidRecord(msg));
    }
    let present = {
        let mut v = Vec::new();
        if record.login.is_some() {
            v.push("login");
        }
        if record.secure_note.is_some() {
            v.push("secure_note");
        }
        if record.card.is_some() {
            v.push("card");
        }
        if record.identity.is_some() {
            v.push("identity");
        }
        if record.ssh_key.is_some() {
            v.push("ssh_key");
        }
        if record.wifi.is_some() {
            v.push("wifi");
        }
        if record.database.is_some() {
            v.push("database");
        }
        if record.api_credential.is_some() {
            v.push("api_credential");
        }
        v
    };
    let payload_count = present.len();

    // A passkey is special: it may ride alongside a `login` payload (a login
    // that also holds a passkey) or stand alone on a `Passkey`-type record.
    // It is not one of the mutually-exclusive typed payloads above.
    let has_passkey = record.passkey.is_some();
    if has_passkey
        && !matches!(
            record.record_type,
            stored::RecordType::Login | stored::RecordType::Passkey
        )
    {
        return Err(NexxError::InvalidRecord(
            "passkey payload is only allowed on login or passkey records".into(),
        ));
    }

    let expected = match record.record_type {
        stored::RecordType::Login | stored::RecordType::Authenticator => {
            record.login.is_some() && payload_count == 1
        }
        stored::RecordType::Passkey => {
            // A standalone passkey record has no login payload — just the
            // passkey credential itself.
            record.passkey.is_some() && payload_count == 0
        }
        stored::RecordType::SecureNote => record.secure_note.is_some() && payload_count == 1,
        stored::RecordType::Card => record.card.is_some() && payload_count == 1,
        stored::RecordType::Identity => {
            // An identity may carry the payment card the editor lets you fill
            // in beside it — "Add new card" on the identity screen writes the
            // card onto the identity record rather than creating a second one.
            // Nothing else may join it.
            record.identity.is_some()
                && (payload_count == 1 || (record.card.is_some() && payload_count == 2))
        }
        stored::RecordType::SshKey => record.ssh_key.is_some() && payload_count == 1,
        stored::RecordType::Wifi => record.wifi.is_some() && payload_count == 1,
        stored::RecordType::Database => record.database.is_some() && payload_count == 1,
        stored::RecordType::ApiCredential => record.api_credential.is_some() && payload_count == 1,
    };
    if expected {
        Ok(())
    } else {
        let msg = format!(
            "record type must have exactly its matching typed payload \
             (type={:?}, payload_count={}, present=[{}], title={:?})",
            record.record_type,
            payload_count,
            present.join(","),
            record.title,
        );
        debug_eprintln!("[import] validation failed: {msg}");
        Err(NexxError::InvalidRecord(msg))
    }
}

fn to_stored_security_questions(qs: &[SecurityQuestion]) -> Vec<stored::SecurityQuestion> {
    qs.iter()
        .filter(|q| !q.question.trim().is_empty() || !q.answer.trim().is_empty())
        .map(|q| stored::SecurityQuestion {
            question: q.question.clone(),
            answer: q.answer.clone(),
        })
        .collect()
}

fn from_stored_security_questions(qs: &[stored::SecurityQuestion]) -> Vec<SecurityQuestion> {
    qs.iter()
        .map(|q| SecurityQuestion {
            question: q.question.clone(),
            answer: q.answer.clone(),
        })
        .collect()
}

fn to_stored_password_history(
    entries: &[PasswordHistoryEntry],
) -> Vec<stored::PasswordHistoryEntry> {
    entries
        .iter()
        .filter(|e| !e.password.is_empty())
        .map(|e| stored::PasswordHistoryEntry {
            password: e.password.clone(),
            changed_at: e.changed_at,
        })
        .collect()
}

fn from_stored_password_history(
    entries: &[stored::PasswordHistoryEntry],
) -> Vec<PasswordHistoryEntry> {
    entries
        .iter()
        .map(|e| PasswordHistoryEntry {
            password: e.password.clone(),
            changed_at: e.changed_at,
        })
        .collect()
}

/// The record's primary display URI: the first URI that is not an
/// `androidapp://` package handler (those are never useful as a favicon or
/// display URL).
fn primary_uri(uris: &[stored::RecordUri]) -> Option<String> {
    uris.iter()
        .map(|u| u.uri.as_str())
        .find(|u| !u.is_empty() && parse_app_uri(u).is_none())
        .map(str::to_string)
}

fn to_stored_card(card: &Option<CardData>) -> Option<stored::CardData> {
    card.as_ref().map(|c| stored::CardData {
        cardholder_name: c.cardholder_name.clone(),
        number: c.number.clone(),
        exp_month: c.exp_month.map(|m| m as u32),
        exp_year: c.exp_year.map(|y| y as u32),
        code: c.code.clone(),
        brand: c.brand.clone(),
        pin: c.pin.clone().unwrap_or_default(),
        valid_from_month: c.valid_from_month.map(|m| m as u32),
        valid_from_year: c.valid_from_year.map(|y| y as u32),
        card_type: c.card_type.clone().unwrap_or_default(),
        billing_identity_uuid: c.billing_identity_uuid.clone(),
        billing_address_line1: c.billing_address_line1.clone().unwrap_or_default(),
        billing_address_line2: c.billing_address_line2.clone().unwrap_or_default(),
        billing_city: c.billing_city.clone().unwrap_or_default(),
        billing_region: c.billing_region.clone().unwrap_or_default(),
        billing_postal_code: c.billing_postal_code.clone().unwrap_or_default(),
        billing_country: c.billing_country.clone().unwrap_or_default(),
    })
}

fn from_stored_card(card: &Option<stored::CardData>) -> Option<CardData> {
    card.as_ref().map(|c| CardData {
        cardholder_name: c.cardholder_name.clone(),
        number: c.number.clone(),
        exp_month: c.exp_month.map(|m| m as i64),
        exp_year: c.exp_year.map(|y| y as i64),
        code: c.code.clone(),
        brand: c.brand.clone(),
        pin: non_empty(&c.pin),
        valid_from_month: c.valid_from_month.map(|m| m as i64),
        valid_from_year: c.valid_from_year.map(|y| y as i64),
        card_type: non_empty(&c.card_type),
        billing_identity_uuid: c.billing_identity_uuid.clone(),
        billing_address_line1: non_empty(&c.billing_address_line1),
        billing_address_line2: non_empty(&c.billing_address_line2),
        billing_city: non_empty(&c.billing_city),
        billing_region: non_empty(&c.billing_region),
        billing_postal_code: non_empty(&c.billing_postal_code),
        billing_country: non_empty(&c.billing_country),
    })
}

/// Dart attachment metadata -> stored refs (inside the record envelope).
#[allow(dead_code)]
fn to_stored_attachments(list: &[AttachmentInfo]) -> Vec<stored::AttachmentRef> {
    list.iter()
        .filter(|a| a.aid > 0)
        .map(|a| stored::AttachmentRef {
            aid: a.aid as u64,
            sync_id: String::new(),
            filename: a.filename.clone(),
            mime: a.mime.clone(),
            size: a.size.max(0) as u64,
            created_at: a.created_at,
        })
        .collect()
}

fn from_stored_attachments(list: &[stored::AttachmentRef]) -> Vec<AttachmentInfo> {
    list.iter()
        .map(|a| AttachmentInfo {
            aid: a.aid as i64,
            filename: a.filename.clone(),
            mime: a.mime.clone(),
            size: a.size as i64,
            created_at: a.created_at,
        })
        .collect()
}

fn folder_from_plaintext(f: &stored::FolderPlaintext) -> Folder {
    Folder {
        uuid: f.uuid.clone(),
        name: f.name.clone(),
        favorite: f.favorite,
        parent_uuid: f.parent_uuid.clone(),
        created_at: f.created_at,
        updated_at: f.updated_at,
    }
}

fn to_stored_identity(id: &Option<IdentityData>) -> Option<stored::IdentityData> {
    id.as_ref().map(|i| stored::IdentityData {
        email: i.email.clone(),
        emails: i.emails.clone(),
        prefix: i.prefix.clone(),
        full_name: i.full_name.clone(),
        given_name: i.given_name.clone(),
        middle_name: i.middle_name.clone(),
        family_name: i.family_name.clone(),
        street_address: i.street_address.clone(),
        extended_address: i.extended_address.clone(),
        address_line3: i.address_line3.clone(),
        full_address: i.full_address.clone(),
        locality: i.locality.clone(),
        region: i.region.clone(),
        country: i.country.clone(),
        postal_code: i.postal_code.clone(),
        phone: i.phone.clone(),
        phones: i.phones.clone(),
        company: i.company.clone(),
        ssn: i.ssn.clone(),
        passport_number: i.passport_number.clone(),
        license_number: i.license_number.clone(),
        linked_card_uuid: i.linked_card_uuid.clone(),
        date_of_birth: i.date_of_birth.clone().unwrap_or_default(),
        gender: i.gender.clone().unwrap_or_default(),
        pronouns: i.pronouns.clone().unwrap_or_default(),
        passport_issuing_country: i.passport_issuing_country.clone().unwrap_or_default(),
        passport_issuing_authority: i.passport_issuing_authority.clone().unwrap_or_default(),
        passport_issue_date: i.passport_issue_date.clone().unwrap_or_default(),
        passport_expiry_date: i.passport_expiry_date.clone().unwrap_or_default(),
        license_issuing_region: i.license_issuing_region.clone().unwrap_or_default(),
        license_issue_date: i.license_issue_date.clone().unwrap_or_default(),
        license_expiry_date: i.license_expiry_date.clone().unwrap_or_default(),
        tax_id: i.tax_id.clone().unwrap_or_default(),
        emergency_contact_name: i.emergency_contact_name.clone().unwrap_or_default(),
        emergency_contact_relationship: i
            .emergency_contact_relationship
            .clone()
            .unwrap_or_default(),
        emergency_contact_phone: i.emergency_contact_phone.clone().unwrap_or_default(),
    })
}

fn from_stored_identity(id: &Option<stored::IdentityData>) -> Option<IdentityData> {
    id.as_ref().map(|i| IdentityData {
        email: i.email.clone(),
        emails: i.emails.clone(),
        prefix: i.prefix.clone(),
        full_name: i.full_name.clone(),
        given_name: i.given_name.clone(),
        middle_name: i.middle_name.clone(),
        family_name: i.family_name.clone(),
        street_address: i.street_address.clone(),
        extended_address: i.extended_address.clone(),
        address_line3: i.address_line3.clone(),
        full_address: i.full_address.clone(),
        locality: i.locality.clone(),
        region: i.region.clone(),
        country: i.country.clone(),
        postal_code: i.postal_code.clone(),
        phone: i.phone.clone(),
        phones: i.phones.clone(),
        company: i.company.clone(),
        ssn: i.ssn.clone(),
        passport_number: i.passport_number.clone(),
        license_number: i.license_number.clone(),
        linked_card_uuid: i.linked_card_uuid.clone(),
        date_of_birth: non_empty(&i.date_of_birth),
        gender: non_empty(&i.gender),
        pronouns: non_empty(&i.pronouns),
        passport_issuing_country: non_empty(&i.passport_issuing_country),
        passport_issuing_authority: non_empty(&i.passport_issuing_authority),
        passport_issue_date: non_empty(&i.passport_issue_date),
        passport_expiry_date: non_empty(&i.passport_expiry_date),
        license_issuing_region: non_empty(&i.license_issuing_region),
        license_issue_date: non_empty(&i.license_issue_date),
        license_expiry_date: non_empty(&i.license_expiry_date),
        tax_id: non_empty(&i.tax_id),
        emergency_contact_name: non_empty(&i.emergency_contact_name),
        emergency_contact_relationship: non_empty(&i.emergency_contact_relationship),
        emergency_contact_phone: non_empty(&i.emergency_contact_phone),
    })
}

/// `Some` only when the stored value is non-empty — the bridge's "unset".
fn non_empty(value: &str) -> Option<String> {
    if value.is_empty() {
        None
    } else {
        Some(value.to_string())
    }
}

/// Build the public `Record` view of a stored record.
fn record_from_plaintext(pt: &RecordPlaintext) -> Record {
    Record {
        uuid: pt.uuid.clone(),
        title: pt.title.clone(),
        username: pt
            .login
            .as_ref()
            .map(|l| l.username.clone())
            .unwrap_or_default(),
        password: pt
            .login
            .as_ref()
            .map(|l| l.password.clone())
            .unwrap_or_default(),
        url: pt.url.clone(),
        totp_secret: pt.login.as_ref().and_then(|l| l.totp.clone()),
        // Legacy "Captured from …" notes derive an androidapp:// URI into
        // `login.uris` only; surface those when the shared list is empty so
        // the editor and list views can still show them.
        uris: if pt.uris.is_empty() {
            pt.login
                .as_ref()
                .map(|l| from_stored_uris(&l.uris))
                .unwrap_or_default()
        } else {
            from_stored_uris(&pt.uris)
        },
        notes: pt.notes.clone(),
        tags: pt.tags.clone(),
        favorite: pt.favorite,
        archived: pt.archived,
        created_at: pt.created_at,
        updated_at: pt.updated_at,
        record_type: match pt.record_type {
            stored::RecordType::Card => RecordType::Card,
            stored::RecordType::Identity => RecordType::Identity,
            stored::RecordType::Login => RecordType::Login,
            stored::RecordType::Authenticator => RecordType::Authenticator,
            stored::RecordType::SecureNote => RecordType::SecureNote,
            stored::RecordType::SshKey => RecordType::SshKey,
            stored::RecordType::Wifi => RecordType::Wifi,
            stored::RecordType::Database => RecordType::Database,
            stored::RecordType::ApiCredential => RecordType::ApiCredential,
            stored::RecordType::Passkey => RecordType::Passkey,
        },
        login: from_stored_login(&pt.login),
        secure_note: from_stored_secure_note(&pt.secure_note),
        card: from_stored_card(&pt.card),
        identity: from_stored_identity(&pt.identity),
        ssh_key: from_stored_ssh_key(&pt.ssh_key),
        wifi: from_stored_wifi(&pt.wifi),
        database: from_stored_database(&pt.database),
        api_credential: from_stored_api_credential(&pt.api_credential),
        passkey: from_stored_passkey(&pt.passkey),
        custom_fields: from_stored_custom_fields(&pt.custom_fields),
        security_questions: from_stored_security_questions(&pt.security_questions),
        password_history: from_stored_password_history(&pt.password_history),
        linked_records: from_stored_linked_records(&pt.linked_records),
        folder_uuid: pt.folder_uuid.clone(),
        attachments: from_stored_attachments(&pt.attachments),
        trashed_at: pt.trashed_at,
    }
}

// ── Helpers ───────────────────────────────────────────────────────────────────

/// Global path of the active vault database, registered by the Flutter layer
/// once at startup via [`set_db_path`].
///
/// Locked-state queries (biometric enrolment state, re-verification policy,
/// biometric unlock) need the database path *before* any session exists. The
/// value is mutable (last write wins) so the test suite can exercise these
/// paths against per-test databases; the Flutter layer sets it once.
static VAULT_DB_PATH: Mutex<Option<PathBuf>> = Mutex::new(None);

/// Test-only serialization lock so the suite's `set_db_path` writer and the
/// locked-state readers never interleave across threads.
#[cfg(test)]
pub(crate) static TEST_LOCK: Mutex<()> = Mutex::new(());

/// Register (or update) the vault database path.
pub fn set_db_path(path: String) {
    if let Ok(mut guard) = VAULT_DB_PATH.lock() {
        *guard = Some(PathBuf::from(path));
    }
}

/// The currently registered vault database path.
fn db_path() -> Result<PathBuf, NexxError> {
    let guard = VAULT_DB_PATH.lock().map_err(|_| NexxError::VaultNotFound)?;
    guard.clone().ok_or(NexxError::VaultNotFound)
}

fn vault_db_path(db_path: &str) -> String {
    db_path.to_string()
}

fn now_unix() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// Build the stable AAD bytes for key slot `slot_idx` (see
/// [`crate::vault::header::header_aad_for_slot`]). Kept as a thin local wrapper
/// so call sites read naturally.
fn slot_aad(header: &VaultHeader, slot_idx: usize) -> Vec<u8> {
    header_aad_for_slot(header, slot_idx)
}

/// True when `header` uses the v2 on-disk format.
fn header_is_v2(header: &VaultHeader) -> bool {
    header.format_version == FORMAT_VERSION_V2
}

// ── Unlock-attempt throttling ────────────────────────────────────────────────
//
// Every code path that verifies the master password funnels through
// [`verify_master_password_throttled`]. A second entry point that skipped the
// accounting would silently make the throttle bypassable, so none exists:
// `unlock_vault`, `verify_master_password`, `change_master_password`,
// `enroll_biometric_slot` and `migrate_vault_to_v2` all call it.

/// The effective unlock policy for an already-open vault connection.
fn unlock_policy_for(conn: &rusqlite::Connection) -> Result<throttle::UnlockPolicy, NexxError> {
    Ok(database::load_app_meta(conn)?.unlock_policy())
}

/// Refuse the attempt outright while a backoff window is open.
///
/// Runs *before* any Argon2id work. A throttled caller must not be able to make
/// the app spend 64 MiB and a full KDF round per request, which would turn the
/// throttle into a denial-of-service amplifier instead of a defence.
fn enforce_unlock_throttle(conn: &rusqlite::Connection) -> Result<(), NexxError> {
    let meta = database::load_app_meta(conn)?;
    let retry_after_secs = meta
        .unlock_policy()
        .retry_after_secs(now_unix(), meta.unlock_locked_until);
    if retry_after_secs > 0 {
        return Err(NexxError::UnlockThrottled { retry_after_secs });
    }
    Ok(())
}

/// Widen the backoff window after a failed master-password verification.
///
/// The clock is read *here*, when the failure is finalised, rather than reusing
/// a timestamp sampled before the Argon2id derivation. Otherwise the window
/// would start one KDF-duration early and every configured delay would be
/// silently shortened by roughly a second (more on a slow device).
///
/// A failure to persist this is reported rather than swallowed: swallowing it
/// would leave the throttle switched off exactly when the app is under stress.
fn record_unlock_failure(conn: &rusqlite::Connection) -> Result<(), NexxError> {
    let mut meta = database::load_app_meta(conn)?;
    let failures = meta.unlock_fail_count.max(0) as u32 + 1;
    meta.unlock_fail_count = i64::from(failures);
    meta.unlock_locked_until = meta.unlock_policy().locked_until(now_unix(), failures);
    database::save_app_meta(conn, &meta)
}

/// Verify `password` against `header`'s master-password slot, throttled.
///
/// On success the failure counter is cleared and the unwrapped DEK returned. On
/// a wrong password the backoff window widens and the caller sees
/// [`NexxError::InvalidMasterPassword`] — indistinguishable, as everywhere else
/// in this codebase, from an AEAD failure.
fn verify_master_password_throttled(
    conn: &rusqlite::Connection,
    password: &[u8],
    header: &VaultHeader,
) -> Result<Zeroizing<[u8; 32]>, NexxError> {
    enforce_unlock_throttle(conn)?;

    let kek: Zeroizing<[u8; 32]> = derive_kek(password, header)?;
    let slot_idx = header
        .slots
        .iter()
        .position(|s| s.slot_type == SLOT_TYPE_MASTER_PASSWORD)
        .ok_or(NexxError::InvalidMasterPassword)?;
    let aad = slot_aad(header, slot_idx);

    match unwrap_dek(&kek, &header.slots[slot_idx], &aad) {
        Ok(dek) => {
            let mut meta = database::load_app_meta(conn)?;
            meta.clear_unlock_failures();
            database::save_app_meta(conn, &meta)?;
            Ok(dek)
        }
        Err(_) => {
            record_unlock_failure(conn)?;
            Err(NexxError::InvalidMasterPassword)
        }
    }
}

/// Number of milliseconds the OS has been booted, or 0 when unavailable.
///
/// On Linux/Android this is read from the `btime` line of `/proc/stat` (kernel
/// boot time in Unix seconds, as reported since Linux 2.6). On other platforms
/// (e.g. macOS where the test suite runs) 0 is returned, meaning "no reboot
/// constraint can be enforced".
fn boot_time_ms() -> i64 {
    let btime = std::fs::read_to_string("/proc/stat").ok().and_then(|stat| {
        stat.lines()
            .find(|l| l.starts_with("btime"))
            .and_then(|l| l.split_whitespace().nth(1))
            .and_then(|v| v.parse::<i64>().ok())
    });
    btime.map(|secs| secs.saturating_mul(1000)).unwrap_or(0)
}

/// The raw 32-byte biometric secret as a zeroizing wrapper.
#[derive(Debug)]
struct BiometricSecret(Zeroizing<[u8; 32]>);

impl BiometricSecret {
    /// Generate a fresh biometric secret from `OsRng`.
    fn generate() -> Self {
        let mut secret = Zeroizing::new([0u8; 32]);
        OsRng.fill_bytes(secret.as_mut());
        BiometricSecret(secret)
    }

    fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
}

impl zeroize::ZeroizeOnDrop for BiometricSecret {}

// ── Vault lifecycle ───────────────────────────────────────────────────────────

/// Returns true if a valid vault (with a saved header) exists at `db_path`.
///
/// The check verifies both that the file exists AND that it contains a
/// vault header in `vault_meta`.  This prevents a stale or empty SQLite
/// file (e.g. created as a side-effect of opening the DB) from being
/// mistaken for a real vault.
pub fn vault_exists(db_path: String) -> bool {
    if !std::path::Path::new(&db_path).exists() {
        return false;
    }
    match database::open_db(&db_path) {
        Ok(conn) => database::load_header(&conn).is_ok(),
        Err(_) => false,
    }
}

/// Create a new vault at `db_path` protected by `master_password`.
///
/// The caller MUST zero `master_password` after this call returns.
///
/// AAD design: The AAD for the key slot wrapping is the serialised header
/// with the slot's nonce and wrapped_dek fields zeroed out. This binds the
/// DEK to the KDF parameters and salt (defeating parameter-downgrade attacks)
/// while remaining computable at unlock time before the DEK is known.
pub fn create_vault(db_path: String, master_password: Vec<u8>) -> Result<(), NexxError> {
    let master_password = Zeroizing::new(master_password);
    // Use vault_exists (header check) instead of Path::exists so that an
    // orphaned empty SQLite file left by a side-effect does not block vault
    // creation.
    if vault_exists(db_path.clone()) {
        return Err(NexxError::VaultAlreadyExists);
    }

    // Generate random KDF salt and nonce.
    let mut kdf_salt = [0u8; 16];
    OsRng.fill_bytes(&mut kdf_salt);
    let mut nonce = [0u8; 24];
    OsRng.fill_bytes(&mut nonce);

    // Build a v2 header with a zero-content placeholder master slot.
    let placeholder_slot = crate::vault::header::KeySlot {
        slot_id: 1,
        slot_type: SLOT_TYPE_MASTER_PASSWORD,
        nonce,                  // final nonce (already generated)
        wrapped_dek: [0u8; 48], // zeroed — filled in after wrap
    };
    let mut header = VaultHeader {
        format_version: FORMAT_VERSION_V2,
        profile: CRYPTO_PROFILE_ARGON2ID_V1,
        kdf_id: KDF_ID_ARGON2ID,
        kdf_memory_kib: DEFAULT_KDF_MEMORY_KIB,
        kdf_iterations: DEFAULT_KDF_ITERATIONS,
        kdf_parallelism: DEFAULT_KDF_PARALLELISM,
        kdf_salt,
        aead_id: AEAD_ID_XCHACHA20_POLY1305,
        slots: vec![placeholder_slot],
    };

    // v2 slot AAD = stable header config prefix + slot index.
    let aad_bytes = slot_aad(&header, 0);

    // Derive KEK from master password.
    let kek: Zeroizing<[u8; 32]> = derive_kek(&master_password, &header)?;

    // Generate fresh DEK.
    let dek: Zeroizing<[u8; 32]> = generate_dek();

    // Wrap the DEK using the pre-generated nonce and stable AAD.
    let wrapped_ct = wrap_dek_with_nonce(&kek, &dek, &aad_bytes, nonce)?;

    // Patch the slot's wrapped_dek with the real ciphertext.
    header.slots[0].wrapped_dek = wrapped_ct;

    let header_bytes = header.to_bytes(); // now has real wrapped_dek

    // Open as a v2 database, save the header and an empty padded manifest.
    let conn = database::open_db_v2(&vault_db_path(&db_path))?;
    database::save_header(&conn, &header_bytes)?;

    let manifest = ManifestV2::new();
    let (m_nonce, m_ct) = encrypt_manifest_v2(&dek, &header_bytes, &manifest)?;
    database::save_manifest_v2(&conn, &m_nonce, &m_ct)?;

    // Initialise the single app_meta row (defaults: 14-day re-verify interval).
    database::ensure_app_meta(&conn)?;

    Ok(())
}

/// Unlock the vault at `db_path` with `master_password`.
///
/// On success, the DEK is stored in `VAULT_STATE` and the master-password
/// unlock timestamp is recorded for the re-verification policy. The caller
/// MUST zero `master_password` after this call returns.
/// Unlock the vault at `db_path` with `master_password`.
///
/// On success, the DEK is stored in `VAULT_STATE` and the master-password
/// unlock timestamp is recorded for the re-verification policy. The caller
/// MUST zero `master_password` after this call returns.
///
/// Throttled: while a backoff window is open this returns
/// [`NexxError::UnlockThrottled`] *without* deriving a key, and a wrong
/// password widens that window. See `crate::vault::throttle`.
pub fn unlock_vault(db_path: String, master_password: Vec<u8>) -> Result<(), NexxError> {
    let master_password = Zeroizing::new(master_password);
    let conn = database::open_db(&vault_db_path(&db_path))?;
    let now = now_unix();

    let header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&header_bytes)?;
    verify_schema_consistency(&conn, &header)?;

    let dek = verify_master_password_throttled(&conn, &master_password, &header)?;

    // Decrypt and verify the manifest + records for this format.
    let v2_envelopes = verify_vault_integrity(&conn, &header, &header_bytes, &dek)?;

    // Record the master-password unlock time (re-verification policy). The
    // failure counter was already cleared by the verification above.
    let mut meta = database::load_app_meta(&conn)?;
    meta.last_master_unlock_at = now;
    database::save_app_meta(&conn, &meta)?;

    if !header_is_v2(&header) {
        drop(conn);
        if let Err(error) = migrate_vault_to_v2(db_path.clone(), master_password.to_vec()) {
            debug_eprintln!("[vault] deferred v1-to-v2 migration after unlock: {error}");
        }
    }

    // Store session.
    state::set_session(VaultSession::new(
        dek,
        std::path::PathBuf::from(&db_path),
        SessionOrigin::MasterPassword,
    ));

    // Housekeeping: a record trashed more than 30 days ago is purged the next
    // time the vault is opened. Best-effort — a purge failure must never turn
    // a successful unlock into an error.
    let _ = purge_expired_trash_with_envelopes(v2_envelopes.as_deref());
    warm_caches_after_unlock();

    Ok(())
}

/// Migrate a v1 vault to the v2 format (`docs/vault-format.md` §8.7).
///
/// Requires the master password. Reads and decrypts every v1 record under the
/// v1 AAD, then rewrites the header, records, and manifest in v2 form inside a
/// single transaction. A pre-migration backup is taken with `VACUUM INTO` next
/// to the vault and removed only on success; a failed migration rolls back,
/// leaving the original v1 vault intact, and leaves the backup in place.
///
/// A `VACUUM` after commit rewrites the database file so the freed v1 pages
/// (which held the old ciphertexts and header) are not left recoverable.
///
/// Biometric slot 2, if present, is **dropped**: re-wrapping it requires the
/// Keystore-sealed secret S, which never enters Rust. The user must re-enrol.
///
/// This is idempotent: calling it on an already-v2 vault is a no-op.
pub fn migrate_vault_to_v2(db_path: String, master_password: Vec<u8>) -> Result<(), NexxError> {
    let master_password = Zeroizing::new(master_password);
    let path = vault_db_path(&db_path);
    let mut conn = database::open_db(&path)?;

    let header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&header_bytes)?;
    if header_is_v2(&header) {
        return Ok(()); // Already migrated.
    }
    verify_schema_consistency(&conn, &header)?;

    // Verify the master password and unwrap the DEK under the v1 AAD.
    // Throttled like every other master-password verification path.
    let slot0_idx = header
        .slots
        .iter()
        .position(|s| s.slot_type == SLOT_TYPE_MASTER_PASSWORD)
        .ok_or(NexxError::InvalidMasterPassword)?;
    let dek = verify_master_password_throttled(&conn, &master_password, &header)?;

    // Decrypt and integrity-verify the v1 manifest and every record.
    let (_, m_nonce_bytes, m_ct) = database::load_manifest(&conn)?;
    let m_nonce: [u8; 24] = m_nonce_bytes
        .try_into()
        .map_err(|_| NexxError::CryptoError("Manifest nonce size".into()))?;
    let manifest_v1 = decrypt_manifest(&dek, &header_bytes, &m_nonce, &m_ct)?;
    let raw_v1 = database::load_all_records(&conn)?;
    verify_manifest(&manifest_v1, &raw_v1)?;

    let mut plaintexts = Vec::with_capacity(raw_v1.len());
    for raw in &raw_v1 {
        let nonce: [u8; 24] = raw
            .nonce
            .as_slice()
            .try_into()
            .map_err(|_| NexxError::CryptoError("Record nonce size".into()))?;
        let pt = decrypt_record(
            &dek,
            &header_bytes,
            &raw.uuid,
            raw.record_version as u32,
            &nonce,
            &raw.ciphertext,
        )?;
        plaintexts.push(pt);
    }

    // Build the v2 header with a single master slot, re-wrapped under the v2
    // AAD. Biometric and any other slots are intentionally not carried over.
    let mut master_slot = header.slots[slot0_idx].clone();
    master_slot.slot_id = 1;
    let mut new_header = VaultHeader::new_v2(
        header.kdf_id,
        header.kdf_memory_kib,
        header.kdf_iterations,
        header.kdf_parallelism,
        header.kdf_salt,
        header.aead_id,
        vec![master_slot],
    )?;

    let mut new_nonce = [0u8; 24];
    generate_nonce_into(&mut new_nonce);
    new_header.slots[0].nonce = new_nonce;
    let new_aad = slot_aad(&new_header, 0);

    let new_kek: Zeroizing<[u8; 32]> = derive_kek(&master_password, &new_header)?;
    let new_wrapped = wrap_dek_with_nonce(&new_kek, &dek, &new_aad, new_nonce)?;
    new_header.slots[0].wrapped_dek = new_wrapped;
    let new_header_bytes = new_header.to_bytes();
    // new_kek zeroized on drop.

    // Consistent pre-migration snapshot (must run outside a transaction).
    let backup_path = format!("{}.v1.bak", path);
    let _ = std::fs::remove_file(&backup_path);
    database::backup_to(&conn, &backup_path)?;

    // Rewrite everything in a single transaction.
    let tx = conn.transaction()?;
    database::drop_format_tables(&tx)?;
    database::create_v2_schema(&tx)?;
    database::set_schema_version(&tx, database::SCHEMA_VERSION_V2)?;
    database::save_header(&tx, &new_header_bytes)?;

    let mut manifest_v2 = ManifestV2::new();
    manifest_v2.manifest_version = manifest_v1.manifest_version;
    for pt in &plaintexts {
        let rid = database::insert_envelope(&tx, &[])?;
        let envelope = encrypt_record_v2(&dek, &new_header_bytes, rid as u64, pt)?;
        database::update_envelope(&tx, rid, &envelope)?;
        manifest_v2.entries.push(ManifestEntryV2 {
            rid: rid as u64,
            envelope_hash: blake3::hash(&envelope).to_hex().to_string(),
            attachments: Vec::new(),
        });
    }

    let (new_m_nonce, new_m_ct) = encrypt_manifest_v2(&dek, &new_header_bytes, &manifest_v2)?;
    database::save_manifest_v2(&tx, &new_m_nonce, &new_m_ct)?;

    // Biometric slot was dropped; its Keystore blob is now stale.
    database::clear_biometric_meta(&tx)?;
    tx.commit()?;

    // Rewrite the file to scrub freed v1 pages, then drop the backup.
    database::vacuum(&conn)?;
    let _ = std::fs::remove_file(&backup_path);

    Ok(())
}

/// Lock the vault: zeroize the DEK and clear the session.
pub fn lock_vault() -> Result<(), NexxError> {
    state::clear_session();
    Ok(())
}

/// Returns true if the vault is currently unlocked.
pub fn is_unlocked() -> bool {
    state::is_unlocked()
}

// ── Record CRUD ───────────────────────────────────────────────────────────────

fn record_type_name(rt: stored::RecordType) -> &'static str {
    match rt {
        stored::RecordType::Card => "card",
        stored::RecordType::Identity => "identity",
        stored::RecordType::Login => "login",
        stored::RecordType::Authenticator => "authenticator",
        stored::RecordType::SecureNote => "secure_note",
        stored::RecordType::SshKey => "ssh_key",
        stored::RecordType::Wifi => "wifi",
        stored::RecordType::Database => "database",
        stored::RecordType::ApiCredential => "api_credential",
        stored::RecordType::Passkey => "passkey",
    }
}

/// Backward-compatible tag projection for older generated bridge code.
pub fn is_favorite(tags: &[String]) -> bool {
    tags.iter().any(|tag| tag == "fav")
}

/// The decrypted list of every record, for a view that does not need secrets.
///
/// Two record types project a different value into `RecordListItem::username`
/// so the list never renders a blank subtitle, because this is a view model:
/// the stored record is untouched, and a caller that wants the real field
/// reads [`get_record`].
///
///  - **Identity** keeps its email in `identity.email` rather than in
///    `username` (see [`crate::vault::records::IdentityData`]); the email —
///    or the name, when there is no email — stands in here.
///  - **Authenticator** has no username at all; its `otpauth://` label
///    ("Issuer (account)") is projected instead.
fn project_record_list_item(pt: &stored::RecordPlaintext) -> RecordListItem {
    let is_identity = pt.record_type == stored::RecordType::Identity;
    let is_authenticator = pt.record_type == stored::RecordType::Authenticator;
    let is_passkey = pt.record_type == stored::RecordType::Passkey;
    let subtitle = if is_identity {
        pt.identity
            .as_ref()
            .map(|i| {
                if i.email.is_empty() {
                    i.full_name.clone()
                } else {
                    i.email.clone()
                }
            })
            .unwrap_or_default()
    } else if is_authenticator {
        authenticator_subtitle(pt.login.as_ref().and_then(|l| l.totp.as_deref()))
    } else if is_passkey {
        pt.passkey
            .as_ref()
            .map(|p| {
                p.user_name
                    .clone()
                    .filter(|n| !n.is_empty())
                    .unwrap_or_else(|| p.rp_id.clone())
            })
            .unwrap_or_default()
    } else {
        pt.login
            .as_ref()
            .map(|l| l.username.clone())
            .unwrap_or_default()
    };
    RecordListItem {
        uuid: pt.uuid.clone(),
        title: pt.title.clone(),
        username: subtitle,
        updated_at: pt.updated_at,
        record_type: record_type_name(pt.record_type).to_string(),
        card_brand: pt.card.as_ref().and_then(|c| c.brand.clone()),
        has_totp: pt
            .login
            .as_ref()
            .and_then(|l| l.totp.as_deref())
            .is_some_and(|k| !k.is_empty()),
        favorite: pt.favorite,
        archived: pt.archived,
        primary_uri: pt.login.as_ref().and_then(|l| primary_uri(&l.uris)),
        tags: {
            let mut tags = pt.tags.clone();
            if pt.passkey.is_some() && !tags.iter().any(|t| t == "passkey") {
                tags.push("passkey".to_string());
            }
            tags
        },
        notes: pt.notes.clone(),
        folder_uuid: pt.folder_uuid.clone(),
        attachment_count: pt.attachments.len() as i32,
        trashed_at: pt.trashed_at,
    }
}

fn project_autofill_item(pt: &stored::RecordPlaintext) -> state::AutofillProjection {
    state::AutofillProjection {
        uuid: pt.uuid.clone(),
        title: pt.title.clone(),
        record_type: pt.record_type,
        uris: pt.uris.clone(),
        url: pt.url.clone(),
        notes: pt.notes.clone(),
        username: pt
            .login
            .as_ref()
            .map(|l| l.username.clone())
            .unwrap_or_default(),
        card_brand: pt.card.as_ref().and_then(|c| c.brand.clone()),
        favorite: pt.favorite,
    }
}

fn warm_session_caches(session: &state::VaultSession, stored: &[StoredRecord]) {
    if let Ok(mut index) = session.record_index.lock() {
        index.clear();
        for item in stored {
            if let Some(rid) = item.rid {
                index.insert(item.plaintext.uuid.clone(), rid);
            }
        }
    }

    let active_records: Vec<&StoredRecord> = stored
        .iter()
        .filter(|s| s.plaintext.trashed_at.is_none())
        .collect();

    let items: Vec<RecordListItem> = active_records
        .iter()
        .map(|s| project_record_list_item(&s.plaintext))
        .collect();

    let mut trash_items: Vec<RecordListItem> = stored
        .iter()
        .filter(|s| s.plaintext.trashed_at.is_some())
        .map(|s| project_record_list_item(&s.plaintext))
        .collect();
    trash_items.sort_by_key(|a| std::cmp::Reverse(a.trashed_at));

    let autofill_proj: Vec<state::AutofillProjection> = active_records
        .iter()
        .map(|s| project_autofill_item(&s.plaintext))
        .collect();

    let expiry_proj: Vec<state::ExpiryCandidate> = active_records
        .iter()
        .flat_map(|s| record_expiry_candidates(&s.plaintext))
        .collect();

    let health = compute_password_health(stored);
    let passkeys = stored
        .iter()
        .filter_map(|record| {
            record
                .plaintext
                .passkey
                .as_ref()
                .map(|passkey| state::PasskeyProjection {
                    record_uuid: record.plaintext.uuid.clone(),
                    credential_id: crate::vault::importers::normalize_b64_to_b64u(
                        &passkey.credential_id,
                    ),
                    rp_id: passkey.rp_id.clone(),
                    rp_name: passkey.rp_name.clone(),
                    user_name: passkey.user_name.clone(),
                    user_display_name: passkey.user_display_name.clone(),
                    title: record.plaintext.title.clone(),
                    is_trashed: record.plaintext.trashed_at.is_some(),
                })
        })
        .collect();

    if let Ok(mut guard) = session.list_cache.lock() {
        *guard = Some(items);
    }
    if let Ok(mut guard) = session.trash_cache.lock() {
        *guard = Some(trash_items);
    }
    if let Ok(mut guard) = session.autofill_cache.lock() {
        *guard = Some(autofill_proj);
    }
    if let Ok(mut guard) = session.expiry_cache.lock() {
        *guard = Some(expiry_proj);
    }
    if let Ok(mut guard) = session.health_cache.lock() {
        *guard = Some(health);
    }
    if let Ok(mut guard) = session.passkey_cache.lock() {
        *guard = Some(passkeys);
    }
}

/// Keep the session's projections current after one record changed, instead
/// of dropping them all: a cold cache makes the next list, trash count or
/// autofill query decrypt the whole vault, which is what made the Recently
/// Deleted card and screen lag behind a delete. `record` is the record as now
/// stored, or `None` when it is gone. If any projection is cold they are all
/// dropped (the next read warms them together); the health audit, which
/// compares records with each other, is recomputed on its next read.
fn apply_record_change(
    session: &state::VaultSession,
    uuid: &str,
    record: Option<&RecordPlaintext>,
) {
    let warm = session
        .list_cache
        .lock()
        .map(|g| g.is_some())
        .unwrap_or(false)
        && session
            .trash_cache
            .lock()
            .map(|g| g.is_some())
            .unwrap_or(false)
        && session
            .autofill_cache
            .lock()
            .map(|g| g.is_some())
            .unwrap_or(false)
        && session
            .expiry_cache
            .lock()
            .map(|g| g.is_some())
            .unwrap_or(false);
    if !warm {
        session.invalidate_projection_cache();
        return;
    }
    let live = record.filter(|pt| pt.trashed_at.is_none());
    let trashed = record.filter(|pt| pt.trashed_at.is_some());

    fn upsert<T>(items: &mut Vec<T>, same: impl Fn(&T) -> bool, next: Option<T>) {
        match (items.iter().position(same), next) {
            (Some(i), Some(item)) => items[i] = item,
            (Some(i), None) => {
                items.remove(i);
            }
            (None, Some(item)) => items.push(item),
            (None, None) => {}
        }
    }

    if let Ok(mut guard) = session.list_cache.lock() {
        if let Some(items) = guard.as_mut() {
            upsert(
                items,
                |i| i.uuid == uuid,
                live.map(project_record_list_item),
            );
        }
    }
    if let Ok(mut guard) = session.trash_cache.lock() {
        if let Some(items) = guard.as_mut() {
            // A record trashed just now goes first: `trashed_at` has whole
            // seconds, and the stable sort keeps it ahead of anything
            // trashed in the same second.
            match (items.iter().position(|i| i.uuid == uuid), trashed) {
                (Some(i), Some(pt)) => items[i] = project_record_list_item(pt),
                (Some(i), None) => {
                    items.remove(i);
                }
                (None, Some(pt)) => items.insert(0, project_record_list_item(pt)),
                (None, None) => {}
            }
            items.sort_by_key(|a| std::cmp::Reverse(a.trashed_at));
        }
    }
    if let Ok(mut guard) = session.autofill_cache.lock() {
        if let Some(items) = guard.as_mut() {
            upsert(items, |i| i.uuid == uuid, live.map(project_autofill_item));
        }
    }
    if let Ok(mut guard) = session.expiry_cache.lock() {
        if let Some(items) = guard.as_mut() {
            items.retain(|c| c.uuid != uuid);
            if let Some(pt) = live {
                items.extend(record_expiry_candidates(pt));
            }
        }
    }
    if let Ok(mut guard) = session.health_cache.lock() {
        *guard = None;
    }
}

fn update_passkey_cache_for_record(
    session: &state::VaultSession,
    record_uuid: &str,
    record: Option<&RecordPlaintext>,
) {
    let Ok(mut cache) = session.passkey_cache.lock() else {
        return;
    };
    let Some(passkeys) = cache.as_mut() else {
        return;
    };
    passkeys.retain(|passkey| passkey.record_uuid != record_uuid);
    if let Some((record, passkey)) =
        record.and_then(|record| record.passkey.as_ref().map(|passkey| (record, passkey)))
    {
        passkeys.push(state::PasskeyProjection {
            record_uuid: record.uuid.clone(),
            credential_id: crate::vault::importers::normalize_b64_to_b64u(&passkey.credential_id),
            rp_id: passkey.rp_id.clone(),
            rp_name: passkey.rp_name.clone(),
            user_name: passkey.user_name.clone(),
            user_display_name: passkey.user_display_name.clone(),
            title: record.title.clone(),
            is_trashed: record.trashed_at.is_some(),
        });
    }
}

/// Build the session caches now, if unlock's housekeeping left them cold.
///
/// Unlock ends with `purge_expired_trash()`, which warms the caches only when
/// there was nothing to purge — when it did purge, it invalidates them
/// instead.  Leaving them cold makes the *first* autofill query decrypt every
/// record in the vault, and on a large vault that lands inside the autofill
/// framework's fill budget: the suggestions arrive late or not at all, and the
/// user has to refocus the field (or focus another one and come back) before
/// anything shows.  Warming here moves that cost to the unlock screen, where
/// the user is already waiting.
fn warm_caches_after_unlock() {
    let _ = state::with_session(|session| {
        let cold = session
            .autofill_cache
            .lock()
            .map(|guard| guard.is_none())
            .unwrap_or(true);
        if !cold {
            return Ok(());
        }
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
        warm_session_caches(session, &stored);
        Ok(())
    });
}

pub fn list_records() -> Result<Vec<RecordListItem>, NexxError> {
    state::with_session(|session| {
        if let Ok(guard) = session.list_cache.lock() {
            if let Some(cached) = &*guard {
                return Ok(cached.clone());
            }
        }

        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
        warm_session_caches(session, &stored);

        if let Ok(guard) = session.list_cache.lock() {
            if let Some(cached) = &*guard {
                return Ok(cached.clone());
            }
        }

        let items: Vec<RecordListItem> = stored
            .into_iter()
            .filter(|s| s.plaintext.trashed_at.is_none())
            .map(|s| project_record_list_item(&s.plaintext))
            .collect();
        Ok(items)
    })
}

/// The list subtitle for an authenticator record: `Issuer (account)` from
/// the stored `otpauth://` label, falling back to whichever half exists and
/// finally to a generic word — a bare base32 key carries no label at all.
fn authenticator_subtitle(totp_secret: Option<&str>) -> String {
    let parsed = totp_secret.and_then(|stored| crate::vault::totp::parse_stored(stored).ok());
    match parsed {
        Some(setup) => match (setup.issuer.is_empty(), setup.account.is_empty()) {
            (false, false) => format!("{} ({})", setup.issuer, setup.account),
            (false, true) => setup.issuer,
            (true, false) => setup.account,
            (true, true) => "Authenticator".to_string(),
        },
        None => "Authenticator".to_string(),
    }
}

fn load_plaintext_by_uuid(
    conn: &rusqlite::Connection,
    header: &VaultHeader,
    header_bytes: &[u8],
    session: &state::VaultSession,
    uuid: &str,
) -> Result<RecordPlaintext, NexxError> {
    let cached_rid = session
        .record_index
        .lock()
        .ok()
        .and_then(|index| index.get(uuid).copied());
    if let Some(rid) = cached_rid {
        let raw = database::load_envelope(conn, rid)?;
        let pt = decrypt_record_v2(&session.dek, header_bytes, rid as u64, &raw.envelope)?;
        if pt.uuid != uuid {
            return Err(NexxError::CryptoError(
                "Record index does not match the encrypted record".into(),
            ));
        }
        return Ok(pt);
    }

    let stored = load_all_decrypted(conn, header, header_bytes, &session.dek)?;
    let mut target = None;
    if let Ok(mut index) = session.record_index.lock() {
        index.clear();
        for item in stored {
            if let Some(rid) = item.rid {
                index.insert(item.plaintext.uuid.clone(), rid);
            }
            if item.plaintext.uuid == uuid {
                target = Some(item.plaintext);
            }
        }
    } else {
        for item in stored {
            if item.plaintext.uuid == uuid {
                target = Some(item.plaintext);
                break;
            }
        }
    }
    target.ok_or(NexxError::RecordNotFound)
}

fn load_record_by_uuid(
    conn: &rusqlite::Connection,
    header: &VaultHeader,
    header_bytes: &[u8],
    session: &state::VaultSession,
    uuid: &str,
) -> Result<StoredRecord, NexxError> {
    if header_is_v2(header) {
        let (rid, plaintext) = load_record_v2_with_rid(conn, header, header_bytes, session, uuid)?;
        return Ok(StoredRecord {
            rid: Some(rid),
            plaintext,
        });
    }
    load_all_decrypted(conn, header, header_bytes, &session.dek)?
        .into_iter()
        .find(|record| record.plaintext.uuid == uuid)
        .ok_or(NexxError::RecordNotFound)
}

fn load_passkey_projections(
    conn: &rusqlite::Connection,
    header: &VaultHeader,
    header_bytes: &[u8],
    session: &state::VaultSession,
) -> Result<Vec<state::PasskeyProjection>, NexxError> {
    if let Ok(cache) = session.passkey_cache.lock() {
        if let Some(passkeys) = &*cache {
            return Ok(passkeys.clone());
        }
    }
    let stored = load_all_decrypted(conn, header, header_bytes, &session.dek)?;
    warm_session_caches(session, &stored);
    session
        .passkey_cache
        .lock()
        .map_err(|_| NexxError::StorageError("Passkey cache is unavailable".into()))?
        .clone()
        .ok_or_else(|| NexxError::StorageError("Passkey cache was not initialized".into()))
}

/// Get a full record by UUID.
pub fn get_record(uuid: String) -> Result<Record, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let pt = load_plaintext_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;
        validate_record_payload(&pt)?;
        Ok(record_from_plaintext(&pt))
    })
}

/// Add a new record and return its generated UUID.
pub fn add_record(record: NewRecord) -> Result<String, NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;

        let uuid = uuid::Uuid::new_v4().to_string();
        let now = now_unix();
        let record_version: u32 = 1;

        let pt = RecordPlaintext {
            schema_version: stored::RECORD_SCHEMA_VERSION,
            uuid: uuid.clone(),
            title: record.title.clone(),
            notes: record.notes.clone(),
            url: record.url.clone(),
            tags: record.tags.clone(),
            favorite: record.favorite || record.tags.iter().any(|tag| tag == FAVORITE_TAG),
            archived: record.archived,
            created_at: now,
            updated_at: now,
            record_type: stored_record_type(record.record_type),
            login: to_stored_login(&effective_login(&record)),
            uris: to_stored_uris(&record.uris),
            secure_note: to_stored_secure_note(&record.secure_note),
            card: to_stored_card(&record.card),
            identity: to_stored_identity(&record.identity),
            ssh_key: to_stored_ssh_key(&record.ssh_key),
            wifi: to_stored_wifi(&record.wifi),
            database: to_stored_database(&record.database),
            api_credential: to_stored_api_credential(&record.api_credential),
            passkey: to_stored_passkey(&record.passkey),
            custom_fields: to_stored_custom_fields(&record.custom_fields),
            security_questions: to_stored_security_questions(&record.security_questions),
            password_history: to_stored_password_history(&record.password_history),
            linked_records: to_stored_linked_records(&record.linked_records),
            folder_uuid: record.folder_uuid.clone(),
            attachments: Vec::new(),
            trashed_at: None,
        };
        validate_record_payload(&pt)?;

        if let Some(folder_uuid) = record.folder_uuid.as_deref() {
            let folders = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
            if !folders.iter().any(|(_, f)| f.uuid == folder_uuid) {
                return Err(NexxError::FolderNotFound);
            }
        }

        if header_is_v2(&header) {
            let tx = conn.transaction()?;
            let rid = database::insert_envelope(&tx, &[])?;
            rewrite_record_v2(&tx, &session.dek, &header_bytes, rid, &pt)?;
            tx.commit()?;
            if let Ok(mut index) = session.record_index.lock() {
                index.insert(uuid.clone(), rid);
            }
            update_passkey_cache_for_record(session, &uuid, Some(&pt));
            apply_record_change(session, &uuid, Some(&pt));
            return Ok(uuid);
        }

        let (nonce, ciphertext, ct_hash) =
            encrypt_record(&session.dek, &header_bytes, &pt, record_version)?;

        let raw = RawRecord {
            uuid: uuid.clone(),
            nonce: nonce.to_vec(),
            ciphertext: ciphertext.clone(),
            record_version: record_version as i64,
            updated_at: now,
        };
        database::upsert_record(&conn, &raw)?;

        update_manifest_after_write(&conn, &session.dek, &header_bytes, |manifest| {
            manifest.entries.retain(|e| e.uuid != uuid);
            manifest.entries.push(ManifestEntry {
                uuid: uuid.clone(),
                record_version,
                ciphertext_hash: ct_hash.to_hex().to_string(),
            });
        })?;

        session.invalidate_cache();
        Ok(uuid)
    })
}

/// Update an existing record.
pub fn update_record(record: Record) -> Result<(), NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;

        let existing = load_record_by_uuid(&conn, &header, &header_bytes, session, &record.uuid)?;
        let v2_rid = existing.rid;

        let now = now_unix();
        let pt = RecordPlaintext {
            schema_version: stored::RECORD_SCHEMA_VERSION,
            uuid: record.uuid.clone(),
            title: record.title.clone(),
            notes: record.notes.clone(),
            url: record.url.clone(),
            tags: record.tags.clone(),
            favorite: record.favorite || record.tags.iter().any(|tag| tag == FAVORITE_TAG),
            archived: record.archived,
            created_at: record.created_at,
            updated_at: now,
            record_type: stored_record_type(record.record_type),
            login: to_stored_login(&effective_login_from_record(&record)),
            uris: to_stored_uris(&record.uris),
            secure_note: to_stored_secure_note(&record.secure_note),
            card: to_stored_card(&record.card),
            identity: to_stored_identity(&record.identity),
            ssh_key: to_stored_ssh_key(&record.ssh_key),
            wifi: to_stored_wifi(&record.wifi),
            database: to_stored_database(&record.database),
            api_credential: to_stored_api_credential(&record.api_credential),
            passkey: to_stored_passkey(&record.passkey).map(|mut pk| {
                pk.keep_prf_secrets_from(existing.plaintext.passkey.as_ref());
                pk
            }),
            custom_fields: to_stored_custom_fields(&record.custom_fields),
            security_questions: to_stored_security_questions(&record.security_questions),
            password_history: to_stored_password_history(&record.password_history),
            linked_records: to_stored_linked_records(&record.linked_records),
            folder_uuid: record.folder_uuid.clone(),
            // Attachment refs ride with the record so an edit never orphans
            // or silently drops a file; bytes are managed by the attachment
            // APIs alone. Preserving existing.plaintext.attachments prevents
            // cross-record attachment collisions that corrupt the manifest.
            attachments: existing.plaintext.attachments.clone(),
            // Trash state is owned by trash/restore, not by the editor.
            trashed_at: existing.plaintext.trashed_at,
        };

        // Ensure caller did not attempt to inject foreign attachment IDs
        for incoming in &record.attachments {
            if incoming.aid > 0
                && !existing
                    .plaintext
                    .attachments
                    .iter()
                    .any(|a| a.aid == incoming.aid as u64)
            {
                return Err(NexxError::StorageError(
                    "Cannot assign attachments not owned by this record".into(),
                ));
            }
        }

        validate_record_payload(&pt)?;

        if let Some(folder_uuid) = record.folder_uuid.as_deref() {
            let folders = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
            if !folders.iter().any(|(_, f)| f.uuid == folder_uuid) {
                return Err(NexxError::FolderNotFound);
            }
        }

        persist_record_plaintext(
            &mut conn,
            &session.dek,
            &header,
            &header_bytes,
            v2_rid,
            &record.uuid,
            &pt,
        )?;
        update_passkey_cache_for_record(session, &record.uuid, Some(&pt));
        apply_record_change(session, &record.uuid, Some(&pt));
        Ok(())
    })
}

/// Replace a record's tags — and nothing else.
///
/// [`update_record`] writes *exactly* the [`Record`] it is handed: it does not
/// merge with the stored row, so a caller that rebuilds a record from scratch
/// to flip one tag and forgets a field silently destroys that field. Starring
/// used to do precisely that from the detail screen, wiping passkeys, custom
/// fields, security questions and password history (and, for the typed record
/// types, failing validation outright because the payload went missing too).
///
/// This entry point closes that hole **by construction**: the stored plaintext
/// is loaded, `tags` are replaced, `favorite` is re-derived from the reserved
/// `fav` tag, and every other field is carried over verbatim before the row is
/// written back through the same path a full edit takes. There is no `Record`
/// on this API to get wrong.
///
/// `favorite` is derived rather than preserved so the flag and the tag the UI
/// actually reads can never drift apart — unstarring clears both, which is what
/// keeps the autofill tie-break (sorted on `favorite`, not on tags) honest.
pub fn update_record_tags(uuid: String, tags: Vec<String>) -> Result<(), NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;

        let existing = load_record_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;
        let v2_rid = existing.rid;

        let now = now_unix();
        let mut pt = existing.plaintext;
        pt.tags = tags;
        pt.favorite = pt.tags.iter().any(|tag| tag == FAVORITE_TAG);
        // A tag change bumps recency exactly as a full edit does, so the star
        // keeps re-ordering the list the way it always has.
        pt.updated_at = now;
        validate_record_payload(&pt)?;

        persist_record_plaintext(
            &mut conn,
            &session.dek,
            &header,
            &header_bytes,
            v2_rid,
            &uuid,
            &pt,
        )?;
        update_passkey_cache_for_record(session, &uuid, Some(&pt));
        apply_record_change(session, &uuid, Some(&pt));
        Ok(())
    })
}

/// Write a fully-built record plaintext back under the header's format
/// version: a v2 envelope rewrite inside one transaction, or the v1
/// ciphertext upsert followed by its manifest update.
///
/// Shared by [`update_record`] (which rebuilds `pt` from a caller-supplied
/// [`Record`]) and [`update_record_tags`] (which mutates the stored plaintext
/// in place) so a narrow tag write and a full edit are indistinguishable once
/// they reach the database — including *when* the manifest learns about them.
///
/// The row's `updated_at` is taken from `pt` rather than passed in: the
/// record's own timestamp *is* the write time, and threading a second copy
/// through would only be a way for the two to disagree.
fn persist_record_plaintext(
    conn: &mut rusqlite::Connection,
    dek: &[u8; 32],
    header: &VaultHeader,
    header_bytes: &[u8],
    v2_rid: Option<i64>,
    uuid: &str,
    pt: &RecordPlaintext,
) -> Result<(), NexxError> {
    if header_is_v2(header) {
        let rid = v2_rid.ok_or(NexxError::RecordNotFound)?;
        let tx = conn.transaction()?;
        rewrite_record_v2(&tx, dek, header_bytes, rid, pt)?;
        tx.commit()?;
        return Ok(());
    }

    let raw_records = database::load_all_records(conn)?;
    let existing_raw = raw_records
        .iter()
        .find(|r| r.uuid == uuid)
        .ok_or(NexxError::RecordNotFound)?;
    let new_version = existing_raw.record_version as u32 + 1;

    let (nonce, ciphertext, ct_hash) = encrypt_record(dek, header_bytes, pt, new_version)?;

    let raw = RawRecord {
        uuid: uuid.to_string(),
        nonce: nonce.to_vec(),
        ciphertext,
        record_version: new_version as i64,
        updated_at: pt.updated_at,
    };
    database::upsert_record(conn, &raw)?;

    let uuid_owned = uuid.to_string();
    update_manifest_after_write(conn, dek, header_bytes, |manifest| {
        manifest.entries.retain(|e| e.uuid != uuid_owned);
        manifest.entries.push(ManifestEntry {
            uuid: uuid_owned.clone(),
            record_version: new_version,
            ciphertext_hash: ct_hash.to_hex().to_string(),
        });
    })?;

    Ok(())
}

/// Delete a record by UUID.
pub fn delete_record(uuid: String) -> Result<(), NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;

        if header_is_v2(&header) {
            let existing = load_record_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;
            let rid = existing.rid.ok_or(NexxError::RecordNotFound)?;

            let tx = conn.transaction()?;
            // Attachment blobs belong to the record; purging it purges them.
            delete_record_attachments(&tx, &existing.plaintext)?;
            database::delete_envelope(&tx, rid)?;
            update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
                manifest.entries.retain(|e| e.rid != rid as u64);
            })?;
            tx.commit()?;
            if let Ok(mut index) = session.record_index.lock() {
                index.remove(&uuid);
            }
            update_passkey_cache_for_record(session, &uuid, None);
            apply_record_change(session, &uuid, None);
            usage_forget_in(session, &conn, &uuid);
            return Ok(());
        }

        database::delete_record_row(&conn, &uuid)?;

        let uuid_clone = uuid.clone();
        update_manifest_after_write(&conn, &session.dek, &header_bytes, |manifest| {
            manifest.entries.retain(|e| e.uuid != uuid_clone);
        })?;

        update_passkey_cache_for_record(session, &uuid, None);
        apply_record_change(session, &uuid, None);
        usage_forget_in(session, &conn, &uuid);
        Ok(())
    })
}

// ── Folders ───────────────────────────────────────────────────────────────────

/// Trim and cap a folder name; an empty name is rejected (a nameless folder
/// is never what the user meant).
fn clean_folder_name(raw: &str) -> Result<String, NexxError> {
    let name: String = raw
        .trim()
        .chars()
        .filter(|c| !c.is_control())
        .take(120)
        .collect();
    if name.is_empty() {
        return Err(NexxError::StorageError(
            "Folder name cannot be empty".into(),
        ));
    }
    Ok(name)
}

/// List every folder, flat. The caller rebuilds the tree from `parent_uuid`.
pub fn list_folders() -> Result<Vec<Folder>, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;
        let folders = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
        Ok(folders
            .into_iter()
            .map(|(_, f)| folder_from_plaintext(&f))
            .collect())
    })
}

/// Create a folder, optionally nested under `parent_uuid`. Returns its UUID.
pub fn add_folder(name: String, parent_uuid: Option<String>) -> Result<String, NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;

        let folders = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
        if let Some(parent) = parent_uuid.as_deref() {
            if !folders.iter().any(|(_, f)| f.uuid == parent) {
                return Err(NexxError::FolderNotFound);
            }
        }

        let clean_name = clean_folder_name(&name)?;
        let normalized_name = clean_name.to_lowercase();
        if let Some((_, existing)) = folders.iter().find(|(_, f)| {
            f.parent_uuid == parent_uuid && f.name.trim().to_lowercase() == normalized_name
        }) {
            return Ok(existing.uuid.clone());
        }

        let now = now_unix();
        let uuid = uuid::Uuid::new_v4().to_string();
        let folder = stored::FolderPlaintext {
            uuid: uuid.clone(),
            name: clean_name,
            favorite: false,
            parent_uuid,
            created_at: now,
            updated_at: now,
        };

        let tx = conn.transaction()?;
        let fid = database::insert_folder(&tx, &[])?;
        let envelope = blobs::encrypt_folder(&session.dek, &header_bytes, fid as u64, &folder)?;
        database::update_folder(&tx, fid, &envelope)?;
        let hash = blake3::hash(&envelope).to_hex().to_string();
        update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
            manifest.folders.retain(|f| f.id != fid as u64);
            manifest.folders.push(ManifestBlobEntry {
                id: fid as u64,
                envelope_hash: hash.clone(),
            });
        })?;
        tx.commit()?;
        Ok(uuid)
    })
}

/// Rename and/or move a folder.
///
/// Moving a folder inside one of its own descendants is rejected
/// ([`NexxError::FolderCycle`]) so the tree can never become a cycle.
pub fn update_folder(
    uuid: String,
    name: String,
    parent_uuid: Option<String>,
) -> Result<(), NexxError> {
    update_folder_inner(uuid, name, parent_uuid)
}

/// Create or update a folder with a specific UUID (used for cross-device sync).
pub fn upsert_folder(
    uuid: String,
    name: String,
    parent_uuid: Option<String>,
    favorite: bool,
) -> Result<(), NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;

        let folders = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
        if let Some(parent) = parent_uuid.as_deref() {
            if parent == uuid {
                return Err(NexxError::FolderCycle);
            }
        }

        let now = now_unix();
        let existing = folders.iter().find(|(_, f)| f.uuid == uuid);

        let tx = conn.transaction()?;
        if let Some((fid, prev)) = existing {
            let mut updated = prev.clone();
            updated.name = clean_folder_name(&name)?;
            updated.parent_uuid = parent_uuid;
            updated.favorite = favorite;
            updated.updated_at = now;
            let envelope =
                blobs::encrypt_folder(&session.dek, &header_bytes, *fid as u64, &updated)?;
            database::update_folder(&tx, *fid, &envelope)?;
            let hash = blake3::hash(&envelope).to_hex().to_string();
            update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
                manifest.folders.retain(|f| f.id != *fid as u64);
                manifest.folders.push(ManifestBlobEntry {
                    id: *fid as u64,
                    envelope_hash: hash.clone(),
                });
            })?;
        } else {
            let folder = stored::FolderPlaintext {
                uuid: uuid.clone(),
                name: clean_folder_name(&name)?,
                favorite,
                parent_uuid,
                created_at: now,
                updated_at: now,
            };
            let fid = database::insert_folder(&tx, &[])?;
            let envelope = blobs::encrypt_folder(&session.dek, &header_bytes, fid as u64, &folder)?;
            database::update_folder(&tx, fid, &envelope)?;
            let hash = blake3::hash(&envelope).to_hex().to_string();
            update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
                manifest.folders.retain(|f| f.id != fid as u64);
                manifest.folders.push(ManifestBlobEntry {
                    id: fid as u64,
                    envelope_hash: hash.clone(),
                });
            })?;
        }
        tx.commit()?;
        Ok(())
    })
}

/// Set whether a folder is the default, without changing its name or
/// position in the folder tree.
///
/// The star marks the *default* folder — where new records and autofill
/// saves land when nothing else says otherwise — so at most one folder
/// carries it: setting it clears the star from every other folder in the
/// same transaction. The invariant holds no matter which surface calls
/// this, and `defaultFolderUuid` never has to break a tie.
pub fn set_folder_favorite(uuid: String, favorite: bool) -> Result<(), NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;
        let folders = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
        let (target_fid, target) = folders
            .iter()
            .find(|(_, f)| f.uuid == uuid)
            .map(|(id, f)| (*id, f.clone()))
            .ok_or(NexxError::FolderNotFound)?;

        let now = now_unix();
        let tx = conn.transaction()?;

        // Starring one folder retires the rest; unstarring only touches the
        // one that had it.
        if favorite {
            for (fid, f) in &folders {
                if f.uuid == uuid || !f.favorite {
                    continue;
                }
                let mut cleared = f.clone();
                cleared.favorite = false;
                cleared.updated_at = now;
                let envelope =
                    blobs::encrypt_folder(&session.dek, &header_bytes, *fid as u64, &cleared)?;
                database::update_folder(&tx, *fid, &envelope)?;
                let hash = blake3::hash(&envelope).to_hex().to_string();
                update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
                    manifest.folders.retain(|entry| entry.id != *fid as u64);
                    manifest.folders.push(ManifestBlobEntry {
                        id: *fid as u64,
                        envelope_hash: hash.clone(),
                    });
                })?;
            }
        }

        let mut folder = target;
        folder.favorite = favorite;
        folder.updated_at = now;
        let envelope =
            blobs::encrypt_folder(&session.dek, &header_bytes, target_fid as u64, &folder)?;
        database::update_folder(&tx, target_fid, &envelope)?;
        let hash = blake3::hash(&envelope).to_hex().to_string();
        update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
            manifest
                .folders
                .retain(|entry| entry.id != target_fid as u64);
            manifest.folders.push(ManifestBlobEntry {
                id: target_fid as u64,
                envelope_hash: hash.clone(),
            });
        })?;

        tx.commit()?;
        Ok(())
    })
}

fn update_folder_inner(
    uuid: String,
    name: String,
    parent_uuid: Option<String>,
) -> Result<(), NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;

        let folders = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
        let (fid, existing) = folders
            .iter()
            .find(|(_, f)| f.uuid == uuid)
            .map(|(id, f)| (*id, f.clone()))
            .ok_or(NexxError::FolderNotFound)?;

        if let Some(parent) = parent_uuid.as_deref() {
            if parent == uuid {
                return Err(NexxError::FolderCycle);
            }
            let mut cursor = Some(parent.to_string());
            while let Some(current) = cursor {
                if current == uuid {
                    return Err(NexxError::FolderCycle);
                }
                cursor = folders
                    .iter()
                    .find(|(_, f)| f.uuid == current)
                    .and_then(|(_, f)| f.parent_uuid.clone());
            }
        }

        let mut folder = existing;
        folder.name = clean_folder_name(&name)?;
        folder.parent_uuid = parent_uuid;
        folder.updated_at = now_unix();

        let tx = conn.transaction()?;
        let envelope = blobs::encrypt_folder(&session.dek, &header_bytes, fid as u64, &folder)?;
        database::update_folder(&tx, fid, &envelope)?;
        let hash = blake3::hash(&envelope).to_hex().to_string();
        update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
            manifest.folders.retain(|f| f.id != fid as u64);
            manifest.folders.push(ManifestBlobEntry {
                id: fid as u64,
                envelope_hash: hash.clone(),
            });
        })?;
        tx.commit()?;
        Ok(())
    })
}

/// Delete a folder and everything filed under it.
///
/// Every record in the folder *or any of its subfolders* is moved to the
/// trash — recoverable, never silently destroyed, and never left pointing
/// at a folder that no longer exists. The subfolders are removed with their
/// parent. The UI warns about the contents before calling this.
///
/// The last folder may be deleted too: a vault with no folders at all is a
/// valid state, and the UI offers "Add folder" until one exists again.
pub fn delete_folder(uuid: String) -> Result<(), NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;

        let folders = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
        if !folders.iter().any(|(_, f)| f.uuid == uuid) {
            return Err(NexxError::FolderNotFound);
        }

        // The folder plus every descendant: records anywhere in this subtree
        // are trashed, and every folder row in it is removed.
        let mut subtree: Vec<String> = vec![uuid.clone()];
        let mut i = 0;
        while i < subtree.len() {
            let parent_id = subtree[i].clone();
            for (_, f) in &folders {
                if f.parent_uuid.as_deref() == Some(parent_id.as_str())
                    && !subtree.contains(&f.uuid)
                {
                    subtree.push(f.uuid.clone());
                }
            }
            i += 1;
        }

        let stored_records = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
        let now = now_unix();
        let tx = conn.transaction()?;

        for s in stored_records {
            let in_subtree = s
                .plaintext
                .folder_uuid
                .as_deref()
                .is_some_and(|f| subtree.iter().any(|u| u == f));
            if !in_subtree {
                continue;
            }
            let Some(rid) = s.rid else { continue };
            let mut pt = s.plaintext.clone();
            // The folder is going away: file the record at "no folder" while
            // it waits in the trash. Restore re-files it into a live folder.
            pt.folder_uuid = None;
            if pt.trashed_at.is_none() {
                pt.trashed_at = Some(now);
            }
            rewrite_record_v2(&tx, &session.dek, &header_bytes, rid, &pt)?;
        }

        for (fid, f) in &folders {
            if !subtree.contains(&f.uuid) {
                continue;
            }
            database::delete_folder_row(&tx, *fid)?;
            update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
                manifest.folders.retain(|entry| entry.id != *fid as u64);
            })?;
        }

        tx.commit()?;
        session.invalidate_projection_cache();
        Ok(())
    })
}

// ── Attachments ───────────────────────────────────────────────────────────────

fn attachment_info(r: &stored::AttachmentRef) -> AttachmentInfo {
    AttachmentInfo {
        aid: r.aid as i64,
        filename: r.filename.clone(),
        mime: r.mime.clone(),
        size: r.size as i64,
        created_at: r.created_at,
    }
}

/// Attach a file (photo, PDF, recovery key, …) to a record.
///
/// The bytes are sealed with the vault DEK in their own AEAD envelope; the
/// record only gains a metadata reference. The record and its manifest entry
/// are rewritten in the same transaction, so a crash can never leave a blob
/// that the manifest cannot vouch for.
pub fn add_attachment(
    uuid: String,
    filename: String,
    mime: String,
    mut data: Vec<u8>,
) -> Result<AttachmentInfo, NexxError> {
    if data.is_empty() {
        return Err(NexxError::StorageError("Attachment is empty".into()));
    }
    if mime.len() > 1024 {
        return Err(NexxError::StorageError(
            "Attachment MIME type is too long".into(),
        ));
    }
    if data.len() > MAX_ATTACHMENT_BYTES {
        return Err(NexxError::AttachmentTooLarge {
            limit: MAX_ATTACHMENT_BYTES as u64,
        });
    }

    let result = state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;

        let existing = load_record_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;
        let rid = existing.rid.ok_or(NexxError::RecordNotFound)?;
        let mut pt = existing.plaintext;
        if pt.attachments.len() >= 100 {
            return Err(NexxError::StorageError(
                "A record cannot contain more than 100 attachments".into(),
            ));
        }

        let now = now_unix();
        let meta = AttachmentMeta {
            filename: sanitize_filename(&filename),
            mime: if mime.trim().is_empty() {
                "application/octet-stream".to_string()
            } else {
                mime.trim().to_string()
            },
            created_at: now,
        };

        let tx = conn.transaction()?;
        let aid = database::insert_attachment(&tx, &[])?;
        let envelope =
            blobs::encrypt_attachment(&session.dek, &header_bytes, aid as u64, &meta, &data)?;
        database::update_attachment(&tx, aid, &envelope)?;

        pt.attachments.push(stored::AttachmentRef {
            aid: aid as u64,
            sync_id: uuid::Uuid::new_v4().to_string(),
            filename: meta.filename.clone(),
            mime: meta.mime.clone(),
            size: data.len() as u64,
            created_at: now,
        });
        pt.updated_at = now;
        rewrite_record_v2(&tx, &session.dek, &header_bytes, rid, &pt)?;
        tx.commit()?;
        apply_record_change(session, &uuid, Some(&pt));

        Ok(AttachmentInfo {
            aid,
            filename: meta.filename,
            mime: meta.mime,
            size: data.len() as i64,
            created_at: now,
        })
    });

    // The caller's copy is done with; wipe it whatever the outcome.
    data.zeroize();
    result
}

/// List one record's attachments (metadata only — never bytes).
pub fn list_attachments(uuid: String) -> Result<Vec<AttachmentInfo>, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let pt = load_plaintext_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;
        Ok(pt.attachments.iter().map(attachment_info).collect())
    })
}

/// Decrypt one attachment's bytes. The caller owns the returned buffer and
/// should drop it as soon as it has been consumed.
pub fn read_attachment(uuid: String, aid: i64) -> Result<Vec<u8>, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let pt = load_plaintext_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;
        let reference = pt
            .attachments
            .iter()
            .find(|a| a.aid == aid as u64)
            .ok_or(NexxError::AttachmentNotFound)?;

        let envelope =
            database::load_attachment(&conn, aid)?.ok_or(NexxError::AttachmentNotFound)?;
        let (_meta, payload) =
            blobs::decrypt_attachment(&session.dek, &header_bytes, aid as u64, &envelope)?;
        let size = (reference.size as usize).min(payload.len());
        Ok(payload[..size].to_vec())
    })
}

/// Remove an attachment from a record and delete its blob.
pub fn delete_attachment(uuid: String, aid: i64) -> Result<(), NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;

        let existing = load_record_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;
        let rid = existing.rid.ok_or(NexxError::RecordNotFound)?;
        let mut pt = existing.plaintext;

        let before = pt.attachments.len();
        pt.attachments.retain(|a| a.aid != aid as u64);
        if pt.attachments.len() == before {
            return Err(NexxError::AttachmentNotFound);
        }
        pt.updated_at = now_unix();

        let tx = conn.transaction()?;
        database::delete_attachment_row(&tx, aid)?;
        rewrite_record_v2(&tx, &session.dek, &header_bytes, rid, &pt)?;
        tx.commit()?;
        apply_record_change(session, &uuid, Some(&pt));
        Ok(())
    })
}

// ── Trash (soft delete) ───────────────────────────────────────────────────────

/// Move a record to the trash. It disappears from `list_records` but keeps
/// its envelope, attachments and manifest entry, and can be restored.
pub fn trash_record(uuid: String) -> Result<(), NexxError> {
    set_record_trashed(uuid, Some(now_unix()))
}

/// Restore a trashed record to the live list.
///
/// A record trashed by a folder deletion has no folder left; restore re-files
/// it into the first live folder (by creation order) so nothing comes back
/// outside a folder. A vault with no folders simply restores it folder-less —
/// the UI's "Add folder" state still applies.
pub fn restore_record(uuid: String) -> Result<(), NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;

        let existing = load_record_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;
        let rid = existing.rid.ok_or(NexxError::RecordNotFound)?;
        let mut pt = existing.plaintext;
        pt.trashed_at = None;

        let mut folders = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
        let folder_alive = pt
            .folder_uuid
            .as_deref()
            .is_some_and(|f| folders.iter().any(|(_, row)| row.uuid == f));
        if !folder_alive {
            folders.sort_by_key(|(_, f)| f.created_at);
            pt.folder_uuid = folders.first().map(|(_, f)| f.uuid.clone());
        }

        let tx = conn.transaction()?;
        rewrite_record_v2(&tx, &session.dek, &header_bytes, rid, &pt)?;
        tx.commit()?;
        update_passkey_cache_for_record(session, &uuid, Some(&pt));
        apply_record_change(session, &uuid, Some(&pt));
        Ok(())
    })
}

fn set_record_trashed(uuid: String, trashed_at: Option<i64>) -> Result<(), NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;

        let existing = load_record_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;
        let rid = existing.rid.ok_or(NexxError::RecordNotFound)?;
        let mut pt = existing.plaintext;
        pt.trashed_at = trashed_at;

        let tx = conn.transaction()?;
        rewrite_record_v2(&tx, &session.dek, &header_bytes, rid, &pt)?;
        tx.commit()?;
        update_passkey_cache_for_record(session, &uuid, Some(&pt));
        apply_record_change(session, &uuid, Some(&pt));
        Ok(())
    })
}

/// The Recently Deleted view: every trashed record, newest deletion first.
pub fn list_trashed_records() -> Result<Vec<RecordListItem>, NexxError> {
    state::with_session(|session| {
        if let Ok(guard) = session.trash_cache.lock() {
            if let Some(cached) = &*guard {
                return Ok(cached.clone());
            }
        }

        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
        warm_session_caches(session, &stored);

        if let Ok(guard) = session.trash_cache.lock() {
            if let Some(cached) = &*guard {
                return Ok(cached.clone());
            }
        }

        let mut items: Vec<RecordListItem> = stored
            .into_iter()
            .filter(|s| s.plaintext.trashed_at.is_some())
            .map(|s| project_record_list_item(&s.plaintext))
            .collect();
        items.sort_by_key(|a| std::cmp::Reverse(a.trashed_at));
        Ok(items)
    })
}

/// Permanently delete one record (and its attachments). The UI calls this
/// only from the trash; live records go through [`trash_record`] first.
pub fn purge_record(uuid: String) -> Result<(), NexxError> {
    delete_record(uuid)
}

/// Purge trashed records older than the 30-day retention window. Returns how
/// many were purged.
pub fn purge_expired_trash() -> Result<u32, NexxError> {
    purge_expired_trash_with_envelopes(None)
}

fn purge_expired_trash_with_envelopes(
    preloaded_v2_envelopes: Option<&[database::RawEnvelopeRecord]>,
) -> Result<u32, NexxError> {
    let cutoff = now_unix() - TRASH_RETENTION_SECONDS;
    let expired: Vec<String> = state::with_session(|session| {
        // Opening Recently Deleted runs this first: with the trash projection
        // warm, the deletion dates are already in memory and nothing needs
        // decrypting.
        if preloaded_v2_envelopes.is_none() {
            if let Ok(guard) = session.trash_cache.lock() {
                if let Some(items) = &*guard {
                    return Ok(items
                        .iter()
                        .filter(|i| i.trashed_at.is_some_and(|t| t <= cutoff))
                        .map(|i| i.uuid.clone())
                        .collect());
                }
            }
        }
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        if !header_is_v2(&header) {
            return Ok(Vec::new());
        }
        let stored = match preloaded_v2_envelopes {
            Some(raws) => decrypt_v2_envelopes(raws, &header_bytes, &session.dek)?,
            None => load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?,
        };
        let expired: Vec<String> = stored
            .iter()
            .filter(|s| s.plaintext.trashed_at.is_some_and(|t| t <= cutoff))
            .map(|s| s.plaintext.uuid.clone())
            .collect();
        if expired.is_empty() {
            warm_session_caches(session, &stored);
        }
        Ok(expired)
    })?;

    if expired.is_empty() {
        return Ok(0);
    }

    let mut purged = 0u32;
    // Each delete keeps the projections, the index and the passkey cache in
    // step, so nothing has to be rebuilt afterwards.
    for uuid in expired {
        delete_record(uuid)?;
        purged += 1;
    }
    Ok(purged)
}

// ── Expiry reminders ──────────────────────────────────────────────────────────

/// Cards, passports and licences expiring within `days_ahead` days (expired
/// ones included, with a negative `days_left`). Sorted soonest-first.
///
/// Dates live inside encrypted payloads, so this only works with an unlocked
/// vault — and it never returns anything but identification and a date.
pub fn expiring_records(days_ahead: i32) -> Result<Vec<ExpiringItem>, NexxError> {
    let window = days_ahead.clamp(0, 3650) as i64;
    state::with_session(|session| {
        let candidates = {
            let cached = session
                .expiry_cache
                .lock()
                .ok()
                .and_then(|guard| guard.clone());
            match cached {
                Some(items) => items,
                None => {
                    let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
                    let header_bytes = database::load_header(&conn)?;
                    let header = VaultHeader::from_bytes(&header_bytes)?;
                    let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
                    warm_session_caches(session, &stored);
                    session
                        .expiry_cache
                        .lock()
                        .ok()
                        .and_then(|guard| guard.clone())
                        .unwrap_or_default()
                }
            }
        };

        let mut items: Vec<ExpiringItem> = candidates
            .into_iter()
            .map(|c| {
                let days_left = days_until(c.target_day);
                ExpiringItem {
                    uuid: c.uuid,
                    title: c.title,
                    kind: c.kind,
                    field: c.field,
                    expires_on: c.expires_on,
                    days_left,
                }
            })
            .filter(|i| i.days_left <= window)
            .collect();
        items.sort_by_key(|i| i.days_left);
        Ok(items)
    })
}

// ── Master password change ────────────────────────────────────────────────────

/// Change the master password. The old password must be correct.
/// On success, the vault's master-password key slot is re-wrapped with the new
/// KEK. The DEK does not change — no record re-encryption needed.
///
/// In the **v1** format the biometric slot's AAD is built by truncating the
/// header at the target slot and zeroing its wrapped DEK, so re-wrapping the
/// master slot (lower index) invalidates biometric slot 2. v1 rotation
/// therefore removes biometric slot 2 and the stale `biometric_meta` blob; the
/// user must re-enrol.
///
/// In the **v2** format the slot AAD is `header[0..28] || slot_index`, which is
/// independent of other slots' wrapped DEKs. Rotation re-wraps only the master
/// slot and leaves biometric slot 2 and its `biometric_meta` intact.
///
/// Records and the manifest are unaffected in both formats (both are bound to
/// the header config bytes, which do not change).
pub fn change_master_password(
    db_path: String,
    old_password: Vec<u8>,
    new_password: Vec<u8>,
) -> Result<(), NexxError> {
    let old_password = Zeroizing::new(old_password);
    let new_password = Zeroizing::new(new_password);
    // Perform the rotation atomically. Record ciphertexts are authenticated
    // against the header config bytes, which are unchanged by this operation,
    // so records are not rewritten.
    let mut conn = database::open_db(&vault_db_path(&db_path))?;

    // Verify the old password *outside* the rotation transaction. The throttle
    // accounting writes `app_meta`; run inside the transaction, a wrong password
    // would roll that write back as the transaction unwinds — leaving this path
    // usable as an unthrottled guessing oracle.
    let header_bytes = database::load_header(&conn)?;
    let old_header = VaultHeader::from_bytes(&header_bytes)?;
    let dek = verify_master_password_throttled(&conn, &old_password, &old_header)?;

    let tx = conn.transaction()?;

    // Build the new header: the master slot is re-wrapped with a fresh nonce.
    // v1 also drops any biometric slot (AAD coupling); v2 keeps it.
    let mut new_header = old_header.clone();
    if !header_is_v2(&old_header) {
        new_header
            .slots
            .retain(|s| s.slot_type != SLOT_TYPE_ANDROID_KEYSTORE);
    }
    let new_slot_idx = new_header
        .slots
        .iter()
        .position(|s| s.slot_type == SLOT_TYPE_MASTER_PASSWORD)
        .ok_or(NexxError::InvalidMasterPassword)?;

    let mut new_nonce = [0u8; 24];
    generate_nonce_into(&mut new_nonce);
    new_header.slots[new_slot_idx].nonce = new_nonce;
    let new_aad = slot_aad(&new_header, new_slot_idx);

    // Derive new KEK and re-wrap DEK.
    let new_kek = derive_kek(&new_password, &new_header)?;
    let new_wrapped_dek = wrap_dek_with_nonce(&new_kek, &dek, &new_aad, new_nonce)?;
    // new_kek zeroized on drop.
    new_header.slots[new_slot_idx].wrapped_dek = new_wrapped_dek;
    let new_header_bytes = new_header.to_bytes();
    // The DEK is unchanged by rotation, so an open session stays valid.

    // Persist the new header; for v1, drop the stale biometric blob if biometric
    // slot 2 was removed (the Keystore key is deleted by the Flutter layer via
    // the platform channel).
    database::save_header(&tx, &new_header_bytes)?;
    if !header_is_v2(&old_header)
        && old_header
            .slots
            .iter()
            .any(|s| s.slot_type == SLOT_TYPE_ANDROID_KEYSTORE)
    {
        database::clear_biometric_meta(&tx)?;
    }
    tx.commit()?;
    // dek, old_kek, new_kek zeroized on drop.

    Ok(())
}

// ── Biometric unlock (Task 3) ────────────────────────────────────────────────

/// Non-secret biometric enrolment metadata, as stored in `biometric_meta`.
///
/// `gcm_iv` and `wrapped_secret` are the Android Keystore AES-256-GCM seal of
/// the biometric secret S. They are useless without the (non-exportable)
/// Keystore key, so crossing the bridge is safe. S itself NEVER crosses this
/// struct — it is returned by [`enroll_biometric_slot`] exactly once.
#[derive(Debug, Clone)]
pub struct BiometricMeta {
    pub key_alias: String,
    pub gcm_iv: Vec<u8>,
    pub wrapped_secret: Vec<u8>,
    pub enrolled_at: i64,
    pub backing: String,
}

/// Returns true if biometric slot 2 is present in the vault header.
///
/// This is a locked-state query (no session required), so the DB path must
/// have been registered via [`set_db_path`].
pub fn biometric_slot_exists() -> Result<bool, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&header_bytes)?;
    Ok(header
        .slots
        .iter()
        .any(|s| s.slot_type == SLOT_TYPE_ANDROID_KEYSTORE))
}

/// Enrol biometric unlock.
///
/// Verifies `master_password`, generates a fresh biometric secret S, wraps the
/// DEK with S into key slot 2, and returns S **exactly once**. The caller
/// (Kotlin via the channel) wraps S in the Android Keystore and never returns
/// it. If any step fails the header is restored, leaving no half-enrolled
/// state.
///
/// This is the ONLY function in the codebase that returns key-adjacent
/// material across the bridge.
///
/// The caller MUST zero the returned bytes after use.
pub fn enroll_biometric_slot(master_password: Vec<u8>) -> Result<Vec<u8>, NexxError> {
    let master_password = Zeroizing::new(master_password);
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;

    let original_header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&original_header_bytes)?;

    // Verify the master password and unwrap the DEK. Enrolment is a
    // master-password verification like any other, so it shares the throttle —
    // otherwise it would be the way around it.
    let dek = verify_master_password_throttled(&conn, &master_password, &header)?;

    // Generate the biometric secret.
    let secret = BiometricSecret::generate();

    // Build the header with slot 2 (replace any existing slot 2 in place so a
    // second enrolment does not append a third slot).
    let mut new_header = header.clone();
    let slot2_idx = match new_header
        .slots
        .iter()
        .position(|s| s.slot_type == SLOT_TYPE_ANDROID_KEYSTORE)
    {
        Some(i) => i,
        None => {
            new_header.slots.push(crate::vault::header::KeySlot {
                slot_id: 2,
                slot_type: SLOT_TYPE_ANDROID_KEYSTORE,
                nonce: [0u8; 24],
                wrapped_dek: [0u8; 48],
            });
            new_header.slots.len() - 1
        }
    };

    // Wrap the DEK with S under the stable slot AAD (higher slots dropped,
    // this slot's wrapped_dek zeroed). The real nonce must be in place BEFORE
    // the AAD is computed, or the unlock-time AAD will differ.
    let mut nonce = [0u8; 24];
    generate_nonce_into(&mut nonce);
    new_header.slots[slot2_idx].slot_id = 2;
    new_header.slots[slot2_idx].nonce = nonce;
    let aad2 = header_aad_for_slot(&new_header, slot2_idx);
    let wrapped = wrap_dek_with_nonce(secret.as_bytes(), &dek, &aad2, nonce)?;

    new_header.slots[slot2_idx].wrapped_dek = wrapped;
    let new_header_bytes = new_header.to_bytes();

    // Write-or-rollback: on any error restore the original header so the vault
    // never holds a partially enrolled slot 2.
    let result = database::save_header(&conn, &new_header_bytes);
    if let Err(e) = result {
        let _ = database::save_header(&conn, &original_header_bytes);
        return Err(e);
    }

    let out = secret.as_bytes().to_vec();
    // `secret` is zeroized when it drops here.
    Ok(out)
}

/// Unlock the vault using the biometric secret S returned by the Keystore.
///
/// Unwraps the DEK from key slot 2 with S (used as the KEK) and opens a session
/// identical to the master-password path. S is zeroized afterwards. The caller
/// (Kotlin/Dart) must also overwrite its own copy.
///
/// Auth failures — wrong S, or no slot 2 present — surface as
/// `InvalidMasterPassword`, indistinguishable from the master-password path.
///
/// Deliberately **not** throttled. S is 32 bytes drawn from `OsRng` on this
/// device, so there is no guessing space for a backoff to slow down; obtaining
/// S at all requires a live biometric prompt gated in the Keystore, which the
/// platform throttles on its own. The two counters stay independent: a vault
/// throttled against master-password guessing still opens by biometric, and a
/// wrong S never advances the master-password counter.
pub fn unlock_with_biometric_secret(secret: Vec<u8>) -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    if requires_master_password()? {
        return Err(NexxError::InvalidMasterPassword);
    }
    let header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&header_bytes)?;
    verify_schema_consistency(&conn, &header)?;

    let slot_idx = header
        .slots
        .iter()
        .position(|s| s.slot_type == SLOT_TYPE_ANDROID_KEYSTORE)
        .ok_or(NexxError::InvalidMasterPassword)?;
    let slot = &header.slots[slot_idx];
    let aad = slot_aad(&header, slot_idx);

    if secret.len() != 32 {
        return Err(NexxError::InvalidMasterPassword);
    }
    let mut s_bytes = Zeroizing::new([0u8; 32]);
    s_bytes.copy_from_slice(&secret);

    let dek = unwrap_dek(&s_bytes, slot, &aad)?;
    // s_bytes zeroized on drop.

    // Decrypt and verify the manifest + records for this format.
    let v2_envelopes = verify_vault_integrity(&conn, &header, &header_bytes, &dek)?;

    state::set_session(VaultSession::new(dek, path, SessionOrigin::BiometricSecret));

    let _ = purge_expired_trash_with_envelopes(v2_envelopes.as_deref());
    warm_caches_after_unlock();

    Ok(())
}

/// Disable biometric unlock: zero and remove key slot 2 from the header and
/// clear the `biometric_meta` blob.
///
/// Does NOT require the master password — turning a convenience off is never
/// gated. The Keystore key itself is deleted by the Flutter layer via the
/// platform channel.
pub fn remove_biometric_slot() -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;

    let header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&header_bytes)?;
    if !header
        .slots
        .iter()
        .any(|s| s.slot_type == SLOT_TYPE_ANDROID_KEYSTORE)
    {
        return Ok(()); // Nothing to remove — idempotent.
    }

    let mut new_header = header.clone();
    new_header
        .slots
        .retain(|s| s.slot_type != SLOT_TYPE_ANDROID_KEYSTORE);
    // Slot content is ciphertext, not key material, so no explicit wipe is
    // required for the dropped slot.
    let new_header_bytes = new_header.to_bytes();
    database::save_header(&conn, &new_header_bytes)?;
    database::clear_biometric_meta(&conn)?;

    Ok(())
}

/// Unix seconds of the last successful master-password unlock, or 0 if the
/// vault has never been unlocked by master password on this install.
///
/// Only this timestamp is stored for the re-verification policy — never the
/// password or anything derived from it.
pub fn last_master_unlock_timestamp() -> Result<i64, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let meta = database::load_app_meta(&conn)?;
    Ok(meta.last_master_unlock_at)
}

/// True if the master password — not a biometric — must be used for this unlock.
///
/// Required when (re-verification policy, Task 3 §6):
///   - the vault has never been unlocked by master password on this install
///   - the device has rebooted since the last master-password unlock
///   - the configured interval (7/14/30 days) has elapsed since the last
///     master-password unlock
///
/// On platforms where boot time cannot be determined (non-Linux, such as the
/// macOS test host), the reboot clause simply does not apply.
pub fn requires_master_password() -> Result<bool, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let meta = database::load_app_meta(&conn)?;

    if meta.last_master_unlock_at <= 0 {
        return Ok(true); // Never unlocked by master password.
    }

    let boot = boot_time_ms() / 1000; // seconds
    if boot > 0 && meta.last_master_unlock_at < boot {
        return Ok(true); // Device rebooted since the last master unlock.
    }

    let interval_secs = meta.reverify_interval_days.saturating_mul(86_400);
    if meta.last_master_unlock_at.saturating_add(interval_secs) < now_unix() {
        return Ok(true); // Interval elapsed.
    }

    Ok(false)
}

/// Persist the non-secret Keystore blob (IV + wrapped S + backing) for a new
/// enrolment. Called by the Flutter layer after the Kotlin side seals S.
pub fn save_biometric_meta(
    key_alias: String,
    gcm_iv: Vec<u8>,
    wrapped_secret: Vec<u8>,
    enrolled_at: i64,
    backing: String,
) -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    database::save_biometric_meta(
        &conn,
        &BiometricMetaRow {
            key_alias,
            gcm_iv,
            wrapped_secret,
            enrolled_at,
            backing,
        },
    )?;
    Ok(())
}

/// Load the stored non-secret Keystore blob for biometric unlock, if any.
pub fn load_biometric_meta() -> Result<Option<BiometricMeta>, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    match database::load_biometric_meta(&conn)? {
        Some(row) => Ok(Some(BiometricMeta {
            key_alias: row.key_alias,
            gcm_iv: row.gcm_iv,
            wrapped_secret: row.wrapped_secret,
            enrolled_at: row.enrolled_at,
            backing: row.backing,
        })),
        None => Ok(None),
    }
}

/// Clear the stored non-secret Keystore blob (used during invalidation /
/// teardown alongside Kotlin-side `destroy()`).
pub fn clear_biometric_meta() -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    database::clear_biometric_meta(&conn)?;
    Ok(())
}

// ── Persistent Vault Sync State (Phase 3) ──────────────────────────────────

#[derive(Debug, Clone)]
pub struct SyncMutationItem {
    pub operation_id: String,
    pub op: String,
    pub item_id: String,
    pub base_version: i64,
    pub key_version: i64,
    pub blob: Option<String>,
    pub created_at: i64,
}

#[derive(Debug, Clone)]
pub struct SyncMutationInput {
    pub op: String,
    pub item_id: String,
    pub base_version: i64,
    pub key_version: i64,
    pub blob: Option<String>,
}

#[derive(Debug, Clone)]
pub struct SyncVersionItem {
    pub item_id: String,
    pub version: i64,
}

#[derive(Debug, Clone)]
pub struct SyncPullItem {
    pub item_id: String,
    pub version: i64,
    pub key_version: i64,
    pub blob: String,
}

#[derive(Debug, Clone)]
pub struct SyncPullAttachment {
    pub attachment_id: String,
    pub filename: String,
    pub mime: String,
    pub size: i64,
    pub created_at: i64,
}

#[derive(Debug, Clone)]
pub struct SyncPullRecord {
    pub record_id: String,
    pub attachments: Vec<SyncPullAttachment>,
}

/// One item's authoritative server state after a pull or an applied push.
#[derive(Debug, Clone)]
pub struct SyncPullVersionUpdate {
    pub item_id: String,
    pub version: i64,
    pub deleted: bool,
}

/// State committed atomically with each imported pull page.
#[derive(Debug, Clone)]
pub struct SyncPullPageCommit {
    pub checkpoint_seq: i64,
    pub continuation_token: String,
    pub pull_progress: i64,
    pub version_updates: Vec<SyncPullVersionUpdate>,
    /// Computed from the committed accumulator by Rust; callers leave empty.
    pub checkpoint_digest: String,
}

/// Durable sync state mirrored through the bridge for migration and debugging.
#[derive(Debug, Clone)]
pub struct SyncStateSnapshot {
    pub watermark_seq: i64,
    pub last_synced_at: i64,
    pub pull_checkpoint_seq: i64,
    pub pull_continuation_token: String,
    pub pull_progress: i64,
    pub checkpoint_digest: String,
    pub sync_seed_state: String,
}

pub fn sync_outbox_enqueue(
    op: String,
    item_id: String,
    base_version: i64,
    key_version: i64,
    blob: Option<String>,
) -> Result<SyncMutationItem, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let op_id = uuid::Uuid::new_v4().to_string();
    let now = now_unix();
    let row = database::SyncMutationRow {
        operation_id: op_id.clone(),
        op: op.clone(),
        item_id: item_id.clone(),
        base_version,
        key_version,
        blob: blob.clone(),
        created_at: now,
    };
    database::sync_outbox_save(&conn, &row)?;
    Ok(SyncMutationItem {
        operation_id: op_id,
        op,
        item_id,
        base_version,
        key_version,
        blob,
        created_at: now,
    })
}

pub fn sync_outbox_enqueue_batch(
    items: Vec<SyncMutationInput>,
) -> Result<Vec<SyncMutationItem>, NexxError> {
    if items.is_empty() {
        return Ok(Vec::new());
    }

    let path = db_path()?;
    let mut conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let now = now_unix();
    let rows: Vec<database::SyncMutationRow> = items
        .into_iter()
        .map(|item| database::SyncMutationRow {
            operation_id: uuid::Uuid::new_v4().to_string(),
            op: item.op,
            item_id: item.item_id,
            base_version: item.base_version,
            key_version: item.key_version,
            blob: item.blob,
            created_at: now,
        })
        .collect();
    database::sync_outbox_save_batch(&mut conn, &rows)?;

    Ok(rows
        .into_iter()
        .map(|row| SyncMutationItem {
            operation_id: row.operation_id,
            op: row.op,
            item_id: row.item_id,
            base_version: row.base_version,
            key_version: row.key_version,
            blob: row.blob,
            created_at: row.created_at,
        })
        .collect())
}

pub fn sync_outbox_get_pending() -> Result<Vec<SyncMutationItem>, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let rows = database::sync_outbox_get_all(&conn)?;
    Ok(rows
        .into_iter()
        .map(|r| SyncMutationItem {
            operation_id: r.operation_id,
            op: r.op,
            item_id: r.item_id,
            base_version: r.base_version,
            key_version: r.key_version,
            blob: r.blob,
            created_at: r.created_at,
        })
        .collect())
}

pub fn sync_outbox_acknowledge(operation_ids: Vec<String>) -> Result<(), NexxError> {
    let path = db_path()?;
    let mut conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let tx = conn.transaction()?;
    // Once an item's pending edit is gone its merge base is stale. (A newer
    // edit that replaced the row has its own operation id and keeps it.)
    let items = database::sync_outbox_item_ids_for_operations(&tx, &operation_ids)?;
    database::sync_outbox_acknowledge(&tx, &operation_ids)?;
    for item_id in items {
        if database::sync_outbox_get_for_item(&tx, &item_id)?.is_none() {
            database::sync_base_remove(&tx, &item_id)?;
        }
    }
    tx.commit()?;
    Ok(())
}

pub fn sync_outbox_clear() -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    database::sync_outbox_clear(&conn)
}

pub fn sync_version_get(item_id: String) -> Result<i64, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    database::sync_version_get(&conn, &item_id)
}

pub fn sync_version_set(item_id: String, version: i64) -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let now = now_unix();
    database::sync_version_set(&conn, &item_id, version, now)
}

pub fn sync_version_set_batch(items: Vec<String>, versions: Vec<i64>) -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let now = now_unix();
    for (item_id, version) in items.into_iter().zip(versions) {
        database::sync_version_set(&conn, &item_id, version, now)?;
    }
    Ok(())
}

pub fn sync_version_remove(item_id: String) -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    database::sync_version_remove(&conn, &item_id)
}

pub fn sync_version_get_all() -> Result<Vec<SyncVersionItem>, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let rows = database::sync_version_get_all(&conn)?;
    Ok(rows
        .into_iter()
        .map(|r| SyncVersionItem {
            item_id: r.item_id,
            version: r.version,
        })
        .collect())
}

pub fn sync_meta_get_watermark() -> Result<i64, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let (watermark, _) = database::sync_meta_get(&conn)?;
    Ok(watermark)
}

pub fn sync_state_get() -> Result<SyncStateSnapshot, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let state = database::sync_state_get(&conn)?;
    Ok(SyncStateSnapshot {
        watermark_seq: state.watermark_seq,
        last_synced_at: state.last_synced_at,
        pull_checkpoint_seq: state.pull_checkpoint_seq,
        pull_continuation_token: state.pull_continuation_token,
        pull_progress: state.pull_progress,
        checkpoint_digest: state.checkpoint_digest,
        sync_seed_state: state.sync_seed_state,
    })
}

/// Applies authoritative item states from a push batch to the local version
/// store and digest accumulator in one transaction. Returns the new digest.
pub fn sync_digest_apply_updates(updates: Vec<SyncPullVersionUpdate>) -> Result<String, NexxError> {
    let path = db_path()?;
    let mut conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let tx = conn.transaction()?;
    let now = now_unix();
    let digest_updates: Vec<(String, i64, bool)> = updates
        .iter()
        .map(|update| (update.item_id.clone(), update.version, !update.deleted))
        .collect();
    let digest = database::sync_digest_apply(&tx, &digest_updates)?;
    for update in &updates {
        if update.version > 0 {
            let current = database::sync_version_get(&tx, &update.item_id)?;
            if update.version > current {
                database::sync_version_set(&tx, &update.item_id, update.version, now)?;
            }
        }
    }
    tx.commit()?;
    Ok(digest)
}

/// Clears the local digest baseline so the next full snapshot rebuilds it.
pub fn sync_digest_reset() -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    database::sync_digest_reset(&conn)
}

/// Mirrors the durable seed state into SQLite.
pub fn sync_meta_set_seed_state(seed_state: String) -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let state = database::sync_state_get(&conn)?;
    conn.execute(
        "INSERT INTO sync_meta
            (id, watermark_seq, last_synced_at, pull_checkpoint_seq,
             pull_continuation_token, pull_progress, checkpoint_digest,
             checkpoint_mac, sync_seed_state)
         VALUES (1, ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
         ON CONFLICT(id) DO UPDATE SET sync_seed_state = excluded.sync_seed_state",
        rusqlite::params![
            state.watermark_seq,
            state.last_synced_at,
            state.pull_checkpoint_seq,
            state.pull_continuation_token,
            state.pull_progress,
            state.checkpoint_digest,
            state.checkpoint_mac,
            seed_state
        ],
    )?;
    Ok(())
}

pub fn sync_state_migrate_from_prefs(
    watermark_seq: i64,
    pull_checkpoint_seq: i64,
    pull_continuation_token: String,
    pull_progress: i64,
    sync_seed_state: String,
) -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    database::sync_state_migrate_from_prefs(
        &conn,
        watermark_seq,
        pull_checkpoint_seq,
        &pull_continuation_token,
        pull_progress,
        &sync_seed_state,
    )
}

/// Advances the verified watermark only after a contiguous pull range was
/// committed, and only when the optional digest matches.
pub fn sync_pull_finalize(target_seq: i64, expected_digest: String) -> Result<bool, NexxError> {
    let path = db_path()?;
    let mut conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let tx = conn.transaction()?;
    let finalized = database::sync_state_finalize(&tx, target_seq, &expected_digest)?;
    if finalized {
        tx.commit()?;
    }
    Ok(finalized)
}

pub fn sync_meta_set_watermark(watermark_seq: i64) -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    database::sync_meta_set_watermark(&conn, watermark_seq)
}

pub fn sync_meta_set_last_synced(timestamp: i64) -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    database::sync_meta_set_last_synced(&conn, timestamp)
}

const SYNC_SECRETS_AAD: &[u8] = b"NexxPass/SyncSecrets/v1";
const MAX_SYNC_SECRETS_BYTES: usize = 64 * 1024;
const MAX_SYNC_BLOB_BYTES: usize = 65_536;
const MAX_SYNC_ATTACHMENTS_PER_RECORD: usize = 100;
const MAX_SYNC_ATTACHMENT_ENVELOPE_BYTES: usize = MAX_ATTACHMENT_BYTES + 64 * 1024;
const SYNC_ATTACHMENT_PAD_STEP: usize = 16 * 1024;

fn sync_attachment_padding_valid(plaintext: &[u8], logical_size: usize) -> bool {
    if plaintext.len() < logical_size || plaintext[logical_size..].iter().any(|byte| *byte != 0) {
        return false;
    }
    if plaintext.len() == logical_size {
        return true;
    }
    let padded_size = logical_size
        .max(SYNC_ATTACHMENT_PAD_STEP)
        .div_ceil(SYNC_ATTACHMENT_PAD_STEP)
        * SYNC_ATTACHMENT_PAD_STEP;
    plaintext.len() == padded_size
}

#[allow(clippy::too_many_arguments)]
fn sync_attachment_aad(
    account_id: &[u8],
    record_uuid: &uuid::Uuid,
    attachment_uuid: &uuid::Uuid,
    key_version: u32,
    filename: &str,
    mime: &str,
    size: u64,
    created_at: i64,
) -> Result<Vec<u8>, NexxError> {
    if account_id.len() != 32 || filename.len() > 1024 || mime.len() > 1024 {
        return Err(NexxError::CryptoError(
            "Invalid sync attachment metadata".into(),
        ));
    }
    let filename_len = u32::try_from(filename.len())
        .map_err(|_| NexxError::CryptoError("Invalid attachment filename".into()))?;
    let mime_len = u32::try_from(mime.len())
        .map_err(|_| NexxError::CryptoError("Invalid attachment MIME type".into()))?;
    let mut aad = Vec::with_capacity(
        29 + account_id.len() + 16 + 16 + 4 + 4 + filename.len() + 4 + mime.len() + 8 + 8,
    );
    aad.extend_from_slice(b"NexxPass/SyncAttachment/v1");
    aad.extend_from_slice(account_id);
    aad.extend_from_slice(record_uuid.as_bytes());
    aad.extend_from_slice(attachment_uuid.as_bytes());
    aad.extend_from_slice(&key_version.to_be_bytes());
    aad.extend_from_slice(&filename_len.to_be_bytes());
    aad.extend_from_slice(filename.as_bytes());
    aad.extend_from_slice(&mime_len.to_be_bytes());
    aad.extend_from_slice(mime.as_bytes());
    aad.extend_from_slice(&size.to_be_bytes());
    aad.extend_from_slice(&created_at.to_be_bytes());
    Ok(aad)
}

fn load_record_v2_with_rid(
    conn: &rusqlite::Connection,
    header: &VaultHeader,
    header_bytes: &[u8],
    session: &VaultSession,
    record_uuid: &str,
) -> Result<(i64, stored::RecordPlaintext), NexxError> {
    require_v2(header)?;
    let plaintext = load_plaintext_by_uuid(conn, header, header_bytes, session, record_uuid)?;
    let cached_rid = session
        .record_index
        .lock()
        .ok()
        .and_then(|index| index.get(record_uuid).copied());
    let rid = if let Some(rid) = cached_rid {
        rid
    } else {
        load_all_decrypted(conn, header, header_bytes, &session.dek)?
            .into_iter()
            .find(|record| record.plaintext.uuid == record_uuid)
            .and_then(|record| record.rid)
            .ok_or(NexxError::RecordNotFound)?
    };
    Ok((rid, plaintext))
}

fn ensure_attachment_sync_ids_for_session(
    session: &VaultSession,
    record_uuid: &str,
) -> Result<(), NexxError> {
    let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
    let header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&header_bytes)?;
    let (rid, mut plaintext) =
        load_record_v2_with_rid(&conn, &header, &header_bytes, session, record_uuid)?;
    let mut changed = false;
    for attachment in &mut plaintext.attachments {
        if attachment.aid == 0 {
            return Err(NexxError::CryptoError(
                "Invalid local attachment reference".into(),
            ));
        }
        if attachment.sync_id.is_empty() {
            attachment.sync_id = uuid::Uuid::new_v4().to_string();
            changed = true;
        } else {
            let parsed = uuid::Uuid::parse_str(&attachment.sync_id)
                .map_err(|_| NexxError::CryptoError("Invalid attachment sync ID".into()))?;
            if parsed.to_string() != attachment.sync_id {
                return Err(NexxError::CryptoError("Invalid attachment sync ID".into()));
            }
        }
    }
    if changed {
        let tx = conn.transaction()?;
        rewrite_record_v2_synced(&tx, &session.dek, &header_bytes, rid, &plaintext)?;
        tx.commit()?;
        session.invalidate_projection_cache();
    }
    Ok(())
}

/// Return attachment metadata and stable IDs for sync without exposing file bytes.
pub fn sync_attachment_manifest_json(record_id: String) -> Result<String, NexxError> {
    state::with_session(|session| {
        ensure_attachment_sync_ids_for_session(session, &record_id)?;
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let (_, record) =
            load_record_v2_with_rid(&conn, &header, &header_bytes, session, &record_id)?;
        if record.attachments.len() > MAX_SYNC_ATTACHMENTS_PER_RECORD {
            return Err(NexxError::StorageError(
                "A record cannot sync more than 100 attachments".into(),
            ));
        }
        serde_json::to_string(
            &record
                .attachments
                .iter()
                .map(|attachment| {
                    serde_json::json!({
                        "aid": attachment.aid,
                        "attachment_id": attachment.sync_id,
                        "filename": attachment.filename,
                        "mime": attachment.mime,
                        "size": attachment.size,
                        "created_at": attachment.created_at,
                    })
                })
                .collect::<Vec<_>>(),
        )
        .map_err(|error| NexxError::CryptoError(format!("Attachment manifest error: {error}")))
    })
}

/// Encrypt an attachment directly from the local DEK envelope for sync.
/// Plaintext file bytes never cross the Rust/Dart boundary.
pub fn sync_encrypt_attachment(
    record_id: String,
    aid: i64,
    attachment_id: String,
    account_id: Vec<u8>,
    key_version: i64,
    sync_key: Vec<u8>,
) -> Result<Vec<u8>, NexxError> {
    if aid <= 0 || account_id.len() != 32 || sync_key.len() != 32 {
        return Err(NexxError::CryptoError(
            "Invalid sync attachment credentials".into(),
        ));
    }
    let record_uuid = uuid::Uuid::parse_str(&record_id)
        .map_err(|_| NexxError::CryptoError("Invalid sync record UUID".into()))?;
    let attachment_uuid = uuid::Uuid::parse_str(&attachment_id)
        .map_err(|_| NexxError::CryptoError("Invalid attachment sync ID".into()))?;
    let key_version = u32::try_from(key_version)
        .map_err(|_| NexxError::CryptoError("Invalid sync key version".into()))?;
    let account_id = Zeroizing::new(account_id);
    let sync_key = Zeroizing::new(sync_key);
    let sync_key: Zeroizing<[u8; 32]> = Zeroizing::new(
        sync_key
            .as_slice()
            .try_into()
            .map_err(|_| NexxError::CryptoError("Invalid sync key length".into()))?,
    );

    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let (_, record) =
            load_record_v2_with_rid(&conn, &header, &header_bytes, session, &record_id)?;
        let reference = record
            .attachments
            .iter()
            .find(|attachment| attachment.aid == aid as u64)
            .ok_or(NexxError::AttachmentNotFound)?;
        if reference.sync_id != attachment_id
            || reference.size == 0
            || reference.size > MAX_ATTACHMENT_BYTES as u64
        {
            return Err(NexxError::CryptoError(
                "Attachment metadata does not match the vault".into(),
            ));
        }
        let envelope =
            database::load_attachment(&conn, aid)?.ok_or(NexxError::AttachmentNotFound)?;
        let (_meta, plaintext) =
            blobs::decrypt_attachment(&session.dek, &header_bytes, aid as u64, &envelope)?;
        let payload_size = reference.size as usize;
        if payload_size > plaintext.len() || plaintext[payload_size..].iter().any(|byte| *byte != 0)
        {
            return Err(NexxError::CryptoError(
                "Attachment size does not match its record".into(),
            ));
        }
        let aad = sync_attachment_aad(
            &account_id,
            &record_uuid,
            &attachment_uuid,
            key_version,
            &reference.filename,
            &reference.mime,
            reference.size,
            reference.created_at,
        )?;
        let padded_size = payload_size
            .max(SYNC_ATTACHMENT_PAD_STEP)
            .div_ceil(SYNC_ATTACHMENT_PAD_STEP)
            * SYNC_ATTACHMENT_PAD_STEP;
        let mut padded_plaintext = Zeroizing::new(vec![0u8; padded_size]);
        padded_plaintext[..payload_size].copy_from_slice(&plaintext[..payload_size]);
        let (nonce, ciphertext) = encrypt_with_dek(&sync_key, &padded_plaintext, &aad)?;
        let mut output = Vec::with_capacity(nonce.len() + ciphertext.len());
        output.extend_from_slice(&nonce);
        output.extend_from_slice(&ciphertext);
        Ok(output)
    })
}

/// Decrypt a sync attachment in Rust and store it under the local vault DEK.
#[allow(clippy::too_many_arguments)]
pub fn sync_import_attachment(
    record_id: String,
    attachment_id: String,
    account_id: Vec<u8>,
    key_version: i64,
    sync_key: Vec<u8>,
    filename: String,
    mime: String,
    size: i64,
    created_at: i64,
    envelope: Vec<u8>,
) -> Result<(), NexxError> {
    if account_id.len() != 32
        || sync_key.len() != 32
        || size <= 0
        || size as usize > MAX_ATTACHMENT_BYTES
        || envelope.len() < 41
        || envelope.len() > MAX_SYNC_ATTACHMENT_ENVELOPE_BYTES
        || filename != sanitize_filename(&filename)
    {
        return Err(NexxError::CryptoError(
            "Invalid sync attachment payload".into(),
        ));
    }
    let record_uuid = uuid::Uuid::parse_str(&record_id)
        .map_err(|_| NexxError::CryptoError("Invalid sync record UUID".into()))?;
    let attachment_uuid = uuid::Uuid::parse_str(&attachment_id)
        .map_err(|_| NexxError::CryptoError("Invalid attachment sync ID".into()))?;
    if record_uuid.to_string() != record_id || attachment_uuid.to_string() != attachment_id {
        return Err(NexxError::CryptoError(
            "Invalid canonical sync attachment ID".into(),
        ));
    }
    let key_version = u32::try_from(key_version)
        .map_err(|_| NexxError::CryptoError("Invalid sync key version".into()))?;
    let account_id = Zeroizing::new(account_id);
    let sync_key = Zeroizing::new(sync_key);
    let sync_key: Zeroizing<[u8; 32]> = Zeroizing::new(
        sync_key
            .as_slice()
            .try_into()
            .map_err(|_| NexxError::CryptoError("Invalid sync key length".into()))?,
    );
    let aad = sync_attachment_aad(
        &account_id,
        &record_uuid,
        &attachment_uuid,
        key_version,
        &filename,
        &mime,
        size as u64,
        created_at,
    )?;
    let nonce: [u8; 24] = envelope[..24]
        .try_into()
        .map_err(|_| NexxError::CryptoError("Invalid sync attachment nonce".into()))?;
    let plaintext = decrypt_with_dek(&sync_key, &nonce, &envelope[24..], &aad)?;
    if !sync_attachment_padding_valid(&plaintext, size as usize) {
        return Err(NexxError::CryptoError(
            "Sync attachment size does not match its record".into(),
        ));
    }

    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;
        let (rid, mut record_plaintext) =
            load_record_v2_with_rid(&conn, &header, &header_bytes, session, &record_id)?;
        let attachment_index = record_plaintext
            .attachments
            .iter()
            .position(|attachment| attachment.sync_id == attachment_id);
        if attachment_index.is_none()
            && record_plaintext.attachments.len() >= MAX_SYNC_ATTACHMENTS_PER_RECORD
        {
            return Err(NexxError::StorageError(
                "A record cannot contain more than 100 attachments".into(),
            ));
        }
        let meta = AttachmentMeta {
            filename: filename.clone(),
            mime: mime.clone(),
            created_at,
        };
        let tx = conn.transaction()?;
        let aid = if let Some(index) = attachment_index {
            record_plaintext.attachments[index].aid as i64
        } else {
            database::insert_attachment(&tx, &[])?
        };
        let local_envelope = blobs::encrypt_attachment(
            &session.dek,
            &header_bytes,
            aid as u64,
            &meta,
            &plaintext[..size as usize],
        )?;
        database::update_attachment(&tx, aid, &local_envelope)?;
        if let Some(index) = attachment_index {
            let reference = &mut record_plaintext.attachments[index];
            reference.filename = filename;
            reference.mime = mime;
            reference.size = size as u64;
            reference.created_at = created_at;
        } else {
            record_plaintext.attachments.push(stored::AttachmentRef {
                aid: aid as u64,
                sync_id: attachment_id,
                filename,
                mime,
                size: size as u64,
                created_at,
            });
        }
        rewrite_record_v2_synced(&tx, &session.dek, &header_bytes, rid, &record_plaintext)?;
        tx.commit()?;
        session.invalidate_projection_cache();
        Ok(())
    })
}

/// Duplicate a record's local attachment blobs for a conflicted-copy record.
pub fn sync_clone_attachments(
    source_record_id: String,
    target_record_id: String,
) -> Result<(), NexxError> {
    if source_record_id == target_record_id {
        return Err(NexxError::CryptoError(
            "Source and target records must differ".into(),
        ));
    }
    state::with_session(|session| {
        ensure_attachment_sync_ids_for_session(session, &source_record_id)?;
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;
        let (_, source_plaintext) =
            load_record_v2_with_rid(&conn, &header, &header_bytes, session, &source_record_id)?;
        let (target_rid, mut target_plaintext) =
            load_record_v2_with_rid(&conn, &header, &header_bytes, session, &target_record_id)?;
        if !target_plaintext.attachments.is_empty() {
            return Err(NexxError::StorageError(
                "Target record already has attachments".into(),
            ));
        }
        if source_plaintext.attachments.len() > MAX_SYNC_ATTACHMENTS_PER_RECORD {
            return Err(NexxError::StorageError(
                "A record cannot contain more than 100 attachments".into(),
            ));
        }

        let tx = conn.transaction()?;
        for source_ref in &source_plaintext.attachments {
            let source_envelope = database::load_attachment(&tx, source_ref.aid as i64)?
                .ok_or(NexxError::AttachmentNotFound)?;
            let (meta, data) = blobs::decrypt_attachment(
                &session.dek,
                &header_bytes,
                source_ref.aid,
                &source_envelope,
            )?;
            let payload_size = source_ref.size as usize;
            if payload_size > data.len() || data[payload_size..].iter().any(|byte| *byte != 0) {
                return Err(NexxError::CryptoError(
                    "Attachment size does not match its record".into(),
                ));
            }
            let aid = database::insert_attachment(&tx, &[])?;
            let envelope = blobs::encrypt_attachment(
                &session.dek,
                &header_bytes,
                aid as u64,
                &meta,
                &data[..payload_size],
            )?;
            database::update_attachment(&tx, aid, &envelope)?;
            target_plaintext.attachments.push(stored::AttachmentRef {
                aid: aid as u64,
                sync_id: uuid::Uuid::new_v4().to_string(),
                filename: source_ref.filename.clone(),
                mime: source_ref.mime.clone(),
                size: source_ref.size,
                created_at: source_ref.created_at,
            });
        }
        if !target_plaintext.attachments.is_empty() {
            rewrite_record_v2_synced(
                &tx,
                &session.dek,
                &header_bytes,
                target_rid,
                &target_plaintext,
            )?;
        }
        tx.commit()?;
        session.invalidate_projection_cache();
        Ok(())
    })
}

/// Remove local attachment references not present in the authenticated remote record.
pub fn sync_reconcile_attachments(
    record_id: String,
    keep_attachment_ids: Vec<String>,
) -> Result<(), NexxError> {
    if keep_attachment_ids.len() > MAX_SYNC_ATTACHMENTS_PER_RECORD {
        return Err(NexxError::StorageError(
            "A record cannot contain more than 100 attachments".into(),
        ));
    }
    let mut keep = std::collections::HashSet::with_capacity(keep_attachment_ids.len());
    for id in keep_attachment_ids {
        let parsed = uuid::Uuid::parse_str(&id)
            .map_err(|_| NexxError::CryptoError("Invalid attachment sync ID".into()))?;
        if parsed.to_string() != id || !keep.insert(id) {
            return Err(NexxError::CryptoError(
                "Invalid or duplicate attachment sync ID".into(),
            ));
        }
    }
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;
        let (rid, mut record_plaintext) =
            load_record_v2_with_rid(&conn, &header, &header_bytes, session, &record_id)?;
        let removed: Vec<i64> = record_plaintext
            .attachments
            .iter()
            .filter(|attachment| !keep.contains(&attachment.sync_id))
            .map(|attachment| attachment.aid as i64)
            .collect();
        if removed.is_empty() {
            return Ok(());
        }
        record_plaintext
            .attachments
            .retain(|attachment| keep.contains(&attachment.sync_id));
        let tx = conn.transaction()?;
        for aid in removed {
            database::delete_attachment_row(&tx, aid)?;
        }
        rewrite_record_v2_synced(&tx, &session.dek, &header_bytes, rid, &record_plaintext)?;
        tx.commit()?;
        session.invalidate_projection_cache();
        Ok(())
    })
}

fn encrypt_sync_blob_payload(
    account_id: &[u8],
    item_uuid: &uuid::Uuid,
    version: u32,
    key_version: u32,
    key: &[u8; 32],
    json: &[u8],
) -> Result<String, NexxError> {
    let json_len = u32::try_from(json.len())
        .map_err(|_| NexxError::CryptoError("Sync record is too large".into()))?;
    let unpadded_len = 4usize
        .checked_add(json.len())
        .ok_or_else(|| NexxError::CryptoError("Sync record is too large".into()))?;
    let padded_len = 512usize.max(unpadded_len.div_ceil(256) * 256);
    if padded_len + 40 > MAX_SYNC_BLOB_BYTES {
        return Err(NexxError::CryptoError("Sync record is too large".into()));
    }

    let mut plaintext = Zeroizing::new(vec![0u8; padded_len]);
    plaintext[..4].copy_from_slice(&json_len.to_le_bytes());
    plaintext[4..4 + json.len()].copy_from_slice(json);

    let mut aad = Zeroizing::new(b"NexxPass/SyncBlob/v1".to_vec());
    aad.extend_from_slice(account_id);
    aad.extend_from_slice(item_uuid.as_bytes());
    aad.extend_from_slice(&version.to_be_bytes());
    aad.extend_from_slice(&key_version.to_be_bytes());
    let (nonce, ciphertext) = encrypt_with_dek(key, &plaintext, &aad)?;

    let mut envelope = Vec::with_capacity(nonce.len() + ciphertext.len());
    envelope.extend_from_slice(&nonce);
    envelope.extend_from_slice(&ciphertext);
    Ok(URL_SAFE_NO_PAD.encode(envelope))
}

#[cfg(test)]
mod sync_attachment_crypto_tests {
    use super::*;

    #[test]
    fn sync_attachment_padding_accepts_legacy_and_padded_envelopes() {
        let logical_size = 19usize;
        let legacy = vec![7u8; logical_size];
        assert!(sync_attachment_padding_valid(&legacy, logical_size));

        let mut padded = vec![0u8; SYNC_ATTACHMENT_PAD_STEP];
        padded[..logical_size].fill(7);
        assert!(sync_attachment_padding_valid(&padded, logical_size));

        padded[logical_size] = 1;
        assert!(!sync_attachment_padding_valid(&padded, logical_size));
        assert!(!sync_attachment_padding_valid(
            &vec![0u8; SYNC_ATTACHMENT_PAD_STEP + 1],
            logical_size
        ));
    }

    #[test]
    fn sync_item_decryption_validates_authentication_and_zero_padding() {
        let account_id = [3u8; 32];
        let item_id = uuid::Uuid::new_v4();
        let sync_key = [9u8; 32];
        let payload = br#"{"uuid":"test","title":"secret"}"#;
        let envelope =
            encrypt_sync_blob_payload(&account_id, &item_id, 4, 1, &sync_key, payload).unwrap();
        let clear = decrypt_sync_item_json(
            &item_id.to_string(),
            4,
            1,
            &envelope,
            &account_id,
            &sync_key,
        )
        .unwrap();
        assert_eq!(clear.as_slice(), payload);

        assert!(decrypt_sync_item_json(
            &item_id.to_string(),
            5,
            1,
            &envelope,
            &account_id,
            &sync_key,
        )
        .is_err());
    }

    #[test]
    fn sync_attachment_aad_binds_record_id_and_private_metadata() {
        let account_id = [1u8; 32];
        let record_id = uuid::Uuid::new_v4();
        let attachment_id = uuid::Uuid::new_v4();
        let key = [7u8; 32];
        let aad = sync_attachment_aad(
            &account_id,
            &record_id,
            &attachment_id,
            1,
            "receipt.pdf",
            "application/pdf",
            123,
            456,
        )
        .unwrap();
        let (nonce, ciphertext) = encrypt_with_dek(&key, b"private bytes", &aad).unwrap();
        let clear = decrypt_with_dek(&key, &nonce, &ciphertext, &aad).unwrap();
        assert_eq!(clear.as_slice(), b"private bytes");

        let other_record_aad = sync_attachment_aad(
            &account_id,
            &uuid::Uuid::new_v4(),
            &attachment_id,
            1,
            "receipt.pdf",
            "application/pdf",
            123,
            456,
        )
        .unwrap();
        assert!(decrypt_with_dek(&key, &nonce, &ciphertext, &other_record_aad).is_err());

        let other_metadata_aad = sync_attachment_aad(
            &account_id,
            &record_id,
            &attachment_id,
            1,
            "renamed.pdf",
            "application/pdf",
            123,
            456,
        )
        .unwrap();
        assert!(decrypt_with_dek(&key, &nonce, &ciphertext, &other_metadata_aad).is_err());
    }
}

/// Store sync credentials encrypted under the unlocked vault DEK.
pub fn sync_secrets_set(secrets: Vec<u8>) -> Result<(), NexxError> {
    if secrets.is_empty() || secrets.len() > MAX_SYNC_SECRETS_BYTES {
        return Err(NexxError::StorageError(
            "Invalid sync secrets payload size".into(),
        ));
    }
    let plaintext = Zeroizing::new(secrets);
    state::with_session(|session| {
        let (nonce, ciphertext) = encrypt_with_dek(&session.dek, &plaintext, SYNC_SECRETS_AAD)?;
        let conn = database::open_db(
            session
                .db_path
                .to_str()
                .ok_or_else(|| NexxError::StorageError("Invalid vault path".into()))?,
        )?;
        database::sync_secrets_set(&conn, &nonce, &ciphertext)
    })
}

/// Retrieve sync credentials after the vault has been unlocked.
pub fn sync_secrets_get() -> Result<Option<Vec<u8>>, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(
            session
                .db_path
                .to_str()
                .ok_or_else(|| NexxError::StorageError("Invalid vault path".into()))?,
        )?;
        let Some((nonce, ciphertext)) = database::sync_secrets_get(&conn)? else {
            return Ok(None);
        };
        let nonce: [u8; 24] = nonce
            .try_into()
            .map_err(|_| NexxError::CryptoError("Invalid sync secrets nonce".into()))?;
        let plaintext = decrypt_with_dek(&session.dek, &nonce, &ciphertext, SYNC_SECRETS_AAD)?;
        if plaintext.len() > MAX_SYNC_SECRETS_BYTES {
            return Err(NexxError::StorageError(
                "Invalid sync secrets payload size".into(),
            ));
        }
        Ok(Some(plaintext.to_vec()))
    })
}

/// Remove the encrypted sync credential envelope.
pub fn sync_secrets_clear() -> Result<(), NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(
            session
                .db_path
                .to_str()
                .ok_or_else(|| NexxError::StorageError("Invalid vault path".into()))?,
        )?;
        database::sync_secrets_clear(&conn)
    })
}

// ── Usage: which records are used, on this device only (vault/usage.rs) ──

const USAGE_AAD: &[u8] = b"NexxPass/UsageStats/v1";
const MAX_USAGE_BYTES: usize = 8 * 1024 * 1024;

/// How much and how lately one record is used, for ordering suggestions.
pub struct RecordUsage {
    pub uuid: String,
    /// Unix seconds of the last use.
    pub last_used_at: i64,
    /// Site of the last use, empty if it wasn't from a site.
    pub last_host: String,
    pub use_count: u32,
    /// Often-and-lately score as of now: each use adds 1, halving monthly.
    pub score: f64,
}

fn usage_conn(session: &VaultSession) -> Result<rusqlite::Connection, NexxError> {
    database::open_db(
        session
            .db_path
            .to_str()
            .ok_or_else(|| NexxError::StorageError("Invalid vault path".into()))?,
    )
}

fn usage_load(
    session: &VaultSession,
    conn: &rusqlite::Connection,
) -> Result<crate::vault::usage::UsageBook, NexxError> {
    use crate::vault::usage::UsageBook;
    let Some((nonce, ciphertext)) = database::usage_stats_get(conn)? else {
        return Ok(UsageBook::new());
    };
    let Ok(nonce) = <[u8; 24]>::try_from(nonce) else {
        return Ok(UsageBook::new());
    };
    // Unreadable (damaged) usage starts over: it only orders suggestions.
    match decrypt_with_dek(&session.dek, &nonce, &ciphertext, USAGE_AAD) {
        Ok(plain) if plain.len() <= MAX_USAGE_BYTES => Ok(UsageBook::from_bytes(&plain)),
        _ => Ok(UsageBook::new()),
    }
}

fn usage_store(
    session: &VaultSession,
    conn: &rusqlite::Connection,
    book: &crate::vault::usage::UsageBook,
) -> Result<(), NexxError> {
    let plain = Zeroizing::new(
        book.to_bytes()
            .map_err(|e| NexxError::StorageError(format!("Usage encode failed: {e}")))?,
    );
    if plain.len() > MAX_USAGE_BYTES {
        return Err(NexxError::StorageError("Usage book too large".into()));
    }
    let (nonce, ciphertext) = encrypt_with_dek(&session.dek, &plain, USAGE_AAD)?;
    database::usage_stats_set(conn, &nonce, &ciphertext)
}

/// A record is gone for good: forget its usage. Best effort: usage only
/// orders suggestions, so failing here must not fail the delete.
fn usage_forget_in(session: &VaultSession, conn: &rusqlite::Connection, uuid: &str) {
    if let Ok(mut book) = usage_load(session, conn) {
        if book.forget(uuid) {
            let _ = usage_store(session, conn, &book);
        }
    }
}

/// Notes one use of a record (filled, copied, opened, signed in with), from
/// `host` when it came from a site. Never changes the record itself.
pub fn usage_record(uuid: String, host: Option<String>) -> Result<(), NexxError> {
    if !crate::vault::usage::valid_id(&uuid) {
        return Err(NexxError::StorageError("Invalid record id".into()));
    }
    state::with_session(|session| {
        let conn = usage_conn(session)?;
        let mut book = usage_load(session, &conn)?;
        book.record(&uuid, host.as_deref(), now_unix());
        usage_store(session, &conn, &book)
    })
}

/// Every used record with its score as of now, most used first.
pub fn usage_list() -> Result<Vec<RecordUsage>, NexxError> {
    state::with_session(|session| {
        let conn = usage_conn(session)?;
        let book = usage_load(session, &conn)?;
        let now = now_unix();
        let mut out: Vec<RecordUsage> = book
            .entries
            .iter()
            .map(|(id, e)| RecordUsage {
                uuid: id.clone(),
                last_used_at: e.last_used_at,
                last_host: e.last_host.clone(),
                use_count: e.use_count,
                score: crate::vault::usage::decay(e.score, e.score_at, now),
            })
            .collect();
        out.sort_by(|a, b| {
            b.score
                .partial_cmp(&a.score)
                .unwrap_or(std::cmp::Ordering::Equal)
        });
        Ok(out)
    })
}

/// Drops usage of records that no longer exist (purged from the trash).
pub fn usage_prune(live_uuids: Vec<String>) -> Result<u32, NexxError> {
    state::with_session(|session| {
        let conn = usage_conn(session)?;
        let mut book = usage_load(session, &conn)?;
        let live: HashSet<String> = live_uuids.into_iter().collect();
        let removed = book.retain_ids(&live);
        if removed > 0 {
            usage_store(session, &conn, &book)?;
        }
        Ok(removed as u32)
    })
}

/// Forgets one record's usage.
pub fn usage_forget(uuid: String) -> Result<(), NexxError> {
    state::with_session(|session| {
        let conn = usage_conn(session)?;
        let mut book = usage_load(session, &conn)?;
        if book.forget(&uuid) {
            usage_store(session, &conn, &book)?;
        }
        Ok(())
    })
}

/// "Clear usage history": suggestions go back to the vault's own order.
pub fn usage_clear() -> Result<(), NexxError> {
    state::with_session(|session| {
        let conn = usage_conn(session)?;
        database::usage_stats_clear(&conn)
    })
}

/// Encrypt one existing vault record into its NPSSv1 blob without returning its
/// decrypted JSON to Dart.
pub fn sync_encrypt_record(
    item_id: String,
    account_id: Vec<u8>,
    version: i64,
    key_version: i64,
    sync_key: Vec<u8>,
) -> Result<String, NexxError> {
    if account_id.len() != 32 || sync_key.len() != 32 {
        return Err(NexxError::CryptoError(
            "Invalid sync account or key length".into(),
        ));
    }
    let version = u32::try_from(version)
        .map_err(|_| NexxError::CryptoError("Invalid sync item version".into()))?;
    let key_version = u32::try_from(key_version)
        .map_err(|_| NexxError::CryptoError("Invalid sync key version".into()))?;
    let item_uuid = uuid::Uuid::parse_str(&item_id)
        .map_err(|_| NexxError::CryptoError("Invalid sync item UUID".into()))?;
    let sync_key = Zeroizing::new(sync_key);
    let key: Zeroizing<[u8; 32]> = Zeroizing::new(
        sync_key
            .as_slice()
            .try_into()
            .map_err(|_| NexxError::CryptoError("Invalid sync key length".into()))?,
    );
    let account_id = Zeroizing::new(account_id);
    state::with_session(|session| {
        ensure_attachment_sync_ids_for_session(session, &item_id)?;
        let json = Zeroizing::new(export_record_json_for_session(session, &item_id)?.into_bytes());
        encrypt_sync_blob_payload(&account_id, &item_uuid, version, key_version, &key, &json)
    })
}

fn decrypt_sync_item_json(
    item_id: &str,
    version: i64,
    key_version: i64,
    blob: &str,
    account_id: &[u8],
    sync_key: &[u8; 32],
) -> Result<Zeroizing<Vec<u8>>, NexxError> {
    if account_id.len() != 32 {
        return Err(NexxError::CryptoError(
            "Invalid sync account or key length".into(),
        ));
    }
    let version = u32::try_from(version)
        .map_err(|_| NexxError::CryptoError("Invalid sync item version".into()))?;
    let key_version = u32::try_from(key_version)
        .map_err(|_| NexxError::CryptoError("Invalid sync key version".into()))?;
    let item_uuid = uuid::Uuid::parse_str(item_id)
        .map_err(|_| NexxError::CryptoError("Invalid sync item UUID".into()))?;
    if item_uuid.to_string() != item_id {
        return Err(NexxError::CryptoError(
            "Invalid canonical sync item UUID".into(),
        ));
    }
    let envelope = URL_SAFE_NO_PAD
        .decode(blob)
        .map_err(|_| NexxError::CryptoError("Invalid sync item envelope".into()))?;
    if URL_SAFE_NO_PAD.encode(&envelope) != blob
        || !(552..=MAX_SYNC_BLOB_BYTES).contains(&envelope.len())
    {
        return Err(NexxError::CryptoError(
            "Invalid sync item envelope size or encoding".into(),
        ));
    }
    let nonce: [u8; 24] = envelope[..24]
        .try_into()
        .map_err(|_| NexxError::CryptoError("Invalid sync item nonce".into()))?;
    let mut aad = Zeroizing::new(b"NexxPass/SyncBlob/v1".to_vec());
    aad.extend_from_slice(account_id);
    aad.extend_from_slice(item_uuid.as_bytes());
    aad.extend_from_slice(&version.to_be_bytes());
    aad.extend_from_slice(&key_version.to_be_bytes());
    let padded = decrypt_with_dek(sync_key, &nonce, &envelope[24..], &aad)?;
    if padded.len() < 4 {
        return Err(NexxError::CryptoError(
            "Sync item plaintext is too short".into(),
        ));
    }
    let json_len = u32::from_le_bytes([padded[0], padded[1], padded[2], padded[3]]) as usize;
    let json_end = 4usize
        .checked_add(json_len)
        .filter(|end| *end <= padded.len())
        .ok_or_else(|| NexxError::CryptoError("Invalid sync item JSON length".into()))?;
    if padded[json_end..].iter().any(|byte| *byte != 0) {
        return Err(NexxError::CryptoError("Invalid sync item padding".into()));
    }
    Ok(Zeroizing::new(padded[4..json_end].to_vec()))
}

#[derive(serde::Deserialize)]
struct SyncItemKind {
    item_type: Option<String>,
}

#[derive(Debug, Clone, serde::Deserialize, serde::Serialize)]
struct SyncFolderPayload {
    uuid: String,
    name: String,
    #[serde(default)]
    parent_uuid: Option<String>,
    #[serde(default)]
    favorite: bool,
    #[serde(default)]
    created_at: Option<i64>,
    #[serde(default)]
    updated_at: Option<i64>,
}

// ── Sync merge base and quarantine ───────────────────────────────────────

const SYNC_BASE_AAD_PREFIX: &[u8] = b"NexxPass/SyncBase/v1:";

fn sync_base_aad(item_id: &str) -> Vec<u8> {
    let mut aad = SYNC_BASE_AAD_PREFIX.to_vec();
    aad.extend_from_slice(item_id.as_bytes());
    aad
}

/// Seal `pt` as the merge base of its record (DEK-encrypted, bound to its id).
fn save_sync_base(
    conn: &rusqlite::Connection,
    dek: &[u8; 32],
    pt: &RecordPlaintext,
) -> Result<(), NexxError> {
    let json = Zeroizing::new(serde_json::to_vec(pt)?);
    let (nonce, ciphertext) = encrypt_with_dek(dek, &json, &sync_base_aad(&pt.uuid))?;
    database::sync_base_save(conn, &pt.uuid, &nonce, &ciphertext)
}

fn load_sync_base(
    conn: &rusqlite::Connection,
    dek: &[u8; 32],
    item_id: &str,
) -> Result<Option<RecordPlaintext>, NexxError> {
    let Some((nonce, ciphertext)) = database::sync_base_load(conn, item_id)? else {
        return Ok(None);
    };
    let nonce: [u8; 24] = match nonce.as_slice().try_into() {
        Ok(n) => n,
        Err(_) => return Ok(None),
    };
    let Ok(json) = decrypt_with_dek(dek, &nonce, &ciphertext, &sync_base_aad(item_id)) else {
        // An unreadable base only costs the merge its precision: without one,
        // every difference is kept as a conflict copy.
        return Ok(None);
    };
    let pt: RecordPlaintext = serde_json::from_slice(&json)?;
    Ok((pt.uuid == item_id).then_some(pt))
}

/// Best effort: before the first local edit of a synced record, keep its
/// current (last synced) plaintext as the merge base. A missing base is
/// always safe (the merge then preserves both sides), so failures are ignored.
fn capture_sync_base(
    conn: &rusqlite::Connection,
    dek: &[u8; 32],
    header_bytes: &[u8],
    rid: i64,
    uuid: &str,
) {
    let result = (|| -> Result<(), NexxError> {
        if uuid.is_empty()
            || database::sync_version_get(conn, uuid)? <= 0
            || database::sync_base_exists(conn, uuid)?
        {
            return Ok(());
        }
        let raw = database::load_envelope(conn, rid)?;
        if raw.envelope.is_empty() {
            return Ok(());
        }
        let current = decrypt_record_v2(dek, header_bytes, rid as u64, &raw.envelope)?;
        if current.uuid != uuid {
            return Ok(());
        }
        save_sync_base(conn, dek, &current)
    })();
    if let Err(_e) = result {
        debug_eprintln!("[sync] could not capture merge base for {uuid}: {_e}");
    }
}

/// Number of pulled items set aside because this device could not read them.
pub fn sync_quarantine_count() -> Result<i64, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    database::sync_quarantine_count(&conn)
}

/// Compare an authenticated remote item to its local record without returning
/// decrypted item data across the Flutter bridge.
pub fn sync_record_conflicts(
    item_id: String,
    version: i64,
    key_version: i64,
    blob: String,
    account_id: Vec<u8>,
    sync_key: Vec<u8>,
) -> Result<bool, NexxError> {
    let account_id = Zeroizing::new(account_id);
    let sync_key = Zeroizing::new(sync_key);
    let sync_key: Zeroizing<[u8; 32]> = Zeroizing::new(
        sync_key
            .as_slice()
            .try_into()
            .map_err(|_| NexxError::CryptoError("Invalid sync key length".into()))?,
    );
    let json = decrypt_sync_item_json(
        &item_id,
        version,
        key_version,
        &blob,
        &account_id,
        &sync_key,
    )?;
    let kind: SyncItemKind = serde_json::from_slice(&json)?;
    if kind.item_type.as_deref() == Some("folder") {
        return Ok(false);
    }
    let mut remote: RecordPlaintext = serde_json::from_slice(&json)?;
    if remote.uuid != item_id {
        return Err(NexxError::CryptoError(
            "Sync record UUID does not match its envelope".into(),
        ));
    }
    state::with_session(|session| {
        ensure_attachment_sync_ids_for_session(session, &item_id)?;
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let mut local = load_plaintext_by_uuid(&conn, &header, &header_bytes, session, &item_id)?;
        for attachment in &mut local.attachments {
            attachment.aid = 0;
        }
        for attachment in &mut remote.attachments {
            attachment.aid = 0;
        }
        // Timestamps and device-local folder placement are metadata, not
        // credential data. A stale re-import or root-folder filing commonly
        // differs only in created_at/updated_at/folder_uuid; treating that as
        // a conflict would manufacture duplicate "(Conflicted Copy)" records.
        local.created_at = 0;
        local.updated_at = 0;
        local.folder_uuid = None;
        remote.created_at = 0;
        remote.updated_at = 0;
        remote.folder_uuid = None;
        Ok(serde_json::to_vec(&local)? != serde_json::to_vec(&remote)?)
    })
}

/// Canonical identity of a conflict copy, with all volatile metadata removed.
///
/// A repeated conflict for the same item must reuse an existing copy instead of
/// inserting another one. The copy drops attachments and rewrites timestamps,
/// so both sides are normalized before comparison.
fn conflict_copy_payload(pt: &RecordPlaintext, suffix: &str) -> Result<String, NexxError> {
    fn strip_volatile(value: &mut serde_json::Value) {
        match value {
            serde_json::Value::Object(map) => {
                map.remove("aid");
                for child in map.values_mut() {
                    strip_volatile(child);
                }
            }
            serde_json::Value::Array(items) => {
                for child in items {
                    strip_volatile(child);
                }
            }
            _ => {}
        }
    }

    let mut value = serde_json::to_value(pt)?;
    if let Some(map) = value.as_object_mut() {
        for key in [
            "uuid",
            "created_at",
            "updated_at",
            "trashed_at",
            "folder_uuid",
        ] {
            map.remove(key);
        }
        if let Some(title) = map.get_mut("title").and_then(|title| title.as_str()) {
            let mut title = title.trim().to_string();
            let suffix = suffix.trim();
            while !suffix.is_empty() {
                match title.strip_suffix(suffix) {
                    Some(stripped) => title = stripped.trim().to_string(),
                    None => break,
                }
            }
            map.insert("title".to_string(), serde_json::Value::String(title));
        }
        // Conflict copies deliberately carry no attachments. Ignore them on
        // both sides so attachment metadata cannot manufacture a new copy.
        map.insert(
            "attachments".to_string(),
            serde_json::Value::Array(Vec::new()),
        );
    }
    strip_volatile(&mut value);
    Ok(serde_json::to_string(&value)?)
}

/// Non-secret duplicate-detection fingerprint for one unlocked vault record.
#[derive(Debug, Clone)]
pub struct SyncRecordFingerprint {
    pub uuid: String,
    pub title: String,
    pub fingerprint: String,
}

/// Computes canonical content fingerprints for every non-trashed record in a
/// single SQLite read and single FFI call. Plaintext never crosses the bridge:
/// only `(uuid, title, blake3_hex)` is returned.
pub fn sync_record_duplicate_fingerprints(
    title_suffix: String,
) -> Result<Vec<SyncRecordFingerprint>, NexxError> {
    let suffix = title_suffix.trim().to_string();
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
        let mut out = Vec::with_capacity(stored.len());
        for item in stored {
            if item.plaintext.trashed_at.is_some() {
                continue;
            }
            let canonical = conflict_copy_payload(&item.plaintext, &suffix)?;
            let fingerprint = blake3::hash(canonical.as_bytes()).to_hex().to_string();
            out.push(SyncRecordFingerprint {
                uuid: item.plaintext.uuid.clone(),
                title: item.plaintext.title.clone(),
                fingerprint,
            });
        }
        Ok(out)
    })
}

/// Materialize an authoritative remote record as a local-only conflict copy
/// with a fresh UUID. Plaintext never leaves Rust. Returns `None` for folders.
///
/// If an identical conflict copy already exists, its UUID is returned instead
/// of inserting another duplicate. This closes the loop where a stale
/// re-import produced one new `(Conflicted Copy)` per sync cycle while the
/// conflict store only remembered the newest copy.
pub fn sync_materialize_conflict_copy(
    item_id: String,
    version: i64,
    key_version: i64,
    blob: String,
    account_id: Vec<u8>,
    sync_key: Vec<u8>,
    title_suffix: String,
) -> Result<Option<String>, NexxError> {
    let account_id = Zeroizing::new(account_id);
    let sync_key = Zeroizing::new(sync_key);
    let sync_key: Zeroizing<[u8; 32]> = Zeroizing::new(
        sync_key
            .as_slice()
            .try_into()
            .map_err(|_| NexxError::CryptoError("Invalid sync key length".into()))?,
    );
    let json = decrypt_sync_item_json(
        &item_id,
        version,
        key_version,
        &blob,
        &account_id,
        &sync_key,
    )?;
    let kind: SyncItemKind = serde_json::from_slice(&json)?;
    if kind.item_type.as_deref() == Some("folder") {
        return Ok(None);
    }
    let remote: RecordPlaintext = serde_json::from_slice(&json)?;
    if remote.uuid != item_id {
        return Err(NexxError::CryptoError(
            "Sync record UUID does not match its envelope".into(),
        ));
    }
    let suffix = title_suffix.trim().to_string();
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;
        let tx = conn.transaction()?;
        let uuid =
            materialize_conflict_copy_in(&tx, session, &header, &header_bytes, remote, &suffix)?;
        tx.commit()?;
        session.invalidate_projection_cache();
        Ok(Some(uuid))
    })
}

/// Insert `remote` as a local-only conflict copy with a fresh UUID inside the
/// caller's transaction, or return the UUID of an identical existing copy.
fn materialize_conflict_copy_in(
    conn: &rusqlite::Connection,
    session: &VaultSession,
    header: &VaultHeader,
    header_bytes: &[u8],
    mut remote: RecordPlaintext,
    suffix: &str,
) -> Result<String, NexxError> {
    let canonical_remote = conflict_copy_payload(&remote, suffix)?;
    if !suffix.is_empty() {
        for stored in load_all_decrypted(conn, header, header_bytes, &session.dek)? {
            let pt = &stored.plaintext;
            if !pt.title.contains(suffix) {
                continue;
            }
            if conflict_copy_payload(pt, suffix)? == canonical_remote {
                return Ok(pt.uuid.clone());
            }
        }
    }
    let now = now_unix();
    let new_uuid = uuid::Uuid::new_v4().to_string();
    remote.uuid = new_uuid.clone();
    remote.created_at = now;
    remote.updated_at = now;
    remote.trashed_at = None;
    remote.attachments.clear();
    if !suffix.is_empty() {
        let mut base_title = remote.title.trim().to_string();
        while let Some(stripped) = base_title.strip_suffix(suffix) {
            base_title = stripped.trim().to_string();
        }
        remote.title = format!("{} {}", base_title, suffix);
    }
    if let Some(folder_uuid) = remote.folder_uuid.clone() {
        let folders = load_folders_decrypted(conn, header_bytes, &session.dek)?;
        if !folders.iter().any(|(_, f)| f.uuid == folder_uuid) {
            remote.folder_uuid = None;
        }
    }
    validate_record_payload(&remote)?;
    let rid = database::insert_envelope(conn, &[])?;
    rewrite_record_v2_synced(conn, &session.dek, header_bytes, rid, &remote)?;
    if let Ok(mut index) = session.record_index.lock() {
        index.insert(new_uuid.clone(), rid);
    }
    Ok(new_uuid)
}

/// A pulled page after decryption, plaintext kept inside Rust.
struct DecryptedSyncItems {
    records: Vec<RecordPlaintext>,
    /// Index into the page's items for each entry of `records`.
    record_items: Vec<usize>,
    folders: Vec<SyncFolderPayload>,
    record_results: Vec<SyncPullRecord>,
    /// Items that could not be read: (index into the page, reason).
    quarantined: Vec<(usize, String)>,
}

fn parse_sync_keys(sync_keys: Vec<Vec<u8>>) -> Result<Vec<Zeroizing<[u8; 32]>>, NexxError> {
    sync_keys
        .into_iter()
        .map(|key| {
            let key = Zeroizing::new(key);
            let key: [u8; 32] = key
                .as_slice()
                .try_into()
                .map_err(|_| NexxError::CryptoError("Invalid sync key length".into()))?;
            Ok(Zeroizing::new(key))
        })
        .collect()
}

enum ItemFailure {
    /// The envelope did not authenticate under the key we hold.
    Decrypt(NexxError),
    /// It authenticated but the content is not a valid item.
    Content(NexxError),
}

enum DecryptedItem {
    Folder(SyncFolderPayload),
    Record(Box<RecordPlaintext>, SyncPullRecord),
}

fn decrypt_one_sync_item(
    item: &SyncPullItem,
    account_id: &[u8],
    sync_key: &[u8; 32],
) -> Result<DecryptedItem, ItemFailure> {
    let json = decrypt_sync_item_json(
        &item.item_id,
        item.version,
        item.key_version,
        &item.blob,
        account_id,
        sync_key,
    )
    .map_err(ItemFailure::Decrypt)?;
    let content = |e: NexxError| ItemFailure::Content(e);
    let kind: SyncItemKind = serde_json::from_slice(&json)
        .map_err(NexxError::from)
        .map_err(content)?;
    if kind.item_type.as_deref() == Some("folder") {
        let folder: SyncFolderPayload = serde_json::from_slice(&json)
            .map_err(NexxError::from)
            .map_err(content)?;
        if folder.uuid != item.item_id {
            return Err(content(NexxError::CryptoError(
                "Sync folder UUID does not match its envelope".into(),
            )));
        }
        return Ok(DecryptedItem::Folder(folder));
    }
    let record: RecordPlaintext = serde_json::from_slice(&json)
        .map_err(NexxError::from)
        .map_err(content)?;
    if record.uuid != item.item_id {
        return Err(content(NexxError::CryptoError(
            "Sync record UUID does not match its envelope".into(),
        )));
    }
    let attachments = record
        .attachments
        .iter()
        .map(|attachment| {
            Ok(SyncPullAttachment {
                attachment_id: attachment.sync_id.clone(),
                filename: attachment.filename.clone(),
                mime: attachment.mime.clone(),
                size: i64::try_from(attachment.size)
                    .map_err(|_| NexxError::CryptoError("Invalid sync attachment size".into()))?,
                created_at: attachment.created_at,
            })
        })
        .collect::<Result<Vec<_>, NexxError>>()
        .map_err(content)?;
    let result = SyncPullRecord {
        record_id: record.uuid.clone(),
        attachments,
    };
    Ok(DecryptedItem::Record(Box::new(record), result))
}

/// Decrypts a pull page without touching SQLite. Plaintext stays inside Rust.
///
/// One unreadable item does not block the page: it is reported in
/// `quarantined` and the rest import. The exception is a page in which
/// *nothing* authenticates: that points at a wrong or missing sync key, not
/// at one corrupt item, so the page fails and the cursor does not advance.
fn decrypt_sync_items(
    items: &[SyncPullItem],
    account_id: &[u8],
    sync_keys: &[Zeroizing<[u8; 32]>],
) -> Result<DecryptedSyncItems, NexxError> {
    if items.len() > 250 || items.len() != sync_keys.len() || account_id.len() != 32 {
        return Err(NexxError::CryptoError("Invalid sync pull batch".into()));
    }

    let mut out = DecryptedSyncItems {
        records: Vec::new(),
        record_items: Vec::new(),
        folders: Vec::new(),
        record_results: Vec::new(),
        quarantined: Vec::new(),
    };
    let mut first_decrypt_error: Option<NexxError> = None;
    let mut any_authenticated = false;
    for (index, (item, sync_key)) in items.iter().zip(sync_keys).enumerate() {
        let describe = |error: &NexxError| {
            format!(
                "Sync batch item {} (version {}, key version {}): {error}",
                index + 1,
                item.version,
                item.key_version
            )
        };
        match decrypt_one_sync_item(item, account_id, sync_key) {
            Ok(DecryptedItem::Folder(folder)) => {
                any_authenticated = true;
                out.folders.push(folder);
            }
            Ok(DecryptedItem::Record(record, result)) => {
                any_authenticated = true;
                out.records.push(*record);
                out.record_items.push(index);
                out.record_results.push(result);
            }
            Err(ItemFailure::Content(error)) => {
                any_authenticated = true;
                out.quarantined.push((index, describe(&error)));
            }
            Err(ItemFailure::Decrypt(error)) => {
                let reason = describe(&error);
                if first_decrypt_error.is_none() {
                    first_decrypt_error = Some(NexxError::CryptoError(reason.clone()));
                }
                out.quarantined.push((index, reason));
            }
        }
    }
    if !any_authenticated {
        if let Some(error) = first_decrypt_error {
            return Err(error);
        }
    }
    Ok(out)
}

/// Keep unreadable items sealed in the quarantine table, and drop older
/// quarantined versions of items that now read fine.
fn record_quarantine(
    conn: &rusqlite::Connection,
    items: &[SyncPullItem],
    decrypted: &DecryptedSyncItems,
) -> Result<(), NexxError> {
    let now = now_unix();
    for (index, reason) in &decrypted.quarantined {
        let item = &items[*index];
        debug_eprintln!("[sync] quarantined {}: {reason}", item.item_id);
        database::sync_quarantine_add(
            conn,
            &item.item_id,
            item.version,
            item.key_version,
            &item.blob,
            reason,
            now,
        )?;
    }
    for record in &decrypted.records {
        database::sync_quarantine_remove_item(conn, &record.uuid)?;
    }
    for folder in &decrypted.folders {
        database::sync_quarantine_remove_item(conn, &folder.uuid)?;
    }
    Ok(())
}

/// Reconcile pulled records with this device's unsynced edits before import.
///
/// For a record with a pending local `put`, the remote version is merged into
/// the local one field by field ([`three_way_merge`]) against the merge base.
/// When the local side contributes anything, the merged record is written
/// locally, the outbox row is re-encrypted on top of the remote version (so
/// the push is a fast-forward, not a conflict), the remote version becomes
/// the new base, and the record is removed from the import list. A part both
/// sides changed differently keeps the local value and the remote version is
/// kept as a conflict copy. Nothing is dropped.
///
/// A pending local delete loses to a remote edit (the record comes back),
/// which never loses data.
///
/// Records with no pending edit import as before and lose any stale base.
fn reconcile_pulled_records_with_pending_edits(
    items: &[SyncPullItem],
    account_id: &[u8],
    sync_keys: &[Zeroizing<[u8; 32]>],
    decrypted: &mut DecryptedSyncItems,
) -> Result<(), NexxError> {
    use crate::vault::sync_merge::three_way_merge;

    if decrypted.records.is_empty() {
        return Ok(());
    }
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        if !header_is_v2(&header) {
            return Ok(());
        }
        let tx = conn.transaction()?;
        let mut keep_local: HashSet<String> = HashSet::new();
        let mut adopt_remote_attachments: HashSet<String> = HashSet::new();
        let mut wrote = false;
        for (pos, remote) in decrypted.records.iter().enumerate() {
            let item = &items[decrypted.record_items[pos]];
            let Some(row) = database::sync_outbox_get_for_item(&tx, &remote.uuid)? else {
                database::sync_base_remove(&tx, &remote.uuid)?;
                continue;
            };
            if row.op != "put" {
                database::sync_outbox_acknowledge(&tx, std::slice::from_ref(&row.operation_id))?;
                database::sync_base_remove(&tx, &remote.uuid)?;
                continue;
            }
            let local =
                match load_plaintext_by_uuid(&tx, &header, &header_bytes, session, &remote.uuid) {
                    Ok(local) => local,
                    Err(NexxError::RecordNotFound) => {
                        database::sync_base_remove(&tx, &remote.uuid)?;
                        continue;
                    }
                    Err(e) => return Err(e),
                };
            let base = load_sync_base(&tx, &session.dek, &remote.uuid)?;
            let outcome = three_way_merge(base.as_ref(), &local, remote)?;

            let merged_json = serde_json::to_value(&outcome.merged)?;
            let remote_json = serde_json::to_value(remote)?;
            if !outcome.conflicted && merged_json == remote_json {
                // The local edit adds nothing the remote version lacks: let
                // the remote version import and retire the pending push.
                database::sync_outbox_acknowledge(&tx, std::slice::from_ref(&row.operation_id))?;
                database::sync_base_remove(&tx, &remote.uuid)?;
                continue;
            }

            // Store the merge locally. Attachment refs must stay the local
            // rows; a remote-only attachment change is adopted by the normal
            // attachment pull afterwards.
            let mut stored_pt = outcome.merged.clone();
            stored_pt.attachments = local.attachments.clone();
            validate_record_payload(&stored_pt)?;
            let rid = session
                .record_index
                .lock()
                .ok()
                .and_then(|index| index.get(&remote.uuid).copied())
                .ok_or(NexxError::RecordNotFound)?;
            rewrite_record_v2_synced(&tx, &session.dek, &header_bytes, rid, &stored_pt)?;

            if outcome.conflicted {
                materialize_conflict_copy_in(
                    &tx,
                    session,
                    &header,
                    &header_bytes,
                    remote.clone(),
                    "(Conflicted Copy)",
                )?;
            }

            // Re-encrypt the pending push on top of the remote version.
            let item_uuid = uuid::Uuid::parse_str(&remote.uuid)
                .map_err(|_| NexxError::CryptoError("Invalid sync item UUID".into()))?;
            let next_version = u32::try_from(item.version + 1)
                .map_err(|_| NexxError::CryptoError("Invalid sync item version".into()))?;
            let key_version = u32::try_from(item.key_version)
                .map_err(|_| NexxError::CryptoError("Invalid sync key version".into()))?;
            let mut outgoing = outcome.merged.clone();
            if !outcome.attachments_from_remote {
                outgoing.attachments = local.attachments.clone();
            }
            let json = Zeroizing::new(serde_json::to_vec(&outgoing)?);
            let blob = encrypt_sync_blob_payload(
                account_id,
                &item_uuid,
                next_version,
                key_version,
                &sync_keys[decrypted.record_items[pos]],
                &json,
            )?;
            database::sync_outbox_save(
                &tx,
                &database::SyncMutationRow {
                    operation_id: uuid::Uuid::new_v4().to_string(),
                    op: "put".to_string(),
                    item_id: remote.uuid.clone(),
                    base_version: item.version,
                    key_version: item.key_version,
                    blob: Some(blob),
                    created_at: row.created_at,
                },
            )?;
            // The remote version is now the common ancestor of the local edit.
            save_sync_base(&tx, &session.dek, remote)?;

            if outcome.attachments_from_remote {
                adopt_remote_attachments.insert(remote.uuid.clone());
            }
            keep_local.insert(remote.uuid.clone());
            wrote = true;
        }
        tx.commit()?;
        if wrote {
            session.invalidate_projection_cache();
        }

        if !keep_local.is_empty() {
            let mut kept_records = Vec::with_capacity(decrypted.records.len());
            let mut kept_items = Vec::with_capacity(decrypted.records.len());
            for (record, index) in decrypted
                .records
                .drain(..)
                .zip(decrypted.record_items.drain(..))
            {
                if !keep_local.contains(&record.uuid) {
                    kept_records.push(record);
                    kept_items.push(index);
                }
            }
            decrypted.records = kept_records;
            decrypted.record_items = kept_items;
            // Only a remote-only attachment change still needs the pull to
            // fetch and reconcile blobs for a merged record.
            decrypted.record_results.retain(|r| {
                !keep_local.contains(&r.record_id)
                    || adopt_remote_attachments.contains(&r.record_id)
            });
        }
        Ok(())
    })
}

#[derive(serde::Serialize)]
struct SyncImportPayload<'a> {
    format: &'static str,
    version: u8,
    folders: &'a [SyncFolderPayload],
    records: &'a [RecordPlaintext],
}

/// Decrypt and import a pull page in Rust. Item plaintext and record fields
/// never cross the Flutter bridge; only IDs and attachment metadata return.
pub fn sync_decrypt_and_import_batch(
    items: Vec<SyncPullItem>,
    account_id: Vec<u8>,
    sync_keys: Vec<Vec<u8>>,
) -> Result<Vec<SyncPullRecord>, NexxError> {
    let account_id = Zeroizing::new(account_id);
    let sync_keys = parse_sync_keys(sync_keys)?;
    let mut decrypted = decrypt_sync_items(&items, &account_id, &sync_keys)?;
    {
        let path = db_path()?;
        let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
        record_quarantine(&conn, &items, &decrypted)?;
    }
    reconcile_pulled_records_with_pending_edits(&items, &account_id, &sync_keys, &mut decrypted)?;
    let DecryptedSyncItems {
        records,
        folders,
        record_results,
        ..
    } = decrypted;
    if records.is_empty() && folders.is_empty() {
        return Ok(record_results);
    }
    let payload = Zeroizing::new(serde_json::to_vec(&SyncImportPayload {
        format: "nexxpass",
        version: 1,
        folders: &folders,
        records: &records,
    })?);
    apply_import_inner(
        payload.to_vec(),
        ImportFormat::NexxPassJson,
        Vec::new(),
        None,
        true,
        &folders,
        None,
        true,
    )?;
    Ok(record_results)
}

/// Decrypt, import and durably commit one pull page in a single SQLite
/// transaction. Imported records/folders, item versions, the pull checkpoint,
/// continuation token and digest state all commit together; the caller may ACK
/// the page only after this function returns.
pub fn sync_commit_pull_page(
    items: Vec<SyncPullItem>,
    account_id: Vec<u8>,
    sync_keys: Vec<Vec<u8>>,
    commit: SyncPullPageCommit,
) -> Result<Vec<SyncPullRecord>, NexxError> {
    let account_id = Zeroizing::new(account_id);
    let sync_keys = parse_sync_keys(sync_keys)?;
    let mut decrypted = decrypt_sync_items(&items, &account_id, &sync_keys)?;
    {
        // Quarantine first: if the import below fails the page is retried and
        // the (idempotent) quarantine rows are simply rewritten.
        let path = db_path()?;
        let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
        record_quarantine(&conn, &items, &decrypted)?;
    }
    // Merge before import. If the process dies between the two, the page is
    // pulled again and the merge is idempotent: the base is now the remote
    // version and the local record already holds the merge.
    reconcile_pulled_records_with_pending_edits(&items, &account_id, &sync_keys, &mut decrypted)?;
    let DecryptedSyncItems {
        records,
        folders,
        record_results,
        ..
    } = decrypted;
    if records.is_empty() && folders.is_empty() {
        // No vault rows to import, but the cursor still has to advance before
        // the page is ACKed. Use the same transaction as a normal import.
        let path = db_path()?;
        let mut conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
        let tx = conn.transaction()?;
        commit_pull_page_state(&tx, &commit)?;
        tx.commit()?;
        return Ok(record_results);
    }
    let payload = Zeroizing::new(serde_json::to_vec(&SyncImportPayload {
        format: "nexxpass",
        version: 1,
        folders: &folders,
        records: &records,
    })?);
    apply_import_inner(
        payload.to_vec(),
        ImportFormat::NexxPassJson,
        Vec::new(),
        None,
        true,
        &folders,
        Some(&commit),
        true,
    )?;
    Ok(record_results)
}

fn commit_pull_page_state(
    conn: &rusqlite::Connection,
    commit: &SyncPullPageCommit,
) -> Result<(), NexxError> {
    let mut digest_updates = Vec::with_capacity(commit.version_updates.len());
    for version in &commit.version_updates {
        if version.version <= 0 {
            continue;
        }
        let current = database::sync_version_get(conn, &version.item_id)?;
        if version.version > current {
            database::sync_version_set(conn, &version.item_id, version.version, now_unix())?;
        }
        digest_updates.push((version.item_id.clone(), version.version, !version.deleted));
    }
    let digest = database::sync_digest_apply(conn, &digest_updates)?;
    database::sync_state_commit_pull(
        conn,
        commit.checkpoint_seq,
        &commit.continuation_token,
        commit.pull_progress,
        &digest,
    )
}

/// The configured master-password re-verification interval in days (7/14/30).
pub fn reverification_interval_days() -> Result<i32, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let meta = database::load_app_meta(&conn)?;
    Ok(meta.reverify_interval_days as i32)
}

/// Set the master-password re-verification interval in days.
pub fn set_reverification_interval_days(days: i32) -> Result<(), NexxError> {
    let days = days.clamp(7, 30) as i64;
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let mut meta = database::load_app_meta(&conn)?;
    meta.reverify_interval_days = days;
    database::save_app_meta(&conn, &meta)?;
    Ok(())
}

/// Whether the device credential (PIN/pattern) may gate the Keystore key in
/// place of a biometric. Default: false.
pub fn pin_fallback_enabled() -> Result<bool, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let meta = database::load_app_meta(&conn)?;
    Ok(meta.pin_fallback_enabled != 0)
}

/// Enable or disable device-PIN fallback for future biometric enrolments.
pub fn set_pin_fallback_enabled(enabled: bool) -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let mut meta = database::load_app_meta(&conn)?;
    meta.pin_fallback_enabled = i64::from(enabled);
    database::save_app_meta(&conn, &meta)?;
    Ok(())
}

// ── Unlock-attempt throttling ────────────────────────────────────────────────

/// The tunable unlock-attempt throttling policy. See `crate::vault::throttle`.
///
/// Values are clamped by Rust on the way in, so an out-of-range setting can
/// never disable the throttle; read the policy back after setting it to see
/// what was actually stored.
#[derive(Debug, Clone, Copy)]
pub struct UnlockPolicyConfig {
    /// Consecutive failed attempts allowed with no delay at all.
    pub free_attempts: i32,
    /// Delay after the first failure past the grace window, in seconds.
    pub base_delay_secs: i64,
    /// Ceiling for the backoff delay, in seconds.
    pub max_delay_secs: i64,
}

impl From<throttle::UnlockPolicy> for UnlockPolicyConfig {
    fn from(policy: throttle::UnlockPolicy) -> Self {
        Self {
            free_attempts: policy.free_attempts as i32,
            base_delay_secs: policy.base_delay_secs as i64,
            max_delay_secs: policy.max_delay_secs as i64,
        }
    }
}

impl From<UnlockPolicyConfig> for throttle::UnlockPolicy {
    fn from(config: UnlockPolicyConfig) -> Self {
        throttle::UnlockPolicy {
            free_attempts: config.free_attempts.max(0) as u32,
            base_delay_secs: config.base_delay_secs.max(0) as u64,
            max_delay_secs: config.max_delay_secs.max(0) as u64,
        }
        .normalized()
    }
}

/// The current lockout state, for display on the unlock screen.
#[derive(Debug, Clone, Copy)]
pub struct UnlockThrottleState {
    /// Consecutive failed verifications so far.
    pub failed_attempts: i32,
    /// Unix seconds before which attempts are refused; 0 = not throttled.
    pub locked_until: i64,
    /// Seconds remaining before the next attempt is accepted (0 = now).
    pub retry_after_secs: i64,
    /// Attempts left before a delay begins.
    pub free_attempts_remaining: i32,
    /// The policy in force.
    pub policy: UnlockPolicyConfig,
}

/// The unlock-throttling policy in force for the registered vault.
///
/// Readable while locked: it holds no secrets, and the unlock screen needs it
/// to explain the countdown.
pub fn unlock_policy() -> Result<UnlockPolicyConfig, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    Ok(unlock_policy_for(&conn)?.into())
}

/// Replace the unlock-throttling policy.
///
/// **Requires an unlocked session.** The policy lives in the plaintext
/// `app_meta` row, so without this gate anyone able to drive the UI at a locked
/// vault could raise `free_attempts` and switch the throttle off — defeating
/// precisely what it exists to protect. Requiring the master password to weaken
/// the master-password throttle costs nothing legitimate: the only caller is the
/// settings screen, and a user there is unlocked by definition.
pub fn set_unlock_policy(policy: UnlockPolicyConfig) -> Result<(), NexxError> {
    let policy: throttle::UnlockPolicy = policy.into();
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let mut meta = database::load_app_meta(&conn)?;
        meta.set_unlock_policy(policy);
        database::save_app_meta(&conn, &meta)?;
        Ok(())
    })
}

/// Current lockout state for the registered vault.
///
/// Readable while locked, so the unlock screen can say "try again in N s"
/// instead of reporting a wrong password for an attempt that never ran.
pub fn unlock_throttle_state() -> Result<UnlockThrottleState, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let meta = database::load_app_meta(&conn)?;
    let policy = meta.unlock_policy();
    let failures = meta.unlock_fail_count.max(0) as u32;
    Ok(UnlockThrottleState {
        failed_attempts: failures as i32,
        locked_until: meta.unlock_locked_until,
        retry_after_secs: policy.retry_after_secs(now_unix(), meta.unlock_locked_until) as i64,
        free_attempts_remaining: policy.free_attempts_remaining(failures) as i32,
        policy: policy.into(),
    })
}

// ── Password generation ───────────────────────────────────────────────────────

/// Generate a random password.
pub fn generate_password(opts: PasswordGeneratorOptions) -> Result<String, NexxError> {
    let gen_opts = GenOpts {
        length: opts.length.clamp(8, 128) as usize,
        use_uppercase: opts.use_uppercase,
        use_lowercase: opts.use_lowercase,
        use_digits: opts.use_digits,
        use_symbols: opts.use_symbols,
        exclude_ambiguous: opts.exclude_ambiguous,
    };
    let result = generator::generate_password(&gen_opts)?;
    Ok(result.as_str().to_string())
}

/// Generate a passphrase from the vendored EFF Large wordlist.
///
/// Each word is an independent uniform draw from 7,776 words, so the phrase
/// carries `word_count × log₂(7776)` ≈ `word_count × 12.93` bits of entropy.
/// Use [`passphrase_entropy_bits`] to display an honest strength figure.
pub fn generate_passphrase(opts: PassphraseGeneratorOptions) -> Result<String, NexxError> {
    let gen_opts = generator::PassphraseOptions {
        word_count: opts.word_count.max(0) as usize,
        separator: opts.separator,
        include_number: opts.include_number,
        capitalize: opts.capitalize,
    };
    let result = generator::generate_passphrase(&gen_opts)?;
    Ok(result.as_str().to_string())
}

/// Entropy, in bits, of a passphrase with the given shape.
///
/// Kept separate from [`estimate_strength`]: the character-class model used
/// there assumes an attacker brute-forces every character position, which
/// overstates a passphrase. Word-draw entropy is the correct figure here.
pub fn passphrase_entropy_bits(word_count: i32, include_number: bool) -> f64 {
    generator::passphrase_entropy_bits(word_count.max(0) as usize, include_number)
}

/// Estimate password strength. Advisory only.
pub fn estimate_strength(password: String) -> Result<PasswordStrengthReport, NexxError> {
    let report = generator::estimate_strength(&password);
    Ok(PasswordStrengthReport {
        score: report.score as i32,
        crack_time_display: report.crack_time_display,
        feedback: report.feedback,
    })
}

// ── Password health (analytics) ───────────────────────────────────────────

/// One entry in the health report: enough for the screen to identify and open
/// it, plus the verdict. **Never carries the password** — nothing that could
/// leak a secret crosses this boundary, only what the screen displays.
#[derive(Debug, Clone, PartialEq)]
pub struct PasswordHealthItem {
    pub uuid: String,
    pub title: String,
    pub username: String,
    /// Core strength score: 0 = guessable in seconds … 4 = very strong.
    pub score: i32,
    /// How long a brute-force attacker would need, in the generator's words.
    pub crack_time: String,
    pub has_two_factor: bool,
}

/// Entries that all share one password (two or more), biggest group first.
#[derive(Debug, Clone, PartialEq)]
pub struct PasswordReuseGroup {
    pub items: Vec<PasswordHealthItem>,
}

/// Aggregated report behind the password-analytics screen.
#[derive(Debug, Clone, PartialEq)]
pub struct PasswordHealth {
    /// Login records with a non-empty password — the denominator for the
    /// strength and reuse figures.
    pub total: i32,
    /// Login records with no password at all (nothing to audit).
    pub empty: i32,
    /// Strength histogram, index 0..=4: `score_counts[0]` is the weakest.
    pub score_counts: Vec<i32>,
    /// Score 0..=1 — guessable in practice, weakest first.
    pub weak: Vec<PasswordHealthItem>,
    /// Passwords reused by two or more entries, largest group first.
    pub reused: Vec<PasswordReuseGroup>,
    /// How many entries the [Self::reused] groups cover.
    pub reused_count: i32,
    /// Login records with no authenticator key.
    pub no_two_factor: i32,
}

/// Audit every login's password without ever returning one.
///
/// Requires an unlocked session. Strength comes from the same generator the
/// create-vault screen uses, so "weak" here means exactly what the meter
/// there means. Reuse is detected by hashing each password first: the hash
/// never leaves this function, and the plaintext is dropped as soon as the
/// groups are built.
pub fn password_health() -> Result<PasswordHealth, NexxError> {
    state::with_session(|session| {
        if let Ok(guard) = session.health_cache.lock() {
            if let Some(cached) = &*guard {
                return Ok(cached.clone());
            }
        }

        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
        warm_session_caches(session, &stored);

        if let Ok(guard) = session.health_cache.lock() {
            if let Some(cached) = &*guard {
                return Ok(cached.clone());
            }
        }

        Ok(compute_password_health(&stored))
    })
}

fn compute_password_health(stored: &[StoredRecord]) -> PasswordHealth {
    let mut total = 0i32;
    let mut empty = 0i32;
    let mut no_two_factor = 0i32;
    let mut score_counts = vec![0i32; 5];
    let mut items: Vec<PasswordHealthItem> = Vec::new();
    let mut by_password: HashMap<[u8; 32], Vec<usize>> = HashMap::new();

    for s in stored {
        if s.plaintext.trashed_at.is_some() {
            continue;
        }
        let pt = &s.plaintext;
        if pt.record_type != stored::RecordType::Login {
            continue;
        }
        let Some(login) = pt.login.as_ref() else {
            continue;
        };
        let has_two_factor = login.totp.as_deref().is_some_and(|k| !k.is_empty());
        if !has_two_factor {
            no_two_factor += 1;
        }
        if login.password.is_empty() {
            empty += 1;
            continue;
        }
        total += 1;
        let report = generator::estimate_strength(&login.password);
        let score = i32::from(report.score.min(4));
        score_counts[score as usize] += 1;
        let key = *blake3::hash(login.password.as_bytes()).as_bytes();
        items.push(PasswordHealthItem {
            uuid: pt.uuid.clone(),
            title: pt.title.clone(),
            username: login.username.clone(),
            score,
            crack_time: report.crack_time_display,
            has_two_factor,
        });
        by_password.entry(key).or_default().push(items.len() - 1);
    }

    let mut weak: Vec<PasswordHealthItem> =
        items.iter().filter(|i| i.score <= 1).cloned().collect();
    weak.sort_by(|a, b| a.score.cmp(&b.score).then_with(|| a.title.cmp(&b.title)));

    let mut reused: Vec<PasswordReuseGroup> = by_password
        .values()
        .filter(|idxs| idxs.len() > 1)
        .map(|idxs| PasswordReuseGroup {
            items: idxs.iter().map(|&i| items[i].clone()).collect(),
        })
        .collect();
    reused.sort_by(|a, b| {
        b.items
            .len()
            .cmp(&a.items.len())
            .then_with(|| a.items[0].title.cmp(&b.items[0].title))
    });
    let reused_count = reused.iter().map(|g| g.items.len() as i32).sum();

    PasswordHealth {
        total,
        empty,
        score_counts,
        weak,
        reused,
        reused_count,
        no_two_factor,
    }
}

// ── Autofill (Task 4) ───────────────────────────────────────────────────────

/// Scheme prefix marking a stored URI as an Android app identity rather than a
/// website. Mirrors the `androidapp://` convention 1Password and Bitwarden use.
const ANDROID_APP_SCHEME: &str = "androidapp://";

/// A record summary suitable for autofill (no password — fetched separately).
#[derive(Debug, Clone)]
pub struct AutofillRecord {
    pub uuid: String,
    pub title: String,
    pub username: String,
    pub url: Option<String>,
    /// How well this record matches the query (0 = weak, 100 = exact).
    /// The autofill service uses it to rank datasets so the best match is
    /// offered first instead of vault order.
    pub match_score: i32,
    /// `"login"` or `"card"`. The service only offers a card on a form it has
    /// classified as a card form, and never a login on one.
    pub record_type: String,
    /// Card brand, when this is a card. Lets the service label a chip without
    /// decrypting the number.
    pub card_brand: Option<String>,
    /// Whether the user starred this entry. It never outranks a better site
    /// match (a favourite for another host must not beat an exact match), but
    /// it breaks ties — so with several logins for one app, the favourite is
    /// offered first.
    pub favorite: bool,
}

/// Return records matching a domain and/or Android package name, best match
/// first.
///
/// Requires an unlocked session. Returns only non-sensitive summary fields;
/// the password is fetched separately via [`fill_record_password`] after the
/// user explicitly selects a dataset.
///
/// Matching strategy:
/// - **Domain** (browsers): case-insensitive, strips scheme/path/port. Exact
///   host ranks highest, then subdomains of the same host name, then the same
///   registrable domain (eTLD+1, Public Suffix List). Bare labels are never
///   compared, so `foo.github.io` does not match `bar.github.io` and
///   `brand.co.uk` does not match `brand.de`.
/// - **Title** (records without a usable URL): a hostname-shaped title is
///   matched like a URL; a bare word ("GitHub") matches the query's primary
///   label at a lower rank.
/// - **Notes**: only a low-rank fallback, and only when the record's own URL
///   does not disagree with the query.
/// - **URIs**: the primary path. Every entry on the record is matched
///   independently, each under its own match mode, and the best one wins.
/// - **Package** (native apps, no queried domain): an `androidapp://` URI for the package
///   URI ranks highest, then the package string in title/URL, then — only when
///   the record's URL agrees — the app label extracted from the package
///   ("com.spotify.music" → "spotify").
///
/// When `domain` is non-empty the request identifies itself as a website, and
/// `package` is ignored entirely: the app that *delivered* a page (browser,
/// WebView host) says nothing about which site's credential may be filled —
/// browsers change, sites stay. Package identity therefore exists only for
/// native-app requests, which carry no domain.
///
/// Both parameters are optional; pass empty string to skip that match type.
pub fn fill_records_for_domain(
    domain: String,
    package: String,
    form_kind: String,
) -> Result<Vec<AutofillRecord>, NexxError> {
    let normalised_domain = if domain.is_empty() {
        String::new()
    } else {
        normalise_domain(&domain)
    };
    // `package` is a bare package name, or the Android facet form
    // `android://<cert digest>[,<digest>…]@<package>` when the caller read the
    // app's signing certificates (see [`parse_app_caller`]).
    let caller = parse_app_caller(&package);
    let pkg_lower = caller.package.clone();
    let pkg_label = extract_package_label(&pkg_lower);

    // Which record types this form may be offered. The service decides from
    // the parsed form: a card form never shows logins, an identity form never
    // shows either, and neither of those ever shows on a login form. "any"
    // keeps the pre-cards behaviour (logins only).
    let want_logins = form_kind != "card" && form_kind != "identity";
    let want_cards = form_kind == "card" || form_kind == "any";
    let want_identities = form_kind == "identity" || form_kind == "any";

    state::with_session(|session| {
        let cached = session
            .autofill_cache
            .lock()
            .ok()
            .and_then(|guard| guard.clone());

        let projections = match cached {
            Some(proj) => proj,
            None => {
                let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
                let header_bytes = database::load_header(&conn)?;
                let header = VaultHeader::from_bytes(&header_bytes)?;
                let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
                warm_session_caches(session, &stored);
                session
                    .autofill_cache
                    .lock()
                    .ok()
                    .and_then(|guard| guard.clone())
                    .unwrap_or_default()
            }
        };

        let mut matches: Vec<AutofillRecord> = Vec::new();
        for pt in &projections {
            let is_card = pt.record_type == stored::RecordType::Card;
            let is_identity = pt.record_type == stored::RecordType::Identity;
            let is_login = pt.record_type == stored::RecordType::Login;

            if !is_login && !is_card && !is_identity {
                continue;
            }

            if (is_card && !want_cards)
                || (is_identity && !want_identities)
                || (!is_card && !is_identity && !want_logins)
            {
                continue;
            }

            let mut score = 0i32;

            // ── Per-URI matching (the primary path) ───────────────────────────
            let uris = &pt.uris;
            // Once a record names this app's certificate, its bare package
            // entries no longer speak for the app: only a caller signed with
            // that certificate is the app.
            let pinned_here = !pkg_lower.is_empty()
                && uris.iter().any(|entry| {
                    matches!(
                        parse_app_uri(entry.value()),
                        Some(AppUri::Pinned { ref package, .. }) if *package == pkg_lower
                    )
                });
            for entry in uris {
                score = score.max(uri_entry_score(
                    entry,
                    &normalised_domain,
                    &caller,
                    pinned_here,
                ));
            }
            let has_uri_deny = uris
                .iter()
                .any(|entry| entry.match_mode == stored::UriMatchMode::Never);
            let url_score = if has_uri_deny {
                0
            } else {
                pt.url
                    .as_deref()
                    .map(|url| domain_match_score(url, &normalised_domain))
                    .unwrap_or(0)
            };
            score = score.max(url_score);

            let any_uri_matches = score > 0;
            let declared_identity = !uris.is_empty();
            let identity_to_enforce = if normalised_domain.is_empty() {
                declared_identity
            } else {
                !uris.is_empty()
            };
            let request_has_identity = !normalised_domain.is_empty() || !pkg_lower.is_empty();
            let url_disagrees = !normalised_domain.is_empty() && pt.url.is_some() && url_score == 0;
            let uri_disagrees =
                (identity_to_enforce && !any_uri_matches && request_has_identity) || url_disagrees;

            if !any_uri_matches && !declared_identity && (is_card || is_identity) {
                score = if is_card {
                    SCORE_CARD_UNSCOPED
                } else {
                    SCORE_IDENTITY_UNSCOPED
                };
            }

            // ── Domain matching (browser autofill) ───────────────────────────
            if !is_card && !is_identity && !normalised_domain.is_empty() && !uri_disagrees {
                if !looks_like_package(&pt.title) {
                    score = score.max(title_match_score(&pt.title, &normalised_domain));
                }
                // Notes are a fallback only for records with no URL/URI of
                // their own. A record that names a site must not be offered on
                // another site because a note mentions its domain.
                if pt.url.is_none() && pt.uris.is_empty() {
                    if let Some(ref notes) = pt.notes {
                        score = score.max(notes_match_score(notes, &normalised_domain));
                    }
                }
            }

            // ── Package matching (native app autofill) ───────────────────────
            if !is_card
                && !is_identity
                && !uri_disagrees
                && !pkg_lower.is_empty()
                && normalised_domain.is_empty()
            {
                score = score.max(package_match_score_fields(
                    &pt.title,
                    pt.url.as_deref(),
                    &pt.uris,
                    pt.notes.as_deref(),
                    &pkg_lower,
                    &pkg_label,
                ));
            }

            if score > 0 {
                matches.push(AutofillRecord {
                    uuid: pt.uuid.clone(),
                    title: pt.title.clone(),
                    username: pt.username.clone(),
                    url: if let Some(url) = &pt.url {
                        Some(url.clone())
                    } else {
                        primary_uri(uris)
                    },
                    match_score: score,
                    record_type: record_type_name(pt.record_type).to_string(),
                    card_brand: pt.card_brand.clone(),
                    favorite: pt.favorite,
                });
            }
        }

        matches.sort_by(|a, b| {
            b.match_score
                .cmp(&a.match_score)
                .then_with(|| b.favorite.cmp(&a.favorite))
                .then_with(|| a.title.cmp(&b.title))
        });
        Ok(matches)
    })
}

/// The secret parts of a card, decrypted together in one call so the service
/// does not round-trip to Rust once per field.
///
/// `expiry` is pre-joined as `MMYY` because that is what a combined expiry field
/// wants; `expiry_month` / `expiry_year` carry the parts for forms that ask for
/// them separately.
#[derive(Debug, Clone)]
pub struct CardSecrets {
    pub cardholder_name: Vec<u8>,
    pub number: Vec<u8>,
    pub code: Vec<u8>,
    pub expiry_month: String,
    pub expiry_year: String,
}

/// Decrypt the card details of one record.
///
/// Requires an unlocked session and a record whose type is `Card`; anything
/// else is [`NexxError::RecordNotFound`] rather than an empty card, so a bug in
/// the caller cannot silently fill a login form with blank card fields.
///
/// The caller MUST zero every returned buffer after use.
pub fn fill_record_card(uuid: String) -> Result<CardSecrets, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let pt = load_plaintext_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;
        if pt.trashed_at.is_some() {
            return Err(NexxError::RecordNotFound);
        }

        let card = match pt.card {
            Some(ref c) if pt.record_type == stored::RecordType::Card => c,
            _ => return Err(NexxError::RecordNotFound),
        };

        let month = card
            .exp_month
            .filter(|m| (1..=12).contains(m))
            .map(|m| format!("{:02}", m))
            .unwrap_or_default();
        // Two-digit year: card expiry fields never take four digits, and a
        // `textFilter`-style numeric input rejects them.
        let year = card
            .exp_year
            .filter(|y| (1000..=9999).contains(y))
            .map(|y| format!("{:02}", y % 100))
            .unwrap_or_default();

        Ok(CardSecrets {
            cardholder_name: card.cardholder_name.as_bytes().to_vec(),
            number: card.number.as_bytes().to_vec(),
            code: card.code.as_bytes().to_vec(),
            expiry_month: month,
            expiry_year: year,
        })
    })
}

/// One identity field's decrypted value, keyed by the role name the Android
/// service uses (`"full_name"`, `"postal_code"`, …).
///
/// A map rather than a fixed struct: the Android side asks for the roles the
/// form it is looking at actually has, and adding a field to [`IdentityData`]
/// must not require a change here.
pub type IdentitySecrets = std::collections::HashMap<String, Vec<u8>>;

/// Role name → value, for every identity field that is set on this record.
///
/// Requires an unlocked session and a record whose type is `Identity`;
/// anything else is [`NexxError::RecordNotFound`], for the same reason as
/// [`fill_record_card`]: a caller bug must not silently fill a login form with
/// blanks.
///
/// `full_address` is synthesised when the record has address parts but no
/// pre-joined value, so a form with one multi-line box is filled from the
/// individual fields without the user having to maintain a second copy.
///
/// The caller MUST zero every returned buffer after use.
pub fn fill_record_identity(uuid: String) -> Result<IdentitySecrets, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let pt = load_plaintext_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;
        if pt.trashed_at.is_some() {
            return Err(NexxError::RecordNotFound);
        }

        let id = match pt.identity {
            Some(ref i) if pt.record_type == stored::RecordType::Identity => i,
            _ => return Err(NexxError::RecordNotFound),
        };

        // `given family` when the parts are known, else the stored whole name.
        // A record the user typed as one "Full name" field still fills a
        // first-name/last-name pair correctly.
        let composed = || {
            let given = id.given_name.trim();
            let family = id.family_name.trim();
            let joined = [given, family]
                .iter()
                .filter(|p| !p.is_empty())
                .copied()
                .collect::<Vec<_>>()
                .join(" ");
            if joined.is_empty() {
                id.full_name.clone()
            } else {
                joined
            }
        };

        let mut out: IdentitySecrets = std::collections::HashMap::new();
        let mut put = |key: &str, value: String| {
            if !value.trim().is_empty() {
                out.insert(key.to_string(), value.into_bytes());
            }
        };
        put("email", id.email.clone());
        put("prefix", id.prefix.clone());
        put("full_name", composed());
        put("given_name", id.given_name.clone());
        put("middle_name", id.middle_name.clone());
        put("family_name", id.family_name.clone());
        put("street_address", id.street_address.clone());
        put("extended_address", id.extended_address.clone());
        put(
            "full_address",
            if id.full_address.trim().is_empty() {
                join_address(id)
            } else {
                id.full_address.clone()
            },
        );
        put("locality", id.locality.clone());
        put("region", id.region.clone());
        put("country", id.country.clone());
        put("postal_code", id.postal_code.clone());
        put("phone", id.phone.clone());
        put("company", id.company.clone());
        put("ssn", id.ssn.clone());
        put("passport_number", id.passport_number.clone());
        put("license_number", id.license_number.clone());
        Ok(out)
    })
}

/// Join the stored address parts into one line for a multi-line address box.
/// Commas only between parts that are actually set, so an unset line 2 does
/// not leave a dangling separator.
fn join_address(id: &stored::IdentityData) -> String {
    [
        id.street_address.as_str(),
        id.extended_address.as_str(),
        id.locality.as_str(),
        id.region.as_str(),
        id.postal_code.as_str(),
        id.country.as_str(),
    ]
    .iter()
    .map(|p| p.trim())
    .filter(|p| !p.is_empty())
    .collect::<Vec<_>>()
    .join(", ")
}

/// Fetch the decrypted password for a single record.
///
/// Requires an unlocked session and a record whose type is `Login`; anything
/// else is [`NexxError::RecordNotFound`] rather than an empty password,
/// matching the guards on `fill_record_card` / `fill_record_identity` — a
/// card, identity or authenticator record is never a password source.
/// The caller (Kotlin autofill service) MUST zero the returned bytes after use.
///
/// This is only called from the Kotlin autofill service after the user
/// explicitly selects a dataset — never proactively.
pub fn fill_record_password(uuid: String) -> Result<Vec<u8>, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let pt = load_plaintext_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;

        if pt.record_type != stored::RecordType::Login || pt.trashed_at.is_some() {
            return Err(NexxError::RecordNotFound);
        }

        let Some(login) = pt.login.as_ref() else {
            return Err(NexxError::RecordNotFound);
        };
        Ok(login.password.as_bytes().to_vec())
    })
}

/// A card that declares no URI still has to be offered: a saved card is almost
/// always reused at a merchant the user has never saved before, which is the
/// whole point of storing one. It ranks below a URI-matched card.
const SCORE_CARD_UNSCOPED: i32 = 30;

/// Same reasoning as [`SCORE_CARD_UNSCOPED`] for personal details: a saved
/// address is reused on every merchant, so scoping it to one URI would make it
/// useless. Scored a little higher than an unscoped card because a form that
/// asks for a name and postcode is far more often a plain shipping form than a
/// payment form is a payment form.
const SCORE_IDENTITY_UNSCOPED: i32 = 35;

/// Strip scheme, userinfo, port, path and query from a URL or domain string,
/// returning a lowercased host suitable for matching.
fn normalise_domain(input: &str) -> String {
    let s = input.trim().to_lowercase();
    let s = s
        .strip_prefix("https://")
        .or_else(|| s.strip_prefix("http://"))
        .unwrap_or(&s)
        .to_string();
    // Drop any userinfo (user:pass@host).
    let s = match s.rsplit_once('@') {
        Some((_, host)) => host.to_string(),
        None => s,
    };
    // Take up to the first '/', '?' or '#'.
    let s = s.split(['/', '?', '#']).next().unwrap_or(&s).to_string();
    // Strip the port, keeping IPv6 literals ([::1]:8080) intact.
    let s = if let Some(rest) = s.strip_prefix('[') {
        match rest.split_once(']') {
            Some((addr, _)) => format!("[{}]", addr),
            None => s,
        }
    } else {
        s.split(':').next().unwrap_or(&s).to_string()
    };
    s.strip_prefix("www.")
        .unwrap_or(&s)
        .trim_end_matches('.')
        .to_string()
}

/// Extract the primary domain label or application identifier.
/// E.g. "auth.reddit.com" -> "reddit", "com.reddit.frontpage" -> "reddit", "netflix.com" -> "netflix".
fn extract_domain_label(s: &str) -> String {
    let parts: Vec<&str> = s.split('.').collect();
    if parts.is_empty() {
        return String::new();
    }
    // If it is a package name: com.example.app -> "example"
    if parts.len() >= 3
        && (parts[0] == "com"
            || parts[0] == "org"
            || parts[0] == "net"
            || parts[0] == "io"
            || parts[0] == "app")
    {
        return parts[1].to_string();
    }
    // If it's a domain with at least 2 parts (e.g. login.reddit.com or reddit.com)
    if parts.len() >= 2 {
        let last = parts[parts.len() - 1];
        let second_last = parts[parts.len() - 2];
        if (last.len() == 2 || last == "com" || last == "net" || last == "org")
            && (second_last == "co" || second_last == "com" || second_last == "org")
            && parts.len() >= 3
        {
            return parts[parts.len() - 3].to_string();
        }
        return second_last.to_string();
    }
    parts[0].to_string()
}

// ── Passkeys (WebAuthn/FIDO2) ───────────────────────────────────────────────
//
// The engine (vault/fido2.rs) owns all crypto; this layer owns persistence,
// exclude/allow matching against the stored vault, and the FRB surface. The
// Kotlin CredentialProviderService is responsible for origin validation and
// user verification before it ever reaches here.

/// Inserts a new plaintext record (v2 envelope row, or v1 record + manifest
/// entry). Used by the passkey APIs, which must not re-enter `state` via the
/// leaf `add_record` — the session mutex is not reentrant.
fn insert_plaintext_record(
    conn: &mut rusqlite::Connection,
    dek: &[u8; 32],
    header_bytes: &[u8],
    header: &VaultHeader,
    pt: &RecordPlaintext,
) -> Result<Option<i64>, NexxError> {
    if header_is_v2(header) {
        let tx = conn.transaction()?;
        let rid = database::insert_envelope(&tx, &[])?;
        rewrite_record_v2(&tx, dek, header_bytes, rid, pt)?;
        tx.commit()?;
        return Ok(Some(rid));
    }

    let (nonce, ciphertext, ct_hash) = encrypt_record(dek, header_bytes, pt, 1)?;
    let raw = RawRecord {
        uuid: pt.uuid.clone(),
        nonce: nonce.to_vec(),
        ciphertext,
        record_version: 1,
        updated_at: pt.updated_at,
    };
    database::upsert_record(conn, &raw)?;

    let uuid = pt.uuid.clone();
    update_manifest_after_write(conn, dek, header_bytes, |manifest| {
        manifest.entries.retain(|e| e.uuid != uuid);
        manifest.entries.push(ManifestEntry {
            uuid,
            record_version: 1,
            ciphertext_hash: ct_hash.to_hex().to_string(),
        });
    })?;
    Ok(None)
}

/// Rewrites an existing plaintext record in place (v2 keeps the row id; v1
/// bumps the record version and manifest entry). Used by the passkey APIs,
/// which must not re-enter `state` via the leaf `update_record`.
fn rewrite_plaintext_record(
    conn: &mut rusqlite::Connection,
    dek: &[u8; 32],
    header_bytes: &[u8],
    header: &VaultHeader,
    existing_rid: Option<i64>,
    pt: &RecordPlaintext,
) -> Result<(), NexxError> {
    if header_is_v2(header) {
        let rid = existing_rid.ok_or(NexxError::RecordNotFound)?;
        let tx = conn.transaction()?;
        rewrite_record_v2(&tx, dek, header_bytes, rid, pt)?;
        tx.commit()?;
        return Ok(());
    }

    let raw_records = database::load_all_records(conn)?;
    let existing_raw = raw_records
        .iter()
        .find(|r| r.uuid == pt.uuid)
        .ok_or(NexxError::RecordNotFound)?;
    let new_version = existing_raw.record_version as u32 + 1;

    let (nonce, ciphertext, ct_hash) = encrypt_record(dek, header_bytes, pt, new_version)?;
    let raw = RawRecord {
        uuid: pt.uuid.clone(),
        nonce: nonce.to_vec(),
        ciphertext,
        record_version: new_version as i64,
        updated_at: pt.updated_at,
    };
    database::upsert_record(conn, &raw)?;

    let uuid = pt.uuid.clone();
    update_manifest_after_write(conn, dek, header_bytes, |manifest| {
        manifest.entries.retain(|e| e.uuid != uuid);
        manifest.entries.push(ManifestEntry {
            uuid,
            record_version: new_version,
            ciphertext_hash: ct_hash.to_hex().to_string(),
        });
    })
}

/// Parsed `PublicKeyCredentialCreationOptions`, projected for the bridge.
#[derive(Debug, Clone, Default)]
pub struct PasskeyCreationOptions {
    pub rp_id: String,
    pub rp_name: Option<String>,
    /// base64url user handle.
    pub user_id: String,
    pub user_name: Option<String>,
    pub user_display_name: Option<String>,
    /// base64url challenge.
    pub challenge: String,
    /// base64url credential ids the RP does not want duplicated.
    pub exclude_credential_ids: Vec<String>,
    pub user_verification: String,
    pub resident_key: String,
}

/// Parsed `PublicKeyCredentialRequestOptions`, projected for the bridge.
#[derive(Debug, Clone, Default)]
pub struct PasskeyAssertionOptions {
    pub rp_id: String,
    pub challenge: String,
    /// base64url credential ids the RP will accept; empty means any.
    pub allow_credential_ids: Vec<String>,
    pub user_verification: String,
}

/// A stored passkey, projected for the picker without its private key.
#[derive(Debug, Clone)]
pub struct PasskeyDescriptor {
    pub record_uuid: String,
    pub credential_id: String,
    pub rp_id: String,
    pub rp_name: Option<String>,
    pub user_name: Option<String>,
    pub user_display_name: Option<String>,
    pub title: String,
}

/// Result of a successful registration.
#[derive(Debug, Clone)]
pub struct PasskeyRegistrationResult {
    pub record_uuid: String,
    /// `PublicKeyCredential` JSON to hand back to the platform.
    pub response_json: String,
}

/// Result of a successful authentication (assertion).
#[derive(Debug, Clone)]
pub struct PasskeyAssertionResult {
    pub record_uuid: String,
    /// `PublicKeyCredential` JSON to hand back to the platform.
    pub response_json: String,
    pub sign_count: i64,
}

/// Parses a `PublicKeyCredentialCreationOptions` request into a bridge
/// projection. Pure — works while the vault is locked.
pub fn parse_passkey_creation_options(
    request_json: String,
) -> Result<PasskeyCreationOptions, NexxError> {
    let opts = crate::vault::fido2::parse_creation_options(&request_json)?;
    Ok(PasskeyCreationOptions {
        rp_id: opts.rp_id,
        rp_name: opts.rp_name,
        user_id: crate::vault::fido2::b64u_encode(&opts.user_id),
        user_name: opts.user_name,
        user_display_name: opts.user_display_name,
        challenge: crate::vault::fido2::b64u_encode(&opts.challenge),
        exclude_credential_ids: opts
            .exclude_credential_ids
            .iter()
            .map(|id| crate::vault::fido2::b64u_encode(id))
            .collect(),
        user_verification: opts.user_verification,
        resident_key: opts.resident_key,
    })
}

/// Parses a `PublicKeyCredentialRequestOptions` request into a bridge
/// projection. Pure — works while the vault is locked.
pub fn parse_passkey_assertion_options(
    request_json: String,
) -> Result<PasskeyAssertionOptions, NexxError> {
    let opts = crate::vault::fido2::parse_assertion_options(&request_json)?;
    Ok(PasskeyAssertionOptions {
        rp_id: opts.rp_id,
        challenge: crate::vault::fido2::b64u_encode(&opts.challenge),
        allow_credential_ids: opts
            .allow_credential_ids
            .iter()
            .map(|id| crate::vault::fido2::b64u_encode(id))
            .collect(),
        user_verification: opts.user_verification,
    })
}

/// Lists the stored passkeys scoped to `rp_id` (discoverable-credential
/// discovery for the begin-get flow). Private keys are never included.
pub fn discover_passkeys(rp_id: String) -> Result<Vec<PasskeyDescriptor>, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let passkeys = load_passkey_projections(&conn, &header, &header_bytes, session)?;
        let mut out = Vec::new();
        for passkey in passkeys {
            if passkey.is_trashed {
                continue;
            }
            if crate::vault::fido2::canonical_rp_id(&passkey.rp_id)
                == crate::vault::fido2::canonical_rp_id(&rp_id)
            {
                out.push(PasskeyDescriptor {
                    record_uuid: passkey.record_uuid,
                    credential_id: passkey.credential_id,
                    rp_id: passkey.rp_id,
                    rp_name: passkey.rp_name,
                    user_name: passkey.user_name,
                    user_display_name: passkey.user_display_name,
                    title: passkey.title,
                });
            }
        }
        Ok(out)
    })
}

/// Runs a registration ceremony and persists the new credential.
///
/// `record_uuid` attaches the passkey to an existing record (typically a
/// `Login`); `None` creates a new standalone `Passkey` record. The caller
/// (Kotlin) must have already validated origin and performed user
/// verification; `folder_uuid` must name a real folder (the app-level rule
/// that nothing lives outside a folder).
pub fn register_passkey(
    origin: String,
    creation_options_json: String,
    record_uuid: Option<String>,
    folder_uuid: Option<String>,
) -> Result<PasskeyRegistrationResult, NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let existing_passkeys = load_passkey_projections(&conn, &header, &header_bytes, session)?;

        let opts = crate::vault::fido2::parse_creation_options(&creation_options_json)?;

        // excludeCredentials: refuse to mint a second credential the RP has
        // already registered with us. The parser hands us decoded raw bytes;
        // the stored credential id is base64url, so decode it before compare.
        for passkey in &existing_passkeys {
            if passkey.is_trashed {
                continue;
            }
            let pk_raw =
                crate::vault::fido2::b64u_decode(&passkey.credential_id).unwrap_or_default();
            if opts.exclude_credential_ids.iter().any(|ex| ex == &pk_raw) {
                return Err(NexxError::InvalidRecord(
                    "a credential for this relying party already exists".into(),
                ));
            }
        }

        // If attaching to an existing record, make sure it does not already
        // hold a passkey (the UI confirms overwrite by passing a record that
        // the user chose to replace; a plain create must not silently clobber).
        if let Some(uuid) = record_uuid.as_deref() {
            let target = load_record_by_uuid(&conn, &header, &header_bytes, session, uuid)?;
            if target.plaintext.trashed_at.is_some() {
                return Err(NexxError::RecordNotFound);
            }
            if target.plaintext.passkey.is_some() {
                return Err(NexxError::InvalidRecord(
                    "this record already holds a passkey".into(),
                ));
            }
            if !matches!(
                target.plaintext.record_type,
                stored::RecordType::Login | stored::RecordType::Passkey
            ) {
                return Err(NexxError::InvalidRecord(
                    "passkeys can only be attached to login or passkey records".into(),
                ));
            }
        }

        // Folder existence (matches the add_record guard).
        if let Some(folder_uuid) = folder_uuid.as_deref() {
            let folders = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
            if !folders.iter().any(|(_, f)| f.uuid == folder_uuid) {
                return Err(NexxError::FolderNotFound);
            }
        }

        let out = crate::vault::fido2::perform_registration(&opts, &origin)?;
        let credential_id_b64u = crate::vault::fido2::b64u_encode(&out.credential_id);
        // Every new passkey can answer PRF later, whether or not this site
        // asked now: the secrets cost nothing and can't be added safely
        // after the fact (two devices would mint different ones).
        let prf_with_uv = zeroize::Zeroizing::new(crate::vault::fido2::generate_prf_secret());
        let prf_without_uv = zeroize::Zeroizing::new(crate::vault::fido2::generate_prf_secret());
        let uv_done = opts.user_verified && opts.user_verification != "discouraged";
        let extension_results = crate::vault::fido2::creation_extension_results(
            opts.prf.as_ref(),
            &prf_with_uv,
            &out.credential_id,
            uv_done,
        )?;
        let now = now_unix();
        let discoverable = matches!(opts.resident_key.as_str(), "required" | "preferred");

        let passkey = stored::PasskeyData {
            credential_id: credential_id_b64u.clone(),
            rp_id: opts.rp_id.clone(),
            rp_name: opts.rp_name.clone(),
            user_id: Some(crate::vault::fido2::b64u_encode(&opts.user_id)),
            user_name: opts.user_name.clone(),
            user_display_name: opts.user_display_name.clone(),
            private_key: crate::vault::fido2::b64u_encode(&out.private_key),
            public_key_cose: crate::vault::fido2::b64u_encode(&out.public_key_cose),
            sign_count: 0,
            discoverable,
            transports: vec!["internal".to_string()],
            prf_cred_with_uv: Some(crate::vault::fido2::b64u_encode(&prf_with_uv)),
            prf_cred_without_uv: Some(crate::vault::fido2::b64u_encode(&prf_without_uv)),
        };

        let response_json = crate::vault::fido2::registration_response_json_with_extensions(
            &out.credential_id,
            &out.client_data_json,
            &out.attestation_object,
            &out.authenticator_data,
            Some(&out.public_key_spki),
            extension_results,
        )?;

        let uuid = match record_uuid {
            Some(uuid) => {
                // Attach to the existing record, preserving everything else.
                let target = load_record_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;
                let mut pt = target.plaintext.clone();
                pt.passkey = Some(passkey);
                pt.updated_at = now;
                let rid = target.rid;
                rewrite_plaintext_record(
                    &mut conn,
                    &session.dek,
                    &header_bytes,
                    &header,
                    rid,
                    &pt,
                )?;
                update_passkey_cache_for_record(session, &uuid, Some(&pt));
                uuid
            }
            None => {
                // New standalone passkey record.
                let new_uuid = uuid::Uuid::new_v4().to_string();
                let pt = RecordPlaintext {
                    schema_version: stored::RECORD_SCHEMA_VERSION,
                    uuid: new_uuid.clone(),
                    title: opts
                        .rp_name
                        .clone()
                        .or_else(|| opts.user_display_name.clone())
                        .unwrap_or_else(|| opts.rp_id.clone()),
                    notes: None,
                    url: Some(format!("https://{}", opts.rp_id)),
                    tags: Vec::new(),
                    favorite: false,
                    archived: false,
                    created_at: now,
                    updated_at: now,
                    record_type: stored::RecordType::Passkey,
                    login: None,
                    uris: vec![stored::RecordUri {
                        uri: format!("https://{}", opts.rp_id),
                        match_mode: stored::UriMatchMode::Domain,
                        pattern: String::new(),
                    }],
                    secure_note: None,
                    card: None,
                    identity: None,
                    ssh_key: None,
                    wifi: None,
                    database: None,
                    api_credential: None,
                    passkey: Some(passkey),
                    custom_fields: Vec::new(),
                    security_questions: Vec::new(),
                    password_history: Vec::new(),
                    linked_records: Vec::new(),
                    folder_uuid: folder_uuid.clone(),
                    attachments: Vec::new(),
                    trashed_at: None,
                };
                validate_record_payload(&pt)?;
                let rid =
                    insert_plaintext_record(&mut conn, &session.dek, &header_bytes, &header, &pt)?;
                if let Some(rid) = rid {
                    if let Ok(mut index) = session.record_index.lock() {
                        index.insert(new_uuid.clone(), rid);
                    }
                }
                update_passkey_cache_for_record(session, &new_uuid, Some(&pt));
                new_uuid
            }
        };

        session.invalidate_projection_cache();
        Ok(PasskeyRegistrationResult {
            record_uuid: uuid,
            response_json,
        })
    })
}

/// Runs an assertion ceremony for `credential_id` and bumps the stored
/// signature counter. The caller must have validated origin and performed
/// Runs an assertion ceremony for `credential_id` and bumps the stored
/// signature counter. The caller must have validated origin and performed
/// user verification first.
///
/// When provided, `client_data_hash` (the raw 32-byte SHA-256 digest of
/// clientDataJSON from the browser/framework) is used directly for signing.
pub fn authenticate_passkey(
    origin: String,
    assertion_options_json: String,
    credential_id: String,
    client_data_hash: Option<Vec<u8>>,
) -> Result<PasskeyAssertionResult, NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let passkeys = load_passkey_projections(&conn, &header, &header_bytes, session)?;

        let opts = crate::vault::fido2::parse_assertion_options(&assertion_options_json)?;

        // Locate the passkey by credential id, honouring allowCredentials
        // when the RP supplied one.
        let target_uuid = passkeys
            .iter()
            .find(|passkey| {
                !passkey.is_trashed
                    && passkey.credential_id == credential_id
                    && crate::vault::fido2::canonical_rp_id(&passkey.rp_id) == opts.rp_id
            })
            .map(|passkey| passkey.record_uuid.clone())
            .ok_or(NexxError::RecordNotFound)?;
        let target = load_record_by_uuid(&conn, &header, &header_bytes, session, &target_uuid)?;

        // The parser hands decoded raw bytes; the caller's credential id is
        // base64url, so decode it before comparing against allowCredentials.
        let credential_id_raw = crate::vault::fido2::b64u_decode(&credential_id)?;
        if !opts.allow_credential_ids.is_empty()
            && !opts
                .allow_credential_ids
                .iter()
                .any(|id| id == &credential_id_raw)
        {
            return Err(NexxError::RecordNotFound);
        }

        let pk = target
            .plaintext
            .passkey
            .clone()
            .ok_or(NexxError::RecordNotFound)?;
        let private_key = crate::vault::fido2::b64u_decode(&pk.private_key)?;
        // `opts.challenge` is already the raw decoded bytes from the parser.
        let challenge = opts.challenge;

        let out = crate::vault::fido2::perform_assertion(
            &private_key,
            &opts.rp_id,
            &challenge,
            &origin,
            pk.sign_count as u32,
            client_data_hash.as_deref(),
            Some(&opts.user_verification),
            Some(opts.user_verified),
        )?;

        let user_handle = pk
            .user_id
            .as_deref()
            .and_then(|id| crate::vault::fido2::b64u_decode(id).ok());
        let prf_secret = pk
            .prf_cred_with_uv
            .as_deref()
            .map(crate::vault::fido2::b64u_decode)
            .transpose()?
            .map(zeroize::Zeroizing::new);
        let uv_done = opts.user_verified && opts.user_verification != "discouraged";
        let extension_results = crate::vault::fido2::assertion_extension_results(
            opts.prf.as_ref(),
            prf_secret.as_deref().map(Vec::as_slice),
            &credential_id_raw,
            uv_done,
        )?;
        let response_json = crate::vault::fido2::assertion_response_json_with_extensions(
            &credential_id_raw,
            &out.client_data_json,
            &out.authenticator_data,
            &out.signature,
            user_handle.as_deref(),
            extension_results,
        )?;

        // Persist the incremented counter (clone detection is the RP's job).
        let mut pt = target.plaintext.clone();
        if let Some(pk_mut) = pt.passkey.as_mut() {
            pk_mut.sign_count = out.sign_count as i64;
        }
        pt.updated_at = now_unix();
        rewrite_plaintext_record(
            &mut conn,
            &session.dek,
            &header_bytes,
            &header,
            target.rid,
            &pt,
        )?;

        Ok(PasskeyAssertionResult {
            record_uuid: target.plaintext.uuid.clone(),
            response_json,
            sign_count: out.sign_count as i64,
        })
    })
}

// ── Match ranks ─────────────────────────────────────────────────────────────
// Higher is better; 0 means "no match". URL-based evidence always outranks
// title/notes heuristics so the best match can be offered first.

/// Saved host equals the queried host exactly.
const SCORE_EXACT_HOST: i32 = 100;
/// Query and saved host are parent/child (`auth.github.com` ↔ `github.com`).
const SCORE_HOST_FAMILY: i32 = 85;
/// A hostname-shaped title matches a URL query.
const SCORE_TITLE_HOST: i32 = 60;
/// A bare-word title matches the query's primary label (legacy records).
const SCORE_TITLE_LABEL: i32 = 40;
/// The queried host appears somewhere in free-text notes (weakest signal).
const SCORE_NOTES: i32 = 20;

/// Raw package string in the notes.
const SCORE_PACKAGE_NOTE: i32 = 90;
/// Package string equals or appears in the title or URL.
const SCORE_PACKAGE_TEXT: i32 = 85;
/// App label derived from the package agrees with the record URL's label
/// ("com.spotify.music" → "spotify" against "spotify.com").
const SCORE_PACKAGE_LABEL_URL: i32 = 60;
/// URL-less record whose title contains the app label as a whole word.
const SCORE_PACKAGE_LABEL_TITLE: i32 = 50;

/// A whole-URI string match — the strongest form of agreement there is.
const SCORE_URI_EXACT: i32 = 100;
/// A `StartsWith` URI entry covered the request.
const SCORE_URI_PREFIX: i32 = 95;
/// A `Regex` URI entry matched the request.
const SCORE_URI_REGEX: i32 = 90;
/// A `Host` URI entry's host equals the queried host.
const SCORE_URI_HOST: i32 = 88;

/// The Android facet scheme Google Password Manager and Chrome use:
/// `android://<base64 SHA-256 of the signing certificate>@<package>`.
const ANDROID_FACET_SCHEME: &str = "android://";

/// An app, as a fill request names it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct AppCaller {
    /// Lower-cased package name; empty for a website request.
    pub package: String,
    /// SHA-256 digests of the app's signing certificates (current signers and
    /// their rotation history), when the caller could read them. `None` for a
    /// bare package name: such a caller cannot prove which app it is.
    pub certs: Option<Vec<Vec<u8>>>,
}

/// Read a request's app: a bare `com.example.app`, or
/// `android://<digest>[,<digest>…]@com.example.app`.
pub(crate) fn parse_app_caller(raw: &str) -> AppCaller {
    let raw = raw.trim();
    if let Some((certs, package)) = split_facet(raw) {
        return AppCaller {
            package,
            certs: Some(certs.split(',').filter_map(decode_cert_digest).collect()),
        };
    }
    AppCaller {
        package: raw.to_lowercase(),
        certs: None,
    }
}

/// A stored app identity.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum AppUri {
    /// `androidapp://pkg`: any app with that package name.
    Unpinned(String),
    /// `android://<digest>@pkg`: only the app signed with that certificate.
    /// An unreadable digest is kept as empty, and never matches.
    Pinned { package: String, cert: Vec<u8> },
}

/// Parse a stored URI as an app identity; `None` for anything else.
pub(crate) fn parse_app_uri(uri: &str) -> Option<AppUri> {
    let uri = uri.trim();
    let lower = uri.to_ascii_lowercase();
    if lower.starts_with(ANDROID_APP_SCHEME) {
        let package = package_part(&uri[ANDROID_APP_SCHEME.len()..]);
        return (!package.is_empty()).then_some(AppUri::Unpinned(package));
    }
    if lower.starts_with(ANDROID_FACET_SCHEME) {
        if let Some((cert, package)) = split_facet(uri) {
            let cert = if cert.contains(',') {
                Vec::new()
            } else {
                decode_cert_digest(cert).unwrap_or_default()
            };
            return (!package.is_empty()).then_some(AppUri::Pinned { package, cert });
        }
        let package = package_part(&uri[ANDROID_FACET_SCHEME.len()..]);
        return (!package.is_empty()).then_some(AppUri::Unpinned(package));
    }
    None
}

/// `android://<certs>@<package>` → (certs, package); `None` without an `@`.
fn split_facet(uri: &str) -> Option<(&str, String)> {
    if !uri.to_ascii_lowercase().starts_with(ANDROID_FACET_SCHEME) {
        return None;
    }
    let rest = &uri[ANDROID_FACET_SCHEME.len()..];
    let (certs, package) = rest.split_once('@')?;
    Some((certs, package_part(package)))
}

/// A package name out of a URI's authority: no path, query or port.
fn package_part(rest: &str) -> String {
    rest.split(['/', '?', '#', ':'])
        .next()
        .unwrap_or_default()
        .trim()
        .to_lowercase()
}

/// A SHA-256 certificate digest in base64 (either alphabet, padded or not)
/// or colon-separated hex. Anything that is not 32 bytes is refused.
fn decode_cert_digest(raw: &str) -> Option<Vec<u8>> {
    let raw = raw.trim();
    if raw.is_empty() {
        return None;
    }
    let bytes = if raw.contains(':') {
        raw.split(':')
            .map(|h| u8::from_str_radix(h, 16).ok())
            .collect::<Option<Vec<u8>>>()?
    } else {
        let normalised: String = raw
            .trim_end_matches('=')
            .chars()
            .map(|c| match c {
                '-' => '+',
                '_' => '/',
                c => c,
            })
            .collect();
        base64::engine::general_purpose::STANDARD_NO_PAD
            .decode(normalised)
            .ok()?
    };
    (bytes.len() == 32).then_some(bytes)
}

/// Drop a leading `http(s)://` and any trailing slashes, changing nothing else.
fn strip_scheme(value: &str) -> String {
    let s = value.trim();
    let s = s
        .strip_prefix("https://")
        .or_else(|| s.strip_prefix("http://"))
        .unwrap_or(s);
    s.trim_end_matches('/').to_string()
}

/// Score one URI entry against the request, honouring its match mode.
///
/// Returns 0 for "no match". A [`stored::UriMatchMode::Never`] entry is a hard
/// deny: it scores 0 no matter what, and — because the caller treats *any*
/// declared-URI mismatch as a disagreement — a record whose only entries are
/// denials is never offered on that site.
fn uri_entry_score(
    entry: &stored::RecordUri,
    domain: &str,
    caller: &AppCaller,
    pinned_here: bool,
) -> i32 {
    use stored::UriMatchMode;

    // A denial is unconditional: it outranks every other entry on the record.
    if entry.match_mode == UriMatchMode::Never {
        return 0;
    }

    let uri = entry.value().trim();
    if uri.is_empty() {
        return 0;
    }

    // An app identity only ever matches an app request (no domain), and a
    // website only ever matches a website request. Mixing them is the leak
    // that would otherwise let an app's credential follow the user onto the web.
    if let Some(app) = parse_app_uri(uri) {
        if !domain.is_empty() || caller.package.is_empty() {
            return 0;
        }
        let matches = match app {
            // A bare package entry stands aside once the record pins this
            // package to a certificate.
            AppUri::Unpinned(pkg) => pkg == caller.package && !pinned_here,
            // A pinned entry needs the caller's proof: a request that could
            // not read the app's certificates does not get it.
            AppUri::Pinned { package, cert } => {
                package == caller.package
                    && !cert.is_empty()
                    && caller
                        .certs
                        .as_ref()
                        .is_some_and(|certs| certs.contains(&cert))
            }
        };
        return if matches { SCORE_EXACT_HOST } else { 0 };
    }

    if domain.is_empty() {
        return 0;
    }

    match entry.match_mode {
        UriMatchMode::Never => 0,
        UriMatchMode::Exact => {
            // The strictest comparison: the stored URI must be the request,
            // once a scheme prefix and a trailing slash are discounted. No
            // port stripping and no registrable-domain or subdomain widening,
            // so `cdn.example.com` and `a.shop.example.com` are *different*
            // sites from `shop.example.com`.
            //
            // Note the caller has already normalised the request host, so
            // `exact` cannot tell `www.shop.example.com` from
            // `shop.example.com`: the autofill service forwards a host, not
            // the full URL. Distinguishing those needs a full-URL request.
            let saved = strip_scheme(uri);
            let query = strip_scheme(domain);
            if !saved.is_empty() && saved == query {
                SCORE_URI_EXACT
            } else {
                0
            }
        }
        UriMatchMode::Host => {
            let saved = normalise_domain(uri);
            let query = normalise_domain(domain);
            if !saved.is_empty() && saved == query {
                SCORE_URI_HOST
            } else {
                0
            }
        }
        UriMatchMode::StartsWith => {
            // Normalise both sides: a stored `https://Example.com/login` or an
            // uppercase host must match the lowercased request host.
            let saved = normalise_domain(uri);
            let query = normalise_domain(domain);
            if !saved.is_empty() && query.starts_with(&saved) {
                SCORE_URI_PREFIX
            } else {
                0
            }
        }
        UriMatchMode::Regex => {
            match regex::Regex::new(&format!("(?i)^{}$", entry.pattern)) {
                Ok(re) => {
                    if re.is_match(domain) {
                        SCORE_URI_REGEX
                    } else {
                        0
                    }
                }
                // An unparseable pattern must never widen what is offered.
                Err(_) => 0,
            }
        }
        UriMatchMode::Domain => domain_match_score(uri, domain),
    }
}

/// Rank how well a saved URL/domain `record_str` matches the queried host.
///
/// Exact host > parent/child host > same registrable domain. Labels alone are
/// never compared: `github.io` and `github.com` are different registrable
/// domains, as are `foo.github.io` and `bar.github.io`.
fn domain_match_score(record_str: &str, query_str: &str) -> i32 {
    let r = normalise_domain(record_str);
    let q = normalise_domain(query_str);
    if r.is_empty() || q.is_empty() {
        return 0;
    }
    if r == q {
        return SCORE_EXACT_HOST;
    }
    // Asymmetric: a credential saved on a parent site covers its subdomains
    // (`example.com` → `auth.example.com`), but a credential saved on one
    // subdomain never covers the root or a sibling (`admin.example.com` must
    // not be offered on `example.com` or `mail.example.com`).
    if r.contains('.') && q.ends_with(&format!(".{}", r)) {
        return SCORE_HOST_FAMILY;
    }
    // Same registrable domain still matches only in the parent direction
    // above; siblings and the reverse direction score 0.
    0
}

/// Rank a record title against the queried host.
///
/// A hostname-shaped title ("github.com", "auth.github.com") is compared like
/// a URL, capped below real URL matches. A bare word ("GitHub") matches the
/// query's primary label — the legacy behaviour for records whose URL was never
/// filled in — at a deliberately low rank.
fn title_match_score(title: &str, query_str: &str) -> i32 {
    let t = normalise_domain(title);
    let q = normalise_domain(query_str);
    if t.is_empty() || q.is_empty() {
        return 0;
    }
    if t.contains('.') {
        let score = domain_match_score(&t, &q);
        return if score > 0 {
            score.min(SCORE_TITLE_HOST)
        } else {
            0
        };
    }
    let q_label = extract_domain_label(&q);
    if t.len() >= 3 && !q_label.is_empty() && t == q_label {
        SCORE_TITLE_LABEL
    } else {
        0
    }
}

/// Rank a free-text notes field against the queried host (weakest signal).
fn notes_match_score(notes: &str, query_str: &str) -> i32 {
    let notes_lower = notes.to_lowercase();
    let query = query_str.trim().to_lowercase();
    if query.is_empty() || !query.contains('.') {
        return 0;
    }
    if notes_lower.contains(&query) {
        SCORE_NOTES
    } else {
        0
    }
}

/// True when a string is shaped like an Android package name
/// (`com.example.app`) rather than a domain or a display title.
///
/// Uses the same first-segment test as [extract_domain_label]'s package
/// branch, so a string is never interpreted both ways: package-shaped titles
/// are app identities and must be excluded from domain matching.
fn looks_like_package(s: &str) -> bool {
    let parts: Vec<&str> = s.split('.').collect();
    parts.len() >= 3
        && (parts[0] == "com"
            || parts[0] == "org"
            || parts[0] == "net"
            || parts[0] == "io"
            || parts[0] == "app"
            || parts[0] == "de")
}

/// Extract the brand label from an Android package name.
///
/// Convention: `com.<brand>.<app>[.<sub>]` or `<brand>.<app>` → the
/// second segment when the first is a TLD-like prefix, otherwise the
/// first.
///
/// Examples:
/// - `com.spotify.music` → `"spotify"`
/// - `com.google.android.gm` → `"google"` (a real brand; whether to trust
///   it at match time is the caller's job — `package_matches` rejects it
///   via `is_generic_package_label` only if the label is on the generic
///   list)
/// - `com.slack` → `"slack"`
/// - `org.mozilla.firefox` → `"mozilla"`
/// - `com.something.slack` → `"something"` (the *second* segment always),
///   so `fill_records_for_domain("", "com.something.slack")` matches a
///   title labelled "Something", not "Slack" — a record titled "Slack"
///   must instead sit at a URL whose domain label agrees with "slack" (or
///   have no URL and be matched by `fill_password`/`fill_records_for_domain`
///   via the title fallback when the label is not generic). This asymmetry
///   is intentional: package labels are weak signals and should not
///   override a disagreeing URL domain.
fn extract_package_label(package: &str) -> String {
    let parts: Vec<&str> = package.split('.').collect();
    if parts.len() < 2 {
        return String::new();
    }
    // Skip common TLDs used as first segment in package names.
    // The second segment is almost always the brand/company name:
    //   com.spotify.music → "spotify"
    //   com.slack         → "slack"
    //   org.mozilla.firefox → "mozilla"
    //   com.github.android → "github"
    let prefix = parts[0];
    let is_tld_prefix = prefix == "com"
        || prefix == "org"
        || prefix == "net"
        || prefix == "io"
        || prefix == "app"
        || prefix == "de";
    if is_tld_prefix {
        parts[1].to_string()
    } else {
        parts[0].to_string()
    }
}

/// Package-name segments that identify a vendor namespace or platform rather
/// than a service. A label drawn from one of these carries no useful signal
/// for matching credentials and is rejected before the title fallback runs.
const GENERIC_PACKAGE_LABELS: &[&str] = &[
    "android", "app", "apps", "client", "company", "corp", "inc", "llc", "ltd", "mobile",
    "services", "software", "the",
];

/// True when `label` is a generic vendor/platform segment (see
/// [`GENERIC_PACKAGE_LABELS`]) rather than a service identity.
fn is_generic_package_label(label: &str) -> bool {
    GENERIC_PACKAGE_LABELS.contains(&label)
}

/// True when `haystack` contains `needle` as a whole word, i.e. delimited by
/// characters that are not alphanumeric. Used instead of a substring test so
/// that "spotify" matches "Spotify" and "Spotify Premium" but not
/// "spotifymusic" or "notspotify".
fn contains_word(haystack: &str, needle: &str) -> bool {
    if needle.is_empty() {
        return false;
    }
    haystack
        .split(|c: char| !c.is_alphanumeric())
        .any(|word| word == needle)
}

/// Rank how well a vault record matches a native Android app by package name.
///
/// Matching priority:
/// 1. **Exact package match in notes** — records saved via autofill store
///    `"Captured from <package>"` in notes (see autofill_bridge.dart).
/// 2. **Raw package string in notes** — e.g. a user note naming the package.
/// 3. **Package string in title or URL** — user manually entered the package.
/// 4. **App label match** — the extracted label (e.g. "spotify" from
///    "com.spotify.music") agrees with the record's URL label, or — only for
///    a URL-less record — appears as a whole word in the title. The label must
///    be ≥4 characters and not a generic vendor/platform segment.
fn package_match_score_fields(
    title: &str,
    url: Option<&str>,
    uris: &[crate::vault::records::RecordUri],
    notes: Option<&str>,
    pkg_lower: &str,
    pkg_label: &str,
) -> i32 {
    let mut score = 0i32;

    // 1. Check notes for the package string (low-rank fallback).
    if let Some(notes) = notes {
        let notes_lower = notes.to_lowercase();
        if notes_lower.contains(pkg_lower) {
            score = score.max(SCORE_PACKAGE_NOTE);
        }
    }

    // 2. Package string in title or the record's primary URI.
    let title_lower = title.to_lowercase();
    if title_lower == pkg_lower || title_lower.contains(pkg_lower) {
        score = score.max(SCORE_PACKAGE_TEXT);
    }
    let primary = if uris.is_empty() {
        url.unwrap_or_default().to_string()
    } else {
        primary_uri(uris).unwrap_or_default()
    };
    if primary.to_lowercase().contains(pkg_lower) {
        score = score.max(SCORE_PACKAGE_TEXT);
    }

    // 3. App label match — only when the label is substantial (≥4 chars) and
    //    not a generic vendor/platform segment, to avoid false positives like
    //    "android" (from com.android.chrome) matching unrelated records.
    if pkg_label.len() >= 4 && !is_generic_package_label(pkg_label) {
        if primary.is_empty() {
            if !title_lower.contains('.') && contains_word(&title_lower, pkg_label) {
                score = score.max(SCORE_PACKAGE_LABEL_TITLE);
            }
        } else {
            let url_label = extract_domain_label(&normalise_domain(&primary));
            if !url_label.is_empty() && url_label == pkg_label {
                score = score.max(SCORE_PACKAGE_LABEL_URL);
            }
        }
    }

    score
}

#[allow(dead_code)]
fn package_match_score(pt: &RecordPlaintext, pkg_lower: &str, pkg_label: &str) -> i32 {
    let primary_opt = if pt.uris.is_empty() {
        if let Some(url) = &pt.url {
            Some(url.clone())
        } else {
            pt.login.as_ref().and_then(|l| primary_uri(&l.uris))
        }
    } else {
        primary_uri(&pt.uris)
    };
    package_match_score_fields(
        &pt.title,
        primary_opt.as_deref(),
        &pt.uris,
        pt.notes.as_deref(),
        pkg_lower,
        pkg_label,
    )
}

// ── Organization helpers: folders, attachments, dates ─────────────────────────

/// Trash retention: a trashed record is purged after 30 days.
pub const TRASH_RETENTION_SECONDS: i64 = 30 * 24 * 60 * 60;

/// Require the v2 on-disk format for folders/attachments/trash. A v1 vault is
/// upgraded on unlock by the Flutter layer, so this only fires when migration
/// was deferred or failed.
fn require_v2(header: &VaultHeader) -> Result<(), NexxError> {
    if header_is_v2(header) {
        Ok(())
    } else {
        Err(NexxError::StorageError(
            "This vault uses the v1 format; unlock once to upgrade it.".into(),
        ))
    }
}

/// Decrypt every folder envelope, returning `(fid, plaintext)` pairs.
fn load_folders_decrypted(
    conn: &rusqlite::Connection,
    header_bytes: &[u8],
    dek: &[u8; 32],
) -> Result<Vec<(i64, stored::FolderPlaintext)>, NexxError> {
    let rows = database::load_all_folders(conn)?;
    let mut out = Vec::with_capacity(rows.len());
    for row in &rows {
        let folder = blobs::decrypt_folder(dek, header_bytes, row.fid as u64, &row.envelope)?;
        out.push((row.fid, folder));
    }
    Ok(out)
}

/// Manifest blob entries for a set of attachment ids, reading each row to
/// hash its envelope. Missing rows are an integrity failure, not a silent
/// omission — that is what makes a deleted attachment detectable.
fn attachment_manifest_entries(
    conn: &rusqlite::Connection,
    refs: &[stored::AttachmentRef],
) -> Result<Vec<ManifestBlobEntry>, NexxError> {
    let mut out = Vec::with_capacity(refs.len());
    for r in refs {
        let envelope =
            database::load_attachment(conn, r.aid as i64)?.ok_or(NexxError::AttachmentNotFound)?;
        out.push(ManifestBlobEntry {
            id: r.aid,
            envelope_hash: blake3::hash(&envelope).to_hex().to_string(),
        });
    }
    Ok(out)
}

/// Re-encrypt a record's payload under its existing `rid`, then replace its
/// manifest entry (including the attachment refs that entry must vouch for).
///
/// Used by every mutation that keeps the row id stable: edits, trash/restore,
/// attachment add/remove, and folder reassignment.
fn rewrite_record_v2(
    conn: &rusqlite::Connection,
    dek: &[u8; 32],
    header_bytes: &[u8],
    rid: i64,
    pt: &RecordPlaintext,
) -> Result<(), NexxError> {
    // A local edit of a synced record: remember what it looked like when it
    // was last synced, so a later pull can merge field by field against it.
    capture_sync_base(conn, dek, header_bytes, rid, &pt.uuid);
    rewrite_record_v2_synced(conn, dek, header_bytes, rid, pt)
}

/// `rewrite_record_v2` for writes that come from sync itself (pull imports,
/// merges, attachment bookkeeping). These are not local edits, so they never
/// capture a merge base.
fn rewrite_record_v2_synced(
    conn: &rusqlite::Connection,
    dek: &[u8; 32],
    header_bytes: &[u8],
    rid: i64,
    pt: &RecordPlaintext,
) -> Result<(), NexxError> {
    let envelope = encrypt_record_v2(dek, header_bytes, rid as u64, pt)?;
    database::update_envelope(conn, rid, &envelope)?;
    let hash = blake3::hash(&envelope).to_hex().to_string();
    let attachments = attachment_manifest_entries(conn, &pt.attachments)?;
    update_manifest_v2_after_write(conn, dek, header_bytes, |manifest| {
        manifest.entries.retain(|e| e.rid != rid as u64);
        manifest.entries.push(ManifestEntryV2 {
            rid: rid as u64,
            envelope_hash: hash.clone(),
            attachments,
        });
    })
}

/// Sanitise a user-supplied file name: base name only, length-capped, and
/// never empty.
fn sanitize_filename(raw: &str) -> String {
    let base = raw
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or("file")
        .trim()
        .trim_start_matches('.');
    let name: String = base.chars().filter(|c| !c.is_control()).take(200).collect();
    if name.is_empty() {
        "attachment".to_string()
    } else {
        name
    }
}

/// Days since 1970-01-01 for a proleptic Gregorian date (Howard Hinnant's
/// `days_from_civil`). Valid for any date this app can store.
fn days_from_civil(y: i64, m: u32, d: u32) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400; // [0, 399]
    let mp = ((m + 9) % 12) as i64; // Mar=0 .. Feb=11
    let doy = (153 * mp + 2) / 5 + d as i64 - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146097 + doe - 719468
}

/// Inverse of [`days_from_civil`].
fn civil_from_days(z: i64) -> (i64, u32, u32) {
    let z = z + 719468;
    let era = if z >= 0 { z } else { z - 146096 } / 146097;
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let m = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    (if m <= 2 { y + 1 } else { y }, m, d)
}

/// Parse a strict ISO-8601 `YYYY-MM-DD` date (no time component).
fn parse_iso_date(raw: &str) -> Option<(i64, u32, u32)> {
    let s = raw.trim();
    let mut parts = s.split('-');
    let y: i64 = parts.next()?.parse().ok()?;
    let m: u32 = parts.next()?.parse().ok()?;
    let d: u32 = parts.next()?.parse().ok()?;
    if parts.next().is_some() || !(1..=12).contains(&m) || !(1..=31).contains(&d) {
        return None;
    }
    Some((y, m, d))
}

/// Format a civil date as `YYYY-MM-DD`.
fn iso_date(y: i64, m: u32, d: u32) -> String {
    format!("{:04}-{:02}-{:02}", y, m, d)
}

/// Last day of an expiry month, as a day number since the epoch.
/// February is treated as 29 days: a card expiring "02/28" is valid through
/// the end of the month.
fn expiry_month_end_days(year: i64, month: u32) -> i64 {
    let (ny, nm) = if month >= 12 {
        (year + 1, 1)
    } else {
        (year, month + 1)
    };
    days_from_civil(ny, nm, 1) - 1
}

/// Days from today until a date, negative once it has passed.
fn days_until(days: i64) -> i64 {
    days - now_unix().div_euclid(86_400)
}

/// The expiry candidates a record carries, independent of the current time.
fn record_expiry_candidates(pt: &RecordPlaintext) -> Vec<state::ExpiryCandidate> {
    let mut out = Vec::new();
    if let Some(card) = pt.card.as_ref() {
        if let (Some(m), Some(y)) = (card.exp_month, card.exp_year) {
            if (1..=12).contains(&m) && (1970..=9999).contains(&y) {
                let days = expiry_month_end_days(y as i64, m);
                let (dy, dm, dd) = civil_from_days(days);
                out.push(state::ExpiryCandidate {
                    uuid: pt.uuid.clone(),
                    title: pt.title.clone(),
                    kind: "card".into(),
                    field: "expiry".into(),
                    expires_on: iso_date(dy, dm, dd),
                    target_day: days,
                });
            }
        }
    }
    if let Some(id) = pt.identity.as_ref() {
        if let Some((y, m, d)) = parse_iso_date(&id.passport_expiry_date) {
            let days = days_from_civil(y, m, d);
            out.push(state::ExpiryCandidate {
                uuid: pt.uuid.clone(),
                title: pt.title.clone(),
                kind: "passport".into(),
                field: "expiry".into(),
                expires_on: iso_date(y, m, d),
                target_day: days,
            });
        }
        if let Some((y, m, d)) = parse_iso_date(&id.license_expiry_date) {
            let days = days_from_civil(y, m, d);
            out.push(state::ExpiryCandidate {
                uuid: pt.uuid.clone(),
                title: pt.title.clone(),
                kind: "license".into(),
                field: "expiry".into(),
                expires_on: iso_date(y, m, d),
                target_day: days,
            });
        }
    }
    out
}

/// Delete every attachment row a record owns. Used by permanent purge.
fn delete_record_attachments(
    conn: &rusqlite::Connection,
    pt: &RecordPlaintext,
) -> Result<(), NexxError> {
    for r in &pt.attachments {
        database::delete_attachment_row(conn, r.aid as i64)?;
    }
    Ok(())
}

// ── Initialisation ────────────────────────────────────────────────────────────

/// Called once by the Flutter layer to initialise the Rust bridge.
/// No sensitive state is set up here. Vault state is managed separately.
pub fn init_app() {
    // Nothing to initialise at startup. Intentionally empty.
}

// ── Version ───────────────────────────────────────────────────────────────────

/// Returns the core library version string.
pub fn core_version() -> String {
    "NexxPass Rust Core 0.1.0".to_string()
}

// ── Internal helpers ──────────────────────────────────────────────────────────

/// A decrypted record plus its storage row id (v2 only; `None` for v1).
struct StoredRecord {
    rid: Option<i64>,
    plaintext: RecordPlaintext,
}

/// Reject a header whose declared format contradicts the on-disk schema marker
/// (guards against a v1 header being swapped into a v2 database).
fn verify_schema_consistency(
    conn: &rusqlite::Connection,
    header: &VaultHeader,
) -> Result<(), NexxError> {
    let schema = database::schema_version(conn)?;
    if schema >= database::SCHEMA_VERSION_V2 && !header_is_v2(header) {
        return Err(NexxError::UnsupportedFormatVersion {
            found: header.format_version,
            supported: FORMAT_VERSION_V2,
        });
    }
    if schema < database::SCHEMA_VERSION_V2 && header_is_v2(header) {
        return Err(NexxError::CryptoError(
            "v2 header found in a v1 database".into(),
        ));
    }
    Ok(())
}

/// Decrypt and integrity-verify the manifest and every record for `header`.
/// Returns the loaded v2 record envelopes so unlock can warm session caches
/// without reading `records` from SQLite a second time.
fn verify_vault_integrity(
    conn: &rusqlite::Connection,
    header: &VaultHeader,
    header_bytes: &[u8],
    dek: &[u8; 32],
) -> Result<Option<Vec<database::RawEnvelopeRecord>>, NexxError> {
    if header_is_v2(header) {
        let (m_nonce_bytes, m_ct) = database::load_manifest_v2(conn)?;
        let m_nonce: [u8; 24] = m_nonce_bytes
            .try_into()
            .map_err(|_| NexxError::CryptoError("Manifest nonce size".into()))?;
        let manifest = decrypt_manifest_v2(dek, header_bytes, &m_nonce, &m_ct)?;

        let envelopes = database::load_all_envelopes(conn)?;
        let folders = database::load_all_folders(conn)?;
        let attachment_hashes = database::load_attachment_hashes(conn)?;
        // Verify the manifest hashes first (tamper/rollback → hash mismatch).
        // Record and attachment AEAD + row-binding checks happen when records
        // are listed or attachments are opened: hashing attachments one row at
        // a time keeps peak unlock memory flat even on vaults with many large
        // files, while still catching any deleted, phantom, or modified row.
        verify_manifest_v2_with_attachment_hashes(
            &manifest,
            &envelopes,
            &folders,
            &attachment_hashes,
        )?;
        for folder in &folders {
            blobs::decrypt_folder(dek, header_bytes, folder.fid as u64, &folder.envelope)?;
        }
        Ok(Some(envelopes))
    } else {
        let (_, m_nonce_bytes, m_ct) = database::load_manifest(conn)?;
        let m_nonce: [u8; 24] = m_nonce_bytes
            .try_into()
            .map_err(|_| NexxError::CryptoError("Manifest nonce size".into()))?;
        let manifest = decrypt_manifest(dek, header_bytes, &m_nonce, &m_ct)?;
        let db_records = database::load_all_records(conn)?;
        verify_manifest(&manifest, &db_records)?;
        Ok(None)
    }
}

fn decrypt_v2_envelopes(
    raws: &[database::RawEnvelopeRecord],
    header_bytes: &[u8],
    dek: &[u8; 32],
) -> Result<Vec<StoredRecord>, NexxError> {
    let mut out = Vec::with_capacity(raws.len());
    for raw in raws {
        let pt = decrypt_record_v2(dek, header_bytes, raw.rid as u64, &raw.envelope)?;
        out.push(StoredRecord {
            rid: Some(raw.rid),
            plaintext: pt,
        });
    }
    Ok(out)
}

/// Decrypt every record for `header`, returning plaintexts and (for v2) row ids.
fn load_all_decrypted(
    conn: &rusqlite::Connection,
    header: &VaultHeader,
    header_bytes: &[u8],
    dek: &[u8; 32],
) -> Result<Vec<StoredRecord>, NexxError> {
    if header_is_v2(header) {
        let raws = database::load_all_envelopes(conn)?;
        decrypt_v2_envelopes(&raws, header_bytes, dek)
    } else {
        let raws = database::load_all_records(conn)?;
        let mut out = Vec::with_capacity(raws.len());
        for raw in &raws {
            let nonce: [u8; 24] = raw
                .nonce
                .as_slice()
                .try_into()
                .map_err(|_| NexxError::CryptoError("Record nonce size".into()))?;
            let pt = decrypt_record(
                dek,
                header_bytes,
                &raw.uuid,
                raw.record_version as u32,
                &nonce,
                &raw.ciphertext,
            )?;
            out.push(StoredRecord {
                rid: None,
                plaintext: pt,
            });
        }
        Ok(out)
    }
}

/// Load the v2 manifest, apply `mutate_fn`, increment its version, re-encrypt,
/// and save.
fn update_manifest_v2_after_write<F>(
    conn: &rusqlite::Connection,
    dek: &[u8; 32],
    header_bytes: &[u8],
    mutate_fn: F,
) -> Result<(), NexxError>
where
    F: FnOnce(&mut ManifestV2),
{
    let (m_nonce_bytes, m_ct) = database::load_manifest_v2(conn)?;
    let m_nonce: [u8; 24] = m_nonce_bytes
        .try_into()
        .map_err(|_| NexxError::CryptoError("Manifest nonce size".into()))?;
    let mut manifest = decrypt_manifest_v2(dek, header_bytes, &m_nonce, &m_ct)?;

    mutate_fn(&mut manifest);
    manifest.increment_version();

    let (new_nonce, new_ct) = encrypt_manifest_v2(dek, header_bytes, &manifest)?;
    database::save_manifest_v2(conn, &new_nonce, &new_ct)?;
    Ok(())
}

/// Load the manifest, apply `mutate_fn`, increment version, re-encrypt, and save.
fn update_manifest_after_write<F>(
    conn: &rusqlite::Connection,
    dek: &[u8; 32],
    header_bytes: &[u8],
    mutate_fn: F,
) -> Result<(), NexxError>
where
    F: FnOnce(&mut Manifest),
{
    let (_, m_nonce_bytes, m_ct) = database::load_manifest(conn)?;
    let m_nonce: [u8; 24] = m_nonce_bytes
        .try_into()
        .map_err(|_| NexxError::CryptoError("Manifest nonce size".into()))?;
    let mut manifest = decrypt_manifest(dek, header_bytes, &m_nonce, &m_ct)?;

    mutate_fn(&mut manifest);
    manifest.increment_version();

    let (new_nonce, new_ct) = encrypt_manifest(dek, header_bytes, &manifest)?;
    database::save_manifest(conn, manifest.manifest_version as i64, &new_nonce, &new_ct)?;

    Ok(())
}

/// Builds the `LoginData` payload for an imported record. Parsers set
/// `username`/`password`/`totp_secret` on the top level of `ImportedRecord`
/// and leave `login` as `None`; this assembles them into the typed payload
/// that `validate_record_payload` requires for `Login`/`Authenticator` types.
pub(crate) fn build_import_login(rec: &ImportedRecord) -> Option<stored::LoginData> {
    if let Some(existing) = &rec.login {
        debug_eprintln!(
            "[import] build_login: reusing existing login for {:?}",
            rec.title
        );
        return Some(existing.clone());
    }
    if matches!(
        rec.record_type,
        stored::RecordType::Login | stored::RecordType::Authenticator
    ) {
        debug_eprintln!(
            "[import] build_login: synthesizing LoginData for {:?} (user_len={}, pass_len={}, totp={}, uris={})",
            rec.title,
            rec.username.len(),
            rec.password.len(),
            rec.totp_secret.is_some(),
            rec.uris.len(),
        );
        Some(stored::LoginData {
            username: rec.username.clone(),
            password: rec.password.clone(),
            totp: rec.totp_secret.clone().filter(|t| !t.trim().is_empty()),
            uris: rec.uris.clone(),
            second_password: None,
            password_changed_at: rec.updated_at,
        })
    } else {
        debug_eprintln!(
            "[import] build_login: not a login type ({:?}) for {:?}",
            rec.record_type,
            rec.title
        );
        None
    }
}

// ── Import: duplicate scan, merge plan ────────────────────────────────────────

/// An already-stored record that collides with an incoming one.
#[derive(Debug, Clone)]
pub struct ExistingImportMatch {
    pub uuid: String,
    pub title: String,
    pub username: String,
    pub url: Option<String>,
    pub created_at: i64,
    pub updated_at: i64,
}

/// One parsed export record, flagged when the vault already holds its twin.
#[derive(Debug, Clone)]
pub struct ImportCandidate {
    pub index: u32,
    pub title: String,
    pub username: String,
    pub url: Option<String>,
    pub record_type: String,
    pub created_at: Option<i64>,
    pub updated_at: Option<i64>,
    /// Vault twin this candidate collides with, if any.
    pub existing: Option<ExistingImportMatch>,
}

/// Dry-run result: what the export holds and which of it already exists.
#[derive(Debug, Clone)]
pub struct ImportScan {
    pub format: String,
    pub total_found: u32,
    pub duplicate_count: u32,
    pub candidates: Vec<ImportCandidate>,
    /// Distinct folder names the export files its own records under, sorted.
    ///
    /// Empty when the source carries no grouping (Chrome CSV, 1Password),
    /// which is the signal for the UI to skip the "how should this be filed?"
    /// question entirely.
    pub folder_names: Vec<String>,
}

/// What should happen to a single incoming record.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ImportAction {
    Insert,
    Skip,
    Merge,
}

/// A per-record decision handed back to Rust by the import UI.
#[derive(Debug, Clone)]
pub struct ImportPlanEntry {
    pub index: u32,
    pub action: ImportAction,
    /// Existing uuid folded into when `action` is [`ImportAction::Merge`].
    pub merge_uuid: Option<String>,
}

fn to_stored_format(format: ImportFormat) -> crate::vault::importers::ImportFormat {
    use crate::vault::importers::ImportFormat as StoredImportFormat;
    match format {
        ImportFormat::AutoDetect => StoredImportFormat::AutoDetect,
        ImportFormat::BitwardenJson => StoredImportFormat::BitwardenJson,
        ImportFormat::ChromeCsv => StoredImportFormat::ChromeCsv,
        ImportFormat::OnePassword1Pux => StoredImportFormat::OnePassword1Pux,
        ImportFormat::OnePasswordJson => StoredImportFormat::OnePasswordJson,
        ImportFormat::NexxPassJson => StoredImportFormat::NexxPassJson,
        ImportFormat::Cxf => StoredImportFormat::Cxf,
    }
}

/// Normalise a URL down to the part that makes two links "the same": lowercase,
/// trailing slashes stripped. Scheme differences (`https` vs `http`) are kept —
/// a different scheme is still a different site in practice.
fn normalize_url(raw: Option<&str>) -> String {
    let mut u = raw.unwrap_or_default().trim().to_lowercase();
    while u.len() > "https:".len() && u.ends_with('/') {
        u.pop();
    }
    u
}

/// The username a record is filed under: its login username, or the identity /
/// cardholder it belongs to. Used so a Card never misses its own twin.
fn canonical_username(
    username: &str,
    identity: Option<&stored::IdentityData>,
    card: Option<&stored::CardData>,
) -> String {
    if !username.trim().is_empty() {
        return username.trim().to_string();
    }
    if let Some(i) = identity {
        if !i.email.trim().is_empty() {
            return i.email.trim().to_string();
        }
        if !i.full_name.trim().is_empty() {
            return i.full_name.trim().to_string();
        }
    }
    if let Some(c) = card {
        if !c.cardholder_name.trim().is_empty() {
            return c.cardholder_name.trim().to_string();
        }
    }
    String::new()
}

fn record_url(pt: &RecordPlaintext) -> Option<String> {
    pt.url
        .clone()
        .filter(|u| !u.trim().is_empty())
        .or_else(|| pt.login.as_ref().and_then(|l| primary_uri(&l.uris)))
        .or_else(|| primary_uri(&pt.uris))
}

fn display_username(pt: &RecordPlaintext) -> String {
    let login_user = pt
        .login
        .as_ref()
        .map(|l| l.username.as_str())
        .unwrap_or_default();
    canonical_username(login_user, pt.identity.as_ref(), pt.card.as_ref())
}

/// Identity used to decide whether an incoming record already exists:
/// record type + title + username + url, all normalised. The type is part of
/// the key so a Card never matches a Login that happens to share a title.
fn import_dedupe_key(
    record_type: stored::RecordType,
    title: &str,
    username: &str,
    url: Option<&str>,
) -> String {
    format!(
        "{}|{}|{}|{}",
        record_type_name(record_type),
        title.trim().to_lowercase(),
        username.trim().to_lowercase(),
        normalize_url(url),
    )
}

fn incoming_username(rec: &ImportedRecord) -> String {
    let login_user = rec
        .login
        .as_ref()
        .map(|l| l.username.as_str())
        .unwrap_or(rec.username.as_str());
    canonical_username(login_user, rec.identity.as_ref(), rec.card.as_ref())
}

fn incoming_url(rec: &ImportedRecord) -> Option<String> {
    rec.url
        .clone()
        .filter(|u| !u.trim().is_empty())
        .or_else(|| primary_uri(&rec.uris))
}

fn incoming_key(rec: &ImportedRecord) -> String {
    import_dedupe_key(
        rec.record_type,
        &rec.title,
        &incoming_username(rec),
        incoming_url(rec).as_deref(),
    )
}

fn existing_key(pt: &RecordPlaintext) -> String {
    import_dedupe_key(
        pt.record_type,
        &pt.title,
        &display_username(pt),
        record_url(pt).as_deref(),
    )
}

/// Looser identity for the first fallback pass of duplicate detection: the
/// same record type + title + username whatever the URL says. An export often
/// carries a different spelling of the same account's site (SSO host vs
/// apex, rpId vs full URL) — keying on it exactly would import a second copy
/// beside the record it matches.
fn title_user_key(record_type: stored::RecordType, title: &str, username: &str) -> String {
    format!(
        "{}|{}|{}",
        record_type_name(record_type),
        title.trim().to_lowercase(),
        username.trim().to_lowercase(),
    )
}

/// Looser identity the other way round: the same record type + username +
/// URL whatever the title says, so a renamed title still finds its twin.
/// Refuses to produce a key unless both halves are present — an empty
/// username would match every record on the site.
fn user_url_key(
    record_type: stored::RecordType,
    username: &str,
    url: Option<&str>,
) -> Option<String> {
    let username = username.trim().to_lowercase();
    let url = normalize_url(url);
    if username.is_empty() || url.is_empty() {
        return None;
    }
    Some(format!(
        "{}|{}|{}",
        record_type_name(record_type),
        username,
        url,
    ))
}

/// `true` when the newer side of a merge has nothing to say about this field,
/// so the older side's populated value survives. This is what stops an import
/// line missing `notes` from blanking the notes you already typed.
fn json_is_empty(v: &serde_json::Value) -> bool {
    match v {
        serde_json::Value::Null => true,
        serde_json::Value::Bool(b) => !b,
        serde_json::Value::Number(n) => n.as_f64().map(|f| f == 0.0).unwrap_or(false),
        serde_json::Value::String(s) => s.trim().is_empty(),
        serde_json::Value::Array(a) => a.is_empty(),
        serde_json::Value::Object(o) => o.is_empty(),
    }
}

/// Concatenate two JSON lists without repeating entries. `uris` compare on the
/// `uri` property (each entry carries a `type`/`match` too), everything else
/// compares whole values (that's the `tags` case).
fn union_json_lists(
    newer: &[serde_json::Value],
    older: &[serde_json::Value],
    key: &str,
) -> serde_json::Value {
    let mut out: Vec<serde_json::Value> = newer.to_vec();
    for ov in older {
        let dup = out.iter().any(|x| {
            if key == "uris" {
                x.get("uri") == ov.get("uri")
            } else {
                x == ov
            }
        });
        if !dup {
            out.push(ov.clone());
        }
    }
    serde_json::Value::Array(out)
}

/// Recursive field-by-field merge: `newer` wins, unless it is empty.
fn merge_fields(
    newer: &serde_json::Value,
    older: &serde_json::Value,
    key: &str,
) -> serde_json::Value {
    match (newer, older) {
        (serde_json::Value::Object(n), serde_json::Value::Object(o)) => {
            let mut out = serde_json::Map::new();
            for (k, ov) in o {
                out.insert(k.clone(), ov.clone());
            }
            for (k, nv) in n {
                let ov = o.get(k).cloned().unwrap_or(serde_json::Value::Null);
                out.insert(k.clone(), merge_fields(nv, &ov, k));
            }
            serde_json::Value::Object(out)
        }
        (serde_json::Value::Array(n), serde_json::Value::Array(o))
            if key == "uris" || key == "tags" =>
        {
            union_json_lists(n, o, key)
        }
        (n, o) => {
            if json_is_empty(n) {
                o.clone()
            } else {
                n.clone()
            }
        }
    }
}

/// Fold an incoming record into an existing one.
///
/// Newest `updated_at` decides, **field by field**: each field takes the newer
/// side's value, except where that value is empty — an absent note never erases
/// a written one. Identity and curation are pinned afterwards so a merge can
/// never move, re-identify or un-shelve a record.
fn merge_plaintext(
    existing: &RecordPlaintext,
    incoming: &RecordPlaintext,
) -> Result<RecordPlaintext, NexxError> {
    let incoming_newer = incoming.updated_at > existing.updated_at;
    let e_val = serde_json::to_value(existing)
        .map_err(|e| NexxError::StorageError(format!("merge (existing): {e}")))?;
    let i_val = serde_json::to_value(incoming)
        .map_err(|e| NexxError::StorageError(format!("merge (incoming): {e}")))?;
    let (newer, older) = if incoming_newer {
        (&i_val, &e_val)
    } else {
        (&e_val, &i_val)
    };
    let merged = merge_fields(newer, older, "");

    let mut out: RecordPlaintext = serde_json::from_value(merged)
        .map_err(|e| NexxError::StorageError(format!("merge (decode): {e}")))?;

    out.schema_version = stored::RECORD_SCHEMA_VERSION;
    out.uuid = existing.uuid.clone();
    out.record_type = existing.record_type;
    out.created_at = existing.created_at;
    out.updated_at = existing.updated_at.max(incoming.updated_at);
    out.folder_uuid = existing.folder_uuid.clone();
    out.trashed_at = existing.trashed_at;
    out.attachments = existing.attachments.clone();
    out.favorite = existing.favorite || incoming.favorite;
    out.archived = existing.archived;
    Ok(out)
}

/// Parse an export into vault-ready records. Shared by [`scan_import`] and
/// [`apply_import`] so both agree on what the file contains.
fn parse_imported_records(
    payload: &[u8],
    format: ImportFormat,
) -> Result<(Vec<ImportedRecord>, crate::vault::importers::ImportFormat), NexxError> {
    use crate::vault::importers;
    let stored_format = to_stored_format(format);
    importers::parse_import_payload(payload, stored_format).map_err(NexxError::StorageError)
}

/// Dry-run an export: parse it and report which incoming records already have a
/// twin in the vault, so the UI can ask merge-or-skip before writing anything.
///
/// Nothing is written. Records the vault does not hold come back with
/// `existing = null` and are meant to be inserted as-is.
pub fn scan_import(payload: Vec<u8>, format: ImportFormat) -> Result<ImportScan, NexxError> {
    let (records, detected) = parse_imported_records(&payload, format)?;
    let total_found = records.len() as u32;

    // Three passes of duplicate detection, most specific first: the exact
    // type|title|username|url key, then title+username with the URL ignored,
    // then username+URL with the title ignored. A record the exact key
    // misses (renamed title, different URL spelling) would otherwise import
    // as a *second* copy beside the very record it matches — the review
    // screen never gets the chance to call it a duplicate.
    let mut existing_exact: HashMap<String, ExistingImportMatch> = HashMap::new();
    let mut existing_title_user: HashMap<String, ExistingImportMatch> = HashMap::new();
    let mut existing_user_url: HashMap<String, ExistingImportMatch> = HashMap::new();
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        for s in load_all_decrypted(&conn, &header, &header_bytes, &session.dek)? {
            let pt = &s.plaintext;
            let m = ExistingImportMatch {
                uuid: pt.uuid.clone(),
                title: pt.title.clone(),
                username: display_username(pt),
                url: record_url(pt),
                created_at: pt.created_at,
                updated_at: pt.updated_at,
            };
            existing_exact
                .entry(existing_key(pt))
                .or_insert_with(|| m.clone());
            existing_title_user
                .entry(title_user_key(
                    pt.record_type,
                    &pt.title,
                    &display_username(pt),
                ))
                .or_insert_with(|| m.clone());
            if let Some(key) = user_url_key(
                pt.record_type,
                &display_username(pt),
                record_url(pt).as_deref(),
            ) {
                existing_user_url.entry(key).or_insert_with(|| m);
            }
        }
        Ok(())
    })?;

    let mut duplicate_count: u32 = 0;
    let mut candidates = Vec::with_capacity(records.len());
    for (index, rec) in records.iter().enumerate() {
        let username = incoming_username(rec);
        let url = incoming_url(rec);
        let existing = existing_exact
            .get(&incoming_key(rec))
            .cloned()
            .or_else(|| {
                existing_title_user
                    .get(&title_user_key(rec.record_type, &rec.title, &username))
                    .cloned()
            })
            .or_else(|| {
                user_url_key(rec.record_type, &username, url.as_deref())
                    .and_then(|key| existing_user_url.get(&key).cloned())
            });
        if existing.is_some() {
            duplicate_count += 1;
        }
        candidates.push(ImportCandidate {
            index: index as u32,
            title: rec.title.clone(),
            username,
            url,
            record_type: record_type_name(rec.record_type).to_string(),
            created_at: rec.created_at,
            updated_at: rec.updated_at,
            existing,
        });
    }

    // What the export would call its folders, had the vault to put them in.
    let mut folder_names: Vec<String> = records
        .iter()
        .filter_map(|r| r.folder_name.clone())
        .filter(|n| !n.is_empty())
        .collect();
    folder_names.sort();
    folder_names.dedup();

    Ok(ImportScan {
        format: format!("{detected:?}"),
        total_found,
        duplicate_count,
        candidates,
        folder_names,
    })
}

/// Ingests and batch-imports records from raw payload bytes (JSON, CSV, or .1pux zip) into the active unlocked vault.
///
/// Shorthand for [`apply_import`] with an empty plan: every parsed record is
/// inserted, nothing is merged or skipped.
pub fn import_vault_records(
    payload: Vec<u8>,
    format: ImportFormat,
) -> Result<ImportResult, NexxError> {
    apply_import(payload, format, Vec::new(), None, true)
}

/// Writes an export into the vault, honouring the per-record decisions the UI
/// collected after [`scan_import`]. Records absent from `plan` are inserted.
///
/// # Folder destination
///
/// * `group_by_export_folder = true` — the export's own folder names win:
///   missing ones are created, records they name land in them, and records
///   the export did not file land in `folder_uuid` (the default folder).
/// * `group_by_export_folder = false` — the whole batch is folded into
///   `folder_uuid` and no folder is invented. `None` means the vault root.
///
/// Either way an `folder_uuid` the vault does not hold falls back to the
/// export's grouping rather than stranding the batch in a folder that no
/// longer exists. Merged records keep the folder they already lived in.
pub fn apply_import(
    payload: Vec<u8>,
    format: ImportFormat,
    plan: Vec<ImportPlanEntry>,
    folder_uuid: Option<String>,
    group_by_export_folder: bool,
) -> Result<ImportResult, NexxError> {
    apply_import_inner(
        payload,
        format,
        plan,
        folder_uuid,
        group_by_export_folder,
        &[],
        None,
        false,
    )
}

#[allow(clippy::too_many_arguments)]
fn apply_import_inner(
    payload: Vec<u8>,
    format: ImportFormat,
    plan: Vec<ImportPlanEntry>,
    folder_uuid: Option<String>,
    group_by_export_folder: bool,
    sync_folders: &[SyncFolderPayload],
    commit: Option<&SyncPullPageCommit>,
    authoritative_sync: bool,
) -> Result<ImportResult, NexxError> {
    let payload = Zeroizing::new(payload);
    let (imported_records, _detected) = parse_imported_records(&payload, format)?;

    let total_found = imported_records.len() as u32;
    debug_eprintln!(
        "[import] parsed {total_found} records, format={:?}, payload_bytes={}",
        format,
        payload.len()
    );
    for (i, rec) in imported_records.iter().enumerate().take(5) {
        debug_eprintln!(
            "[import] rec[{i}] type={:?} login={} secure_note={} card={} identity={} \
             ssh={} wifi={} db={} api={} custom_fields={}",
            rec.record_type,
            rec.login.is_some(),
            rec.secure_note.is_some(),
            rec.card.is_some(),
            rec.identity.is_some(),
            rec.ssh_key.is_some(),
            rec.wifi.is_some(),
            rec.database.is_some(),
            rec.api_credential.is_some(),
            rec.custom_fields.len(),
        );
    }
    if imported_records.len() > 5 {
        debug_eprintln!("[import] … {} more records", imported_records.len() - 5);
    }
    if imported_records.is_empty() && sync_folders.is_empty() {
        return Ok(ImportResult {
            total_found: 0,
            imported_count: 0,
            merged_count: 0,
            skipped_count: 0,
            errors: Vec::new(),
        });
    }

    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let now = now_unix();

        // Map imported folder names → vault folder uuids, creating missing
        // folders. Importers are the only source of folder names (Bitwarden
        // `folders[]`, 1Password vault names). v1 has no folder table, so
        // names are simply dropped there.
        let mut folder_map: std::collections::HashMap<String, String> =
            std::collections::HashMap::new();
        // Sync folders are upserted with the records in this import's single
        // transaction. `Option<i64>` is the existing folder row id, if any.
        let mut synced_folders_to_upsert: Vec<(Option<i64>, stored::FolderPlaintext)> = Vec::new();
        let mut folders_to_create: Vec<String> = Vec::new();
        // `destination` holds every record when the export's grouping is not
        // used; `fallback` holds only the ones the export did not file when
        // it is. `use_export_folders` is which of the two is in play.
        let mut destination: Option<String> = None;
        let mut fallback: Option<String> = None;
        let mut use_export_folders = false;
        if header_is_v2(&header) {
            let existing = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
            // Only a folder the vault actually holds can take the batch.
            // Synced folders are applied below in the same transaction, so a
            // folder arriving in this page counts as held too.
            let merge_requested = folder_uuid.is_some();
            let asked = folder_uuid.filter(|uuid| {
                existing.iter().any(|(_, f)| f.uuid == *uuid)
                    || sync_folders.iter().any(|f| f.uuid == *uuid)
            });
            for (_, f) in &existing {
                folder_map.insert(f.name.clone(), f.uuid.clone());
            }
            for folder in sync_folders {
                if folder.parent_uuid.as_deref() == Some(folder.uuid.as_str()) {
                    return Err(NexxError::FolderCycle);
                }
                let name = clean_folder_name(&folder.name)?;
                let (fid, existing_created_at) = existing
                    .iter()
                    .find(|(_, f)| f.uuid == folder.uuid)
                    .map(|(fid, f)| (Some(*fid), Some(f.created_at)))
                    .unwrap_or((None, None));
                let created_at = folder.created_at.or(existing_created_at).unwrap_or(now);
                let updated_at = folder.updated_at.unwrap_or(now);
                if let Some(old_name) = existing
                    .iter()
                    .find(|(_, f)| f.uuid == folder.uuid)
                    .map(|(_, f)| f.name.clone())
                {
                    folder_map.remove(&old_name);
                }
                if let Some(index) = synced_folders_to_upsert
                    .iter()
                    .position(|(_, f)| f.uuid == folder.uuid)
                {
                    synced_folders_to_upsert.remove(index);
                }
                folder_map.insert(name.clone(), folder.uuid.clone());
                synced_folders_to_upsert.push((
                    fid,
                    stored::FolderPlaintext {
                        uuid: folder.uuid.clone(),
                        name,
                        favorite: folder.favorite,
                        parent_uuid: folder.parent_uuid.clone(),
                        created_at,
                        updated_at,
                    },
                ));
            }

            if folder_map.is_empty() {
                // A v2 vault must never strand a new import at the root.
                // Create the stable default destination inside this same
                // transaction before inserting any records.
                let personal_uuid = uuid::Uuid::new_v4().to_string();
                folder_map.insert("Personal".to_string(), personal_uuid.clone());
                folders_to_create.push("Personal".to_string());
                if group_by_export_folder {
                    use_export_folders = true;
                    fallback = Some(personal_uuid);
                } else {
                    destination = Some(personal_uuid);
                }
            } else if group_by_export_folder {
                // "Create folders to match the export": names are honoured,
                // `asked` is the home for whatever the export left unfoldered.
                use_export_folders = true;
                fallback = asked;
            } else if merge_requested && asked.is_none() {
                // An unknown destination would strand the whole batch at the
                // root, so keep the export's own grouping instead.
                use_export_folders = true;
            } else {
                // "Merge into one folder" — `asked` may be None, meaning the
                // vault root for a vault with nowhere else to put them.
                destination = asked;
            }

            if use_export_folders {
                for rec in &imported_records {
                    if let Some(name) = rec.folder_name.as_deref() {
                        if !name.is_empty() && !folder_map.contains_key(name) {
                            // De-dupe requested names before creating anything.
                            folder_map
                                .entry(name.to_string())
                                .or_insert_with(|| uuid::Uuid::new_v4().to_string());
                            if !folders_to_create.iter().any(|n| n == name) {
                                folders_to_create.push(name.to_string());
                            }
                        }
                    }
                }
            }
        }

        let mut errors: Vec<String> = Vec::new();
        let mut imported_count: u32 = 0;
        let mut merged_count: u32 = 0;

        let plan_by_index: HashMap<u32, ImportPlanEntry> =
            plan.iter().map(|p| (p.index, p.clone())).collect();
        // Resolve only the UUIDs this batch can touch; scanning the whole v2
        // vault here made each incoming sync page decrypt every local record.
        let mut existing_by_uuid: HashMap<String, (Option<i64>, RecordPlaintext)> = HashMap::new();
        let mut lookup_uuids: HashSet<String> = imported_records
            .iter()
            .filter_map(|record| record.uuid.clone())
            .collect();
        lookup_uuids.extend(
            plan.iter()
                .filter(|entry| entry.action == ImportAction::Merge)
                .filter_map(|entry| entry.merge_uuid.clone()),
        );
        if header_is_v2(&header) {
            for uuid in lookup_uuids {
                match load_record_by_uuid(&conn, &header, &header_bytes, session, &uuid) {
                    Ok(record) => {
                        existing_by_uuid.insert(uuid, (record.rid, record.plaintext));
                    }
                    Err(NexxError::RecordNotFound) => {}
                    Err(error) => return Err(error),
                }
            }
        } else if !lookup_uuids.is_empty() {
            for s in load_all_decrypted(&conn, &header, &header_bytes, &session.dek)? {
                existing_by_uuid
                    .entry(s.plaintext.uuid.clone())
                    .or_insert((s.rid, s.plaintext));
            }
        }

        if header_is_v2(&header) {
            let tx = conn.transaction()?;
            let mut new_manifest_entries = Vec::new();
            let mut merged_manifest_entries = Vec::new();
            let mut new_folder_manifest = Vec::new();
            // Chained merges: one plan can fold several records into the same
            // target (an export carrying both the password and the passkey
            // variant of one account). Each merge must start from the previous
            // merge's output — the pre-import snapshot the second merge would
            // otherwise re-read silently discards the first merge's fields.
            let mut merged_working: HashMap<String, (Option<i64>, RecordPlaintext)> =
                HashMap::new();

            // Apply folders from this sync page in the same transaction as the
            // records and cursor state. This replaces the old separate
            // `upsert_folder` call, which could commit without the page.
            for (existing_fid, folder) in &synced_folders_to_upsert {
                let (fid, envelope) = if let Some(fid) = existing_fid {
                    let envelope =
                        blobs::encrypt_folder(&session.dek, &header_bytes, *fid as u64, folder)?;
                    database::update_folder(&tx, *fid, &envelope)?;
                    (*fid, envelope)
                } else {
                    let fid = database::insert_folder(&tx, &[])?;
                    let envelope =
                        blobs::encrypt_folder(&session.dek, &header_bytes, fid as u64, folder)?;
                    database::update_folder(&tx, fid, &envelope)?;
                    (fid, envelope)
                };
                let hash = blake3::hash(&envelope).to_hex().to_string();
                new_folder_manifest.push(ManifestBlobEntry {
                    id: fid as u64,
                    envelope_hash: hash,
                });
            }

            // Create the missing folders first so records can reference them.
            for name in &folders_to_create {
                let uuid = folder_map.get(name).cloned().unwrap_or_default();
                let folder = stored::FolderPlaintext {
                    uuid: uuid.clone(),
                    name: clean_folder_name(name)?,
                    favorite: false,
                    parent_uuid: None,
                    created_at: now,
                    updated_at: now,
                };
                let fid = database::insert_folder(&tx, &[])?;
                let envelope =
                    blobs::encrypt_folder(&session.dek, &header_bytes, fid as u64, &folder)?;
                database::update_folder(&tx, fid, &envelope)?;
                let hash = blake3::hash(&envelope).to_hex().to_string();
                new_folder_manifest.push(ManifestBlobEntry {
                    id: fid as u64,
                    envelope_hash: hash,
                });
            }

            for (idx, rec) in imported_records.iter().enumerate() {
                let action = plan_by_index
                    .get(&(idx as u32))
                    .map(|p| p.action)
                    .unwrap_or(ImportAction::Insert);
                if action == ImportAction::Skip {
                    continue;
                }
                let uuid = rec
                    .uuid
                    .clone()
                    .unwrap_or_else(|| uuid::Uuid::new_v4().to_string());
                let folder_uuid = if use_export_folders {
                    rec.folder_name
                        .as_deref()
                        .filter(|n| !n.is_empty())
                        .and_then(|n| folder_map.get(n).cloned())
                        .or_else(|| fallback.clone())
                } else {
                    destination.clone()
                };

                let pt = RecordPlaintext {
                    schema_version: stored::RECORD_SCHEMA_VERSION,
                    uuid: uuid.clone(),
                    title: rec.title.clone(),
                    notes: rec.notes.clone(),
                    url: rec.url.clone(),
                    tags: rec.tags.clone(),
                    favorite: rec.favorite,
                    archived: rec.archived,
                    created_at: rec.created_at.unwrap_or(now),
                    updated_at: rec.updated_at.unwrap_or(now),
                    record_type: rec.record_type,
                    login: build_import_login(rec),
                    uris: rec.uris.clone(),
                    secure_note: rec.secure_note.clone(),
                    card: rec.card.clone(),
                    identity: rec.identity.clone(),
                    ssh_key: rec.ssh_key.clone(),
                    wifi: rec.wifi.clone(),
                    database: rec.database.clone(),
                    api_credential: rec.api_credential.clone(),
                    passkey: rec.passkey.clone(),
                    custom_fields: rec.custom_fields.clone(),
                    security_questions: rec.security_questions.clone(),
                    password_history: rec.password_history.clone(),
                    linked_records: rec.linked_records.clone(),
                    folder_uuid,
                    // Attachment blobs are device-local and are not part of
                    // the sync protocol. Keep this vault's references when a
                    // synced record updates an existing UUID; never import
                    // foreign SQLite attachment IDs from another device.
                    attachments: existing_by_uuid
                        .get(&uuid)
                        .map(|(_, existing)| existing.attachments.clone())
                        .unwrap_or_default(),
                    trashed_at: rec.trashed_at,
                };
                debug_eprintln!(
                    "[import] validate(v2): type={:?} login={} secure_note={} card={} identity={} ssh={} wifi={} db={} api={} schema={}",
                    pt.record_type,
                    pt.login.is_some(),
                    pt.secure_note.is_some(),
                    pt.card.is_some(),
                    pt.identity.is_some(),
                    pt.ssh_key.is_some(),
                    pt.wifi.is_some(),
                    pt.database.is_some(),
                    pt.api_credential.is_some(),
                    pt.schema_version,
                );
                if action == ImportAction::Merge {
                    let Some(target) = plan_by_index
                        .get(&(idx as u32))
                        .and_then(|p| p.merge_uuid.clone())
                    else {
                        errors.push(format!("{} — merge target missing", pt.title));
                        continue;
                    };
                    let Some((rid, existing)) = merged_working
                        .get(&target)
                        .cloned()
                        .or_else(|| existing_by_uuid.get(&target).cloned())
                    else {
                        errors.push(format!("{} — nothing to merge into", pt.title));
                        continue;
                    };
                    let Some(rid) = rid else {
                        errors.push(format!("{} — merge target is not a v2 record", pt.title));
                        continue;
                    };
                    let merged = merge_plaintext(&existing, &pt)?;
                    if let Err(e) = validate_record_payload(&merged) {
                        debug_eprintln!("[import] skipping v2 merge {:?}: {e}", merged.title);
                        errors.push(format!("{} — {e}", merged.title));
                        continue;
                    }
                    let envelope =
                        encrypt_record_v2(&session.dek, &header_bytes, rid as u64, &merged)?;
                    database::update_envelope(&tx, rid, &envelope)?;
                    let ct_hash = blake3::hash(&envelope).to_hex().to_string();
                    merged_manifest_entries.push(ManifestEntryV2 {
                        rid: rid as u64,
                        envelope_hash: ct_hash,
                        attachments: attachment_manifest_entries(&tx, &merged.attachments)?,
                    });
                    merged_working.insert(target, (Some(rid), merged));
                    merged_count += 1;
                    continue;
                }

                if let Some((Some(existing_rid), existing_pt)) = existing_by_uuid.get(&uuid) {
                    let rid = *existing_rid;
                    if authoritative_sync || pt.updated_at >= existing_pt.updated_at {
                        if let Err(e) = validate_record_payload(&pt) {
                            debug_eprintln!(
                                "[import] skipping v2 record update {:?}: {e}",
                                pt.title
                            );
                            errors.push(format!("{} — {e}", pt.title));
                            continue;
                        }
                        let envelope =
                            encrypt_record_v2(&session.dek, &header_bytes, rid as u64, &pt)?;
                        database::update_envelope(&tx, rid, &envelope)?;
                        let ct_hash = blake3::hash(&envelope).to_hex().to_string();
                        merged_manifest_entries.push(ManifestEntryV2 {
                            rid: rid as u64,
                            envelope_hash: ct_hash,
                            attachments: attachment_manifest_entries(&tx, &pt.attachments)?,
                        });
                        existing_by_uuid.insert(uuid.clone(), (Some(rid), pt.clone()));
                        imported_count += 1;
                    } else {
                        imported_count += 1;
                    }
                    continue;
                }

                if let Err(e) = validate_record_payload(&pt) {
                    debug_eprintln!("[import] skipping v2 record {:?}: {e}", pt.title);
                    errors.push(format!("{} — {e}", pt.title));
                    continue;
                }
                imported_count += 1;

                let rid = database::insert_envelope(&tx, &[])?;
                let envelope = encrypt_record_v2(&session.dek, &header_bytes, rid as u64, &pt)?;
                database::update_envelope(&tx, rid, &envelope)?;
                let ct_hash = blake3::hash(&envelope).to_hex().to_string();
                new_manifest_entries.push(ManifestEntryV2 {
                    rid: rid as u64,
                    envelope_hash: ct_hash,
                    attachments: Vec::new(),
                });
                existing_by_uuid.insert(uuid.clone(), (Some(rid), pt.clone()));
            }

            update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
                manifest.entries.extend(new_manifest_entries);
                for e in merged_manifest_entries {
                    manifest.entries.retain(|x| x.rid != e.rid);
                    manifest.entries.push(e);
                }
                for fe in new_folder_manifest {
                    manifest.folders.retain(|f| f.id != fe.id);
                    manifest.folders.push(fe);
                }
            })?;

            if let Some(commit) = commit {
                commit_pull_page_state(&tx, commit)?;
            }
            tx.commit()?;
        } else {
            let tx = conn.transaction()?;
            let mut new_manifest_entries = Vec::new();
            let mut merged_manifest_entries: Vec<ManifestEntry> = Vec::new();
            // v1 identifies rows by uuid, and merging must bump the version of
            // the row it overwrites — so index the current table up front.
            let mut raw_by_uuid: HashMap<String, RawRecord> =
                if plan.iter().any(|p| p.action == ImportAction::Merge)
                    || imported_records.iter().any(|r| r.uuid.is_some())
                {
                    database::load_all_records(&tx)?
                        .into_iter()
                        .map(|r| (r.uuid.clone(), r))
                        .collect()
                } else {
                    HashMap::new()
                };
            // Chained merges — the v1 twin of merged_working's rule: several
            // plan entries may target one row, and each merge continues from
            // the previous merge's version and plaintext, not the snapshot.
            let mut merged_working: HashMap<String, (u32, RecordPlaintext)> = HashMap::new();
            for (idx, rec) in imported_records.iter().enumerate() {
                let action = plan_by_index
                    .get(&(idx as u32))
                    .map(|p| p.action)
                    .unwrap_or(ImportAction::Insert);
                if action == ImportAction::Skip {
                    continue;
                }
                let uuid = rec
                    .uuid
                    .clone()
                    .unwrap_or_else(|| uuid::Uuid::new_v4().to_string());
                let pt = RecordPlaintext {
                    schema_version: stored::RECORD_SCHEMA_VERSION,
                    uuid: uuid.clone(),
                    title: rec.title.clone(),
                    notes: rec.notes.clone(),
                    url: rec.url.clone(),
                    tags: rec.tags.clone(),
                    favorite: rec.favorite,
                    archived: rec.archived,
                    created_at: rec.created_at.unwrap_or(now),
                    updated_at: rec.updated_at.unwrap_or(now),
                    record_type: rec.record_type,
                    login: build_import_login(rec),
                    uris: rec.uris.clone(),
                    secure_note: rec.secure_note.clone(),
                    card: rec.card.clone(),
                    identity: rec.identity.clone(),
                    ssh_key: rec.ssh_key.clone(),
                    wifi: rec.wifi.clone(),
                    database: rec.database.clone(),
                    api_credential: rec.api_credential.clone(),
                    passkey: rec.passkey.clone(),
                    custom_fields: rec.custom_fields.clone(),
                    security_questions: rec.security_questions.clone(),
                    password_history: rec.password_history.clone(),
                    linked_records: rec.linked_records.clone(),
                    // v1 has no folders; the folder name (if any) is dropped.
                    folder_uuid: None,
                    attachments: existing_by_uuid
                        .get(&uuid)
                        .map(|(_, existing)| existing.attachments.clone())
                        .unwrap_or_default(),
                    trashed_at: rec.trashed_at,
                };
                debug_eprintln!(
                    "[import] validate(v1): type={:?} login={} secure_note={} card={} identity={} ssh={} wifi={} db={} api={} schema={}",
                    pt.record_type,
                    pt.login.is_some(),
                    pt.secure_note.is_some(),
                    pt.card.is_some(),
                    pt.identity.is_some(),
                    pt.ssh_key.is_some(),
                    pt.wifi.is_some(),
                    pt.database.is_some(),
                    pt.api_credential.is_some(),
                    pt.schema_version,
                );
                if action == ImportAction::Merge {
                    let Some(target) = plan_by_index
                        .get(&(idx as u32))
                        .and_then(|p| p.merge_uuid.clone())
                    else {
                        errors.push(format!("{} — merge target missing", pt.title));
                        continue;
                    };
                    let Some((prev_version, existing)) =
                        merged_working.get(&target).cloned().or_else(|| {
                            let version = raw_by_uuid.get(&target)?.record_version as u32;
                            let (_, plaintext) = existing_by_uuid.get(&target).cloned()?;
                            Some((version, plaintext))
                        })
                    else {
                        if existing_by_uuid.contains_key(&target) {
                            errors.push(format!("{} — merge target not found in vault", pt.title));
                        } else {
                            errors.push(format!("{} — nothing to merge into", pt.title));
                        }
                        continue;
                    };
                    let merged = merge_plaintext(&existing, &pt)?;
                    if let Err(e) = validate_record_payload(&merged) {
                        debug_eprintln!("[import] skipping v1 merge {:?}: {e}", merged.title);
                        errors.push(format!("{} — {e}", merged.title));
                        continue;
                    }
                    let record_version = prev_version.saturating_add(1);
                    let (nonce, ciphertext, ct_hash) =
                        encrypt_record(&session.dek, &header_bytes, &merged, record_version)?;
                    let raw = RawRecord {
                        uuid: target.clone(),
                        nonce: nonce.to_vec(),
                        ciphertext,
                        record_version: record_version as i64,
                        updated_at: now,
                    };
                    database::upsert_record(&tx, &raw)?;
                    merged_manifest_entries.push(ManifestEntry {
                        uuid: target.clone(),
                        record_version,
                        ciphertext_hash: ct_hash.to_hex().to_string(),
                    });
                    merged_working.insert(target, (record_version, merged));
                    merged_count += 1;
                    continue;
                }

                if let Some(existing_raw) = raw_by_uuid.get(&uuid) {
                    if let Err(e) = validate_record_payload(&pt) {
                        debug_eprintln!("[import] skipping v1 record update {:?}: {e}", pt.title);
                        errors.push(format!("{} — {e}", pt.title));
                        continue;
                    }
                    let record_version = (existing_raw.record_version as u32).saturating_add(1);
                    let (nonce, ciphertext, ct_hash) =
                        encrypt_record(&session.dek, &header_bytes, &pt, record_version)?;
                    let raw = RawRecord {
                        uuid: uuid.clone(),
                        nonce: nonce.to_vec(),
                        ciphertext: ciphertext.clone(),
                        record_version: record_version as i64,
                        updated_at: now,
                    };
                    database::upsert_record(&tx, &raw)?;
                    merged_manifest_entries.push(ManifestEntry {
                        uuid: uuid.clone(),
                        record_version,
                        ciphertext_hash: ct_hash.to_hex().to_string(),
                    });
                    raw_by_uuid.insert(uuid.clone(), raw);
                    imported_count += 1;
                    continue;
                }

                if let Err(e) = validate_record_payload(&pt) {
                    debug_eprintln!("[import] skipping v1 record {:?}: {e}", pt.title);
                    errors.push(format!("{} — {e}", pt.title));
                    continue;
                }
                imported_count += 1;
                let record_version: u32 = 1;
                let (nonce, ciphertext, ct_hash) =
                    encrypt_record(&session.dek, &header_bytes, &pt, record_version)?;

                let raw = RawRecord {
                    uuid: uuid.clone(),
                    nonce: nonce.to_vec(),
                    ciphertext: ciphertext.clone(),
                    record_version: record_version as i64,
                    updated_at: now,
                };
                database::upsert_record(&tx, &raw)?;
                new_manifest_entries.push(ManifestEntry {
                    uuid: uuid.clone(),
                    record_version,
                    ciphertext_hash: ct_hash.to_hex().to_string(),
                });
                raw_by_uuid.insert(uuid.clone(), raw);
            }

            update_manifest_after_write(&tx, &session.dek, &header_bytes, |manifest| {
                manifest.entries.extend(new_manifest_entries);
                for e in merged_manifest_entries {
                    manifest.entries.retain(|x| x.uuid != e.uuid);
                    manifest.entries.push(e);
                }
            })?;

            if let Some(commit) = commit {
                commit_pull_page_state(&tx, commit)?;
            }
            tx.commit()?;
        }

        let skipped_count = total_found - imported_count - merged_count;
        debug_eprintln!(
            "[import] done: imported={imported_count} merged={merged_count}              skipped={skipped_count} errors={}",
            errors.len()
        );
        session.invalidate_cache();
        Ok(ImportResult {
            total_found,
            imported_count,
            merged_count,
            skipped_count,
            errors,
        })
    })
}

// ── Vault Export & Encrypted Backup (.nxp) ───────────────────────────────────

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct NexxPassExportPayload {
    pub format: String,
    pub version: u32,
    pub exported_at: i64,
    pub folders: Vec<stored::FolderPlaintext>,
    pub records: Vec<stored::RecordPlaintext>,
}

/// Verifies that the provided master password correctly unwraps the current vault DEK.
pub fn verify_master_password(password: Vec<u8>) -> Result<(), NexxError> {
    let password = Zeroizing::new(password);
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;

        // Re-verification is a real password check, so it shares the throttle.
        // If it did not, a re-verification prompt would become the unlimited
        // guessing oracle the throttle exists to close.
        let _dek = verify_master_password_throttled(&conn, &password, &header)?;
        Ok(())
    })
}

/// Exports the unlocked vault as a formatted JSON string.
/// Includes all active folders and records (trashed records are excluded).
pub fn export_vault_json() -> Result<String, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;

        let folders_decrypted = if header_is_v2(&header) {
            load_folders_decrypted(&conn, &header_bytes, &session.dek)?
                .into_iter()
                .map(|(_, f)| f)
                .collect()
        } else {
            Vec::new()
        };

        let mut stored_records = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
        stored_records.retain(|r| r.plaintext.trashed_at.is_none());
        let records: Vec<stored::RecordPlaintext> =
            stored_records.into_iter().map(|r| r.plaintext).collect();

        let payload = NexxPassExportPayload {
            format: "nexxpass".to_string(),
            version: 1,
            exported_at: now_unix(),
            folders: folders_decrypted,
            records,
        };

        serde_json::to_string_pretty(&payload)
            .map_err(|e| NexxError::CryptoError(format!("JSON serialization error: {e}")))
    })
}

/// Serializes a single record as JSON for incremental sync encryption.
pub fn export_record_json(uuid: String) -> Result<String, NexxError> {
    state::with_session(|session| export_record_json_for_session(session, &uuid))
}

fn export_record_json_for_session(session: &VaultSession, uuid: &str) -> Result<String, NexxError> {
    let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
    let header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&header_bytes)?;
    let pt = load_plaintext_by_uuid(&conn, &header, &header_bytes, session, uuid)?;
    serde_json::to_string(&pt)
        .map_err(|e| NexxError::CryptoError(format!("Record serialization error: {e}")))
}

const ACCOUNT_RECOVERY_MAGIC: &[u8; 8] = b"NXPREC01";
const ACCOUNT_RECOVERY_VERSION: u8 = 3;
const ACCOUNT_RECOVERY_SALT_LEN: usize = 16;
const ACCOUNT_RECOVERY_NONCE_LEN: usize = 12;
const ACCOUNT_RECOVERY_TAG_LEN: usize = 16;
const ACCOUNT_RECOVERY_AAD: &[u8] = b"NexxPass/AccountRecovery/v3";

fn derive_account_recovery_key(
    password: &[u8],
    salt: &[u8],
    memory_kib: u32,
    iterations: u32,
    parallelism: u32,
) -> Result<Zeroizing<[u8; 32]>, NexxError> {
    if memory_kib > 262_144 || iterations > 10 || parallelism > 8 {
        return Err(NexxError::CryptoError(
            "Account recovery KDF parameters exceed limits".to_string(),
        ));
    }

    let params = argon2::Params::new(memory_kib, iterations, parallelism, Some(32))
        .map_err(|e| NexxError::CryptoError(format!("Argon2 param error: {e}")))?;
    let argon2 = argon2::Argon2::new(argon2::Algorithm::Argon2id, argon2::Version::V0x13, params);
    let mut key = Zeroizing::new([0u8; 32]);
    argon2
        .hash_password_into(password, salt, key.as_mut())
        .map_err(|e| NexxError::CryptoError(format!("Argon2 error: {e}")))?;
    Ok(key)
}

/// Encrypts an account recovery payload using the version-3 recovery envelope.
/// The Argon2id-derived key stays inside Rust and is zeroized after use.
pub fn encrypt_account_recovery_v3(
    payload: Vec<u8>,
    master_password: String,
    memory_kib: u32,
    iterations: u32,
    parallelism: u32,
) -> Result<Vec<u8>, NexxError> {
    use aes_gcm::aead::{Aead, KeyInit, Payload as AeadPayload};
    use aes_gcm::{Aes256Gcm, Nonce};

    if master_password.is_empty() {
        return Err(NexxError::CryptoError(
            "Master password cannot be empty".to_string(),
        ));
    }

    let password = Zeroizing::new(master_password.into_bytes());
    let plaintext = Zeroizing::new(payload);
    let mut salt = [0u8; ACCOUNT_RECOVERY_SALT_LEN];
    let mut nonce = [0u8; ACCOUNT_RECOVERY_NONCE_LEN];
    OsRng.fill_bytes(&mut salt);
    OsRng.fill_bytes(&mut nonce);

    let key = derive_account_recovery_key(&password, &salt, memory_kib, iterations, parallelism)?;
    let cipher = Aes256Gcm::new_from_slice(key.as_ref())
        .map_err(|_| NexxError::CryptoError("Recovery cipher initialization failed".to_string()))?;
    let ciphertext = cipher
        .encrypt(
            Nonce::from_slice(&nonce),
            AeadPayload {
                msg: plaintext.as_slice(),
                aad: ACCOUNT_RECOVERY_AAD,
            },
        )
        .map_err(|_| NexxError::CryptoError("Recovery encryption failed".to_string()))?;

    let mut output = Vec::with_capacity(
        ACCOUNT_RECOVERY_MAGIC.len()
            + 1
            + ACCOUNT_RECOVERY_SALT_LEN
            + ACCOUNT_RECOVERY_NONCE_LEN
            + ciphertext.len(),
    );
    output.extend_from_slice(ACCOUNT_RECOVERY_MAGIC);
    output.push(ACCOUNT_RECOVERY_VERSION);
    output.extend_from_slice(&salt);
    output.extend_from_slice(&nonce);
    output.extend_from_slice(&ciphertext);
    Ok(output)
}

/// Decrypts a version-3 account recovery envelope.
/// Authentication failures map to the same error as an incorrect password.
pub fn decrypt_account_recovery_v3(
    payload: Vec<u8>,
    master_password: String,
    memory_kib: u32,
    iterations: u32,
    parallelism: u32,
) -> Result<Vec<u8>, NexxError> {
    use aes_gcm::aead::{Aead, KeyInit, Payload as AeadPayload};
    use aes_gcm::{Aes256Gcm, Nonce};

    let header_len =
        ACCOUNT_RECOVERY_MAGIC.len() + 1 + ACCOUNT_RECOVERY_SALT_LEN + ACCOUNT_RECOVERY_NONCE_LEN;
    if payload.len() < header_len + ACCOUNT_RECOVERY_TAG_LEN
        || !payload.starts_with(ACCOUNT_RECOVERY_MAGIC)
        || payload[ACCOUNT_RECOVERY_MAGIC.len()] != ACCOUNT_RECOVERY_VERSION
    {
        return Err(NexxError::CryptoError(
            "Invalid version-3 account recovery envelope".to_string(),
        ));
    }

    let salt_start = ACCOUNT_RECOVERY_MAGIC.len() + 1;
    let nonce_start = salt_start + ACCOUNT_RECOVERY_SALT_LEN;
    let ciphertext_start = nonce_start + ACCOUNT_RECOVERY_NONCE_LEN;
    let salt = &payload[salt_start..nonce_start];
    let nonce = &payload[nonce_start..ciphertext_start];
    let ciphertext = &payload[ciphertext_start..];

    let password = Zeroizing::new(master_password.into_bytes());
    let key = derive_account_recovery_key(&password, salt, memory_kib, iterations, parallelism)?;
    let cipher = Aes256Gcm::new_from_slice(key.as_ref())
        .map_err(|_| NexxError::CryptoError("Recovery cipher initialization failed".to_string()))?;
    cipher
        .decrypt(
            Nonce::from_slice(nonce),
            AeadPayload {
                msg: ciphertext,
                aad: ACCOUNT_RECOVERY_AAD,
            },
        )
        .map_err(|_| NexxError::InvalidMasterPassword)
}

/// Serializes the unlocked vault as a FIDO Credential Exchange Format (CXF
/// 1.0) document — the payload Android's Credentials Transfer API hands a
/// peer credential provider when the user moves credentials *out of*
/// NexxPass. Logins, passkeys, authenticators, notes, cards and identities
/// are included; record types CXF cannot express here (SSH keys, Wi-Fi,
/// databases, API credentials) and trashed records are left out. See
/// `vault::cxf` for the mapping rules.
pub fn build_cxf_export() -> Result<String, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let mut stored_records = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
        stored_records.retain(|r| r.plaintext.trashed_at.is_none());
        let records: Vec<stored::RecordPlaintext> =
            stored_records.into_iter().map(|r| r.plaintext).collect();
        crate::vault::cxf::build(&records, now_unix())
            .map_err(|e| NexxError::CryptoError(format!("CXF export error: {e}")))
    })
}

/// Exports the unlocked vault as an encrypted `.nxp` binary backup.
/// Protected by Argon2id + XChaCha20-Poly1305 with the specified export password.
pub fn export_vault_encrypted(export_password: String) -> Result<Vec<u8>, NexxError> {
    use chacha20poly1305::aead::{Aead, KeyInit, Payload};
    use chacha20poly1305::XChaCha20Poly1305;

    if export_password.trim().is_empty() {
        return Err(NexxError::CryptoError(
            "Export password cannot be empty".to_string(),
        ));
    }
    let export_password = Zeroizing::new(export_password.into_bytes());
    let json_bytes = Zeroizing::new(export_vault_json()?.into_bytes());

    let mut salt = [0u8; 32];
    OsRng.fill_bytes(&mut salt);

    let kdf_memory_kib: u32 = 65_536;
    let kdf_iterations: u32 = 3;
    let kdf_parallelism: u32 = 4;

    let params = argon2::Params::new(kdf_memory_kib, kdf_iterations, kdf_parallelism, Some(32))
        .map_err(|e| NexxError::CryptoError(format!("Argon2 param error: {e}")))?;

    let argon2 = argon2::Argon2::new(argon2::Algorithm::Argon2id, argon2::Version::V0x13, params);
    let mut kek = Zeroizing::new([0u8; 32]);
    argon2
        .hash_password_into(&export_password, &salt, kek.as_mut())
        .map_err(|e| NexxError::CryptoError(format!("Argon2 error: {e}")))?;

    let mut nonce = [0u8; 24];
    OsRng.fill_bytes(&mut nonce);

    // Build 50-byte header:
    // 0..4: b"NEXP"
    // 4..6: version (u16 BE = 1)
    // 6..10: memory_kib (u32 BE = 65536)
    // 10..14: iterations (u32 BE = 3)
    // 14..18: parallelism (u32 BE = 4)
    // 18..50: salt (32 bytes)
    let mut header_bytes = Vec::with_capacity(50);
    header_bytes.extend_from_slice(b"NEXP");
    header_bytes.extend_from_slice(&1u16.to_be_bytes());
    header_bytes.extend_from_slice(&kdf_memory_kib.to_be_bytes());
    header_bytes.extend_from_slice(&kdf_iterations.to_be_bytes());
    header_bytes.extend_from_slice(&kdf_parallelism.to_be_bytes());
    header_bytes.extend_from_slice(&salt);

    let cipher = XChaCha20Poly1305::new_from_slice(kek.as_ref())
        .map_err(|e| NexxError::CryptoError(format!("Cipher init error: {e}")))?;

    let ciphertext = cipher
        .encrypt(
            (&nonce).into(),
            Payload {
                msg: &json_bytes,
                aad: &header_bytes,
            },
        )
        .map_err(|_| NexxError::CryptoError("Encryption failed".to_string()))?;

    let mut result = Vec::with_capacity(header_bytes.len() + nonce.len() + ciphertext.len());
    result.extend_from_slice(&header_bytes);
    result.extend_from_slice(&nonce);
    result.extend_from_slice(&ciphertext);

    Ok(result)
}

/// Decrypts an encrypted `.nxp` backup file into its JSON plaintext string.
pub fn decrypt_nxp_export(payload: Vec<u8>, export_password: String) -> Result<String, NexxError> {
    use chacha20poly1305::aead::{Aead, KeyInit, Payload};
    use chacha20poly1305::XChaCha20Poly1305;

    if payload.len() < 50 + 24 + 16 {
        return Err(NexxError::CryptoError(
            "File is too small to be a valid NexxPass encrypted export (.nxp)".to_string(),
        ));
    }
    if &payload[0..4] != b"NEXP" {
        return Err(NexxError::CryptoError(
            "Invalid file format: missing NEXP header magic".to_string(),
        ));
    }

    let version = u16::from_be_bytes([payload[4], payload[5]]);
    if version != 1 {
        return Err(NexxError::CryptoError(format!(
            "Unsupported .nxp version: {version}"
        )));
    }

    let kdf_memory_kib = u32::from_be_bytes([payload[6], payload[7], payload[8], payload[9]]);
    let kdf_iterations = u32::from_be_bytes([payload[10], payload[11], payload[12], payload[13]]);
    let kdf_parallelism = u32::from_be_bytes([payload[14], payload[15], payload[16], payload[17]]);

    if kdf_memory_kib != DEFAULT_KDF_MEMORY_KIB
        || kdf_iterations != DEFAULT_KDF_ITERATIONS
        || kdf_parallelism != DEFAULT_KDF_PARALLELISM
    {
        return Err(NexxError::CryptoError(
            "Unsupported or out-of-range KDF parameters in .nxp archive".to_string(),
        ));
    }

    let salt = &payload[18..50];

    let header_bytes = &payload[0..50];
    let nonce: [u8; 24] = payload[50..74]
        .try_into()
        .map_err(|_| NexxError::CryptoError("Invalid nonce".to_string()))?;
    let ciphertext = &payload[74..];

    let export_password = Zeroizing::new(export_password.into_bytes());

    let params = argon2::Params::new(kdf_memory_kib, kdf_iterations, kdf_parallelism, Some(32))
        .map_err(|e| NexxError::CryptoError(format!("Argon2 param error: {e}")))?;

    let argon2 = argon2::Argon2::new(argon2::Algorithm::Argon2id, argon2::Version::V0x13, params);
    let mut kek = Zeroizing::new([0u8; 32]);
    argon2
        .hash_password_into(&export_password, salt, kek.as_mut())
        .map_err(|e| NexxError::CryptoError(format!("Argon2 error: {e}")))?;

    let cipher = XChaCha20Poly1305::new_from_slice(kek.as_ref())
        .map_err(|_| NexxError::InvalidMasterPassword)?;

    let plaintext_bytes = Zeroizing::new(
        cipher
            .decrypt(
                (&nonce).into(),
                Payload {
                    msg: ciphertext,
                    aad: header_bytes,
                },
            )
            .map_err(|_| NexxError::InvalidMasterPassword)?,
    );

    String::from_utf8(plaintext_bytes.to_vec())
        .map_err(|e| NexxError::CryptoError(format!("Decrypted data is not valid UTF-8: {e}")))
}

// ── Tests ─────────────────────────────────────────────────────────────────────

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn account_recovery_v3_round_trip_and_wrong_password() {
        let payload = br#"{"accountId":"test","secret":"sensitive"}"#.to_vec();
        let encrypted = encrypt_account_recovery_v3(
            payload.clone(),
            "correct-password".to_string(),
            8192,
            1,
            1,
        )
        .unwrap();

        assert_eq!(&encrypted[..8], ACCOUNT_RECOVERY_MAGIC);
        assert_eq!(encrypted[8], ACCOUNT_RECOVERY_VERSION);
        assert_eq!(
            decrypt_account_recovery_v3(
                encrypted.clone(),
                "correct-password".to_string(),
                8192,
                1,
                1,
            )
            .unwrap(),
            payload
        );
        assert!(matches!(
            decrypt_account_recovery_v3(encrypted, "wrong-password".to_string(), 8192, 1, 1,),
            Err(NexxError::InvalidMasterPassword)
        ));
    }

    #[test]
    fn test_core_version() {
        assert_eq!(core_version(), "NexxPass Rust Core 0.1.0");
    }

    #[test]
    fn sync_record_blob_uses_npssv1_envelope_and_binds_versions() {
        let account_id = [0x31; 32];
        let item_id = uuid::Uuid::parse_str("c6ea9a34-770d-4c62-9c33-9ffb5041f0a3").unwrap();
        let key = [0x72; 32];
        let json = br#"{"password":"secret"}"#;
        let blob = encrypt_sync_blob_payload(&account_id, &item_id, 9, 1, &key, json).unwrap();
        let envelope = URL_SAFE_NO_PAD.decode(blob).unwrap();
        assert!(envelope.len() >= 552);
        assert!(!envelope.windows(json.len()).any(|window| window == json));

        let nonce: [u8; 24] = envelope[..24].try_into().unwrap();
        let aad = [
            b"NexxPass/SyncBlob/v1".as_slice(),
            account_id.as_slice(),
            item_id.as_bytes(),
            &9u32.to_be_bytes(),
            &1u32.to_be_bytes(),
        ]
        .concat();
        let plaintext = decrypt_with_dek(&key, &nonce, &envelope[24..], &aad).unwrap();
        let json_len = u32::from_le_bytes(plaintext[..4].try_into().unwrap()) as usize;
        assert_eq!(&plaintext[4..4 + json_len], json);
        assert!(plaintext[4 + json_len..].iter().all(|byte| *byte == 0));

        let mut wrong_aad = aad;
        let last = wrong_aad.len() - 1;
        wrong_aad[last] = 2;
        assert!(decrypt_with_dek(&key, &nonce, &envelope[24..], &wrong_aad).is_err());
    }

    #[test]
    fn test_import_records_validate_after_login_build() {
        use crate::vault::importers;

        // Realistic 1PUX export.data JSON covering every category the parser handles.
        let json = r#"{
            "accounts": [{
                "vaults": [{
                    "items": [
                        {
                            "categoryUuid": "001",
                            "overview": {"title": "GitHub", "url": "https://github.com"},
                            "details": {
                                "loginFields": [
                                    {"designation": "username", "value": {"string": "octocat"}},
                                    {"designation": "password", "value": {"concealed": "hunter2"}}
                                ]
                            }
                        },
                        {
                            "categoryUuid": "003",
                            "overview": {"title": "WiFi Note"},
                            "details": {"notesPlain": "home network note"}
                        },
                        {
                            "categoryUuid": "002",
                            "overview": {"title": "Corporate Visa"},
                            "details": {"sections": [{"fields": [
                                {"id": "ccnum", "value": {"string": "4111111111111111"}},
                                {"id": "cardholder", "value": {"string": "Octo Cat"}}
                            ]}]}
                        },
                        {
                            "categoryUuid": "004",
                            "overview": {"title": "My Identity"},
                            "details": {"sections": [{"fields": [
                                {"id": "firstname", "value": {"string": "Octo"}},
                                {"id": "lastname", "value": {"string": "Cat"}}
                            ]}]}
                        },
                        {
                            "categoryUuid": "102",
                            "overview": {"title": "Prod DB"},
                            "details": {"sections": [{"fields": [
                                {"id": "host", "value": {"string": "db.example.com"}},
                                {"id": "password", "value": {"concealed": "pw"}}
                            ]}]}
                        },
                        {
                            "categoryUuid": "109",
                            "overview": {"title": "Home WiFi"},
                            "details": {"sections": [{"fields": [
                                {"id": "ssid", "value": {"string": "MyNetwork"}},
                                {"id": "password", "value": {"concealed": "wifipw"}}
                            ]}]}
                        }
                    ]
                }]
            }]
        }"#;

        let (records, _) =
            importers::parse_import_payload(json.as_bytes(), importers::ImportFormat::AutoDetect)
                .expect("parse failed");
        assert!(!records.is_empty(), "parser produced no records");

        for rec in &records {
            let pt = RecordPlaintext {
                schema_version: stored::RECORD_SCHEMA_VERSION,
                uuid: uuid::Uuid::new_v4().to_string(),
                title: rec.title.clone(),
                notes: rec.notes.clone(),
                url: rec.url.clone(),
                tags: rec.tags.clone(),
                favorite: rec.favorite,
                archived: rec.archived,
                created_at: rec.created_at.unwrap_or(0),
                updated_at: rec.updated_at.unwrap_or(0),
                record_type: rec.record_type,
                login: build_import_login(rec),
                uris: rec.uris.clone(),
                secure_note: rec.secure_note.clone(),
                card: rec.card.clone(),
                identity: rec.identity.clone(),
                ssh_key: rec.ssh_key.clone(),
                wifi: rec.wifi.clone(),
                database: rec.database.clone(),
                api_credential: rec.api_credential.clone(),
                passkey: rec.passkey.clone(),
                custom_fields: rec.custom_fields.clone(),
                security_questions: rec.security_questions.clone(),
                password_history: rec.password_history.clone(),
                linked_records: rec.linked_records.clone(),
                folder_uuid: None,
                attachments: Vec::new(),
                trashed_at: None,
            };
            validate_record_payload(&pt).unwrap_or_else(|e| {
                panic!(
                    "record {:?} ({:?}) failed validation: {e}",
                    pt.title, pt.record_type
                )
            });
        }
    }

    #[test]
    fn test_build_import_login_populates_from_top_level_fields() {
        use crate::vault::importers::ImportedRecord;

        // Simulates what every parser produces: top-level username/password,
        // login field left as None via ..Default::default().
        let rec = ImportedRecord {
            title: "Example".into(),
            username: "user".into(),
            password: "pass".into(),
            totp_secret: Some("JBSWY3DPEHPK3PXP".into()),
            record_type: stored::RecordType::Login,
            uris: vec![stored::RecordUri {
                uri: "https://example.com".into(),
                match_mode: stored::UriMatchMode::Domain,
                pattern: String::new(),
            }],
            ..Default::default()
        };
        assert!(rec.login.is_none(), "parser should leave login as None");

        let login = build_import_login(&rec).expect("Login type must produce LoginData");
        assert_eq!(login.username, "user");
        assert_eq!(login.password, "pass");
        assert_eq!(login.totp.as_deref(), Some("JBSWY3DPEHPK3PXP"));
        assert_eq!(login.uris.len(), 1);

        // Non-login types must not get a login payload.
        let note = ImportedRecord {
            record_type: stored::RecordType::SecureNote,
            ..Default::default()
        };
        assert!(build_import_login(&note).is_none());
    }

    #[test]
    fn test_date_helpers_anchor_and_month_end() {
        assert_eq!(days_from_civil(1970, 1, 1), 0);
        assert_eq!(civil_from_days(0), (1970, 1, 1));
        assert_eq!(
            civil_from_days(days_from_civil(2031, 12, 31)),
            (2031, 12, 31)
        );

        assert_eq!(parse_iso_date("2030-01-14"), Some((2030, 1, 14)));
        assert_eq!(parse_iso_date("2030-01"), None);
        assert_eq!(parse_iso_date("2030-13-01"), None);
        assert_eq!(parse_iso_date("not-a-date"), None);
        assert_eq!(parse_iso_date(""), None);

        // An 02/2028 card is valid through the 29th (leap February), and a
        // December card through the 31st — the reminder counts whole months.
        assert_eq!(expiry_month_end_days(2028, 2), days_from_civil(2028, 2, 29));
        assert_eq!(
            expiry_month_end_days(2027, 12),
            days_from_civil(2027, 12, 31)
        );
        assert_eq!(iso_date(2030, 1, 4), "2030-01-04");
    }

    fn mk_record(uuid: &str, title: &str, updated_at: i64) -> RecordPlaintext {
        RecordPlaintext {
            schema_version: stored::RECORD_SCHEMA_VERSION,
            uuid: uuid.to_string(),
            title: title.to_string(),
            notes: None,
            url: None,
            tags: Vec::new(),
            favorite: false,
            archived: false,
            created_at: 100,
            updated_at,
            record_type: stored::RecordType::Login,
            login: None,
            uris: Vec::new(),
            secure_note: None,
            card: None,
            identity: None,
            ssh_key: None,
            wifi: None,
            database: None,
            api_credential: None,
            passkey: None,
            custom_fields: Vec::new(),
            security_questions: Vec::new(),
            password_history: Vec::new(),
            linked_records: Vec::new(),
            folder_uuid: None,
            attachments: Vec::new(),
            trashed_at: None,
        }
    }

    fn mk_login(username: &str, password: &str) -> stored::LoginData {
        stored::LoginData {
            username: username.to_string(),
            password: password.to_string(),
            totp: None,
            uris: Vec::new(),
            second_password: None,
            password_changed_at: None,
        }
    }

    #[test]
    fn test_merge_plaintext_newer_wins_but_empty_never_erases() {
        let mut existing = mk_record("uuid-existing", "Old title", 200);
        existing.notes = Some("keep me".to_string());
        existing.tags = vec!["keep".to_string()];
        existing.login = Some(mk_login("alice", "old-pass"));

        let mut incoming = mk_record("uuid-incoming", "New title", 300);
        incoming.notes = None; // absent in the export
        incoming.tags = vec!["add".to_string()];
        incoming.login = Some(mk_login("alice", "new-pass"));

        let merged = merge_plaintext(&existing, &incoming).expect("merge");
        assert_eq!(merged.title, "New title", "newer title wins");
        assert_eq!(
            merged.notes.as_deref(),
            Some("keep me"),
            "an absent field must not blank a populated one"
        );
        assert_eq!(
            merged.login.as_ref().map(|l| l.password.clone()).as_deref(),
            Some("new-pass"),
            "newer password wins"
        );
        assert!(merged.tags.contains(&"keep".to_string()));
        assert!(merged.tags.contains(&"add".to_string()), "tags union");
        assert_eq!(merged.uuid, "uuid-existing", "uuid is pinned to the target");
        assert_eq!(merged.created_at, 100, "created_at is pinned to the target");
        assert_eq!(merged.updated_at, 300, "updated_at moves to the newest");
    }

    #[test]
    fn test_merge_plaintext_older_wins_when_incoming_is_stale() {
        let mut existing = mk_record("uuid-existing", "Existing", 500);
        existing.folder_uuid = Some("folder-b".to_string());
        existing.archived = true;
        existing.trashed_at = Some(700);

        let mut incoming = mk_record("uuid-incoming", "Incoming", 100);
        incoming.favorite = true;
        incoming.archived = false;
        incoming.created_at = 1;

        let merged = merge_plaintext(&existing, &incoming).expect("merge");
        assert_eq!(merged.title, "Existing", "stale export cannot rename");
        assert_eq!(merged.folder_uuid.as_deref(), Some("folder-b"));
        assert_eq!(merged.created_at, 100, "created_at is pinned to the target");
        assert_eq!(merged.updated_at, 500, "a stale import cannot lower it");
        assert!(merged.archived, "merging must not un-shelve a record");
        assert!(merged.favorite, "favourites union, never drop");
        assert_eq!(merged.trashed_at, Some(700), "trash state is pinned");
        assert_eq!(merged.record_type, stored::RecordType::Login);
    }

    #[test]
    fn test_import_dedupe_key_is_normalized_and_type_scoped() {
        let login = import_dedupe_key(
            stored::RecordType::Login,
            "  GitHub ",
            " Alice ",
            Some("https://github.com/"),
        );
        let same = import_dedupe_key(
            stored::RecordType::Login,
            "github",
            "alice",
            Some("HTTPS://GitHub.com"),
        );
        assert_eq!(
            login, same,
            "case, padding and trailing slash are irrelevant"
        );

        let card = import_dedupe_key(stored::RecordType::Card, "GitHub", "Alice", None);
        assert_ne!(login, card, "a Card must never match a Login");

        let other_user = import_dedupe_key(
            stored::RecordType::Login,
            "GitHub",
            "bob",
            Some("https://github.com/"),
        );
        assert_ne!(
            login, other_user,
            "a different username is a different record"
        );
    }

    #[test]
    fn test_canonical_username_falls_back_to_identity_and_card() {
        assert_eq!(
            canonical_username(" alice ", Some(&stored::IdentityData::default()), None),
            "alice",
            "the login username wins when present"
        );

        let mut id = stored::IdentityData::default();
        id.email = "alice@example.com".to_string();
        id.full_name = "Alice Example".to_string();
        assert_eq!(canonical_username("", Some(&id), None), "alice@example.com");

        let mut id2 = stored::IdentityData::default();
        id2.full_name = "Alice Example".to_string();
        assert_eq!(canonical_username("", Some(&id2), None), "Alice Example");

        let mut card = stored::CardData::default();
        card.cardholder_name = "Alice Example".to_string();
        assert_eq!(canonical_username("", None, Some(&card)), "Alice Example");

        assert_eq!(canonical_username("", None, None), "");
    }
}
