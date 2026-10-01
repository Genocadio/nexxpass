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

use rand::rngs::OsRng;
use rand::RngCore;
use std::path::PathBuf;
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};
use zeroize::Zeroizing;

use crate::database::{self, BiometricMetaRow, RawRecord};
use crate::errors::NexxError;
use crate::generator::{self, PasswordOptions as GenOpts};
use crate::vault::crypto::{
    derive_kek, generate_dek, generate_nonce_into, unwrap_dek, wrap_dek_with_nonce,
};
use crate::vault::header::{
    header_aad_for_slot, VaultHeader, AEAD_ID_XCHACHA20_POLY1305, CRYPTO_PROFILE_ARGON2ID_V1,
    DEFAULT_KDF_ITERATIONS, DEFAULT_KDF_MEMORY_KIB, DEFAULT_KDF_PARALLELISM, FORMAT_VERSION_V2,
    KDF_ID_ARGON2ID, SLOT_TYPE_ANDROID_KEYSTORE, SLOT_TYPE_MASTER_PASSWORD,
};
use crate::vault::manifest::{
    decrypt_manifest, decrypt_manifest_v2, encrypt_manifest, encrypt_manifest_v2, verify_manifest,
    verify_manifest_v2, Manifest, ManifestEntry, ManifestEntryV2, ManifestV2,
};
use crate::vault::records::{
    decrypt_record, decrypt_record_v2, encrypt_record, encrypt_record_v2, RecordPlaintext,
};
use crate::vault::records as stored;
use crate::vault::state::{self, SessionOrigin, VaultSession};

// ── Shared data types exposed to Dart ────────────────────────────────────────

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
}

/// Personal details for a checkout or account form.
///
/// Every field is a `String` rather than an `Option` so the Flutter layer can
/// bind a text controller to it directly; an unset field is the empty string.
#[derive(Debug, Clone, Default)]
pub struct IdentityData {
    pub email: String,
    pub prefix: String,
    pub full_name: String,
    pub given_name: String,
    pub middle_name: String,
    pub family_name: String,
    pub street_address: String,
    pub extended_address: String,
    pub full_address: String,
    pub locality: String,
    pub region: String,
    pub country: String,
    pub postal_code: String,
    pub phone: String,
    pub company: String,
    pub ssn: String,
    pub passport_number: String,
    pub license_number: String,
}

/// A full password record as seen by the Flutter layer.
#[derive(Debug, Clone)]
pub struct Record {
    pub uuid: String,
    pub title: String,
    pub username: String,
    pub password: String,
    pub url: Option<String>,
    pub notes: Option<String>,
    pub totp_secret: Option<String>,
    pub tags: Vec<String>,
    pub created_at: i64,
    pub updated_at: i64,
    pub record_type: RecordType,
    pub card: Option<CardData>,
    pub identity: Option<IdentityData>,
    pub uris: Vec<RecordUri>,
}

/// Data required to create a new record.
///
/// [`Default`] is an empty login record, so callers only spell out the fields
/// they care about via `..Default::default()`.
#[derive(Debug, Clone, Default)]
pub struct NewRecord {
    pub title: String,
    pub username: String,
    pub password: String,
    pub url: Option<String>,
    pub notes: Option<String>,
    /// Bare base32 key or full `otpauth://` URI; `None` means no 2FA.
    pub totp_secret: Option<String>,
    pub tags: Vec<String>,
    pub record_type: RecordType,
    pub card: Option<CardData>,
    pub identity: Option<IdentityData>,
    pub uris: Vec<RecordUri>,
}

/// Summary used for the list view (no sensitive fields).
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
    pub has_totp: bool,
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
    uris
        .iter()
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
    uris
        .iter()
        .map(|u| RecordUri {
            uri: u.uri.clone(),
            match_mode: uri_match_mode_name(u.match_mode).to_string(),
            pattern: u.pattern.clone(),
        })
        .collect()
}

fn to_stored_card(card: &Option<CardData>) -> Option<stored::CardData> {
    card.as_ref().map(|c| stored::CardData {
        cardholder_name: c.cardholder_name.clone(),
        number: c.number.clone(),
        exp_month: c.exp_month.map(|m| m as u32),
        exp_year: c.exp_year.map(|y| y as u32),
        code: c.code.clone(),
        brand: c.brand.clone(),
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
    })
}

fn to_stored_identity(id: &Option<IdentityData>) -> Option<stored::IdentityData> {
    id.as_ref().map(|i| stored::IdentityData {
        email: i.email.clone(),
        prefix: i.prefix.clone(),
        full_name: i.full_name.clone(),
        given_name: i.given_name.clone(),
        middle_name: i.middle_name.clone(),
        family_name: i.family_name.clone(),
        street_address: i.street_address.clone(),
        extended_address: i.extended_address.clone(),
        full_address: i.full_address.clone(),
        locality: i.locality.clone(),
        region: i.region.clone(),
        country: i.country.clone(),
        postal_code: i.postal_code.clone(),
        phone: i.phone.clone(),
        company: i.company.clone(),
        ssn: i.ssn.clone(),
        passport_number: i.passport_number.clone(),
        license_number: i.license_number.clone(),
    })
}

fn from_stored_identity(id: &Option<stored::IdentityData>) -> Option<IdentityData> {
    id.as_ref().map(|i| IdentityData {
        email: i.email.clone(),
        prefix: i.prefix.clone(),
        full_name: i.full_name.clone(),
        given_name: i.given_name.clone(),
        middle_name: i.middle_name.clone(),
        family_name: i.family_name.clone(),
        street_address: i.street_address.clone(),
        extended_address: i.extended_address.clone(),
        full_address: i.full_address.clone(),
        locality: i.locality.clone(),
        region: i.region.clone(),
        country: i.country.clone(),
        postal_code: i.postal_code.clone(),
        phone: i.phone.clone(),
        company: i.company.clone(),
        ssn: i.ssn.clone(),
        passport_number: i.passport_number.clone(),
        license_number: i.license_number.clone(),
    })
}

/// Build the public `Record` view of a stored record.
///
/// `uris` reports [`RecordPlaintext::effective_uris`], so a legacy single-`url`
/// record and one carrying a retired `Captured from <pkg>` note both surface
/// every URI they actually answer to.
fn record_from_plaintext(pt: &RecordPlaintext) -> Record {
    Record {
        uuid: pt.uuid.clone(),
        title: pt.title.clone(),
        username: pt.username.clone(),
        password: pt.password.clone(),
        url: pt.url.clone(),
        notes: pt.notes.clone(),
        totp_secret: pt.totp_secret.clone(),
        tags: pt.tags.clone(),
        created_at: pt.created_at,
        updated_at: pt.updated_at,
        record_type: match pt.record_type {
            stored::RecordType::Card => RecordType::Card,
            stored::RecordType::Identity => RecordType::Identity,
            stored::RecordType::Login => RecordType::Login,
            stored::RecordType::Authenticator => RecordType::Authenticator,
        },
        card: from_stored_card(&pt.card),
        identity: from_stored_identity(&pt.identity),
        uris: from_stored_uris(&pt.effective_uris()),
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
pub fn unlock_vault(db_path: String, master_password: Vec<u8>) -> Result<(), NexxError> {
    let conn = database::open_db(&vault_db_path(&db_path))?;
    let header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&header_bytes)?;
    verify_schema_consistency(&conn, &header)?;

    // Derive KEK.
    let kek: Zeroizing<[u8; 32]> = derive_kek(&master_password, &header)?;

    // Find the master-password slot (slot_type == 1).
    let slot_idx = header
        .slots
        .iter()
        .position(|s| s.slot_type == SLOT_TYPE_MASTER_PASSWORD)
        .ok_or(NexxError::InvalidMasterPassword)?;

    // Stable slot AAD for this header format.
    let aad_bytes = slot_aad(&header, slot_idx);

    // Unwrap DEK. Errors are InvalidMasterPassword — indistinguishable from wrong password.
    let dek = unwrap_dek(&kek, &header.slots[slot_idx], &aad_bytes)?;
    // KEK zeroized on drop.

    // Decrypt and verify the manifest + records for this format.
    verify_vault_integrity(&conn, &header, &header_bytes, &dek)?;

    // Record the master-password unlock time (re-verification policy).
    let mut meta = database::load_app_meta(&conn)?;
    meta.last_master_unlock_at = now_unix();
    database::save_app_meta(&conn, &meta)?;

    // Store session.
    state::set_session(VaultSession {
        dek,
        db_path: std::path::PathBuf::from(&db_path),
        origin: SessionOrigin::MasterPassword,
    });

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
    let path = vault_db_path(&db_path);
    let mut conn = database::open_db(&path)?;

    let header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&header_bytes)?;
    if header_is_v2(&header) {
        return Ok(()); // Already migrated.
    }
    verify_schema_consistency(&conn, &header)?;

    // Verify the master password and unwrap the DEK under the v1 AAD.
    let kek: Zeroizing<[u8; 32]> = derive_kek(&master_password, &header)?;
    let slot0_idx = header
        .slots
        .iter()
        .position(|s| s.slot_type == SLOT_TYPE_MASTER_PASSWORD)
        .ok_or(NexxError::InvalidMasterPassword)?;
    let old_aad = slot_aad(&header, slot0_idx);
    let dek = unwrap_dek(&kek, &header.slots[slot0_idx], &old_aad)?;
    // kek zeroized on drop.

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
    }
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
pub fn list_records() -> Result<Vec<RecordListItem>, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;

        Ok(stored
            .into_iter()
            .map(|s| {
                let is_identity = s.plaintext.record_type == stored::RecordType::Identity;
                let is_authenticator = s.plaintext.record_type == stored::RecordType::Authenticator;
                let subtitle = if is_identity {
                    s.plaintext
                        .identity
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
                    authenticator_subtitle(s.plaintext.totp_secret.as_deref())
                } else {
                    s.plaintext.username.clone()
                };
                RecordListItem {
                    uuid: s.plaintext.uuid.clone(),
                    title: s.plaintext.title.clone(),
                    username: subtitle,
                    updated_at: s.plaintext.updated_at,
                    record_type: record_type_name(s.plaintext.record_type).to_string(),
                    card_brand: s.plaintext.card.as_ref().and_then(|c| c.brand.clone()),
                    has_totp: s
                        .plaintext
                        .totp_secret
                        .as_deref()
                        .is_some_and(|k| !k.is_empty()),
                }
            })
            .collect())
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

/// Get a full record by UUID.
pub fn get_record(uuid: String) -> Result<Record, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;

        let pt = stored
            .into_iter()
            .find(|s| s.plaintext.uuid == uuid)
            .ok_or(NexxError::RecordNotFound)?
            .plaintext;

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
            uuid: uuid.clone(),
            title: record.title.clone(),
            username: record.username.clone(),
            password: record.password.clone(),
            url: record.url.clone(),
            notes: record.notes.clone(),
            totp_secret: record.totp_secret.clone(),
            tags: record.tags.clone(),
            created_at: now,
            updated_at: now,
            record_type: match record.record_type {
                RecordType::Card => stored::RecordType::Card,
                RecordType::Identity => stored::RecordType::Identity,
                RecordType::Login => stored::RecordType::Login,
                RecordType::Authenticator => stored::RecordType::Authenticator,
            },
            card: to_stored_card(&record.card),
            identity: to_stored_identity(&record.identity),
            uris: to_stored_uris(&record.uris),
        };

        if header_is_v2(&header) {
            let tx = conn.transaction()?;
            let rid = database::insert_envelope(&tx, &[])?;
            let envelope = encrypt_record_v2(&session.dek, &header_bytes, rid as u64, &pt)?;
            database::update_envelope(&tx, rid, &envelope)?;
            let ct_hash = blake3::hash(&envelope).to_hex().to_string();
            update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
                manifest.entries.retain(|e| e.rid != rid as u64);
                manifest.entries.push(ManifestEntryV2 {
                    rid: rid as u64,
                    envelope_hash: ct_hash.clone(),
                });
            })?;
            tx.commit()?;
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

        Ok(uuid)
    })
}

/// Update an existing record.
pub fn update_record(record: Record) -> Result<(), NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;

        let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
        let existing = stored
            .iter()
            .find(|s| s.plaintext.uuid == record.uuid)
            .ok_or(NexxError::RecordNotFound)?;
        let v2_rid = existing.rid;

        let now = now_unix();
        let pt = RecordPlaintext {
            uuid: record.uuid.clone(),
            title: record.title.clone(),
            username: record.username.clone(),
            password: record.password.clone(),
            url: record.url.clone(),
            notes: record.notes.clone(),
            totp_secret: record.totp_secret.clone(),
            tags: record.tags.clone(),
            created_at: record.created_at,
            updated_at: now,
            record_type: match record.record_type {
                RecordType::Card => stored::RecordType::Card,
                RecordType::Identity => stored::RecordType::Identity,
                RecordType::Login => stored::RecordType::Login,
                RecordType::Authenticator => stored::RecordType::Authenticator,
            },
            card: to_stored_card(&record.card),
            identity: to_stored_identity(&record.identity),
            uris: to_stored_uris(&record.uris),
        };

        if header_is_v2(&header) {
            let rid = v2_rid.ok_or(NexxError::RecordNotFound)?;
            let tx = conn.transaction()?;
            let envelope = encrypt_record_v2(&session.dek, &header_bytes, rid as u64, &pt)?;
            database::update_envelope(&tx, rid, &envelope)?;
            let ct_hash = blake3::hash(&envelope).to_hex().to_string();
            update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
                manifest.entries.retain(|e| e.rid != rid as u64);
                manifest.entries.push(ManifestEntryV2 {
                    rid: rid as u64,
                    envelope_hash: ct_hash.clone(),
                });
            })?;
            tx.commit()?;
            return Ok(());
        }

        let raw_records = database::load_all_records(&conn)?;
        let existing_raw = raw_records
            .iter()
            .find(|r| r.uuid == record.uuid)
            .ok_or(NexxError::RecordNotFound)?;
        let new_version = existing_raw.record_version as u32 + 1;

        let (nonce, ciphertext, ct_hash) =
            encrypt_record(&session.dek, &header_bytes, &pt, new_version)?;

        let raw = RawRecord {
            uuid: record.uuid.clone(),
            nonce: nonce.to_vec(),
            ciphertext,
            record_version: new_version as i64,
            updated_at: now,
        };
        database::upsert_record(&conn, &raw)?;

        let uuid = record.uuid.clone();
        update_manifest_after_write(&conn, &session.dek, &header_bytes, |manifest| {
            manifest.entries.retain(|e| e.uuid != uuid);
            manifest.entries.push(ManifestEntry {
                uuid: uuid.clone(),
                record_version: new_version,
                ciphertext_hash: ct_hash.to_hex().to_string(),
            });
        })?;

        Ok(())
    })
}

/// Delete a record by UUID.
pub fn delete_record(uuid: String) -> Result<(), NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;

        if header_is_v2(&header) {
            let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
            let rid = stored
                .iter()
                .find(|s| s.plaintext.uuid == uuid)
                .and_then(|s| s.rid)
                .ok_or(NexxError::RecordNotFound)?;

            let tx = conn.transaction()?;
            database::delete_envelope(&tx, rid)?;
            update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
                manifest.entries.retain(|e| e.rid != rid as u64);
            })?;
            tx.commit()?;
            return Ok(());
        }

        database::delete_record_row(&conn, &uuid)?;

        let uuid_clone = uuid.clone();
        update_manifest_after_write(&conn, &session.dek, &header_bytes, |manifest| {
            manifest.entries.retain(|e| e.uuid != uuid_clone);
        })?;

        Ok(())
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
    // Perform the rotation atomically. Record ciphertexts are authenticated
    // against the header config bytes, which are unchanged by this operation,
    // so records are not rewritten.
    let mut conn = database::open_db(&vault_db_path(&db_path))?;
    let tx = conn.transaction()?;

    let header_bytes = database::load_header(&tx)?;
    let old_header = VaultHeader::from_bytes(&header_bytes)?;

    // Verify old password and unwrap the DEK.
    let old_kek = derive_kek(&old_password, &old_header)?;
    let old_slot_idx = old_header
        .slots
        .iter()
        .position(|s| s.slot_type == SLOT_TYPE_MASTER_PASSWORD)
        .ok_or(NexxError::InvalidMasterPassword)?;
    let old_aad = slot_aad(&old_header, old_slot_idx);
    let dek = unwrap_dek(&old_kek, &old_header.slots[old_slot_idx], &old_aad)?;
    // old_kek zeroized on drop.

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
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;

    let original_header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&original_header_bytes)?;

    // Verify the master password and unwrap the DEK.
    let kek: Zeroizing<[u8; 32]> = derive_kek(&master_password, &header)?;
    let slot0_idx = header
        .slots
        .iter()
        .position(|s| s.slot_type == SLOT_TYPE_MASTER_PASSWORD)
        .ok_or(NexxError::InvalidMasterPassword)?;
    let aad0 = header_aad_for_slot(&header, slot0_idx);
    let dek = unwrap_dek(&kek, &header.slots[slot0_idx], &aad0)?;
    // kek zeroized on drop.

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
pub fn unlock_with_biometric_secret(secret: Vec<u8>) -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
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
    verify_vault_integrity(&conn, &header, &header_bytes, &dek)?;

    state::set_session(VaultSession {
        dek,
        db_path: path,
        origin: SessionOrigin::BiometricSecret,
    });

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
    let pkg_lower = package.trim().to_lowercase();
    let pkg_label = extract_package_label(&pkg_lower);

    // Which record types this form may be offered. The service decides from
    // the parsed form: a card form never shows logins, an identity form never
    // shows either, and neither of those ever shows on a login form. "any"
    // keeps the pre-cards behaviour (logins only).
    let want_logins = form_kind != "card" && form_kind != "identity";
    let want_cards = form_kind == "card" || form_kind == "any";
    let want_identities = form_kind == "identity" || form_kind == "any";

    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;

        let mut matches: Vec<AutofillRecord> = Vec::new();
        for s in &stored {
            let pt = &s.plaintext;

            let is_card = pt.record_type == stored::RecordType::Card;
            let is_identity = pt.record_type == stored::RecordType::Identity;
            // An authenticator record holds a code to *read*, never a
            // credential to fill, so it is offered on no form kind. Without
            // this it would fall through the card/identity tests below and be
            // treated as a login (it has no card and no identity payload).
            if pt.record_type == stored::RecordType::Authenticator {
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
            // Every URI the record declares is evaluated under its own match
            // mode, and the best score wins. A record with no URI entries at
            // all is not excluded here — the title/notes fallbacks below still
            // apply to it, which is what keeps pre-`uris` records matching.
            let uris = pt.effective_uris();
            for entry in &uris {
                score = score.max(uri_entry_score(entry, &normalised_domain, &pkg_lower));
            }

            let any_uri_matches = score > 0;
            // Whether this record *declared* an identity, as opposed to merely
            // having one derived from its url field. `effective_uris`
            // synthesises a URI from `url` for records that declare none.
            //
            // The two are not interchangeable, because a url and a package
            // answer different questions: a url says which **site** a record is
            // for, a package says which **app** it belongs to. A record whose
            // url is example.com must never be offered on github.com, however
            // its notes read — so on a website request the url vetoes. But that
            // same url says nothing about which app may have the credential,
            // and the url/label agreement fallback exists precisely to pair a
            // record's site with its app. So on a package-only request the url
            // does not veto; only a declared `uris` entry or a legacy
            // `Captured from <package>` note does.
            let declared_identity = !pt.uris.is_empty() || pt.captured_package().is_some();
            let identity_to_enforce = if normalised_domain.is_empty() {
                declared_identity
            } else {
                !uris.is_empty()
            };
            // A hard no: the record's identity is explicit and none of it
            // matched, so a title or note must not offer it somewhere else. A
            // record with no identity at all still falls back to title/notes,
            // which is how legacy records keep working.
            let request_has_identity = !normalised_domain.is_empty() || !pkg_lower.is_empty();
            let uri_disagrees = identity_to_enforce && !any_uri_matches && request_has_identity;

            // A card or identity that has declared no identity of its own is
            // still offered on a form of its kind — a saved card is normally
            // reused somewhere it was never saved for, and personal details are
            // reused on every checkout. One that *did* declare a URI keeps the
            // strict rule above.
            if !any_uri_matches && !declared_identity && (is_card || is_identity) {
                score = if is_card {
                    SCORE_CARD_UNSCOPED
                } else {
                    SCORE_IDENTITY_UNSCOPED
                };
            }

            // ── Domain matching (browser autofill) ───────────────────────────
            if !is_card && !is_identity && !normalised_domain.is_empty() && !uri_disagrees {
                // A package-shaped title names a native app, not a site —
                // domain-matching it would offer a native app's credential
                // on e.g. "example.com" (extract_domain_label reads the
                // vendor segment out of "com.example.app").
                if !looks_like_package(&pt.title) {
                    score = score.max(title_match_score(&pt.title, &normalised_domain));
                }
                if let Some(ref notes) = pt.notes {
                    score = score.max(notes_match_score(notes, &normalised_domain));
                }
            }

            // ── Package matching (native app autofill) ───────────────────────
            // Only for requests with no domain: a website is identified by its
            // domain alone, and honouring a package alongside a domain would
            // let one captured login follow the user across every site that
            // app (or browser) touches.
            if !is_card && !is_identity && !uri_disagrees && !pkg_lower.is_empty() && normalised_domain.is_empty() {
                score = score.max(package_match_score(pt, &pkg_lower, &pkg_label));
            }

            if score > 0 {
                matches.push(AutofillRecord {
                    uuid: pt.uuid.clone(),
                    title: pt.title.clone(),
                    username: pt.username.clone(),
                    url: pt.url.clone(),
                    match_score: score,
                    record_type: record_type_name(pt.record_type).to_string(),
                    card_brand: pt.card.as_ref().and_then(|c| c.brand.clone()),
                });
            }
        }

        // Best match first; title as a tie-breaker so the order is stable.
        matches.sort_by(|a, b| {
            b.match_score
                .cmp(&a.match_score)
                .then_with(|| a.title.cmp(&b.title))
        });
        Ok(matches)
    })
}

/// One card field's decrypted value, for the autofill service to place into a
/// single `AutofillId`.
///
/// The service fetches these one at a time, like [`fill_record_password`], so a
/// card is only decrypted after the user picks it.
#[derive(Debug, Clone)]
pub struct CardFieldValue {
    pub value: Vec<u8>,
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
        let rows = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;

        let pt = rows
            .into_iter()
            .find(|s| s.plaintext.uuid == uuid)
            .ok_or(NexxError::RecordNotFound)?
            .plaintext;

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
        let rows = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;

        let pt = rows
            .into_iter()
            .find(|s| s.plaintext.uuid == uuid)
            .ok_or(NexxError::RecordNotFound)?
            .plaintext;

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
        let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;

        let pt = stored
            .into_iter()
            .find(|s| s.plaintext.uuid == uuid)
            .ok_or(NexxError::RecordNotFound)?
            .plaintext;

        if pt.record_type != stored::RecordType::Login {
            return Err(NexxError::RecordNotFound);
        }

        Ok(pt.password.as_bytes().to_vec())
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

/// Registrable domain (eTLD+1) via the Public Suffix List.
///
/// `login.example.com` → `example.com`; `foo.github.io` → `foo.github.io`
/// (`github.io` is itself a public suffix, so the two GitHub Pages sites have
/// *different* registrable domains); IPs and single-label hosts → `None`.
fn registrable_domain(host: &str) -> Option<String> {
    let host = host.trim().trim_end_matches('.');
    if host.is_empty() || !host.contains('.') {
        return None;
    }
    psl::domain_str(host).map(|domain| domain.to_string())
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

// ── Match ranks ─────────────────────────────────────────────────────────────
// Higher is better; 0 means "no match". URL-based evidence always outranks
// title/notes heuristics so the best match can be offered first.

/// Saved host equals the queried host exactly.
const SCORE_EXACT_HOST: i32 = 100;
/// Query and saved host are parent/child (`auth.github.com` ↔ `github.com`).
const SCORE_HOST_FAMILY: i32 = 85;
/// Same registrable domain (eTLD+1) but neither host contains the other —
/// e.g. `login.example.co.uk` ↔ `www.example.co.uk`.
const SCORE_REGISTRABLE: i32 = 75;
/// A hostname-shaped title matches a URL query.
const SCORE_TITLE_HOST: i32 = 60;
/// A bare-word title matches the query's primary label (legacy records).
const SCORE_TITLE_LABEL: i32 = 40;
/// The queried host appears somewhere in free-text notes (weakest signal).
const SCORE_NOTES: i32 = 20;

/// Exact `Captured from <package>` note (a credential captured for this app).
const SCORE_PACKAGE_CAPTURE_NOTE: i32 = 100;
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

/// True when a URI entry is an Android app identity (`androidapp://com.foo`).
fn is_android_uri(uri: &str) -> bool {
    uri.trim().to_ascii_lowercase().starts_with(ANDROID_APP_SCHEME)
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
fn uri_entry_score(entry: &stored::RecordUri, domain: &str, package: &str) -> i32 {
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
    if is_android_uri(uri) {
        if !domain.is_empty() || package.is_empty() {
            return 0;
        }
        let pkg = uri[ANDROID_APP_SCHEME.len()..].trim().to_ascii_lowercase();
        if pkg.is_empty() {
            return 0;
        }
        return if pkg == package { SCORE_EXACT_HOST } else { 0 };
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
            if domain.starts_with(uri) {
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
    if r.contains('.') && q.ends_with(&format!(".{}", r)) {
        return SCORE_HOST_FAMILY;
    }
    if q.contains('.') && r.ends_with(&format!(".{}", q)) {
        return SCORE_HOST_FAMILY;
    }
    match (registrable_domain(&r), registrable_domain(&q)) {
        (Some(record_domain), Some(query_domain)) if record_domain == query_domain => {
            SCORE_REGISTRABLE
        }
        _ => 0,
    }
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
fn package_match_score(pt: &RecordPlaintext, pkg_lower: &str, pkg_label: &str) -> i32 {
    let mut score = 0i32;

    // 1. Check notes for the autofill capture pattern.
    if let Some(ref notes) = pt.notes {
        let notes_lower = notes.to_lowercase();
        let captured_pattern = format!("captured from {}", pkg_lower);
        if notes_lower.contains(&captured_pattern) {
            score = score.max(SCORE_PACKAGE_CAPTURE_NOTE);
        }
        if notes_lower.contains(pkg_lower) {
            score = score.max(SCORE_PACKAGE_NOTE);
        }
    }

    // 2. Package string in title or URL.
    let title_lower = pt.title.to_lowercase();
    if title_lower == pkg_lower || title_lower.contains(pkg_lower) {
        score = score.max(SCORE_PACKAGE_TEXT);
    }
    if let Some(ref url) = pt.url {
        if url.to_lowercase().contains(pkg_lower) {
            score = score.max(SCORE_PACKAGE_TEXT);
        }
    }

    // 3. App label match — only when the label is substantial (≥4 chars) and
    //    not a generic vendor/platform segment, to avoid false positives like
    //    "android" (from com.android.chrome) matching unrelated records.
    //
    //    The label is derived from the package name and is therefore generic
    //    ("com.spotify.music" → "spotify").  When the record names a service
    //    domain, the label must AGREE with that domain; otherwise this is a
    //    different service that merely shares a word (a record titled "Slack"
    //    pointing at example.com must not be offered to the Slack app).
    //    Only a URL-less record — the native-app-only credential — falls back
    //    to a title match, because there is no domain to disagree with. That
    //    fallback is a whole-word match so "spotify" does not match
    //    "spotifymusic".
    if pkg_label.len() >= 4 && !is_generic_package_label(pkg_label) {
        match pt.url {
            Some(ref url) => {
                let url_label = extract_domain_label(&normalise_domain(url));
                if !url_label.is_empty() && url_label == pkg_label {
                    score = score.max(SCORE_PACKAGE_LABEL_URL);
                }
            }
            None => {
                // A package-shaped title (e.g. "com.example.logintesta")
                // names an app, not a brand word: the label fallback would
                // leak one app's credential into a sibling app that shares
                // the same vendor segment ("com.example.*"). Only an exact
                // package mention may match such a title.
                if !title_lower.contains('.') && contains_word(&title_lower, pkg_label) {
                    score = score.max(SCORE_PACKAGE_LABEL_TITLE);
                }
            }
        }
    }

    score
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
fn verify_vault_integrity(
    conn: &rusqlite::Connection,
    header: &VaultHeader,
    header_bytes: &[u8],
    dek: &[u8; 32],
) -> Result<(), NexxError> {
    if header_is_v2(header) {
        let (m_nonce_bytes, m_ct) = database::load_manifest_v2(conn)?;
        let m_nonce: [u8; 24] = m_nonce_bytes
            .try_into()
            .map_err(|_| NexxError::CryptoError("Manifest nonce size".into()))?;
        let manifest = decrypt_manifest_v2(dek, header_bytes, &m_nonce, &m_ct)?;

        let envelopes = database::load_all_envelopes(conn)?;
        // Verify the manifest hashes first (tamper/rollback → hash mismatch),
        // then decrypt every envelope as defense in depth. Decryption also
        // validates the rid binding, rejecting relocated/reordered rows.
        verify_manifest_v2(&manifest, &envelopes)?;
        for rec in &envelopes {
            decrypt_record_v2(dek, header_bytes, rec.rid as u64, &rec.envelope)?;
        }
    } else {
        let (_, m_nonce_bytes, m_ct) = database::load_manifest(conn)?;
        let m_nonce: [u8; 24] = m_nonce_bytes
            .try_into()
            .map_err(|_| NexxError::CryptoError("Manifest nonce size".into()))?;
        let manifest = decrypt_manifest(dek, header_bytes, &m_nonce, &m_ct)?;
        let db_records = database::load_all_records(conn)?;
        verify_manifest(&manifest, &db_records)?;
    }
    Ok(())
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
        let mut out = Vec::with_capacity(raws.len());
        for raw in &raws {
            let pt = decrypt_record_v2(dek, header_bytes, raw.rid as u64, &raw.envelope)?;
            out.push(StoredRecord {
                rid: Some(raw.rid),
                plaintext: pt,
            });
        }
        Ok(out)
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

// ── Tests ─────────────────────────────────────────────────────────────────────

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_core_version() {
        assert_eq!(core_version(), "NexxPass Rust Core 0.1.0");
    }
}
