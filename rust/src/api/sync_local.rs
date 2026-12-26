//! Recording local writes for upload, in Rust (`docs/autofill-review.md` §10,
//! phase 2a).
//!
//! A put reads the item's synced version, encrypts the item under the
//! session's sync write key and saves the outbox row, all here: the sync key
//! never crosses FFI and a writer with no Dart running records the same way.
//! Whether to record at all (`local_recording`) and the account the blobs are
//! bound to live in `sync_meta`, and the items that never sync (conflict
//! copies) in `sync_local_only`, all written through by Dart.
//!
//! The vault's own save functions (`add_record`, `update_record`, the folder,
//! trash and passkey-registration writes) record their change through
//! [`record_local_write`] once it is saved, and `delete_record` (with the
//! purges built on it) and `delete_folder` through [`record_local_delete`].
//! Pull and import write through other paths and never record. Dart can hold recording off for writes it
//! queues itself ([`sync_local_suppress_begin`]).
//!
//! A delete is recorded the same way, with no blob: the outbox row holds the
//! item and the version it deletes, and the item's version moves on by one.
//! Its `delete_proof` is signed when the row is pushed, not here, so no
//! identity key is needed to record one.

use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use zeroize::Zeroizing;

use super::convert::folder_from_plaintext;
use super::export::export_record_json_for_session;
use super::internal::now_unix;
use super::organization::load_folders_decrypted;
use super::sync::{encrypt_sync_blob_payload, read_sync_secrets};
use super::sync_attachments::ensure_attachment_sync_ids_for_session;
use super::vault::{db_path, vault_db_path};
use crate::database::{self};
use crate::errors::NexxError;
use crate::vault::state::{self, VaultSession};
use crate::vault::sync_keyring::SyncKeyring;

/// Turn local recording on or off and set the account blobs are bound to
/// (base64url of 32 bytes, or empty when no account is linked). Dart calls
/// this whenever either changes and after every unlock.
pub fn sync_local_config_set(recording: bool, account_id: String) -> Result<(), NexxError> {
    if !account_id.is_empty() {
        decode_account_id(&account_id)?;
    }
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    database::sync_local_config_set(&conn, recording, &account_id)
}

/// Record a local create or edit of one record or folder for upload.
///
/// Returns `false`, writing nothing, while recording is off or for an item
/// that never syncs. Fails (and
/// writes nothing) when the vault is locked, the item does not exist, no
/// account is linked, or the sync key is missing: a blob under a wrong or
/// made-up key is never queued.
pub fn sync_record_local_put(item_id: String) -> Result<bool, NexxError> {
    record_put(&item_id)
}

/// Record a change the vault just saved. Never fails the save: recording off,
/// held off by Dart, or an item that never syncs is a quiet no-op, and an
/// error is logged (the reconcile sweep picks up never-synced items).
pub(crate) fn record_local_write(item_id: &str) {
    if suppressed() {
        return;
    }
    if let Err(_e) = record_put(item_id) {
        debug_eprintln!("[sync] local write not recorded: {_e}");
    }
}

/// Record a local deletion of one record or folder for upload. Returns
/// `false`, writing nothing, while recording is off or for an item that never
/// syncs.
pub fn sync_record_local_delete(item_id: String) -> Result<bool, NexxError> {
    record_delete(&item_id)
}

/// Record a deletion the vault just made; like [`record_local_write`], it
/// never fails the deletion.
pub(crate) fn record_local_delete(item_id: &str) {
    if suppressed() {
        return;
    }
    if let Err(_e) = record_delete(item_id) {
        debug_eprintln!("[sync] local deletion not recorded: {_e}");
    }
}

/// The key version stored on a delete row. The protocol leaves it out of a
/// delete (`SyncMutation.toJson`), so it is never read.
const DELETE_ROW_KEY_VERSION: i64 = 1;

fn record_delete(item_id: &str) -> Result<bool, NexxError> {
    // No blob is bound to the id, so any id the vault holds is accepted, as
    // Dart's deletes always were; a refused id would leave the item live on
    // the server and bring it back on other devices.
    if item_id.is_empty() {
        return Err(NexxError::StorageError("Empty sync item id".into()));
    }
    let path = db_path()?;
    let mut conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let (recording, _) = database::sync_local_config_get(&conn)?;
    if !recording || database::sync_local_only_contains(&conn, item_id)? {
        return Ok(false);
    }
    let tx = database::write_tx(&mut conn)?;
    let base_version = database::sync_version_get(&tx, item_id)?;
    let now = now_unix();
    database::sync_outbox_save(
        &tx,
        &database::SyncMutationRow {
            operation_id: uuid::Uuid::new_v4().to_string(),
            op: "delete".into(),
            item_id: item_id.to_string(),
            base_version,
            key_version: DELETE_ROW_KEY_VERSION,
            blob: None,
            created_at: now,
        },
    )?;
    database::sync_version_set(&tx, item_id, base_version + 1, now)?;
    tx.commit()?;
    Ok(true)
}

fn canonical_uuid(item_id: &str) -> Result<uuid::Uuid, NexxError> {
    uuid::Uuid::parse_str(item_id)
        .ok()
        .filter(|u| u.to_string() == item_id)
        .ok_or_else(|| NexxError::CryptoError("Invalid sync item UUID".into()))
}

/// Replace the set of items that never sync (local-only conflict copies).
pub fn sync_local_only_set(item_ids: Vec<String>) -> Result<(), NexxError> {
    let path = db_path()?;
    let mut conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    database::sync_local_only_set(&mut conn, &item_ids)
}

/// How long a hold lasts if Dart never ends it (a crash or a hot restart),
/// so recording cannot stay off for the rest of the process.
const SUPPRESS_TTL: Duration = Duration::from_secs(10 * 60);

static SUPPRESSIONS: Mutex<Vec<(u32, Instant)>> = Mutex::new(Vec::new());
static NEXT_SUPPRESSION: AtomicU32 = AtomicU32::new(1);

/// Hold recording off for the vault's own save functions until
/// [`sync_local_suppress_end`] with the returned token (or ten minutes).
/// Explicit [`sync_record_local_put`] calls are not affected.
pub fn sync_local_suppress_begin() -> u32 {
    let token = NEXT_SUPPRESSION.fetch_add(1, Ordering::Relaxed);
    if let Ok(mut held) = SUPPRESSIONS.lock() {
        held.push((token, Instant::now()));
    }
    token
}

pub fn sync_local_suppress_end(token: u32) {
    if let Ok(mut held) = SUPPRESSIONS.lock() {
        held.retain(|(t, _)| *t != token);
    }
}

fn suppressed() -> bool {
    match SUPPRESSIONS.lock() {
        Ok(mut held) => {
            held.retain(|(_, since)| since.elapsed() < SUPPRESS_TTL);
            !held.is_empty()
        }
        // A poisoned lock: fail towards not recording, as a hold would.
        Err(_) => true,
    }
}

fn record_put(item_id: &str) -> Result<bool, NexxError> {
    let item_uuid = canonical_uuid(item_id)?;
    let item_id = item_id.to_string();
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let (recording, account_b64) = database::sync_local_config_get(&conn)?;
        if !recording || database::sync_local_only_contains(&conn, &item_id)? {
            return Ok(false);
        }
        let account_id = decode_account_id(&account_b64)?;
        let header_bytes = database::load_header(&conn)?;
        let folder = folder_payload(session, &conn, &header_bytes, &item_id)?;
        if folder.is_none() {
            // A write of its own, so it goes before the transaction below.
            ensure_attachment_sync_ids_for_session(session, &item_id)?;
        }

        with_keyring(session, |ring| {
            let key = ring.write_key();
            // The content and the version are read inside one write
            // transaction, so a pull cannot commit between them and leave a
            // blob of old content under the newer version.
            let tx = database::write_tx(&mut conn)?;
            let json = match &folder {
                Some(payload) => Zeroizing::new(payload.clone()),
                None => {
                    Zeroizing::new(export_record_json_for_session(session, &item_id)?.into_bytes())
                }
            };
            let base_version = database::sync_version_get(&tx, &item_id)?;
            let next_version = u32::try_from(base_version + 1)
                .map_err(|_| NexxError::CryptoError("Invalid sync item version".into()))?;
            let blob = encrypt_sync_blob_payload(
                &account_id,
                &item_uuid,
                next_version,
                key.version,
                &key.key,
                &json,
            )?;
            database::sync_outbox_save(
                &tx,
                &database::SyncMutationRow {
                    operation_id: uuid::Uuid::new_v4().to_string(),
                    op: "put".into(),
                    item_id: item_id.clone(),
                    base_version,
                    key_version: i64::from(key.version),
                    blob: Some(blob),
                    created_at: now_unix(),
                },
            )?;
            tx.commit()?;
            Ok(())
        })?;
        Ok(true)
    })
}

/// Drop the session's cached sync keys, so the next use reads the stored
/// secrets again. Called whenever they are written or cleared.
pub(crate) fn forget_sync_keyring(session: &VaultSession) {
    if let Ok(mut ring) = session.sync_keyring.lock() {
        *ring = None;
    }
}

fn with_keyring<T>(
    session: &VaultSession,
    f: impl FnOnce(&SyncKeyring) -> Result<T, NexxError>,
) -> Result<T, NexxError> {
    let mut slot = session
        .sync_keyring
        .lock()
        .map_err(|_| NexxError::StorageError("Sync keyring unavailable".into()))?;
    if slot.is_none() {
        let secrets = read_sync_secrets(session)?
            .ok_or_else(|| NexxError::StorageError("Sync key is missing".into()))?;
        *slot = Some(SyncKeyring::from_secrets_json(&secrets)?);
    }
    match slot.as_ref() {
        Some(ring) => f(ring),
        None => Err(NexxError::StorageError("Sync key is missing".into())),
    }
}

/// The JSON a peer decrypts for a folder (`item_type: folder`), or `None`
/// when the id is not a folder (it is then a record: its sync export).
fn folder_payload(
    session: &VaultSession,
    conn: &rusqlite::Connection,
    header_bytes: &[u8],
    item_id: &str,
) -> Result<Option<Vec<u8>>, NexxError> {
    let folders = load_folders_decrypted(conn, header_bytes, &session.dek)?;
    let Some((_, stored)) = folders.iter().find(|(_, f)| f.uuid == item_id) else {
        return Ok(None);
    };
    let folder = folder_from_plaintext(stored);
    let payload = serde_json::json!({
        "item_type": "folder",
        "uuid": folder.uuid,
        "name": folder.name,
        "parent_uuid": folder.parent_uuid,
        "favorite": folder.favorite,
        "created_at": folder.created_at,
        "updated_at": folder.updated_at,
    });
    Ok(Some(serde_json::to_vec(&payload)?))
}

fn decode_account_id(b64: &str) -> Result<[u8; 32], NexxError> {
    let bytes = URL_SAFE_NO_PAD
        .decode(b64.trim_end_matches('='))
        .map_err(|_| NexxError::CryptoError("Invalid sync account id".into()))?;
    bytes
        .as_slice()
        .try_into()
        .map_err(|_| NexxError::CryptoError("No sync account is linked".into()))
}
