//! Internal helpers shared by the API modules.

use std::time::{SystemTime, UNIX_EPOCH};

use crate::database::{self};
use crate::errors::NexxError;
use crate::vault::blobs::{self};
use crate::vault::header::{header_aad_for_slot, VaultHeader, FORMAT_VERSION_V2};
use crate::vault::importers::ImportedRecord;
use crate::vault::manifest::{
    decrypt_manifest, decrypt_manifest_v2, encrypt_manifest, encrypt_manifest_v2, verify_manifest,
    verify_manifest_v2_with_attachment_hashes, Manifest, ManifestV2,
};
use crate::vault::records as stored;
use crate::vault::records::{decrypt_record, decrypt_record_v2, RecordPlaintext};

/// A decrypted record plus its storage row id (v2 only; `None` for v1).
pub(crate) struct StoredRecord {
    pub(crate) rid: Option<i64>,
    pub(crate) plaintext: RecordPlaintext,
}

/// Reject a header whose declared format contradicts the on-disk schema marker
/// (guards against a v1 header being swapped into a v2 database).
pub(crate) fn verify_schema_consistency(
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
pub(crate) fn verify_vault_integrity(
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

pub(crate) fn decrypt_v2_envelopes(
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
pub(crate) fn load_all_decrypted(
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
pub(crate) fn update_manifest_v2_after_write<F>(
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
pub(crate) fn update_manifest_after_write<F>(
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

/// Test-only serialization lock so the suite's `set_db_path` writer and the
/// locked-state readers never interleave across threads.
#[cfg(test)]
pub(crate) static TEST_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

pub(crate) fn now_unix() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// Build the stable AAD bytes for key slot `slot_idx` (see
/// [`crate::vault::header::header_aad_for_slot`]). Kept as a thin local wrapper
/// so call sites read naturally.
pub(crate) fn slot_aad(header: &VaultHeader, slot_idx: usize) -> Vec<u8> {
    header_aad_for_slot(header, slot_idx)
}

/// True when `header` uses the v2 on-disk format.
pub(crate) fn header_is_v2(header: &VaultHeader) -> bool {
    header.format_version == FORMAT_VERSION_V2
}

// ── Unlock-attempt throttling ────────────────────────────────────────────────
//
// Every code path that verifies the master password funnels through
// [`verify_master_password_throttled`]. A second entry point that skipped the
// accounting would silently make the throttle bypassable, so none exists:
// `unlock_vault`, `verify_master_password`, `change_master_password`,
// `enroll_biometric_slot` and `migrate_vault_to_v2` all call it.
