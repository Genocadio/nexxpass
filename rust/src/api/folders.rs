//! Folders.

use super::convert::folder_from_plaintext;
use super::internal::{load_all_decrypted, now_unix, update_manifest_v2_after_write};
use super::organization::{load_folders_decrypted, require_v2, rewrite_record_v2};
use super::sync_local::{record_local_delete, record_local_write};
use super::types::Folder;
use crate::database::{self};
use crate::errors::NexxError;
use crate::vault::blobs::{self};
use crate::vault::header::VaultHeader;
use crate::vault::manifest::ManifestBlobEntry;
use crate::vault::records as stored;
use crate::vault::state::{self};

/// Trim and cap a folder name; an empty name is rejected (a nameless folder
/// is never what the user meant).
pub(crate) fn clean_folder_name(raw: &str) -> Result<String, NexxError> {
    let name: String = raw
        .trim()
        .chars()
        .filter(|c| !c.is_control())
        .take(120)
        .collect();
    if name.is_empty() {
        return Err(NexxError::StorageError(
            "Folder name cannot be empty".into(),
        ));
    }
    Ok(name)
}

/// List every folder, flat. The caller rebuilds the tree from `parent_uuid`.
pub fn list_folders() -> Result<Vec<Folder>, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;
        let folders = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
        Ok(folders
            .into_iter()
            .map(|(_, f)| folder_from_plaintext(&f))
            .collect())
    })
}

/// Create a folder, optionally nested under `parent_uuid`. Returns its UUID.
///
/// The change is recorded for upload ([`record_local_write`]).
pub fn add_folder(name: String, parent_uuid: Option<String>) -> Result<String, NexxError> {
    let uuid = add_folder_unrecorded(name, parent_uuid)?;
    record_local_write(&uuid);
    Ok(uuid)
}

/// [`add_folder`] without recording the change for sync.
fn add_folder_unrecorded(name: String, parent_uuid: Option<String>) -> Result<String, NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;

        let folders = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
        if let Some(parent) = parent_uuid.as_deref() {
            if !folders.iter().any(|(_, f)| f.uuid == parent) {
                return Err(NexxError::FolderNotFound);
            }
        }

        let clean_name = clean_folder_name(&name)?;
        let normalized_name = clean_name.to_lowercase();
        if let Some((_, existing)) = folders.iter().find(|(_, f)| {
            f.parent_uuid == parent_uuid && f.name.trim().to_lowercase() == normalized_name
        }) {
            return Ok(existing.uuid.clone());
        }

        let now = now_unix();
        let uuid = uuid::Uuid::new_v4().to_string();
        let folder = stored::FolderPlaintext {
            uuid: uuid.clone(),
            name: clean_name,
            favorite: false,
            parent_uuid,
            created_at: now,
            updated_at: now,
        };

        let tx = database::write_tx(&mut conn)?;
        let fid = database::insert_folder(&tx, &[])?;
        let envelope = blobs::encrypt_folder(&session.dek, &header_bytes, fid as u64, &folder)?;
        database::update_folder(&tx, fid, &envelope)?;
        let hash = blake3::hash(&envelope).to_hex().to_string();
        update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
            manifest.folders.retain(|f| f.id != fid as u64);
            manifest.folders.push(ManifestBlobEntry {
                id: fid as u64,
                envelope_hash: hash.clone(),
            });
        })?;
        tx.commit()?;
        Ok(uuid)
    })
}

/// Rename and/or move a folder.
///
/// Moving a folder inside one of its own descendants is rejected
/// ([`NexxError::FolderCycle`]) so the tree can never become a cycle.
///
/// The change is recorded for upload ([`record_local_write`]).
pub fn update_folder(
    uuid: String,
    name: String,
    parent_uuid: Option<String>,
) -> Result<(), NexxError> {
    update_folder_unrecorded(uuid.clone(), name, parent_uuid)?;
    record_local_write(&uuid);
    Ok(())
}

/// [`update_folder`] without recording the change for sync.
fn update_folder_unrecorded(
    uuid: String,
    name: String,
    parent_uuid: Option<String>,
) -> Result<(), NexxError> {
    update_folder_inner(uuid, name, parent_uuid)
}

/// Create or update a folder with a specific UUID (used for cross-device sync).
pub fn upsert_folder(
    uuid: String,
    name: String,
    parent_uuid: Option<String>,
    favorite: bool,
) -> Result<(), NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;

        let folders = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
        if let Some(parent) = parent_uuid.as_deref() {
            if parent == uuid {
                return Err(NexxError::FolderCycle);
            }
        }

        let now = now_unix();
        let existing = folders.iter().find(|(_, f)| f.uuid == uuid);

        let tx = database::write_tx(&mut conn)?;
        if let Some((fid, prev)) = existing {
            let mut updated = prev.clone();
            updated.name = clean_folder_name(&name)?;
            updated.parent_uuid = parent_uuid;
            updated.favorite = favorite;
            updated.updated_at = now;
            let envelope =
                blobs::encrypt_folder(&session.dek, &header_bytes, *fid as u64, &updated)?;
            database::update_folder(&tx, *fid, &envelope)?;
            let hash = blake3::hash(&envelope).to_hex().to_string();
            update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
                manifest.folders.retain(|f| f.id != *fid as u64);
                manifest.folders.push(ManifestBlobEntry {
                    id: *fid as u64,
                    envelope_hash: hash.clone(),
                });
            })?;
        } else {
            let folder = stored::FolderPlaintext {
                uuid: uuid.clone(),
                name: clean_folder_name(&name)?,
                favorite,
                parent_uuid,
                created_at: now,
                updated_at: now,
            };
            let fid = database::insert_folder(&tx, &[])?;
            let envelope = blobs::encrypt_folder(&session.dek, &header_bytes, fid as u64, &folder)?;
            database::update_folder(&tx, fid, &envelope)?;
            let hash = blake3::hash(&envelope).to_hex().to_string();
            update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
                manifest.folders.retain(|f| f.id != fid as u64);
                manifest.folders.push(ManifestBlobEntry {
                    id: fid as u64,
                    envelope_hash: hash.clone(),
                });
            })?;
        }
        tx.commit()?;
        Ok(())
    })
}

/// Set whether a folder is the default, without changing its name or
/// position in the folder tree.
///
/// The star marks the *default* folder — where new records and autofill
/// saves land when nothing else says otherwise — so at most one folder
/// carries it: setting it clears the star from every other folder in the
/// same transaction. The invariant holds no matter which surface calls
/// this, and `defaultFolderUuid` never has to break a tie.
///
/// The change is recorded for upload ([`record_local_write`]).
pub fn set_folder_favorite(uuid: String, favorite: bool) -> Result<(), NexxError> {
    set_folder_favorite_unrecorded(uuid.clone(), favorite)?;
    record_local_write(&uuid);
    Ok(())
}

/// [`set_folder_favorite`] without recording the change for sync.
fn set_folder_favorite_unrecorded(uuid: String, favorite: bool) -> Result<(), NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;
        let folders = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
        let (target_fid, target) = folders
            .iter()
            .find(|(_, f)| f.uuid == uuid)
            .map(|(id, f)| (*id, f.clone()))
            .ok_or(NexxError::FolderNotFound)?;

        let now = now_unix();
        let tx = database::write_tx(&mut conn)?;

        // Starring one folder retires the rest; unstarring only touches the
        // one that had it.
        if favorite {
            for (fid, f) in &folders {
                if f.uuid == uuid || !f.favorite {
                    continue;
                }
                let mut cleared = f.clone();
                cleared.favorite = false;
                cleared.updated_at = now;
                let envelope =
                    blobs::encrypt_folder(&session.dek, &header_bytes, *fid as u64, &cleared)?;
                database::update_folder(&tx, *fid, &envelope)?;
                let hash = blake3::hash(&envelope).to_hex().to_string();
                update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
                    manifest.folders.retain(|entry| entry.id != *fid as u64);
                    manifest.folders.push(ManifestBlobEntry {
                        id: *fid as u64,
                        envelope_hash: hash.clone(),
                    });
                })?;
            }
        }

        let mut folder = target;
        folder.favorite = favorite;
        folder.updated_at = now;
        let envelope =
            blobs::encrypt_folder(&session.dek, &header_bytes, target_fid as u64, &folder)?;
        database::update_folder(&tx, target_fid, &envelope)?;
        let hash = blake3::hash(&envelope).to_hex().to_string();
        update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
            manifest
                .folders
                .retain(|entry| entry.id != target_fid as u64);
            manifest.folders.push(ManifestBlobEntry {
                id: target_fid as u64,
                envelope_hash: hash.clone(),
            });
        })?;

        tx.commit()?;
        Ok(())
    })
}

fn update_folder_inner(
    uuid: String,
    name: String,
    parent_uuid: Option<String>,
) -> Result<(), NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;

        let folders = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
        let (fid, existing) = folders
            .iter()
            .find(|(_, f)| f.uuid == uuid)
            .map(|(id, f)| (*id, f.clone()))
            .ok_or(NexxError::FolderNotFound)?;

        if let Some(parent) = parent_uuid.as_deref() {
            if parent == uuid {
                return Err(NexxError::FolderCycle);
            }
            let mut cursor = Some(parent.to_string());
            while let Some(current) = cursor {
                if current == uuid {
                    return Err(NexxError::FolderCycle);
                }
                cursor = folders
                    .iter()
                    .find(|(_, f)| f.uuid == current)
                    .and_then(|(_, f)| f.parent_uuid.clone());
            }
        }

        let mut folder = existing;
        folder.name = clean_folder_name(&name)?;
        folder.parent_uuid = parent_uuid;
        folder.updated_at = now_unix();

        let tx = database::write_tx(&mut conn)?;
        let envelope = blobs::encrypt_folder(&session.dek, &header_bytes, fid as u64, &folder)?;
        database::update_folder(&tx, fid, &envelope)?;
        let hash = blake3::hash(&envelope).to_hex().to_string();
        update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
            manifest.folders.retain(|f| f.id != fid as u64);
            manifest.folders.push(ManifestBlobEntry {
                id: fid as u64,
                envelope_hash: hash.clone(),
            });
        })?;
        tx.commit()?;
        Ok(())
    })
}

/// Delete a folder and everything filed under it.
///
/// Every record in the folder *or any of its subfolders* is moved to the
/// trash — recoverable, never silently destroyed, and never left pointing
/// at a folder that no longer exists. The subfolders are removed with their
/// parent. The UI warns about the contents before calling this.
///
/// The last folder may be deleted too: a vault with no folders at all is a
/// valid state, and the UI offers "Add folder" until one exists again.
///
/// The deletion is recorded for upload ([`record_local_delete`]).
pub fn delete_folder(uuid: String) -> Result<(), NexxError> {
    delete_folder_unrecorded(uuid.clone())?;
    record_local_delete(&uuid);
    Ok(())
}

/// [`delete_folder`] without recording the deletion for sync.
fn delete_folder_unrecorded(uuid: String) -> Result<(), NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        require_v2(&header)?;

        let folders = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
        if !folders.iter().any(|(_, f)| f.uuid == uuid) {
            return Err(NexxError::FolderNotFound);
        }

        // The folder plus every descendant: records anywhere in this subtree
        // are trashed, and every folder row in it is removed.
        let mut subtree: Vec<String> = vec![uuid.clone()];
        let mut i = 0;
        while i < subtree.len() {
            let parent_id = subtree[i].clone();
            for (_, f) in &folders {
                if f.parent_uuid.as_deref() == Some(parent_id.as_str())
                    && !subtree.contains(&f.uuid)
                {
                    subtree.push(f.uuid.clone());
                }
            }
            i += 1;
        }

        let stored_records = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
        let now = now_unix();
        let tx = database::write_tx(&mut conn)?;

        for s in stored_records {
            let in_subtree = s
                .plaintext
                .folder_uuid
                .as_deref()
                .is_some_and(|f| subtree.iter().any(|u| u == f));
            if !in_subtree {
                continue;
            }
            let Some(rid) = s.rid else { continue };
            let mut pt = s.plaintext.clone();
            // The folder is going away: file the record at "no folder" while
            // it waits in the trash. Restore re-files it into a live folder.
            pt.folder_uuid = None;
            if pt.trashed_at.is_none() {
                pt.trashed_at = Some(now);
            }
            rewrite_record_v2(&tx, &session.dek, &header_bytes, rid, &pt)?;
        }

        for (fid, f) in &folders {
            if !subtree.contains(&f.uuid) {
                continue;
            }
            database::delete_folder_row(&tx, *fid)?;
            update_manifest_v2_after_write(&tx, &session.dek, &header_bytes, |manifest| {
                manifest.folders.retain(|entry| entry.id != *fid as u64);
            })?;
        }

        tx.commit()?;
        session.invalidate_projection_cache();
        Ok(())
    })
}
