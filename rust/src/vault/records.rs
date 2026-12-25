//! Record encryption and decryption (AGENTS2 §7).
//!
//! All fields — title, username, password, URL, notes — are encrypted.
//! Titles and URLs leak what accounts a person holds; encrypt them.
//!
//! Record AAD = blake3(header_config_bytes) || uuid_bytes || record_version_le_u32
//!
//! The header is represented by its *config bytes* (magic through AEAD id,
//! excluding slot_count and every key slot), which are invariant across slot
//! add/remove and master-password rewraps. This is what lets biometric slot 2
//! be enrolled or removed without re-encrypting any records, while still
//! binding each ciphertext to the vault's KDF parameters and salt (defeating
//! parameter-downgrade replay).
//!
//! The AAD binds each ciphertext to its identity and version, preventing
//! cross-uuid replay and version rollback attacks.
//!
//! # Schema v3
//!
//! Record payload schema v3 (see `docs/record-schema-v3-plan.md`): login
//! fields are grouped under a `login` sub-object, favourites are a first-class
//! `favorite` bool, and every item type can carry `custom_fields`,
//! `security_questions` and `password_history`. Wire enum names are lowercase.

use serde::{Deserialize, Serialize};
use zeroize::{Zeroize, ZeroizeOnDrop};

use crate::errors::NexxError;
use crate::vault::crypto::{decrypt_with_dek, encrypt_with_dek};
use crate::vault::header::header_config_bytes;

/// What a record is for. Drives which autofill fields it may be offered on.
///
/// Fieldless, so there is nothing secret to zeroise; it only has to satisfy the
/// `Zeroize` bound required by [`RecordPlaintext`]'s derive.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum RecordType {
    #[default]
    Login,
    SecureNote,
    Card,
    /// A reusable personal-details record: name, address, phone, and the
    /// high-sensitivity government identifiers. Offered only on a form the
    /// service has classified as an identity form.
    Identity,
    /// A standalone 2FA entry: an authenticator key with no username or
    /// password of its own. Never offered on any autofill form — it holds a
    /// code to read, not a credential to fill.
    Authenticator,
    SshKey,
    Wifi,
    Database,
    ApiCredential,
    /// A passkey (WebAuthn/FIDO2 credential). The private key lives sealed
    /// inside the record envelope like every other secret. Appended last so
    /// existing variant indices stay stable.
    Passkey,
    /// Environment variables for one project and stage (`docs/cli-env.md`).
    /// Never offered by autofill. Appended last so indices stay stable;
    /// app versions before it quarantine such records instead of showing
    /// them.
    Environment,
}

impl Zeroize for RecordType {
    fn zeroize(&mut self) {
        // No secret material.
    }
}

/// Credit-card details. Never offered outside a form that looks like a card
/// form; see [`RecordType::Card`].
#[derive(Debug, Clone, Default, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct CardData {
    pub cardholder_name: String,
    pub number: String,
    pub exp_month: Option<u32>,
    pub exp_year: Option<u32>,
    /// CVV / CVC / CID.
    pub code: String,
    pub brand: Option<String>,
    /// Card PIN / ATM code. Separate from the CVV: a PIN is chosen by the
    /// cardholder and reused across the physical card's life, never printed
    /// on it, so it is stored (and revealed) independently.
    #[serde(default)]
    pub pin: String,
    /// `valid_from` — the month/year the card becomes valid ("08/25").
    /// Distinct from expiry: some cards print both, and a virtual card's
    /// start date is when it was issued.
    #[serde(default)]
    pub valid_from_month: Option<u32>,
    #[serde(default)]
    pub valid_from_year: Option<u32>,
    /// `"physical"`, `"virtual"` or `"single_use"`; empty when unset.
    #[serde(default)]
    pub card_type: String,
    /// UUID of an identity record holding the billing address, or `None`.
    #[serde(default)]
    pub billing_identity_uuid: Option<String>,
    /// Inline billing address, used when no identity record is linked.
    #[serde(default)]
    pub billing_address_line1: String,
    #[serde(default)]
    pub billing_address_line2: String,
    #[serde(default)]
    pub billing_city: String,
    #[serde(default)]
    pub billing_region: String,
    #[serde(default)]
    pub billing_postal_code: String,
    #[serde(default)]
    pub billing_country: String,
}

/// Personal details for a checkout or account form.
///
/// Mirrors the field set of Bitwarden's `AutofillPartition.Identity`, with two
/// deliberate differences:
///
///  - **Email lives here, not in `username`.** Bitwarden stores the address in
///    the cipher's username and maps it back with `AutofillHint.Login.USERNAME`.
///    Keeping it in `identity.email` means an identity record can hold a name
///    and address without a login-shaped `username` sitting next to it.
///  - **Phone is an identity field, not a login identifier.** Bitwarden
///    classifies `phone` as `Login.USERNAME`; that turns every "contact us"
///    form into a login form. Here it is `identity.phone`.
///
/// Everything is `#[serde(default)]` via [`RecordPlaintext`], so a vault
/// written before this struct existed deserialises unchanged.
#[derive(Debug, Clone, Default, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct IdentityData {
    pub email: String,
    #[serde(default)]
    pub emails: Vec<String>,
    /// Honourific / title ("Dr", "Mx").
    pub prefix: String,
    pub full_name: String,
    pub given_name: String,
    pub middle_name: String,
    pub family_name: String,
    /// Street line 1.
    pub street_address: String,
    /// Street line 2 — apartment, suite, unit.
    pub extended_address: String,
    /// Street line 3 (Bitwarden `address3`).
    #[serde(default)]
    pub address_line3: String,
    /// Pre-joined "line1, line2, city, region, postcode" for forms that ask
    /// for one multi-line box.
    pub full_address: String,
    pub locality: String,
    pub region: String,
    pub country: String,
    pub postal_code: String,
    pub phone: String,
    #[serde(default)]
    pub phones: Vec<String>,
    pub company: String,
    /// Social security number. Classified on narrow terms only — a false
    /// positive here writes a government identifier where the user expected
    /// some innocuous field.
    pub ssn: String,
    pub passport_number: String,
    pub license_number: String,
    /// Optional UUID of a linked vault card record, or None if inline / unlinked.
    #[serde(default)]
    pub linked_card_uuid: Option<String>,

    // ── Personal details ────────────────────────────────────────────────────
    /// ISO-8601 `YYYY-MM-DD`; empty when unset.
    #[serde(default)]
    pub date_of_birth: String,
    /// Free text ("Female", "Male", "Non-binary", "Prefer not to say").
    #[serde(default)]
    pub gender: String,
    /// Free text ("she/her", "he/him", "they/them").
    #[serde(default)]
    pub pronouns: String,

    // ── Passport ────────────────────────────────────────────────────────────
    #[serde(default)]
    pub passport_issuing_country: String,
    #[serde(default)]
    pub passport_issuing_authority: String,
    /// ISO-8601 `YYYY-MM-DD`; empty when unset.
    #[serde(default)]
    pub passport_issue_date: String,
    #[serde(default)]
    pub passport_expiry_date: String,

    // ── Driver's licence ────────────────────────────────────────────────────
    /// State / province that issued the licence ("CA", "Ontario").
    #[serde(default)]
    pub license_issuing_region: String,
    #[serde(default)]
    pub license_issue_date: String,
    #[serde(default)]
    pub license_expiry_date: String,

    // ── Tax identification ──────────────────────────────────────────────────
    /// Tax ID / National Insurance / NIE / CPF / VAT ID, as the user labels it.
    #[serde(default)]
    pub tax_id: String,

    // ── Emergency contact ───────────────────────────────────────────────────
    #[serde(default)]
    pub emergency_contact_name: String,
    #[serde(default)]
    pub emergency_contact_relationship: String,
    #[serde(default)]
    pub emergency_contact_phone: String,
}

/// One attachment's metadata, stored inside its owning record's encrypted
/// envelope.
///
/// Only the blob row's id is needed to fetch the bytes; the file name, MIME
/// type and size ride here so the record itself is the single source of truth
/// (and so no attachment metadata is ever written in the clear).
#[derive(Debug, Clone, Default, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct AttachmentRef {
    /// Row id in the `attachments` table.
    pub aid: u64,
    /// Stable cross-device identifier; unlike `aid`, this is not a local row id.
    #[serde(default)]
    pub sync_id: String,
    pub filename: String,
    pub mime: String,
    pub size: u64,
    pub created_at: i64,
}

/// How a stored URI is compared against the site requesting a fill.
///
/// Fieldless, so there is nothing secret to zeroise; see [`RecordType`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "lowercase")]
pub enum UriMatchMode {
    /// Host, then parent/child host, then the registrable domain (eTLD+1).
    #[default]
    Domain,
    /// Host (with port only when both sides carry one).
    Host,
    /// Whole-URI string equality.
    Exact,
    /// The stored URI is a prefix of the request URI.
    StartsWith,
    /// Never offered. A hard deny the user controls.
    Never,
    /// `match_mode` holds a regular expression; the request URI must match it
    /// in full (case-insensitive).
    Regex,
}

impl Zeroize for UriMatchMode {
    fn zeroize(&mut self) {
        // No secret material.
    }
}

/// One website or app a record is associated with.
///
/// A record holds many of these so a single login can cover `site.com`,
/// `m.site.com` and `androidapp://com.site.app` without the user saving it
/// three times.
#[derive(Debug, Clone, Default, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct RecordUri {
    pub uri: String,
    #[serde(default)]
    pub match_mode: UriMatchMode,
    /// Only meaningful for [`UriMatchMode::Regex`].
    #[serde(default)]
    pub pattern: String,
}

impl RecordUri {
    /// The URI this entry matches against, as a plain string.
    pub fn value(&self) -> &str {
        if self.match_mode == UriMatchMode::Regex && !self.pattern.is_empty() {
            &self.pattern
        } else {
            &self.uri
        }
    }
}

/// Credential material for a login-shaped record.
///
/// Groups what used to sit flat on [`RecordPlaintext`] so the record root
/// matches the industry cipher shape (Bitwarden `cipher.login`, 1Password
/// `loginFields`, Proton `data.content`).
#[derive(Debug, Clone, Default, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct LoginData {
    pub username: String,
    pub password: String,
    /// RFC 4648 base32 key or a full `otpauth://` URI.
    #[serde(default)]
    pub totp: Option<String>,
    #[serde(default)]
    pub uris: Vec<RecordUri>,
    /// A second secret for services that need two passwords on one login
    /// (1Password's "second password" designation).
    #[serde(default)]
    pub second_password: Option<String>,
    /// Unix seconds of the last password change as reported by an import
    /// source (Bitwarden `passwordRevisionDate`).
    #[serde(default)]
    pub password_changed_at: Option<i64>,
}

/// Body and rendering mode for an encrypted secure note.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "lowercase")]
pub enum SecureNoteFormat {
    #[default]
    PlainText,
    Markdown,
}

impl Zeroize for SecureNoteFormat {
    fn zeroize(&mut self) {}
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct SecureNoteData {
    pub body: String,
    #[serde(default)]
    pub format: SecureNoteFormat,
}

/// SSH key material. Private key and passphrase are always treated as secrets.
#[derive(Debug, Clone, Default, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct SshKeyData {
    pub private_key: String,
    #[serde(default)]
    pub public_key: Option<String>,
    #[serde(default)]
    pub fingerprint: Option<String>,
    #[serde(default)]
    pub key_type: Option<String>,
    #[serde(default)]
    pub comment: Option<String>,
    #[serde(default)]
    pub passphrase: Option<String>,
}

/// Wi-Fi credentials. Identifiers stay open strings to preserve unknown
/// security/EAP methods; certificate/key bytes are encrypted attachments.
#[derive(Debug, Clone, Default, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct WifiData {
    pub ssid: String,
    pub security: String,
    #[serde(default)]
    pub password: Option<String>,
    #[serde(default)]
    pub hidden: bool,
    #[serde(default)]
    pub eap_method: Option<String>,
    #[serde(default)]
    pub phase2_method: Option<String>,
    #[serde(default)]
    pub identity: Option<String>,
    #[serde(default)]
    pub anonymous_identity: Option<String>,
    #[serde(default)]
    pub ca_certificate_attachment_uuid: Option<String>,
    #[serde(default)]
    pub client_certificate_attachment_uuid: Option<String>,
    #[serde(default)]
    pub private_key_attachment_uuid: Option<String>,
}

/// Database connection details, including a secret-compatible raw connection
/// string for engines or options not represented by the common fields.
#[derive(Debug, Clone, Default, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct DatabaseData {
    pub engine: String,
    #[serde(default)]
    pub host: Option<String>,
    #[serde(default)]
    pub port: Option<u16>,
    #[serde(default)]
    pub database: Option<String>,
    #[serde(default)]
    pub username: Option<String>,
    #[serde(default)]
    pub password: Option<String>,
    #[serde(default)]
    pub socket_path: Option<String>,
    #[serde(default)]
    pub ssl_mode: Option<String>,
    #[serde(default)]
    pub connection_string: Option<String>,
    #[serde(default)]
    pub options: Vec<CustomField>,
}

/// Environment variables for one `(project, stage)`, e.g. `billing-api` /
/// `production` (`docs/cli-env.md`). One record per stage, so stages sync,
/// merge and (later) share independently.
#[derive(Debug, Clone, Default, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct EnvironmentData {
    /// Project slug, e.g. `billing-api`; groups stages in the app and CLI.
    pub project: String,
    /// Stage name, e.g. `development`, `staging`, `production`.
    pub stage: String,
    /// Always ask before handing these to the CLI; approvals are never
    /// remembered. On by default for production-like stage names.
    #[serde(default)]
    pub protected: bool,
    /// Variables in `.env` order.
    #[serde(default)]
    pub entries: Vec<EnvVar>,
}

/// One environment variable.
#[derive(Debug, Clone, Default, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct EnvVar {
    /// A POSIX name: `[A-Za-z_][A-Za-z0-9_]*`.
    pub key: String,
    /// The value; `${OTHER}` expands from the same stage.
    pub value: String,
    /// Masked in the app and in `nxp run --mask` output. Defaults to true:
    /// unknown means secret.
    #[serde(default = "default_true")]
    pub secret: bool,
    /// A comment, kept on `.env` import and export.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub note: String,
    /// Kept but not exported (`# KEY=value` in a `.env`).
    #[serde(default, skip_serializing_if = "is_false")]
    pub disabled: bool,
}

fn default_true() -> bool {
    true
}

fn is_false(b: &bool) -> bool {
    !*b
}

/// API key, bearer/basic token and OAuth client credential shapes.
#[derive(Debug, Clone, Default, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct ApiCredentialData {
    pub auth_type: String,
    #[serde(default)]
    pub base_url: Option<String>,
    #[serde(default)]
    pub header_name: Option<String>,
    #[serde(default)]
    pub scheme: Option<String>,
    #[serde(default)]
    pub key_name: Option<String>,
    #[serde(default)]
    pub key_value: Option<String>,
    #[serde(default)]
    pub username: Option<String>,
    #[serde(default)]
    pub password: Option<String>,
    #[serde(default)]
    pub token: Option<String>,
    #[serde(default)]
    pub client_id: Option<String>,
    #[serde(default)]
    pub client_secret: Option<String>,
    #[serde(default)]
    pub refresh_token: Option<String>,
    #[serde(default)]
    pub scopes: Vec<String>,
    #[serde(default)]
    pub audience: Option<String>,
    #[serde(default)]
    pub token_url: Option<String>,
    #[serde(default)]
    pub expires_at: Option<i64>,
}

/// A passkey (WebAuthn/FIDO2) credential.
///
/// The private key is a raw 32-byte P-256 scalar, base64url-encoded. It is
/// sealed inside the record envelope by the same DEK that protects every
/// other secret in the vault, and is zeroized on drop. The public half is
/// kept as a COSE_Key (CBOR) so responses never need to re-derive it.
#[derive(Debug, Clone, Default, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct PasskeyData {
    /// base64url credential id (128-bit random).
    pub credential_id: String,
    /// Relying Party id (the domain the credential is scoped to).
    pub rp_id: String,
    #[serde(default)]
    pub rp_name: Option<String>,
    /// base64url user handle (`user.id` from the creation options).
    #[serde(default)]
    pub user_id: Option<String>,
    #[serde(default)]
    pub user_name: Option<String>,
    #[serde(default)]
    pub user_display_name: Option<String>,
    /// base64url 32-byte P-256 scalar. Sealed with the record; never leaves
    /// the vault in plaintext except to sign an assertion.
    pub private_key: String,
    /// base64url CBOR COSE_Key (EC2/P-256/ES256) of the public half.
    pub public_key_cose: String,
    /// WebAuthn signature counter; incremented on every assertion. Clone
    /// detection is the Relying Party's job — it compares against its own.
    #[serde(default)]
    pub sign_count: i64,
    /// Whether this is a discoverable (resident) credential.
    #[serde(default)]
    pub discoverable: bool,
    /// Transports reported to Relying Parties (e.g. `["internal"]`).
    #[serde(default = "default_passkey_transports")]
    pub transports: Vec<String>,
    /// base64url 32-byte PRF (hmac-secret) secret used when the user was
    /// verified; what sites' `prf` outputs are derived from (fido2.rs).
    /// None for passkeys made before PRF support or imported without one.
    /// Changing or losing it changes every key a site derived, so it is
    /// carried over on every edit and travels with the record.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub prf_cred_with_uv: Option<String>,
    /// The CTAP2 without-UV secret. Never answered (results need UV); kept
    /// so an export carries the full hmac-secret pair.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub prf_cred_without_uv: Option<String>,
}

impl PasskeyData {
    /// Keeps `previous`'s PRF secrets when this is the same credential and
    /// carries none itself: the app edits records through a projection
    /// without them, and dropping one would break every site-derived key.
    pub fn keep_prf_secrets_from(&mut self, previous: Option<&PasskeyData>) {
        let Some(prev) = previous else { return };
        if prev.credential_id != self.credential_id {
            return;
        }
        if self.prf_cred_with_uv.is_none() {
            self.prf_cred_with_uv = prev.prf_cred_with_uv.clone();
        }
        if self.prf_cred_without_uv.is_none() {
            self.prf_cred_without_uv = prev.prf_cred_without_uv.clone();
        }
    }
}

fn default_passkey_transports() -> Vec<String> {
    vec!["internal".to_string()]
}

/// Typed custom field value. The secret variant drives masked-by-default UI.
#[derive(Debug, Clone, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
#[serde(tag = "type", content = "value", rename_all = "lowercase")]
pub enum CustomFieldValue {
    Text(String),
    Secret(String),
    Boolean(bool),
    Url(String),
    Email(String),
    Date(String),
    Phone(String),
    Number(String),
}

impl Default for CustomFieldValue {
    fn default() -> Self {
        Self::Text(String::new())
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct CustomField {
    pub name: String,
    pub value: CustomFieldValue,
    #[serde(default)]
    pub section: Option<String>,
    #[serde(default)]
    pub sort_order: u32,
    #[serde(default)]
    pub source_type: Option<String>,
    #[serde(default)]
    pub raw_value_json: Option<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct SecurityQuestion {
    pub question: String,
    pub answer: String,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct PasswordHistoryEntry {
    pub password: String,
    pub changed_at: i64,
}

/// A relation to another record. `external_ref` preserves a source-side link
/// that cannot be resolved to a local vault record.
#[derive(Debug, Clone, Default, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct LinkedRecordRef {
    #[serde(default)]
    pub record_uuid: Option<String>,
    pub relation: String,
    #[serde(default)]
    pub external_ref: Option<String>,
}

/// All record fields. Serialised to JSON then encrypted.
///
/// Every field added after the initial format carries `#[serde(default)]`, so
/// an older ciphertext deserialises unchanged — the format is additive and
/// needs no migration.
#[derive(Debug, Clone, Default, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct RecordPlaintext {
    #[serde(default = "record_schema_version")]
    pub schema_version: u16,
    pub uuid: String,
    pub title: String,
    #[serde(default)]
    pub notes: Option<String>,
    /// Legacy single URL retained separately from explicit URI associations.
    #[serde(default)]
    pub url: Option<String>,
    #[serde(default)]
    pub tags: Vec<String>,
    /// First-class favourite flag (replaces the old `fav` tag convention).
    #[serde(default)]
    pub favorite: bool,
    #[serde(default)]
    pub archived: bool,
    pub created_at: i64,
    pub updated_at: i64,
    #[serde(default)]
    pub record_type: RecordType,
    /// Credential material. Present for `Login` and `Authenticator` records
    /// (an Authenticator uses it to hold `totp` alone); `None` for bare
    /// notes-as-logins, cards and identities.
    #[serde(default)]
    pub login: Option<LoginData>,
    /// URI associations shared by all record kinds for autofill scoping.
    #[serde(default)]
    pub uris: Vec<RecordUri>,
    #[serde(default)]
    pub secure_note: Option<SecureNoteData>,
    #[serde(default)]
    pub card: Option<CardData>,
    #[serde(default)]
    pub identity: Option<IdentityData>,
    #[serde(default)]
    pub ssh_key: Option<SshKeyData>,
    #[serde(default)]
    pub wifi: Option<WifiData>,
    #[serde(default)]
    pub database: Option<DatabaseData>,
    #[serde(default)]
    pub api_credential: Option<ApiCredentialData>,
    /// Skipped when empty so records of every other type serialise exactly
    /// as before (older app versions ignore the absent field).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub environment: Option<EnvironmentData>,
    /// A passkey (WebAuthn/FIDO2) credential. May ride alongside a `login`
    /// payload (a login that also holds a passkey) or stand alone on a
    /// `Passkey`-type record.
    #[serde(default)]
    pub passkey: Option<PasskeyData>,
    /// User-defined fields, available on every record type.
    #[serde(default)]
    pub custom_fields: Vec<CustomField>,
    /// Security question/answer pairs, available on every record type.
    #[serde(default)]
    pub security_questions: Vec<SecurityQuestion>,
    /// Previous passwords, available on every record type.
    #[serde(default)]
    pub password_history: Vec<PasswordHistoryEntry>,
    #[serde(default)]
    pub linked_records: Vec<LinkedRecordRef>,
    /// UUID of the folder this record lives in, or `None` for the root.
    /// Inside the encrypted payload, so folder membership never leaks.
    #[serde(default)]
    pub folder_uuid: Option<String>,
    /// Every attachment this record owns. The blob bytes live in the
    /// `attachments` table (also AEAD-sealed); this is the index.
    #[serde(default)]
    pub attachments: Vec<AttachmentRef>,
    /// Unix seconds when the user moved this record to the trash, or `None`
    /// when it is live. Inside the payload so nobody can silently un-trash a
    /// record without the DEK (and the manifest still covers the envelope).
    #[serde(default)]
    pub trashed_at: Option<i64>,
}

pub const RECORD_SCHEMA_VERSION: u16 = 1;

fn record_schema_version() -> u16 {
    RECORD_SCHEMA_VERSION
}

/// Folder metadata as stored inside a folder envelope.
///
/// Folders are a separate encrypted tree rather than a field on the record so
/// a rename or move rewrites one small envelope instead of every member
/// record. Membership is recorded on the record (`folder_uuid`), keeping a
/// single source of truth and no plaintext parent links anywhere on disk.
#[derive(Debug, Clone, Default, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct FolderPlaintext {
    pub uuid: String,
    pub name: String,
    #[serde(default)]
    pub favorite: bool,
    /// Parent folder UUID, or `None` for a top-level folder.
    pub parent_uuid: Option<String>,
    pub created_at: i64,
    pub updated_at: i64,
}

/// Build the AAD bytes for a record.
///
/// AAD = blake3(header_config_bytes) || uuid_bytes || record_version_le_u32
pub fn build_record_aad(header_bytes: &[u8], uuid: &str, record_version: u32) -> Vec<u8> {
    let config = header_config_bytes(header_bytes);
    let header_hash = blake3::hash(config);
    let uuid_bytes = uuid.as_bytes();
    let version_bytes = record_version.to_le_bytes();
    let mut aad = Vec::with_capacity(32 + uuid_bytes.len() + 4);
    aad.extend_from_slice(header_hash.as_bytes());
    aad.extend_from_slice(uuid_bytes);
    aad.extend_from_slice(&version_bytes);
    aad
}

/// Error text for a record payload that fails to deserialise. Schema v3 is a
/// breaking payload change on top of an unchanged envelope format, so a
/// pre-v3 record surfaces here rather than as a generic crypto failure.
fn deserialise_error(context: &str, e: impl std::fmt::Display) -> NexxError {
    NexxError::CryptoError(format!(
        "Record deserialise ({context}; legacy pre-v3 schema? recreate the vault): {e}"
    ))
}

/// Encrypt a record plaintext. Returns (nonce, ciphertext, blake3_hash_of_ciphertext).
pub fn encrypt_record(
    dek: &[u8; 32],
    header_bytes: &[u8],
    plaintext: &RecordPlaintext,
    record_version: u32,
) -> Result<([u8; 24], Vec<u8>, blake3::Hash), NexxError> {
    let json = serde_json::to_vec(plaintext)?;
    let aad = build_record_aad(header_bytes, &plaintext.uuid, record_version);
    let (nonce, ciphertext) = encrypt_with_dek(dek, &json, &aad)?;
    let ct_hash = blake3::hash(&ciphertext);
    Ok((nonce, ciphertext, ct_hash))
}

/// Decrypt a record ciphertext back to its plaintext.
pub fn decrypt_record(
    dek: &[u8; 32],
    header_bytes: &[u8],
    uuid: &str,
    record_version: u32,
    nonce: &[u8; 24],
    ciphertext: &[u8],
) -> Result<RecordPlaintext, NexxError> {
    let aad = build_record_aad(header_bytes, uuid, record_version);
    let plaintext_bytes = decrypt_with_dek(dek, nonce, ciphertext, &aad)?;
    let record: RecordPlaintext =
        serde_json::from_slice(&plaintext_bytes).map_err(|e| deserialise_error("v1", e))?;
    Ok(record)
}

// ── v2 record envelopes (docs/vault-format.md §8.5) ──────────────────────────

/// Minimum padded record payload size in bytes.
pub const RECORD_PAD_MIN: usize = 512;
/// Padding bucket granularity in bytes.
pub const RECORD_PAD_STEP: usize = 256;
/// Length-prefix size prepended to the JSON before padding.
pub const RECORD_LEN_PREFIX: usize = 4;
/// XChaCha20-Poly1305 nonce size.
pub const RECORD_NONCE_SIZE: usize = 24;
/// Poly1305 tag size.
pub const RECORD_TAG_SIZE: usize = 16;

/// Smallest padded payload length `>= payload_len` that is a multiple of
/// [`RECORD_PAD_STEP`], with a floor of [`RECORD_PAD_MIN`].
pub fn padded_record_len(payload_len: usize) -> usize {
    let mut n = payload_len.max(RECORD_PAD_MIN);
    let rem = n % RECORD_PAD_STEP;
    if rem != 0 {
        n += RECORD_PAD_STEP - rem;
    }
    n
}

/// v2 record AAD = `blake3(header_config_bytes) || rid_le_u64`.
///
/// Binding the row id means an envelope cannot be relocated to a different row
/// (the AEAD tag fails), so row reordering is detected without exposing the
/// record's UUID in the clear.
pub fn build_record_aad_v2(header_bytes: &[u8], rid: u64) -> Vec<u8> {
    let config = header_config_bytes(header_bytes);
    let header_hash = blake3::hash(config);
    let mut aad = Vec::with_capacity(32 + 8);
    aad.extend_from_slice(header_hash.as_bytes());
    aad.extend_from_slice(&rid.to_le_bytes());
    aad
}

/// Encrypt a record into a v2 envelope: `nonce(24) || AEAD_ciphertext`.
///
/// The padded plaintext is `u32_le(json_len) || json || 0x00*`, so the exact
/// JSON length (and therefore the record's size and fields) is not observable
/// from the ciphertext size.
pub fn encrypt_record_v2(
    dek: &[u8; 32],
    header_bytes: &[u8],
    rid: u64,
    plaintext: &RecordPlaintext,
) -> Result<Vec<u8>, NexxError> {
    let json = serde_json::to_vec(plaintext)?;
    let payload_len = RECORD_LEN_PREFIX + json.len();
    let padded_len = padded_record_len(payload_len);

    let mut buf = Vec::with_capacity(padded_len);
    buf.extend_from_slice(&(json.len() as u32).to_le_bytes());
    buf.extend_from_slice(&json);
    buf.resize(padded_len, 0);

    let aad = build_record_aad_v2(header_bytes, rid);
    let (nonce, ciphertext) = encrypt_with_dek(dek, &buf, &aad)?;

    let mut envelope = Vec::with_capacity(RECORD_NONCE_SIZE + ciphertext.len());
    envelope.extend_from_slice(&nonce);
    envelope.extend_from_slice(&ciphertext);
    Ok(envelope)
}

/// Decrypt a v2 record envelope. `rid` must be the row id the envelope is
/// stored under, or authentication fails.
pub fn decrypt_record_v2(
    dek: &[u8; 32],
    header_bytes: &[u8],
    rid: u64,
    envelope: &[u8],
) -> Result<RecordPlaintext, NexxError> {
    let min_len = RECORD_NONCE_SIZE + RECORD_TAG_SIZE + RECORD_LEN_PREFIX;
    if envelope.len() < min_len {
        return Err(NexxError::CryptoError("Record envelope too short".into()));
    }
    let nonce: [u8; RECORD_NONCE_SIZE] = envelope[..RECORD_NONCE_SIZE]
        .try_into()
        .map_err(|_| NexxError::CryptoError("Record nonce size".into()))?;
    let ciphertext = &envelope[RECORD_NONCE_SIZE..];

    let aad = build_record_aad_v2(header_bytes, rid);
    let padded = decrypt_with_dek(dek, &nonce, ciphertext, &aad)?;

    if padded.len() < RECORD_LEN_PREFIX {
        return Err(NexxError::CryptoError("Record payload too short".into()));
    }
    let json_len = u32::from_le_bytes([padded[0], padded[1], padded[2], padded[3]]) as usize;
    let end = RECORD_LEN_PREFIX
        .checked_add(json_len)
        .filter(|&e| e <= padded.len())
        .ok_or_else(|| NexxError::CryptoError("Record length prefix out of range".into()))?;

    let record: RecordPlaintext = serde_json::from_slice(&padded[RECORD_LEN_PREFIX..end])
        .map_err(|e| deserialise_error("v2", e))?;
    Ok(record)
}

#[cfg(test)]
mod attachment_ref_tests {
    use super::AttachmentRef;

    #[test]
    fn older_attachment_refs_default_to_no_sync_id() {
        let reference: AttachmentRef = serde_json::from_str(
            r#"{"aid":3,"filename":"file.pdf","mime":"application/pdf","size":10,"created_at":1}"#,
        )
        .unwrap();
        assert!(reference.sync_id.is_empty());
    }
}
