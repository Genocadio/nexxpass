//! Attachment envelopes for sync: manifest, encrypt, import, clone and reconcile.

use zeroize::Zeroizing;

use super::internal::load_all_decrypted;
use super::organization::{require_v2, rewrite_record_v2_synced, sanitize_filename};
use super::records::load_plaintext_by_uuid;
use crate::database::{self};
use crate::errors::NexxError;
use crate::vault::blobs::{self, AttachmentMeta, MAX_ATTACHMENT_BYTES};
use crate::vault::crypto::{decrypt_with_dek, encrypt_with_dek};
use crate::vault::header::VaultHeader;
use crate::vault::records as stored;
use crate::vault::state::{self, VaultSession};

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

pub(crate) fn load_record_v2_with_rid(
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

pub(crate) fn ensure_attachment_sync_ids_for_session(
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
        let tx = database::write_tx(&mut conn)?;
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
        let tx = database::write_tx(&mut conn)?;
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

        let tx = database::write_tx(&mut conn)?;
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
        let tx = database::write_tx(&mut conn)?;
        for aid in removed {
            database::delete_attachment_row(&tx, aid)?;
        }
        rewrite_record_v2_synced(&tx, &session.dek, &header_bytes, rid, &record_plaintext)?;
        tx.commit()?;
        session.invalidate_projection_cache();
        Ok(())
    })
}

#[cfg(test)]
mod sync_attachment_crypto_tests {
    use super::*;
    use crate::api::sync::encrypt_sync_blob_payload;
    use crate::api::usage::decrypt_sync_item_json;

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
