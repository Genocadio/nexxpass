//! Attachments.

use zeroize::Zeroize;

use super::internal::now_unix;
use super::organization::{require_v2, rewrite_record_v2, sanitize_filename};
use super::record_cache::apply_record_change;
use super::records::{load_plaintext_by_uuid, load_record_by_uuid};
use super::types::AttachmentInfo;
use crate::database::{self};
use crate::errors::NexxError;
use crate::vault::blobs::{self, AttachmentMeta, MAX_ATTACHMENT_BYTES};
use crate::vault::header::VaultHeader;
use crate::vault::records as stored;
use crate::vault::state::{self};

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

        let tx = database::write_tx(&mut conn)?;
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

        let tx = database::write_tx(&mut conn)?;
        database::delete_attachment_row(&tx, aid)?;
        rewrite_record_v2(&tx, &session.dek, &header_bytes, rid, &pt)?;
        tx.commit()?;
        apply_record_change(session, &uuid, Some(&pt));
        Ok(())
    })
}
