//! Pull pages: decrypt, quarantine, reconcile with pending edits, and commit atomically.

use std::collections::HashSet;
use zeroize::Zeroizing;

use super::convert::validate_record_payload;
use super::import_apply::apply_import_inner;
use super::internal::{header_is_v2, now_unix};
use super::organization::rewrite_record_v2_synced;
use super::records::load_plaintext_by_uuid;
use super::sync::{
    encrypt_sync_blob_payload, SyncPullAttachment, SyncPullItem, SyncPullPageCommit, SyncPullRecord,
};
use super::sync_merge::{load_sync_base, materialize_conflict_copy_in, save_sync_base};
use super::types::ImportFormat;
use super::usage::{decrypt_sync_item_json, SyncFolderPayload, SyncItemKind};
use super::vault::{db_path, vault_db_path};
use crate::database::{self};
use crate::errors::NexxError;
use crate::vault::header::VaultHeader;
use crate::vault::records::RecordPlaintext;
use crate::vault::state::{self};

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
        let tx = database::write_tx(&mut conn)?;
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
        let tx = database::write_tx(&mut conn)?;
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

pub(crate) fn commit_pull_page_state(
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
