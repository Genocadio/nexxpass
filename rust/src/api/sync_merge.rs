//! Sync merge base and quarantine.

use zeroize::Zeroizing;

use super::convert::validate_record_payload;
use super::internal::{load_all_decrypted, now_unix};
use super::organization::{load_folders_decrypted, require_v2, rewrite_record_v2_synced};
use super::records::load_plaintext_by_uuid;
use super::sync_attachments::ensure_attachment_sync_ids_for_session;
use super::usage::{decrypt_sync_item_json, SyncItemKind};
use super::vault::{db_path, vault_db_path};
use crate::database::{self};
use crate::errors::NexxError;
use crate::vault::crypto::{decrypt_with_dek, encrypt_with_dek};
use crate::vault::header::VaultHeader;
use crate::vault::records::{decrypt_record_v2, RecordPlaintext};
use crate::vault::state::{self, VaultSession};

const SYNC_BASE_AAD_PREFIX: &[u8] = b"NexxPass/SyncBase/v1:";

fn sync_base_aad(item_id: &str) -> Vec<u8> {
    let mut aad = SYNC_BASE_AAD_PREFIX.to_vec();
    aad.extend_from_slice(item_id.as_bytes());
    aad
}

/// Seal `pt` as the merge base of its record (DEK-encrypted, bound to its id).
pub(crate) fn save_sync_base(
    conn: &rusqlite::Connection,
    dek: &[u8; 32],
    pt: &RecordPlaintext,
) -> Result<(), NexxError> {
    let json = Zeroizing::new(serde_json::to_vec(pt)?);
    let (nonce, ciphertext) = encrypt_with_dek(dek, &json, &sync_base_aad(&pt.uuid))?;
    database::sync_base_save(conn, &pt.uuid, &nonce, &ciphertext)
}

pub(crate) fn load_sync_base(
    conn: &rusqlite::Connection,
    dek: &[u8; 32],
    item_id: &str,
) -> Result<Option<RecordPlaintext>, NexxError> {
    let Some((nonce, ciphertext)) = database::sync_base_load(conn, item_id)? else {
        return Ok(None);
    };
    let nonce: [u8; 24] = match nonce.as_slice().try_into() {
        Ok(n) => n,
        Err(_) => return Ok(None),
    };
    let Ok(json) = decrypt_with_dek(dek, &nonce, &ciphertext, &sync_base_aad(item_id)) else {
        // An unreadable base only costs the merge its precision: without one,
        // every difference is kept as a conflict copy.
        return Ok(None);
    };
    let pt: RecordPlaintext = serde_json::from_slice(&json)?;
    Ok((pt.uuid == item_id).then_some(pt))
}

/// Best effort: before the first local edit of a synced record, keep its
/// current (last synced) plaintext as the merge base. A missing base is
/// always safe (the merge then preserves both sides), so failures are ignored.
pub(crate) fn capture_sync_base(
    conn: &rusqlite::Connection,
    dek: &[u8; 32],
    header_bytes: &[u8],
    rid: i64,
    uuid: &str,
) {
    let result = (|| -> Result<(), NexxError> {
        if uuid.is_empty()
            || database::sync_version_get(conn, uuid)? <= 0
            || database::sync_base_exists(conn, uuid)?
        {
            return Ok(());
        }
        let raw = database::load_envelope(conn, rid)?;
        if raw.envelope.is_empty() {
            return Ok(());
        }
        let current = decrypt_record_v2(dek, header_bytes, rid as u64, &raw.envelope)?;
        if current.uuid != uuid {
            return Ok(());
        }
        save_sync_base(conn, dek, &current)
    })();
    if let Err(_e) = result {
        debug_eprintln!("[sync] could not capture merge base for {uuid}: {_e}");
    }
}

/// Number of pulled items set aside because this device could not read them.
pub fn sync_quarantine_count() -> Result<i64, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    database::sync_quarantine_count(&conn)
}

/// Compare an authenticated remote item to its local record without returning
/// decrypted item data across the Flutter bridge.
pub fn sync_record_conflicts(
    item_id: String,
    version: i64,
    key_version: i64,
    blob: String,
    account_id: Vec<u8>,
    sync_key: Vec<u8>,
) -> Result<bool, NexxError> {
    let account_id = Zeroizing::new(account_id);
    let sync_key = Zeroizing::new(sync_key);
    let sync_key: Zeroizing<[u8; 32]> = Zeroizing::new(
        sync_key
            .as_slice()
            .try_into()
            .map_err(|_| NexxError::CryptoError("Invalid sync key length".into()))?,
    );
    let json = decrypt_sync_item_json(
        &item_id,
        version,
        key_version,
        &blob,
        &account_id,
        &sync_key,
    )?;
    let kind: SyncItemKind = serde_json::from_slice(&json)?;
    if kind.item_type.as_deref() == Some("folder") {
        return Ok(false);
    }
    let mut remote: RecordPlaintext = serde_json::from_slice(&json)?;
    if remote.uuid != item_id {
        return Err(NexxError::CryptoError(
            "Sync record UUID does not match its envelope".into(),
        ));
    }
    state::with_session(|session| {
        ensure_attachment_sync_ids_for_session(session, &item_id)?;
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let mut local = load_plaintext_by_uuid(&conn, &header, &header_bytes, session, &item_id)?;
        for attachment in &mut local.attachments {
            attachment.aid = 0;
        }
        for attachment in &mut remote.attachments {
            attachment.aid = 0;
        }
        // Timestamps and device-local folder placement are metadata, not
        // credential data. A stale re-import or root-folder filing commonly
        // differs only in created_at/updated_at/folder_uuid; treating that as
        // a conflict would manufacture duplicate "(Conflicted Copy)" records.
        local.created_at = 0;
        local.updated_at = 0;
        local.folder_uuid = None;
        remote.created_at = 0;
        remote.updated_at = 0;
        remote.folder_uuid = None;
        Ok(serde_json::to_vec(&local)? != serde_json::to_vec(&remote)?)
    })
}

/// Canonical identity of a conflict copy, with all volatile metadata removed.
///
/// A repeated conflict for the same item must reuse an existing copy instead of
/// inserting another one. The copy drops attachments and rewrites timestamps,
/// so both sides are normalized before comparison.
fn conflict_copy_payload(pt: &RecordPlaintext, suffix: &str) -> Result<String, NexxError> {
    fn strip_volatile(value: &mut serde_json::Value) {
        match value {
            serde_json::Value::Object(map) => {
                map.remove("aid");
                for child in map.values_mut() {
                    strip_volatile(child);
                }
            }
            serde_json::Value::Array(items) => {
                for child in items {
                    strip_volatile(child);
                }
            }
            _ => {}
        }
    }

    let mut value = serde_json::to_value(pt)?;
    if let Some(map) = value.as_object_mut() {
        for key in [
            "uuid",
            "created_at",
            "updated_at",
            "trashed_at",
            "folder_uuid",
        ] {
            map.remove(key);
        }
        if let Some(title) = map.get_mut("title").and_then(|title| title.as_str()) {
            let mut title = title.trim().to_string();
            let suffix = suffix.trim();
            while !suffix.is_empty() {
                match title.strip_suffix(suffix) {
                    Some(stripped) => title = stripped.trim().to_string(),
                    None => break,
                }
            }
            map.insert("title".to_string(), serde_json::Value::String(title));
        }
        // Conflict copies deliberately carry no attachments. Ignore them on
        // both sides so attachment metadata cannot manufacture a new copy.
        map.insert(
            "attachments".to_string(),
            serde_json::Value::Array(Vec::new()),
        );
    }
    strip_volatile(&mut value);
    Ok(serde_json::to_string(&value)?)
}

/// Non-secret duplicate-detection fingerprint for one unlocked vault record.
#[derive(Debug, Clone)]
pub struct SyncRecordFingerprint {
    pub uuid: String,
    pub title: String,
    pub fingerprint: String,
}

/// Computes canonical content fingerprints for every non-trashed record in a
/// single SQLite read and single FFI call. Plaintext never crosses the bridge:
/// only `(uuid, title, blake3_hex)` is returned.
pub fn sync_record_duplicate_fingerprints(
    title_suffix: String,
) -> Result<Vec<SyncRecordFingerprint>, NexxError> {
    let suffix = title_suffix.trim().to_string();
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
        let mut out = Vec::with_capacity(stored.len());
        for item in stored {
            if item.plaintext.trashed_at.is_some() {
                continue;
            }
            let canonical = conflict_copy_payload(&item.plaintext, &suffix)?;
            let fingerprint = blake3::hash(canonical.as_bytes()).to_hex().to_string();
            out.push(SyncRecordFingerprint {
                uuid: item.plaintext.uuid.clone(),
                title: item.plaintext.title.clone(),
                fingerprint,
            });
        }
        Ok(out)
    })
}

/// Materialize an authoritative remote record as a local-only conflict copy
/// with a fresh UUID. Plaintext never leaves Rust. Returns `None` for folders.
///
/// If an identical conflict copy already exists, its UUID is returned instead
/// of inserting another duplicate. This closes the loop where a stale
/// re-import produced one new `(Conflicted Copy)` per sync cycle while the
/// conflict store only remembered the newest copy.
pub fn sync_materialize_conflict_copy(
    item_id: String,
    version: i64,
    key_version: i64,
    blob: String,
    account_id: Vec<u8>,
    sync_key: Vec<u8>,
    title_suffix: String,
) -> Result<Option<String>, NexxError> {
    let account_id = Zeroizing::new(account_id);
    let sync_key = Zeroizing::new(sync_key);
    let sync_key: Zeroizing<[u8; 32]> = Zeroizing::new(
        sync_key
            .as_slice()
            .try_into()
            .map_err(|_| NexxError::CryptoError("Invalid sync key length".into()))?,
    );
    let json = decrypt_sync_item_json(
        &item_id,
        version,
        key_version,
        &blob,
        &account_id,
        &sync_key,
    )?;
    let kind: SyncItemKind = serde_json::from_slice(&json)?;
    if kind.item_type.as_deref() == Some("folder") {
        return Ok(None);
    }
    let remote: RecordPlaintext = serde_json::from_slice(&json)?;
    if remote.uuid != item_id {
        return Err(NexxError::CryptoError(
            "Sync record UUID does not match its envelope".into(),
        ));
    }
    let suffix = title_suffix.trim().to_string();
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;
        let tx = database::write_tx(&mut conn)?;
        let uuid =
            materialize_conflict_copy_in(&tx, session, &header, &header_bytes, remote, &suffix)?;
        tx.commit()?;
        session.invalidate_projection_cache();
        Ok(Some(uuid))
    })
}

/// Insert `remote` as a local-only conflict copy with a fresh UUID inside the
/// caller's transaction, or return the UUID of an identical existing copy.
pub(crate) fn materialize_conflict_copy_in(
    conn: &rusqlite::Connection,
    session: &VaultSession,
    header: &VaultHeader,
    header_bytes: &[u8],
    mut remote: RecordPlaintext,
    suffix: &str,
) -> Result<String, NexxError> {
    let canonical_remote = conflict_copy_payload(&remote, suffix)?;
    if !suffix.is_empty() {
        for stored in load_all_decrypted(conn, header, header_bytes, &session.dek)? {
            let pt = &stored.plaintext;
            if !pt.title.contains(suffix) {
                continue;
            }
            if conflict_copy_payload(pt, suffix)? == canonical_remote {
                return Ok(pt.uuid.clone());
            }
        }
    }
    let now = now_unix();
    let new_uuid = uuid::Uuid::new_v4().to_string();
    remote.uuid = new_uuid.clone();
    remote.created_at = now;
    remote.updated_at = now;
    remote.trashed_at = None;
    remote.attachments.clear();
    if !suffix.is_empty() {
        let mut base_title = remote.title.trim().to_string();
        while let Some(stripped) = base_title.strip_suffix(suffix) {
            base_title = stripped.trim().to_string();
        }
        remote.title = format!("{} {}", base_title, suffix);
    }
    if let Some(folder_uuid) = remote.folder_uuid.clone() {
        let folders = load_folders_decrypted(conn, header_bytes, &session.dek)?;
        if !folders.iter().any(|(_, f)| f.uuid == folder_uuid) {
            remote.folder_uuid = None;
        }
    }
    validate_record_payload(&remote)?;
    let rid = database::insert_envelope(conn, &[])?;
    rewrite_record_v2_synced(conn, &session.dek, header_bytes, rid, &remote)?;
    if let Ok(mut index) = session.record_index.lock() {
        index.insert(new_uuid.clone(), rid);
    }
    Ok(new_uuid)
}
