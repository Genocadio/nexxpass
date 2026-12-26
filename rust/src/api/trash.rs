//! Trash (soft delete).

use super::internal::{decrypt_v2_envelopes, header_is_v2, load_all_decrypted, now_unix};
use super::organization::{
    load_folders_decrypted, require_v2, rewrite_record_v2, TRASH_RETENTION_SECONDS,
};
use super::record_cache::{
    apply_record_change, project_record_list_item, update_passkey_cache_for_record,
    warm_session_caches,
};
use super::records::{delete_record, load_record_by_uuid};
use super::sync_local::record_local_write;
use super::types::RecordListItem;
use crate::database::{self};
use crate::errors::NexxError;
use crate::vault::header::VaultHeader;
use crate::vault::state::{self};

/// Move a record to the trash. It disappears from `list_records` but keeps
/// its envelope, attachments and manifest entry, and can be restored.
///
/// The change is recorded for upload ([`record_local_write`]).
pub fn trash_record(uuid: String) -> Result<(), NexxError> {
    trash_record_unrecorded(uuid.clone())?;
    record_local_write(&uuid);
    Ok(())
}

/// [`trash_record`] without recording the change for sync.
fn trash_record_unrecorded(uuid: String) -> Result<(), NexxError> {
    set_record_trashed(uuid, Some(now_unix()))
}

/// Restore a trashed record to the live list.
///
/// A record trashed by a folder deletion has no folder left; restore re-files
/// it into the first live folder (by creation order) so nothing comes back
/// outside a folder. A vault with no folders simply restores it folder-less —
/// the UI's "Add folder" state still applies.
///
/// The change is recorded for upload ([`record_local_write`]).
pub fn restore_record(uuid: String) -> Result<(), NexxError> {
    restore_record_unrecorded(uuid.clone())?;
    record_local_write(&uuid);
    Ok(())
}

/// [`restore_record`] without recording the change for sync.
fn restore_record_unrecorded(uuid: String) -> Result<(), NexxError> {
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

        let tx = database::write_tx(&mut conn)?;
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

        let tx = database::write_tx(&mut conn)?;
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

pub(crate) fn purge_expired_trash_with_envelopes(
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
