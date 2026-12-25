//! Applying an import plan to the vault.

use std::collections::{HashMap, HashSet};
use zeroize::Zeroizing;

use super::convert::validate_record_payload;
use super::folders::clean_folder_name;
use super::import::{parse_imported_records, ImportAction, ImportPlanEntry};
use super::import_merge::merge_plaintext;
use super::internal::{
    build_import_login, header_is_v2, load_all_decrypted, now_unix, update_manifest_after_write,
    update_manifest_v2_after_write,
};
use super::organization::{attachment_manifest_entries, load_folders_decrypted};
use super::records::load_record_by_uuid;
use super::sync::SyncPullPageCommit;
use super::sync_pull::commit_pull_page_state;
use super::types::{ImportFormat, ImportResult};
use super::usage::SyncFolderPayload;
use crate::database::{self, RawRecord};
use crate::errors::NexxError;
use crate::vault::blobs::{self};
use crate::vault::header::VaultHeader;
use crate::vault::manifest::{ManifestBlobEntry, ManifestEntry, ManifestEntryV2};
use crate::vault::records as stored;
use crate::vault::records::{encrypt_record, encrypt_record_v2, RecordPlaintext};
use crate::vault::state::{self};

#[allow(clippy::too_many_arguments)]
pub(crate) fn apply_import_inner(
    payload: Vec<u8>,
    format: ImportFormat,
    plan: Vec<ImportPlanEntry>,
    folder_uuid: Option<String>,
    group_by_export_folder: bool,
    sync_folders: &[SyncFolderPayload],
    commit: Option<&SyncPullPageCommit>,
    authoritative_sync: bool,
) -> Result<ImportResult, NexxError> {
    let payload = Zeroizing::new(payload);
    let (imported_records, _detected) = parse_imported_records(&payload, format)?;

    let total_found = imported_records.len() as u32;
    debug_eprintln!(
        "[import] parsed {total_found} records, format={:?}, payload_bytes={}",
        format,
        payload.len()
    );
    for (i, rec) in imported_records.iter().enumerate().take(5) {
        debug_eprintln!(
            "[import] rec[{i}] type={:?} login={} secure_note={} card={} identity={} \
             ssh={} wifi={} db={} api={} custom_fields={}",
            rec.record_type,
            rec.login.is_some(),
            rec.secure_note.is_some(),
            rec.card.is_some(),
            rec.identity.is_some(),
            rec.ssh_key.is_some(),
            rec.wifi.is_some(),
            rec.database.is_some(),
            rec.api_credential.is_some(),
            rec.custom_fields.len(),
        );
    }
    if imported_records.len() > 5 {
        debug_eprintln!("[import] … {} more records", imported_records.len() - 5);
    }
    if imported_records.is_empty() && sync_folders.is_empty() {
        return Ok(ImportResult {
            total_found: 0,
            imported_count: 0,
            merged_count: 0,
            skipped_count: 0,
            errors: Vec::new(),
        });
    }

    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let now = now_unix();

        // Map imported folder names → vault folder uuids, creating missing
        // folders. Importers are the only source of folder names (Bitwarden
        // `folders[]`, 1Password vault names). v1 has no folder table, so
        // names are simply dropped there.
        let mut folder_map: std::collections::HashMap<String, String> =
            std::collections::HashMap::new();
        // Sync folders are upserted with the records in this import's single
        // transaction. `Option<i64>` is the existing folder row id, if any.
        let mut synced_folders_to_upsert: Vec<(Option<i64>, stored::FolderPlaintext)> = Vec::new();
        let mut folders_to_create: Vec<String> = Vec::new();
        // `destination` holds every record when the export's grouping is not
        // used; `fallback` holds only the ones the export did not file when
        // it is. `use_export_folders` is which of the two is in play.
        let mut destination: Option<String> = None;
        let mut fallback: Option<String> = None;
        let mut use_export_folders = false;
        if header_is_v2(&header) {
            let existing = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
            // Only a folder the vault actually holds can take the batch.
            // Synced folders are applied below in the same transaction, so a
            // folder arriving in this page counts as held too.
            let merge_requested = folder_uuid.is_some();
            let asked = folder_uuid.filter(|uuid| {
                existing.iter().any(|(_, f)| f.uuid == *uuid)
                    || sync_folders.iter().any(|f| f.uuid == *uuid)
            });
            for (_, f) in &existing {
                folder_map.insert(f.name.clone(), f.uuid.clone());
            }
            for folder in sync_folders {
                if folder.parent_uuid.as_deref() == Some(folder.uuid.as_str()) {
                    return Err(NexxError::FolderCycle);
                }
                let name = clean_folder_name(&folder.name)?;
                let (fid, existing_created_at) = existing
                    .iter()
                    .find(|(_, f)| f.uuid == folder.uuid)
                    .map(|(fid, f)| (Some(*fid), Some(f.created_at)))
                    .unwrap_or((None, None));
                let created_at = folder.created_at.or(existing_created_at).unwrap_or(now);
                let updated_at = folder.updated_at.unwrap_or(now);
                if let Some(old_name) = existing
                    .iter()
                    .find(|(_, f)| f.uuid == folder.uuid)
                    .map(|(_, f)| f.name.clone())
                {
                    folder_map.remove(&old_name);
                }
                if let Some(index) = synced_folders_to_upsert
                    .iter()
                    .position(|(_, f)| f.uuid == folder.uuid)
                {
                    synced_folders_to_upsert.remove(index);
                }
                folder_map.insert(name.clone(), folder.uuid.clone());
                synced_folders_to_upsert.push((
                    fid,
                    stored::FolderPlaintext {
                        uuid: folder.uuid.clone(),
                        name,
                        favorite: folder.favorite,
                        parent_uuid: folder.parent_uuid.clone(),
                        created_at,
                        updated_at,
                    },
                ));
            }

            if folder_map.is_empty() {
                // A v2 vault must never strand a new import at the root.
                // Create the stable default destination inside this same
                // transaction before inserting any records.
                let personal_uuid = uuid::Uuid::new_v4().to_string();
                folder_map.insert("Personal".to_string(), personal_uuid.clone());
                folders_to_create.push("Personal".to_string());
                if group_by_export_folder {
                    use_export_folders = true;
                    fallback = Some(personal_uuid);
                } else {
                    destination = Some(personal_uuid);
                }
            } else if group_by_export_folder {
                // "Create folders to match the export": names are honoured,
                // `asked` is the home for whatever the export left unfoldered.
                use_export_folders = true;
                fallback = asked;
            } else if merge_requested && asked.is_none() {
                // An unknown destination would strand the whole batch at the
                // root, so keep the export's own grouping instead.
                use_export_folders = true;
            } else {
                // "Merge into one folder" — `asked` may be None, meaning the
                // vault root for a vault with nowhere else to put them.
                destination = asked;
            }

            if use_export_folders {
                for rec in &imported_records {
                    if let Some(name) = rec.folder_name.as_deref() {
                        if !name.is_empty() && !folder_map.contains_key(name) {
                            // De-dupe requested names before creating anything.
                            folder_map
                                .entry(name.to_string())
                                .or_insert_with(|| uuid::Uuid::new_v4().to_string());
                            if !folders_to_create.iter().any(|n| n == name) {
                                folders_to_create.push(name.to_string());
                            }
                        }
                    }
                }
            }
        }

        let mut errors: Vec<String> = Vec::new();
        let mut imported_count: u32 = 0;
        let mut merged_count: u32 = 0;

        let plan_by_index: HashMap<u32, ImportPlanEntry> =
            plan.iter().map(|p| (p.index, p.clone())).collect();
        // Resolve only the UUIDs this batch can touch; scanning the whole v2
        // vault here made each incoming sync page decrypt every local record.
        let mut existing_by_uuid: HashMap<String, (Option<i64>, RecordPlaintext)> = HashMap::new();
        let mut lookup_uuids: HashSet<String> = imported_records
            .iter()
            .filter_map(|record| record.uuid.clone())
            .collect();
        lookup_uuids.extend(
            plan.iter()
                .filter(|entry| entry.action == ImportAction::Merge)
                .filter_map(|entry| entry.merge_uuid.clone()),
        );
        if header_is_v2(&header) {
            for uuid in lookup_uuids {
                match load_record_by_uuid(&conn, &header, &header_bytes, session, &uuid) {
                    Ok(record) => {
                        existing_by_uuid.insert(uuid, (record.rid, record.plaintext));
                    }
                    Err(NexxError::RecordNotFound) => {}
                    Err(error) => return Err(error),
                }
            }
        } else if !lookup_uuids.is_empty() {
            for s in load_all_decrypted(&conn, &header, &header_bytes, &session.dek)? {
                existing_by_uuid
                    .entry(s.plaintext.uuid.clone())
                    .or_insert((s.rid, s.plaintext));
            }
        }

        if header_is_v2(&header) {
            let tx = database::write_tx(&mut conn)?;
            let mut new_manifest_entries = Vec::new();
            let mut merged_manifest_entries = Vec::new();
            let mut new_folder_manifest = Vec::new();
            // Chained merges: one plan can fold several records into the same
            // target (an export carrying both the password and the passkey
            // variant of one account). Each merge must start from the previous
            // merge's output — the pre-import snapshot the second merge would
            // otherwise re-read silently discards the first merge's fields.
            let mut merged_working: HashMap<String, (Option<i64>, RecordPlaintext)> =
                HashMap::new();

            // Apply folders from this sync page in the same transaction as the
            // records and cursor state. This replaces the old separate
            // `upsert_folder` call, which could commit without the page.
            for (existing_fid, folder) in &synced_folders_to_upsert {
                let (fid, envelope) = if let Some(fid) = existing_fid {
                    let envelope =
                        blobs::encrypt_folder(&session.dek, &header_bytes, *fid as u64, folder)?;
                    database::update_folder(&tx, *fid, &envelope)?;
                    (*fid, envelope)
                } else {
                    let fid = database::insert_folder(&tx, &[])?;
                    let envelope =
                        blobs::encrypt_folder(&session.dek, &header_bytes, fid as u64, folder)?;
                    database::update_folder(&tx, fid, &envelope)?;
                    (fid, envelope)
                };
                let hash = blake3::hash(&envelope).to_hex().to_string();
                new_folder_manifest.push(ManifestBlobEntry {
                    id: fid as u64,
                    envelope_hash: hash,
                });
            }

            // Create the missing folders first so records can reference them.
            for name in &folders_to_create {
                let uuid = folder_map.get(name).cloned().unwrap_or_default();
                let folder = stored::FolderPlaintext {
                    uuid: uuid.clone(),
                    name: clean_folder_name(name)?,
                    favorite: false,
                    parent_uuid: None,
                    created_at: now,
                    updated_at: now,
                };
                let fid = database::insert_folder(&tx, &[])?;
                let envelope =
                    blobs::encrypt_folder(&session.dek, &header_bytes, fid as u64, &folder)?;
                database::update_folder(&tx, fid, &envelope)?;
                let hash = blake3::hash(&envelope).to_hex().to_string();
                new_folder_manifest.push(ManifestBlobEntry {
                    id: fid as u64,
                    envelope_hash: hash,
                });
            }

            for (idx, rec) in imported_records.iter().enumerate() {
                let action = plan_by_index
                    .get(&(idx as u32))
                    .map(|p| p.action)
                    .unwrap_or(ImportAction::Insert);
                if action == ImportAction::Skip {
                    continue;
                }
                let uuid = rec
                    .uuid
                    .clone()
                    .unwrap_or_else(|| uuid::Uuid::new_v4().to_string());
                let folder_uuid = if use_export_folders {
                    rec.folder_name
                        .as_deref()
                        .filter(|n| !n.is_empty())
                        .and_then(|n| folder_map.get(n).cloned())
                        .or_else(|| fallback.clone())
                } else {
                    destination.clone()
                };

                let pt = RecordPlaintext {
                    schema_version: stored::RECORD_SCHEMA_VERSION,
                    uuid: uuid.clone(),
                    title: rec.title.clone(),
                    notes: rec.notes.clone(),
                    url: rec.url.clone(),
                    tags: rec.tags.clone(),
                    favorite: rec.favorite,
                    archived: rec.archived,
                    created_at: rec.created_at.unwrap_or(now),
                    updated_at: rec.updated_at.unwrap_or(now),
                    record_type: rec.record_type,
                    login: build_import_login(rec),
                    uris: rec.uris.clone(),
                    secure_note: rec.secure_note.clone(),
                    card: rec.card.clone(),
                    identity: rec.identity.clone(),
                    ssh_key: rec.ssh_key.clone(),
                    wifi: rec.wifi.clone(),
                    database: rec.database.clone(),
                    api_credential: rec.api_credential.clone(),
                    environment: rec.environment.clone(),
                    passkey: rec.passkey.clone(),
                    custom_fields: rec.custom_fields.clone(),
                    security_questions: rec.security_questions.clone(),
                    password_history: rec.password_history.clone(),
                    linked_records: rec.linked_records.clone(),
                    folder_uuid,
                    // Attachment blobs are device-local and are not part of
                    // the sync protocol. Keep this vault's references when a
                    // synced record updates an existing UUID; never import
                    // foreign SQLite attachment IDs from another device.
                    attachments: existing_by_uuid
                        .get(&uuid)
                        .map(|(_, existing)| existing.attachments.clone())
                        .unwrap_or_default(),
                    trashed_at: rec.trashed_at,
                };
                debug_eprintln!(
                    "[import] validate(v2): type={:?} login={} secure_note={} card={} identity={} ssh={} wifi={} db={} api={} schema={}",
                    pt.record_type,
                    pt.login.is_some(),
                    pt.secure_note.is_some(),
                    pt.card.is_some(),
                    pt.identity.is_some(),
                    pt.ssh_key.is_some(),
                    pt.wifi.is_some(),
                    pt.database.is_some(),
                    pt.api_credential.is_some(),
                    pt.schema_version,
                );
                if action == ImportAction::Merge {
                    let Some(target) = plan_by_index
                        .get(&(idx as u32))
                        .and_then(|p| p.merge_uuid.clone())
                    else {
                        errors.push(format!("{} — merge target missing", pt.title));
                        continue;
                    };
                    let Some((rid, existing)) = merged_working
                        .get(&target)
                        .cloned()
                        .or_else(|| existing_by_uuid.get(&target).cloned())
                    else {
                        errors.push(format!("{} — nothing to merge into", pt.title));
                        continue;
                    };
                    let Some(rid) = rid else {
                        errors.push(format!("{} — merge target is not a v2 record", pt.title));
                        continue;
                    };
                    let merged = merge_plaintext(&existing, &pt)?;
                    if let Err(e) = validate_record_payload(&merged) {
                        debug_eprintln!("[import] skipping v2 merge {:?}: {e}", merged.title);
                        errors.push(format!("{} — {e}", merged.title));
                        continue;
                    }
                    let envelope =
                        encrypt_record_v2(&session.dek, &header_bytes, rid as u64, &merged)?;
                    database::update_envelope(&tx, rid, &envelope)?;
                    let ct_hash = blake3::hash(&envelope).to_hex().to_string();
                    merged_manifest_entries.push(ManifestEntryV2 {
                        rid: rid as u64,
                        envelope_hash: ct_hash,
                        attachments: attachment_manifest_entries(&tx, &merged.attachments)?,
                    });
                    merged_working.insert(target, (Some(rid), merged));
                    merged_count += 1;
                    continue;
                }

                if let Some((Some(existing_rid), existing_pt)) = existing_by_uuid.get(&uuid) {
                    let rid = *existing_rid;
                    if authoritative_sync || pt.updated_at >= existing_pt.updated_at {
                        if let Err(e) = validate_record_payload(&pt) {
                            debug_eprintln!(
                                "[import] skipping v2 record update {:?}: {e}",
                                pt.title
                            );
                            errors.push(format!("{} — {e}", pt.title));
                            continue;
                        }
                        let envelope =
                            encrypt_record_v2(&session.dek, &header_bytes, rid as u64, &pt)?;
                        database::update_envelope(&tx, rid, &envelope)?;
                        let ct_hash = blake3::hash(&envelope).to_hex().to_string();
                        merged_manifest_entries.push(ManifestEntryV2 {
                            rid: rid as u64,
                            envelope_hash: ct_hash,
                            attachments: attachment_manifest_entries(&tx, &pt.attachments)?,
                        });
                        existing_by_uuid.insert(uuid.clone(), (Some(rid), pt.clone()));
                        imported_count += 1;
                    } else {
                        imported_count += 1;
                    }
                    continue;
                }

                if let Err(e) = validate_record_payload(&pt) {
                    debug_eprintln!("[import] skipping v2 record {:?}: {e}", pt.title);
                    errors.push(format!("{} — {e}", pt.title));
                    continue;
                }
                imported_count += 1;

                let rid = database::insert_envelope(&tx, &[])?;
                let envelope = encrypt_record_v2(&session.dek, &header_bytes, rid as u64, &pt)?;
                database::update_envelope(&tx, rid, &envelope)?;
                let ct_hash = blake3::hash(&envelope).to_hex().to_string();
                new_manifest_entries.push(ManifestEntryV2 {
                    rid: rid as u64,
                    envelope_hash: ct_hash,
                    attachments: Vec::new(),
                });
                existing_by_uuid.insert(uuid.clone(), (Some(rid), pt.clone()));
            }

            update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
                manifest.entries.extend(new_manifest_entries);
                for e in merged_manifest_entries {
                    manifest.entries.retain(|x| x.rid != e.rid);
                    manifest.entries.push(e);
                }
                for fe in new_folder_manifest {
                    manifest.folders.retain(|f| f.id != fe.id);
                    manifest.folders.push(fe);
                }
            })?;

            if let Some(commit) = commit {
                commit_pull_page_state(&tx, commit)?;
            }
            tx.commit()?;
        } else {
            let tx = database::write_tx(&mut conn)?;
            let mut new_manifest_entries = Vec::new();
            let mut merged_manifest_entries: Vec<ManifestEntry> = Vec::new();
            // v1 identifies rows by uuid, and merging must bump the version of
            // the row it overwrites — so index the current table up front.
            let mut raw_by_uuid: HashMap<String, RawRecord> =
                if plan.iter().any(|p| p.action == ImportAction::Merge)
                    || imported_records.iter().any(|r| r.uuid.is_some())
                {
                    database::load_all_records(&tx)?
                        .into_iter()
                        .map(|r| (r.uuid.clone(), r))
                        .collect()
                } else {
                    HashMap::new()
                };
            // Chained merges — the v1 twin of merged_working's rule: several
            // plan entries may target one row, and each merge continues from
            // the previous merge's version and plaintext, not the snapshot.
            let mut merged_working: HashMap<String, (u32, RecordPlaintext)> = HashMap::new();
            for (idx, rec) in imported_records.iter().enumerate() {
                let action = plan_by_index
                    .get(&(idx as u32))
                    .map(|p| p.action)
                    .unwrap_or(ImportAction::Insert);
                if action == ImportAction::Skip {
                    continue;
                }
                let uuid = rec
                    .uuid
                    .clone()
                    .unwrap_or_else(|| uuid::Uuid::new_v4().to_string());
                let pt = RecordPlaintext {
                    schema_version: stored::RECORD_SCHEMA_VERSION,
                    uuid: uuid.clone(),
                    title: rec.title.clone(),
                    notes: rec.notes.clone(),
                    url: rec.url.clone(),
                    tags: rec.tags.clone(),
                    favorite: rec.favorite,
                    archived: rec.archived,
                    created_at: rec.created_at.unwrap_or(now),
                    updated_at: rec.updated_at.unwrap_or(now),
                    record_type: rec.record_type,
                    login: build_import_login(rec),
                    uris: rec.uris.clone(),
                    secure_note: rec.secure_note.clone(),
                    card: rec.card.clone(),
                    identity: rec.identity.clone(),
                    ssh_key: rec.ssh_key.clone(),
                    wifi: rec.wifi.clone(),
                    database: rec.database.clone(),
                    api_credential: rec.api_credential.clone(),
                    environment: rec.environment.clone(),
                    passkey: rec.passkey.clone(),
                    custom_fields: rec.custom_fields.clone(),
                    security_questions: rec.security_questions.clone(),
                    password_history: rec.password_history.clone(),
                    linked_records: rec.linked_records.clone(),
                    // v1 has no folders; the folder name (if any) is dropped.
                    folder_uuid: None,
                    attachments: existing_by_uuid
                        .get(&uuid)
                        .map(|(_, existing)| existing.attachments.clone())
                        .unwrap_or_default(),
                    trashed_at: rec.trashed_at,
                };
                debug_eprintln!(
                    "[import] validate(v1): type={:?} login={} secure_note={} card={} identity={} ssh={} wifi={} db={} api={} schema={}",
                    pt.record_type,
                    pt.login.is_some(),
                    pt.secure_note.is_some(),
                    pt.card.is_some(),
                    pt.identity.is_some(),
                    pt.ssh_key.is_some(),
                    pt.wifi.is_some(),
                    pt.database.is_some(),
                    pt.api_credential.is_some(),
                    pt.schema_version,
                );
                if action == ImportAction::Merge {
                    let Some(target) = plan_by_index
                        .get(&(idx as u32))
                        .and_then(|p| p.merge_uuid.clone())
                    else {
                        errors.push(format!("{} — merge target missing", pt.title));
                        continue;
                    };
                    let Some((prev_version, existing)) =
                        merged_working.get(&target).cloned().or_else(|| {
                            let version = raw_by_uuid.get(&target)?.record_version as u32;
                            let (_, plaintext) = existing_by_uuid.get(&target).cloned()?;
                            Some((version, plaintext))
                        })
                    else {
                        if existing_by_uuid.contains_key(&target) {
                            errors.push(format!("{} — merge target not found in vault", pt.title));
                        } else {
                            errors.push(format!("{} — nothing to merge into", pt.title));
                        }
                        continue;
                    };
                    let merged = merge_plaintext(&existing, &pt)?;
                    if let Err(e) = validate_record_payload(&merged) {
                        debug_eprintln!("[import] skipping v1 merge {:?}: {e}", merged.title);
                        errors.push(format!("{} — {e}", merged.title));
                        continue;
                    }
                    let record_version = prev_version.saturating_add(1);
                    let (nonce, ciphertext, ct_hash) =
                        encrypt_record(&session.dek, &header_bytes, &merged, record_version)?;
                    let raw = RawRecord {
                        uuid: target.clone(),
                        nonce: nonce.to_vec(),
                        ciphertext,
                        record_version: record_version as i64,
                        updated_at: now,
                    };
                    database::upsert_record(&tx, &raw)?;
                    merged_manifest_entries.push(ManifestEntry {
                        uuid: target.clone(),
                        record_version,
                        ciphertext_hash: ct_hash.to_hex().to_string(),
                    });
                    merged_working.insert(target, (record_version, merged));
                    merged_count += 1;
                    continue;
                }

                if let Some(existing_raw) = raw_by_uuid.get(&uuid) {
                    if let Err(e) = validate_record_payload(&pt) {
                        debug_eprintln!("[import] skipping v1 record update {:?}: {e}", pt.title);
                        errors.push(format!("{} — {e}", pt.title));
                        continue;
                    }
                    let record_version = (existing_raw.record_version as u32).saturating_add(1);
                    let (nonce, ciphertext, ct_hash) =
                        encrypt_record(&session.dek, &header_bytes, &pt, record_version)?;
                    let raw = RawRecord {
                        uuid: uuid.clone(),
                        nonce: nonce.to_vec(),
                        ciphertext: ciphertext.clone(),
                        record_version: record_version as i64,
                        updated_at: now,
                    };
                    database::upsert_record(&tx, &raw)?;
                    merged_manifest_entries.push(ManifestEntry {
                        uuid: uuid.clone(),
                        record_version,
                        ciphertext_hash: ct_hash.to_hex().to_string(),
                    });
                    raw_by_uuid.insert(uuid.clone(), raw);
                    imported_count += 1;
                    continue;
                }

                if let Err(e) = validate_record_payload(&pt) {
                    debug_eprintln!("[import] skipping v1 record {:?}: {e}", pt.title);
                    errors.push(format!("{} — {e}", pt.title));
                    continue;
                }
                imported_count += 1;
                let record_version: u32 = 1;
                let (nonce, ciphertext, ct_hash) =
                    encrypt_record(&session.dek, &header_bytes, &pt, record_version)?;

                let raw = RawRecord {
                    uuid: uuid.clone(),
                    nonce: nonce.to_vec(),
                    ciphertext: ciphertext.clone(),
                    record_version: record_version as i64,
                    updated_at: now,
                };
                database::upsert_record(&tx, &raw)?;
                new_manifest_entries.push(ManifestEntry {
                    uuid: uuid.clone(),
                    record_version,
                    ciphertext_hash: ct_hash.to_hex().to_string(),
                });
                raw_by_uuid.insert(uuid.clone(), raw);
            }

            update_manifest_after_write(&tx, &session.dek, &header_bytes, |manifest| {
                manifest.entries.extend(new_manifest_entries);
                for e in merged_manifest_entries {
                    manifest.entries.retain(|x| x.uuid != e.uuid);
                    manifest.entries.push(e);
                }
            })?;

            if let Some(commit) = commit {
                commit_pull_page_state(&tx, commit)?;
            }
            tx.commit()?;
        }

        let skipped_count = total_found - imported_count - merged_count;
        debug_eprintln!(
            "[import] done: imported={imported_count} merged={merged_count}              skipped={skipped_count} errors={}",
            errors.len()
        );
        session.invalidate_cache();
        Ok(ImportResult {
            total_found,
            imported_count,
            merged_count,
            skipped_count,
            errors,
        })
    })
}
