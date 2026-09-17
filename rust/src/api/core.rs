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

use rand::rngs::OsRng;
use rand::RngCore;
use std::time::{SystemTime, UNIX_EPOCH};
use zeroize::Zeroizing;

use crate::database::{self, RawRecord};
use crate::errors::NexxError;
use crate::generator::{self, PasswordOptions as GenOpts};
use crate::vault::crypto::{derive_kek, generate_dek, wrap_dek_with_nonce};
use crate::vault::header::{
    VaultHeader, AEAD_ID_XCHACHA20_POLY1305, DEFAULT_KDF_ITERATIONS, DEFAULT_KDF_MEMORY_KIB,
    DEFAULT_KDF_PARALLELISM, FORMAT_VERSION, KDF_ID_ARGON2ID, SLOT_TYPE_MASTER_PASSWORD,
};
use crate::vault::manifest::{
    decrypt_manifest, encrypt_manifest, verify_manifest, Manifest, ManifestEntry,
};
use crate::vault::records::{decrypt_record, encrypt_record, RecordPlaintext};
use crate::vault::state::{self, VaultSession};

// ── Shared data types exposed to Dart ────────────────────────────────────────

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
}

/// Data required to create a new record.
#[derive(Debug, Clone)]
pub struct NewRecord {
    pub title: String,
    pub username: String,
    pub password: String,
    pub url: Option<String>,
    pub notes: Option<String>,
    pub tags: Vec<String>,
}

/// Summary used for the list view (no sensitive fields).
#[derive(Debug, Clone)]
pub struct RecordListItem {
    pub uuid: String,
    pub title: String,
    pub username: String,
    pub updated_at: i64,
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

/// Password strength estimate.
#[derive(Debug, Clone)]
pub struct PasswordStrengthReport {
    pub score: i32,
    pub crack_time_display: String,
    pub feedback: Option<String>,
}

// ── Helpers ───────────────────────────────────────────────────────────────────

fn vault_db_path(db_path: &str) -> String {
    db_path.to_string()
}

fn now_unix() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// Build the stable AAD bytes for key slot `slot_idx`.
///
/// The AAD is the header serialised with slot `slot_idx`'s `wrapped_dek`
/// field zeroed out. This is computable at both vault creation and unlock
/// time before the DEK is known, and binds the wrapped key to all header
/// parameters (KDF type, memory, iterations, parallelism, salt, AEAD type).
fn header_aad_for_slot(header: &VaultHeader, slot_idx: usize) -> Vec<u8> {
    let mut h = header.clone();
    if slot_idx < h.slots.len() {
        h.slots[slot_idx].wrapped_dek = [0u8; 48];
    }
    h.to_bytes()
}

// ── Vault lifecycle ───────────────────────────────────────────────────────────

/// Returns true if a vault database exists at `db_path`.
pub fn vault_exists(db_path: String) -> bool {
    std::path::Path::new(&db_path).exists()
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
    if std::path::Path::new(&db_path).exists() {
        return Err(NexxError::VaultAlreadyExists);
    }

    // Generate random KDF salt and nonce.
    let mut kdf_salt = [0u8; 16];
    OsRng.fill_bytes(&mut kdf_salt);
    let mut nonce = [0u8; 24];
    OsRng.fill_bytes(&mut nonce);

    // Build full header structure with a zero-content placeholder slot.
    // The placeholder slot is what we use as stable AAD for the wrap operation.
    let placeholder_slot = crate::vault::header::KeySlot {
        slot_id: 1,
        slot_type: SLOT_TYPE_MASTER_PASSWORD,
        nonce,                  // final nonce (already generated)
        wrapped_dek: [0u8; 48], // zeroed — filled in after wrap
    };
    let mut header = VaultHeader {
        format_version: FORMAT_VERSION,
        kdf_id: KDF_ID_ARGON2ID,
        kdf_memory_kib: DEFAULT_KDF_MEMORY_KIB,
        kdf_iterations: DEFAULT_KDF_ITERATIONS,
        kdf_parallelism: DEFAULT_KDF_PARALLELISM,
        kdf_salt,
        aead_id: AEAD_ID_XCHACHA20_POLY1305,
        slots: vec![placeholder_slot],
    };

    // Compute stable AAD = serialised header with zeroed wrapped_dek.
    let aad_bytes = header.to_bytes(); // wrapped_dek is still all zeros here

    // Derive KEK from master password.
    let kek: Zeroizing<[u8; 32]> = derive_kek(&master_password, &header)?;

    // Generate fresh DEK.
    let dek: Zeroizing<[u8; 32]> = generate_dek();

    // Wrap the DEK using the pre-generated nonce and stable AAD.
    let wrapped_ct = wrap_dek_with_nonce(&kek, &dek, &aad_bytes, nonce)?;

    // Patch the slot's wrapped_dek with the real ciphertext.
    header.slots[0].wrapped_dek = wrapped_ct;

    let header_bytes = header.to_bytes(); // now has real wrapped_dek

    // Open DB, save header.
    let conn = database::open_db(&vault_db_path(&db_path))?;
    database::save_header(&conn, &header_bytes)?;

    // Create an empty manifest encrypted with the DEK.
    // Manifest AAD = full header bytes (with real wrapped_dek).
    let manifest = Manifest::new();
    let (m_nonce, m_ct) = encrypt_manifest(&dek, &header_bytes, &manifest)?;
    database::save_manifest(&conn, manifest.manifest_version as i64, &m_nonce, &m_ct)?;

    Ok(())
}

/// Unlock the vault at `db_path` with `master_password`.
///
/// On success, the DEK is stored in `VAULT_STATE`. The caller MUST zero
/// `master_password` after this call returns.
pub fn unlock_vault(db_path: String, master_password: Vec<u8>) -> Result<(), NexxError> {
    let conn = database::open_db(&vault_db_path(&db_path))?;
    let header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&header_bytes)?;

    // Derive KEK.
    let kek: Zeroizing<[u8; 32]> = derive_kek(&master_password, &header)?;

    // Find the master-password slot (slot_type == 1).
    let slot_idx = header
        .slots
        .iter()
        .position(|s| s.slot_type == SLOT_TYPE_MASTER_PASSWORD)
        .ok_or(NexxError::InvalidMasterPassword)?;
    let slot = &header.slots[slot_idx];

    // Build the stable AAD: header bytes with this slot's wrapped_dek zeroed.
    // This matches the AAD computed in create_vault.
    let aad_bytes = header_aad_for_slot(&header, slot_idx);

    // Unwrap DEK. Errors are InvalidMasterPassword — indistinguishable from wrong password.
    let dek = crate::vault::crypto::unwrap_dek(&kek, slot, &aad_bytes)?;
    // KEK zeroized on drop.

    // Decrypt and verify manifest.
    // Manifest AAD = full header bytes (as stored, with real wrapped_dek).
    let (_, m_nonce_bytes, m_ct) = database::load_manifest(&conn)?;
    let m_nonce: [u8; 24] = m_nonce_bytes
        .try_into()
        .map_err(|_| NexxError::CryptoError("Manifest nonce size".into()))?;
    let manifest = decrypt_manifest(&dek, &header_bytes, &m_nonce, &m_ct)?;
    let db_records = database::load_all_records(&conn)?;
    verify_manifest(&manifest, &db_records)?;

    // Store session.
    state::set_session(VaultSession {
        dek,
        db_path: std::path::PathBuf::from(&db_path),
    });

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

/// List all records (title + username only) for the list view.
pub fn list_records() -> Result<Vec<RecordListItem>, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let raw_records = database::load_all_records(&conn)?;

        let mut items = Vec::with_capacity(raw_records.len());
        for raw in &raw_records {
            let nonce: [u8; 24] = raw
                .nonce
                .as_slice()
                .try_into()
                .map_err(|_| NexxError::CryptoError("Record nonce size".into()))?;
            let pt = decrypt_record(
                &session.dek,
                &header_bytes,
                &raw.uuid,
                raw.record_version as u32,
                &nonce,
                &raw.ciphertext,
            )?;
            items.push(RecordListItem {
                uuid: pt.uuid.clone(),
                title: pt.title.clone(),
                username: pt.username.clone(),
                updated_at: pt.updated_at,
            });
        }
        Ok(items)
    })
}

/// Get a full record by UUID.
pub fn get_record(uuid: String) -> Result<Record, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let raw_records = database::load_all_records(&conn)?;

        let raw = raw_records
            .iter()
            .find(|r| r.uuid == uuid)
            .ok_or(NexxError::RecordNotFound)?;

        let nonce: [u8; 24] = raw
            .nonce
            .as_slice()
            .try_into()
            .map_err(|_| NexxError::CryptoError("Record nonce size".into()))?;
        let pt = decrypt_record(
            &session.dek,
            &header_bytes,
            &raw.uuid,
            raw.record_version as u32,
            &nonce,
            &raw.ciphertext,
        )?;

        Ok(Record {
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
        })
    })
}

/// Add a new record and return its generated UUID.
pub fn add_record(record: NewRecord) -> Result<String, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;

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
            totp_secret: None,
            tags: record.tags.clone(),
            created_at: now,
            updated_at: now,
        };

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

        // Update manifest.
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
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let raw_records = database::load_all_records(&conn)?;

        let existing = raw_records
            .iter()
            .find(|r| r.uuid == record.uuid)
            .ok_or(NexxError::RecordNotFound)?;

        let new_version = existing.record_version as u32 + 1;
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
        };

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
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;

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
/// On success, the vault's key slot is re-wrapped with the new KEK.
/// The DEK does not change — no record re-encryption needed.
pub fn change_master_password(
    db_path: String,
    old_password: Vec<u8>,
    new_password: Vec<u8>,
) -> Result<(), NexxError> {
    // Perform the rotation atomically. Record ciphertexts are authenticated
    // against blake3(header_bytes); because the header changes on rotation
    // (new nonce + re-wrapped DEK), every record must be decrypted and
    // re-encrypted under the new header. If any record fails, the whole
    // rotation rolls back and the vault is left unchanged.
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
    let old_aad = header_aad_for_slot(&old_header, old_slot_idx);
    let dek =
        crate::vault::crypto::unwrap_dek(&old_kek, &old_header.slots[old_slot_idx], &old_aad)?;
    // old_kek zeroized on drop.

    // Build new header with a placeholder (zeroed) slot to compute new AAD.
    let mut new_nonce = [0u8; 24];
    crate::vault::crypto::generate_nonce_into(&mut new_nonce);

    let mut new_header = old_header.clone();
    new_header.slots[old_slot_idx].nonce = new_nonce;
    new_header.slots[old_slot_idx].wrapped_dek = [0u8; 48];
    let new_aad = new_header.to_bytes();

    // Derive new KEK and re-wrap DEK.
    let new_kek = derive_kek(&new_password, &new_header)?;
    let new_wrapped_dek = wrap_dek_with_nonce(&new_kek, &dek, &new_aad, new_nonce)?;
    // new_kek zeroized on drop.

    new_header.slots[old_slot_idx].wrapped_dek = new_wrapped_dek;
    let new_header_bytes = new_header.to_bytes();
    // The DEK is unchanged by rotation, so an open session stays valid.

    // Re-encrypt every record under the new header bytes.
    let db_records = database::load_all_records(&tx)?;
    let mut rewritten: Vec<RawRecord> = Vec::with_capacity(db_records.len());
    for raw in &db_records {
        let nonce: [u8; 24] = raw
            .nonce
            .clone()
            .try_into()
            .map_err(|_| NexxError::CryptoError("Record nonce size".into()))?;
        let plaintext = decrypt_record(
            &dek,
            &header_bytes,
            &raw.uuid,
            raw.record_version as u32,
            &nonce,
            &raw.ciphertext,
        )?;
        let (new_nonce, new_ct, _) = encrypt_record(
            &dek,
            &new_header_bytes,
            &plaintext,
            raw.record_version as u32,
        )?;
        rewritten.push(RawRecord {
            uuid: raw.uuid.clone(),
            nonce: new_nonce.to_vec(),
            ciphertext: new_ct,
            record_version: raw.record_version,
            updated_at: raw.updated_at,
        });
    }

    // Decrypt the manifest, bump its version, and refresh the per-record
    // ciphertext hashes to match the re-encrypted records.
    let (_, m_nonce_bytes, m_ct) = database::load_manifest(&tx)?;
    let m_nonce: [u8; 24] = m_nonce_bytes
        .try_into()
        .map_err(|_| NexxError::CryptoError("Manifest nonce size".into()))?;
    let mut manifest = decrypt_manifest(&dek, &header_bytes, &m_nonce, &m_ct)?;
    manifest.increment_version();
    for entry in &mut manifest.entries {
        if let Some(rec) = rewritten.iter().find(|r| r.uuid == entry.uuid) {
            entry.ciphertext_hash = blake3::hash(&rec.ciphertext).to_hex().to_string();
        }
    }

    // Persist everything inside the transaction, then commit.
    database::save_header(&tx, &new_header_bytes)?;
    for rec in &rewritten {
        database::upsert_record(&tx, rec)?;
    }
    let (new_m_nonce, new_m_ct) = encrypt_manifest(&dek, &new_header_bytes, &manifest)?;
    database::save_manifest(
        &tx,
        manifest.manifest_version as i64,
        &new_m_nonce,
        &new_m_ct,
    )?;
    tx.commit()?;
    // dek, old_kek, new_kek zeroized on drop.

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

/// Estimate password strength. Advisory only.
pub fn estimate_strength(password: String) -> Result<PasswordStrengthReport, NexxError> {
    let report = generator::estimate_strength(&password);
    Ok(PasswordStrengthReport {
        score: report.score as i32,
        crack_time_display: report.crack_time_display,
        feedback: report.feedback,
    })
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
