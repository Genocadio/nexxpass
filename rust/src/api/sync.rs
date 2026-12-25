//! Persistent sync state: secrets, checkpoints, outbox support, attachment envelopes.

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use zeroize::Zeroizing;

use super::internal::now_unix;
use super::vault::{db_path, vault_db_path};
use crate::database::{self};
use crate::errors::NexxError;
use crate::vault::crypto::{decrypt_with_dek, encrypt_with_dek};
use crate::vault::state::{self};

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
    let tx = database::write_tx(&mut conn)?;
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
    let tx = database::write_tx(&mut conn)?;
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
    let tx = database::write_tx(&mut conn)?;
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

pub(crate) const MAX_SYNC_BLOB_BYTES: usize = 65_536;

pub(crate) fn encrypt_sync_blob_payload(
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
        database::sync_secrets_set(&conn, &nonce, &ciphertext)?;
        super::sync_local::forget_sync_keyring(session);
        Ok(())
    })
}

/// Retrieve sync credentials after the vault has been unlocked.
pub fn sync_secrets_get() -> Result<Option<Vec<u8>>, NexxError> {
    state::with_session(|session| {
        Ok(read_sync_secrets(session)?.map(|plaintext| plaintext.to_vec()))
    })
}

/// The decrypted sync secrets of an unlocked session, if any are stored.
pub(crate) fn read_sync_secrets(
    session: &state::VaultSession,
) -> Result<Option<Zeroizing<Vec<u8>>>, NexxError> {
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
    Ok(Some(plaintext))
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
        database::sync_secrets_clear(&conn)?;
        super::sync_local::forget_sync_keyring(session);
        Ok(())
    })
}
