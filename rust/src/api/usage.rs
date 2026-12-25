//! Usage: which records are used, on this device only.

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use std::collections::HashSet;
use zeroize::Zeroizing;

use super::export::export_record_json_for_session;
use super::internal::now_unix;
use super::sync::{encrypt_sync_blob_payload, MAX_SYNC_BLOB_BYTES};
use super::sync_attachments::ensure_attachment_sync_ids_for_session;
use crate::database::{self};
use crate::errors::NexxError;
use crate::vault::crypto::{decrypt_with_dek, encrypt_with_dek};
use crate::vault::state::{self, VaultSession};

const USAGE_AAD: &[u8] = b"NexxPass/UsageStats/v1";

const MAX_USAGE_BYTES: usize = 8 * 1024 * 1024;

/// How much and how lately one record is used, for ordering suggestions.
pub struct RecordUsage {
    pub uuid: String,
    /// Unix seconds of the last use.
    pub last_used_at: i64,
    /// Site of the last use, empty if it wasn't from a site.
    pub last_host: String,
    pub use_count: u32,
    /// Often-and-lately score as of now: each use adds 1, halving monthly.
    pub score: f64,
}

fn usage_conn(session: &VaultSession) -> Result<rusqlite::Connection, NexxError> {
    database::open_db(
        session
            .db_path
            .to_str()
            .ok_or_else(|| NexxError::StorageError("Invalid vault path".into()))?,
    )
}

fn usage_load(
    session: &VaultSession,
    conn: &rusqlite::Connection,
) -> Result<crate::vault::usage::UsageBook, NexxError> {
    use crate::vault::usage::UsageBook;
    let Some((nonce, ciphertext)) = database::usage_stats_get(conn)? else {
        return Ok(UsageBook::new());
    };
    let Ok(nonce) = <[u8; 24]>::try_from(nonce) else {
        return Ok(UsageBook::new());
    };
    // Unreadable (damaged) usage starts over: it only orders suggestions.
    match decrypt_with_dek(&session.dek, &nonce, &ciphertext, USAGE_AAD) {
        Ok(plain) if plain.len() <= MAX_USAGE_BYTES => Ok(UsageBook::from_bytes(&plain)),
        _ => Ok(UsageBook::new()),
    }
}

fn usage_store(
    session: &VaultSession,
    conn: &rusqlite::Connection,
    book: &crate::vault::usage::UsageBook,
) -> Result<(), NexxError> {
    let plain = Zeroizing::new(
        book.to_bytes()
            .map_err(|e| NexxError::StorageError(format!("Usage encode failed: {e}")))?,
    );
    if plain.len() > MAX_USAGE_BYTES {
        return Err(NexxError::StorageError("Usage book too large".into()));
    }
    let (nonce, ciphertext) = encrypt_with_dek(&session.dek, &plain, USAGE_AAD)?;
    database::usage_stats_set(conn, &nonce, &ciphertext)
}

/// A record is gone for good: forget its usage. Best effort: usage only
/// orders suggestions, so failing here must not fail the delete.
pub(crate) fn usage_forget_in(session: &VaultSession, conn: &rusqlite::Connection, uuid: &str) {
    if let Ok(mut book) = usage_load(session, conn) {
        if book.forget(uuid) {
            let _ = usage_store(session, conn, &book);
        }
    }
}

/// Notes one use of a record (filled, copied, opened, signed in with), from
/// `host` when it came from a site. Never changes the record itself.
pub fn usage_record(uuid: String, host: Option<String>) -> Result<(), NexxError> {
    if !crate::vault::usage::valid_id(&uuid) {
        return Err(NexxError::StorageError("Invalid record id".into()));
    }
    state::with_session(|session| {
        let conn = usage_conn(session)?;
        let mut book = usage_load(session, &conn)?;
        book.record(&uuid, host.as_deref(), now_unix());
        usage_store(session, &conn, &book)
    })
}

/// Every used record with its score as of now, most used first.
pub fn usage_list() -> Result<Vec<RecordUsage>, NexxError> {
    state::with_session(|session| {
        let conn = usage_conn(session)?;
        let book = usage_load(session, &conn)?;
        let now = now_unix();
        let mut out: Vec<RecordUsage> = book
            .entries
            .iter()
            .map(|(id, e)| RecordUsage {
                uuid: id.clone(),
                last_used_at: e.last_used_at,
                last_host: e.last_host.clone(),
                use_count: e.use_count,
                score: crate::vault::usage::decay(e.score, e.score_at, now),
            })
            .collect();
        out.sort_by(|a, b| {
            b.score
                .partial_cmp(&a.score)
                .unwrap_or(std::cmp::Ordering::Equal)
        });
        Ok(out)
    })
}

/// Drops usage of records that no longer exist (purged from the trash).
pub fn usage_prune(live_uuids: Vec<String>) -> Result<u32, NexxError> {
    state::with_session(|session| {
        let conn = usage_conn(session)?;
        let mut book = usage_load(session, &conn)?;
        let live: HashSet<String> = live_uuids.into_iter().collect();
        let removed = book.retain_ids(&live);
        if removed > 0 {
            usage_store(session, &conn, &book)?;
        }
        Ok(removed as u32)
    })
}

/// Forgets one record's usage.
pub fn usage_forget(uuid: String) -> Result<(), NexxError> {
    state::with_session(|session| {
        let conn = usage_conn(session)?;
        let mut book = usage_load(session, &conn)?;
        if book.forget(&uuid) {
            usage_store(session, &conn, &book)?;
        }
        Ok(())
    })
}

/// "Clear usage history": suggestions go back to the vault's own order.
pub fn usage_clear() -> Result<(), NexxError> {
    state::with_session(|session| {
        let conn = usage_conn(session)?;
        database::usage_stats_clear(&conn)
    })
}

/// Encrypt one existing vault record into its NPSSv1 blob without returning its
/// decrypted JSON to Dart.
pub fn sync_encrypt_record(
    item_id: String,
    account_id: Vec<u8>,
    version: i64,
    key_version: i64,
    sync_key: Vec<u8>,
) -> Result<String, NexxError> {
    if account_id.len() != 32 || sync_key.len() != 32 {
        return Err(NexxError::CryptoError(
            "Invalid sync account or key length".into(),
        ));
    }
    let version = u32::try_from(version)
        .map_err(|_| NexxError::CryptoError("Invalid sync item version".into()))?;
    let key_version = u32::try_from(key_version)
        .map_err(|_| NexxError::CryptoError("Invalid sync key version".into()))?;
    let item_uuid = uuid::Uuid::parse_str(&item_id)
        .map_err(|_| NexxError::CryptoError("Invalid sync item UUID".into()))?;
    let sync_key = Zeroizing::new(sync_key);
    let key: Zeroizing<[u8; 32]> = Zeroizing::new(
        sync_key
            .as_slice()
            .try_into()
            .map_err(|_| NexxError::CryptoError("Invalid sync key length".into()))?,
    );
    let account_id = Zeroizing::new(account_id);
    state::with_session(|session| {
        ensure_attachment_sync_ids_for_session(session, &item_id)?;
        let json = Zeroizing::new(export_record_json_for_session(session, &item_id)?.into_bytes());
        encrypt_sync_blob_payload(&account_id, &item_uuid, version, key_version, &key, &json)
    })
}

pub(crate) fn decrypt_sync_item_json(
    item_id: &str,
    version: i64,
    key_version: i64,
    blob: &str,
    account_id: &[u8],
    sync_key: &[u8; 32],
) -> Result<Zeroizing<Vec<u8>>, NexxError> {
    if account_id.len() != 32 {
        return Err(NexxError::CryptoError(
            "Invalid sync account or key length".into(),
        ));
    }
    let version = u32::try_from(version)
        .map_err(|_| NexxError::CryptoError("Invalid sync item version".into()))?;
    let key_version = u32::try_from(key_version)
        .map_err(|_| NexxError::CryptoError("Invalid sync key version".into()))?;
    let item_uuid = uuid::Uuid::parse_str(item_id)
        .map_err(|_| NexxError::CryptoError("Invalid sync item UUID".into()))?;
    if item_uuid.to_string() != item_id {
        return Err(NexxError::CryptoError(
            "Invalid canonical sync item UUID".into(),
        ));
    }
    let envelope = URL_SAFE_NO_PAD
        .decode(blob)
        .map_err(|_| NexxError::CryptoError("Invalid sync item envelope".into()))?;
    if URL_SAFE_NO_PAD.encode(&envelope) != blob
        || !(552..=MAX_SYNC_BLOB_BYTES).contains(&envelope.len())
    {
        return Err(NexxError::CryptoError(
            "Invalid sync item envelope size or encoding".into(),
        ));
    }
    let nonce: [u8; 24] = envelope[..24]
        .try_into()
        .map_err(|_| NexxError::CryptoError("Invalid sync item nonce".into()))?;
    let mut aad = Zeroizing::new(b"NexxPass/SyncBlob/v1".to_vec());
    aad.extend_from_slice(account_id);
    aad.extend_from_slice(item_uuid.as_bytes());
    aad.extend_from_slice(&version.to_be_bytes());
    aad.extend_from_slice(&key_version.to_be_bytes());
    let padded = decrypt_with_dek(sync_key, &nonce, &envelope[24..], &aad)?;
    if padded.len() < 4 {
        return Err(NexxError::CryptoError(
            "Sync item plaintext is too short".into(),
        ));
    }
    let json_len = u32::from_le_bytes([padded[0], padded[1], padded[2], padded[3]]) as usize;
    let json_end = 4usize
        .checked_add(json_len)
        .filter(|end| *end <= padded.len())
        .ok_or_else(|| NexxError::CryptoError("Invalid sync item JSON length".into()))?;
    if padded[json_end..].iter().any(|byte| *byte != 0) {
        return Err(NexxError::CryptoError("Invalid sync item padding".into()));
    }
    Ok(Zeroizing::new(padded[4..json_end].to_vec()))
}

#[derive(serde::Deserialize)]
pub(crate) struct SyncItemKind {
    pub(crate) item_type: Option<String>,
}

#[derive(Debug, Clone, serde::Deserialize, serde::Serialize)]
pub(crate) struct SyncFolderPayload {
    pub(crate) uuid: String,
    pub(crate) name: String,
    #[serde(default)]
    pub(crate) parent_uuid: Option<String>,
    #[serde(default)]
    pub(crate) favorite: bool,
    #[serde(default)]
    pub(crate) created_at: Option<i64>,
    #[serde(default)]
    pub(crate) updated_at: Option<i64>,
}
