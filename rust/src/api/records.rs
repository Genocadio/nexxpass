//! Record CRUD.

use super::convert::{
    record_from_plaintext, stored_record_type, to_stored_api_credential, to_stored_card,
    to_stored_custom_fields, to_stored_database, to_stored_environment, to_stored_identity,
    to_stored_linked_records, to_stored_login, to_stored_passkey, to_stored_password_history,
    to_stored_secure_note, to_stored_security_questions, to_stored_ssh_key, to_stored_uris,
    to_stored_wifi, validate_record_payload,
};
use super::internal::{
    header_is_v2, load_all_decrypted, now_unix, update_manifest_after_write,
    update_manifest_v2_after_write, StoredRecord,
};
use super::organization::{delete_record_attachments, load_folders_decrypted, rewrite_record_v2};
use super::record_cache::{
    apply_record_change, project_record_list_item, update_passkey_cache_for_record,
    warm_session_caches,
};
use super::sync_attachments::load_record_v2_with_rid;
use super::sync_local::{record_local_delete, record_local_write};
use super::types::{
    effective_login, effective_login_from_record, NewRecord, Record, RecordListItem, FAVORITE_TAG,
};
use super::usage::usage_forget_in;
use crate::database::{self, RawRecord};
use crate::errors::NexxError;
use crate::vault::header::VaultHeader;
use crate::vault::manifest::ManifestEntry;
use crate::vault::records as stored;
use crate::vault::records::{decrypt_record_v2, encrypt_record, RecordPlaintext};
use crate::vault::state::{self};

pub(crate) fn record_type_name(rt: stored::RecordType) -> &'static str {
    match rt {
        stored::RecordType::Card => "card",
        stored::RecordType::Identity => "identity",
        stored::RecordType::Login => "login",
        stored::RecordType::Authenticator => "authenticator",
        stored::RecordType::SecureNote => "secure_note",
        stored::RecordType::SshKey => "ssh_key",
        stored::RecordType::Wifi => "wifi",
        stored::RecordType::Database => "database",
        stored::RecordType::ApiCredential => "api_credential",
        stored::RecordType::Passkey => "passkey",
        stored::RecordType::Environment => "environment",
    }
}

/// Backward-compatible tag projection for older generated bridge code.
pub fn is_favorite(tags: &[String]) -> bool {
    tags.iter().any(|tag| tag == "fav")
}

pub fn list_records() -> Result<Vec<RecordListItem>, NexxError> {
    state::with_session(|session| {
        if let Ok(guard) = session.list_cache.lock() {
            if let Some(cached) = &*guard {
                return Ok(cached.clone());
            }
        }

        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
        warm_session_caches(session, &stored);

        if let Ok(guard) = session.list_cache.lock() {
            if let Some(cached) = &*guard {
                return Ok(cached.clone());
            }
        }

        let items: Vec<RecordListItem> = stored
            .into_iter()
            .filter(|s| s.plaintext.trashed_at.is_none())
            .map(|s| project_record_list_item(&s.plaintext))
            .collect();
        Ok(items)
    })
}

/// The list subtitle for an authenticator record: `Issuer (account)` from
/// the stored `otpauth://` label, falling back to whichever half exists and
/// finally to a generic word — a bare base32 key carries no label at all.
pub(crate) fn authenticator_subtitle(totp_secret: Option<&str>) -> String {
    let parsed = totp_secret.and_then(|stored| crate::vault::totp::parse_stored(stored).ok());
    match parsed {
        Some(setup) => match (setup.issuer.is_empty(), setup.account.is_empty()) {
            (false, false) => format!("{} ({})", setup.issuer, setup.account),
            (false, true) => setup.issuer,
            (true, false) => setup.account,
            (true, true) => "Authenticator".to_string(),
        },
        None => "Authenticator".to_string(),
    }
}

pub(crate) fn load_plaintext_by_uuid(
    conn: &rusqlite::Connection,
    header: &VaultHeader,
    header_bytes: &[u8],
    session: &state::VaultSession,
    uuid: &str,
) -> Result<RecordPlaintext, NexxError> {
    let cached_rid = session
        .record_index
        .lock()
        .ok()
        .and_then(|index| index.get(uuid).copied());
    if let Some(rid) = cached_rid {
        let raw = database::load_envelope(conn, rid)?;
        let pt = decrypt_record_v2(&session.dek, header_bytes, rid as u64, &raw.envelope)?;
        if pt.uuid != uuid {
            return Err(NexxError::CryptoError(
                "Record index does not match the encrypted record".into(),
            ));
        }
        return Ok(pt);
    }

    let stored = load_all_decrypted(conn, header, header_bytes, &session.dek)?;
    let mut target = None;
    if let Ok(mut index) = session.record_index.lock() {
        index.clear();
        for item in stored {
            if let Some(rid) = item.rid {
                index.insert(item.plaintext.uuid.clone(), rid);
            }
            if item.plaintext.uuid == uuid {
                target = Some(item.plaintext);
            }
        }
    } else {
        for item in stored {
            if item.plaintext.uuid == uuid {
                target = Some(item.plaintext);
                break;
            }
        }
    }
    target.ok_or(NexxError::RecordNotFound)
}

pub(crate) fn load_record_by_uuid(
    conn: &rusqlite::Connection,
    header: &VaultHeader,
    header_bytes: &[u8],
    session: &state::VaultSession,
    uuid: &str,
) -> Result<StoredRecord, NexxError> {
    if header_is_v2(header) {
        let (rid, plaintext) = load_record_v2_with_rid(conn, header, header_bytes, session, uuid)?;
        return Ok(StoredRecord {
            rid: Some(rid),
            plaintext,
        });
    }
    load_all_decrypted(conn, header, header_bytes, &session.dek)?
        .into_iter()
        .find(|record| record.plaintext.uuid == uuid)
        .ok_or(NexxError::RecordNotFound)
}

pub(crate) fn load_passkey_projections(
    conn: &rusqlite::Connection,
    header: &VaultHeader,
    header_bytes: &[u8],
    session: &state::VaultSession,
) -> Result<Vec<state::PasskeyProjection>, NexxError> {
    if let Ok(cache) = session.passkey_cache.lock() {
        if let Some(passkeys) = &*cache {
            return Ok(passkeys.clone());
        }
    }
    let stored = load_all_decrypted(conn, header, header_bytes, &session.dek)?;
    warm_session_caches(session, &stored);
    session
        .passkey_cache
        .lock()
        .map_err(|_| NexxError::StorageError("Passkey cache is unavailable".into()))?
        .clone()
        .ok_or_else(|| NexxError::StorageError("Passkey cache was not initialized".into()))
}

/// Get a full record by UUID.
pub fn get_record(uuid: String) -> Result<Record, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let pt = load_plaintext_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;
        validate_record_payload(&pt)?;
        Ok(record_from_plaintext(&pt))
    })
}

/// Add a new record and return its generated UUID.
///
/// The change is recorded for upload ([`record_local_write`]).
pub fn add_record(record: NewRecord) -> Result<String, NexxError> {
    let uuid = add_record_unrecorded(record)?;
    record_local_write(&uuid);
    Ok(uuid)
}

/// [`add_record`] without recording the change for sync.
fn add_record_unrecorded(record: NewRecord) -> Result<String, NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;

        let uuid = uuid::Uuid::new_v4().to_string();
        let now = now_unix();
        let record_version: u32 = 1;

        let pt = RecordPlaintext {
            schema_version: stored::RECORD_SCHEMA_VERSION,
            uuid: uuid.clone(),
            title: record.title.clone(),
            notes: record.notes.clone(),
            url: record.url.clone(),
            tags: record.tags.clone(),
            favorite: record.favorite || record.tags.iter().any(|tag| tag == FAVORITE_TAG),
            archived: record.archived,
            created_at: now,
            updated_at: now,
            record_type: stored_record_type(record.record_type),
            login: to_stored_login(&effective_login(&record)),
            uris: to_stored_uris(&record.uris),
            secure_note: to_stored_secure_note(&record.secure_note),
            card: to_stored_card(&record.card),
            identity: to_stored_identity(&record.identity),
            ssh_key: to_stored_ssh_key(&record.ssh_key),
            wifi: to_stored_wifi(&record.wifi),
            database: to_stored_database(&record.database),
            api_credential: to_stored_api_credential(&record.api_credential),
            environment: to_stored_environment(&record.environment),
            passkey: to_stored_passkey(&record.passkey),
            custom_fields: to_stored_custom_fields(&record.custom_fields),
            security_questions: to_stored_security_questions(&record.security_questions),
            password_history: to_stored_password_history(&record.password_history),
            linked_records: to_stored_linked_records(&record.linked_records),
            folder_uuid: record.folder_uuid.clone(),
            attachments: Vec::new(),
            trashed_at: None,
        };
        validate_record_payload(&pt)?;

        if let Some(folder_uuid) = record.folder_uuid.as_deref() {
            let folders = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
            if !folders.iter().any(|(_, f)| f.uuid == folder_uuid) {
                return Err(NexxError::FolderNotFound);
            }
        }

        if header_is_v2(&header) {
            let tx = database::write_tx(&mut conn)?;
            let rid = database::insert_envelope(&tx, &[])?;
            rewrite_record_v2(&tx, &session.dek, &header_bytes, rid, &pt)?;
            tx.commit()?;
            if let Ok(mut index) = session.record_index.lock() {
                index.insert(uuid.clone(), rid);
            }
            update_passkey_cache_for_record(session, &uuid, Some(&pt));
            apply_record_change(session, &uuid, Some(&pt));
            return Ok(uuid);
        }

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

        update_manifest_after_write(&conn, &session.dek, &header_bytes, |manifest| {
            manifest.entries.retain(|e| e.uuid != uuid);
            manifest.entries.push(ManifestEntry {
                uuid: uuid.clone(),
                record_version,
                ciphertext_hash: ct_hash.to_hex().to_string(),
            });
        })?;

        session.invalidate_cache();
        Ok(uuid)
    })
}

/// Update an existing record.
///
/// The change is recorded for upload ([`record_local_write`]).
pub fn update_record(record: Record) -> Result<(), NexxError> {
    let uuid = record.uuid.clone();
    update_record_unrecorded(record)?;
    record_local_write(&uuid);
    Ok(())
}

/// [`update_record`] without recording the change for sync.
fn update_record_unrecorded(record: Record) -> Result<(), NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;

        let existing = load_record_by_uuid(&conn, &header, &header_bytes, session, &record.uuid)?;
        let v2_rid = existing.rid;

        let now = now_unix();
        let pt = RecordPlaintext {
            schema_version: stored::RECORD_SCHEMA_VERSION,
            uuid: record.uuid.clone(),
            title: record.title.clone(),
            notes: record.notes.clone(),
            url: record.url.clone(),
            tags: record.tags.clone(),
            favorite: record.favorite || record.tags.iter().any(|tag| tag == FAVORITE_TAG),
            archived: record.archived,
            created_at: record.created_at,
            updated_at: now,
            record_type: stored_record_type(record.record_type),
            login: to_stored_login(&effective_login_from_record(&record)),
            uris: to_stored_uris(&record.uris),
            secure_note: to_stored_secure_note(&record.secure_note),
            card: to_stored_card(&record.card),
            identity: to_stored_identity(&record.identity),
            ssh_key: to_stored_ssh_key(&record.ssh_key),
            wifi: to_stored_wifi(&record.wifi),
            database: to_stored_database(&record.database),
            api_credential: to_stored_api_credential(&record.api_credential),
            environment: to_stored_environment(&record.environment),
            passkey: to_stored_passkey(&record.passkey).map(|mut pk| {
                pk.keep_prf_secrets_from(existing.plaintext.passkey.as_ref());
                pk
            }),
            custom_fields: to_stored_custom_fields(&record.custom_fields),
            security_questions: to_stored_security_questions(&record.security_questions),
            password_history: to_stored_password_history(&record.password_history),
            linked_records: to_stored_linked_records(&record.linked_records),
            folder_uuid: record.folder_uuid.clone(),
            // Attachment refs ride with the record so an edit never orphans
            // or silently drops a file; bytes are managed by the attachment
            // APIs alone. Preserving existing.plaintext.attachments prevents
            // cross-record attachment collisions that corrupt the manifest.
            attachments: existing.plaintext.attachments.clone(),
            // Trash state is owned by trash/restore, not by the editor.
            trashed_at: existing.plaintext.trashed_at,
        };

        // Ensure caller did not attempt to inject foreign attachment IDs
        for incoming in &record.attachments {
            if incoming.aid > 0
                && !existing
                    .plaintext
                    .attachments
                    .iter()
                    .any(|a| a.aid == incoming.aid as u64)
            {
                return Err(NexxError::StorageError(
                    "Cannot assign attachments not owned by this record".into(),
                ));
            }
        }

        validate_record_payload(&pt)?;

        if let Some(folder_uuid) = record.folder_uuid.as_deref() {
            let folders = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
            if !folders.iter().any(|(_, f)| f.uuid == folder_uuid) {
                return Err(NexxError::FolderNotFound);
            }
        }

        persist_record_plaintext(
            &mut conn,
            &session.dek,
            &header,
            &header_bytes,
            v2_rid,
            &record.uuid,
            &pt,
        )?;
        update_passkey_cache_for_record(session, &record.uuid, Some(&pt));
        apply_record_change(session, &record.uuid, Some(&pt));
        Ok(())
    })
}

/// Replace a record's tags — and nothing else.
///
/// [`update_record`] writes *exactly* the [`Record`] it is handed: it does not
/// merge with the stored row, so a caller that rebuilds a record from scratch
/// to flip one tag and forgets a field silently destroys that field. Starring
/// used to do precisely that from the detail screen, wiping passkeys, custom
/// fields, security questions and password history (and, for the typed record
/// types, failing validation outright because the payload went missing too).
///
/// This entry point closes that hole **by construction**: the stored plaintext
/// is loaded, `tags` are replaced, `favorite` is re-derived from the reserved
/// `fav` tag, and every other field is carried over verbatim before the row is
/// written back through the same path a full edit takes. There is no `Record`
/// on this API to get wrong.
///
/// `favorite` is derived rather than preserved so the flag and the tag the UI
/// actually reads can never drift apart — unstarring clears both, which is what
/// keeps the autofill tie-break (sorted on `favorite`, not on tags) honest.
///
/// The change is recorded for upload ([`record_local_write`]).
pub fn update_record_tags(uuid: String, tags: Vec<String>) -> Result<(), NexxError> {
    update_record_tags_unrecorded(uuid.clone(), tags)?;
    record_local_write(&uuid);
    Ok(())
}

/// [`update_record_tags`] without recording the change for sync.
fn update_record_tags_unrecorded(uuid: String, tags: Vec<String>) -> Result<(), NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;

        let existing = load_record_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;
        let v2_rid = existing.rid;

        let now = now_unix();
        let mut pt = existing.plaintext;
        pt.tags = tags;
        pt.favorite = pt.tags.iter().any(|tag| tag == FAVORITE_TAG);
        // A tag change bumps recency exactly as a full edit does, so the star
        // keeps re-ordering the list the way it always has.
        pt.updated_at = now;
        validate_record_payload(&pt)?;

        persist_record_plaintext(
            &mut conn,
            &session.dek,
            &header,
            &header_bytes,
            v2_rid,
            &uuid,
            &pt,
        )?;
        update_passkey_cache_for_record(session, &uuid, Some(&pt));
        apply_record_change(session, &uuid, Some(&pt));
        Ok(())
    })
}

/// Write a fully-built record plaintext back under the header's format
/// version: a v2 envelope rewrite inside one transaction, or the v1
/// ciphertext upsert followed by its manifest update.
///
/// Shared by [`update_record`] (which rebuilds `pt` from a caller-supplied
/// [`Record`]) and [`update_record_tags`] (which mutates the stored plaintext
/// in place) so a narrow tag write and a full edit are indistinguishable once
/// they reach the database — including *when* the manifest learns about them.
///
/// The row's `updated_at` is taken from `pt` rather than passed in: the
/// record's own timestamp *is* the write time, and threading a second copy
/// through would only be a way for the two to disagree.
fn persist_record_plaintext(
    conn: &mut rusqlite::Connection,
    dek: &[u8; 32],
    header: &VaultHeader,
    header_bytes: &[u8],
    v2_rid: Option<i64>,
    uuid: &str,
    pt: &RecordPlaintext,
) -> Result<(), NexxError> {
    if header_is_v2(header) {
        let rid = v2_rid.ok_or(NexxError::RecordNotFound)?;
        let tx = database::write_tx(conn)?;
        rewrite_record_v2(&tx, dek, header_bytes, rid, pt)?;
        tx.commit()?;
        return Ok(());
    }

    let raw_records = database::load_all_records(conn)?;
    let existing_raw = raw_records
        .iter()
        .find(|r| r.uuid == uuid)
        .ok_or(NexxError::RecordNotFound)?;
    let new_version = existing_raw.record_version as u32 + 1;

    let (nonce, ciphertext, ct_hash) = encrypt_record(dek, header_bytes, pt, new_version)?;

    let raw = RawRecord {
        uuid: uuid.to_string(),
        nonce: nonce.to_vec(),
        ciphertext,
        record_version: new_version as i64,
        updated_at: pt.updated_at,
    };
    database::upsert_record(conn, &raw)?;

    let uuid_owned = uuid.to_string();
    update_manifest_after_write(conn, dek, header_bytes, |manifest| {
        manifest.entries.retain(|e| e.uuid != uuid_owned);
        manifest.entries.push(ManifestEntry {
            uuid: uuid_owned.clone(),
            record_version: new_version,
            ciphertext_hash: ct_hash.to_hex().to_string(),
        });
    })?;

    Ok(())
}

/// Delete a record by UUID.
///
/// The deletion is recorded for upload ([`record_local_delete`]).
pub fn delete_record(uuid: String) -> Result<(), NexxError> {
    delete_record_unrecorded(uuid.clone())?;
    record_local_delete(&uuid);
    Ok(())
}

/// [`delete_record`] without recording the deletion for sync.
fn delete_record_unrecorded(uuid: String) -> Result<(), NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;

        if header_is_v2(&header) {
            let existing = load_record_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;
            let rid = existing.rid.ok_or(NexxError::RecordNotFound)?;

            let tx = database::write_tx(&mut conn)?;
            // Attachment blobs belong to the record; purging it purges them.
            delete_record_attachments(&tx, &existing.plaintext)?;
            database::delete_envelope(&tx, rid)?;
            update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
                manifest.entries.retain(|e| e.rid != rid as u64);
            })?;
            tx.commit()?;
            if let Ok(mut index) = session.record_index.lock() {
                index.remove(&uuid);
            }
            update_passkey_cache_for_record(session, &uuid, None);
            apply_record_change(session, &uuid, None);
            usage_forget_in(session, &conn, &uuid);
            return Ok(());
        }

        database::delete_record_row(&conn, &uuid)?;

        let uuid_clone = uuid.clone();
        update_manifest_after_write(&conn, &session.dek, &header_bytes, |manifest| {
            manifest.entries.retain(|e| e.uuid != uuid_clone);
        })?;

        update_passkey_cache_for_record(session, &uuid, None);
        apply_record_change(session, &uuid, None);
        usage_forget_in(session, &conn, &uuid);
        Ok(())
    })
}
