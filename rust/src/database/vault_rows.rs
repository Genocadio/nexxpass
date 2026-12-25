//! Vault header, records (v1 and v2), folders, attachments and manifests.

use super::*;

pub fn save_header(conn: &Connection, header_bytes: &[u8]) -> Result<(), NexxError> {
    conn.execute(
        "INSERT OR REPLACE INTO vault_meta (id, header) VALUES (1, ?1)",
        params![header_bytes],
    )?;
    Ok(())
}

pub fn load_header(conn: &Connection) -> Result<Vec<u8>, NexxError> {
    let bytes: Vec<u8> = conn
        .query_row("SELECT header FROM vault_meta WHERE id = 1", [], |row| {
            row.get(0)
        })
        .map_err(|_| NexxError::VaultNotFound)?;
    Ok(bytes)
}

// ── records (v1) ─────────────────────────────────────────────────────────────

pub fn upsert_record(conn: &Connection, rec: &RawRecord) -> Result<(), NexxError> {
    conn.execute(
        "INSERT OR REPLACE INTO records
            (uuid, nonce, ciphertext, record_version, updated_at)
         VALUES (?1, ?2, ?3, ?4, ?5)",
        params![
            rec.uuid,
            rec.nonce,
            rec.ciphertext,
            rec.record_version,
            rec.updated_at,
        ],
    )?;
    Ok(())
}

pub fn load_all_records(conn: &Connection) -> Result<Vec<RawRecord>, NexxError> {
    let mut stmt =
        conn.prepare("SELECT uuid, nonce, ciphertext, record_version, updated_at FROM records")?;
    let rows = stmt
        .query_map([], |row| {
            Ok(RawRecord {
                uuid: row.get(0)?,
                nonce: row.get(1)?,
                ciphertext: row.get(2)?,
                record_version: row.get(3)?,
                updated_at: row.get(4)?,
            })
        })?
        .collect::<Result<Vec<_>, _>>()?;
    Ok(rows)
}

pub fn delete_record_row(conn: &Connection, uuid: &str) -> Result<(), NexxError> {
    let affected = conn.execute("DELETE FROM records WHERE uuid = ?1", params![uuid])?;
    if affected == 0 {
        return Err(NexxError::RecordNotFound);
    }
    Ok(())
}

// ── records (v2) ─────────────────────────────────────────────────────────────

/// Insert an empty placeholder envelope, returning the new stable `rid`.
/// The caller then encrypts with that `rid` and calls [`update_envelope`].
pub fn insert_envelope(conn: &Connection, envelope: &[u8]) -> Result<i64, NexxError> {
    conn.execute(
        "INSERT INTO records (envelope) VALUES (?1)",
        params![envelope],
    )?;
    Ok(conn.last_insert_rowid())
}

pub fn update_envelope(conn: &Connection, rid: i64, envelope: &[u8]) -> Result<(), NexxError> {
    let affected = conn.execute(
        "UPDATE records SET envelope = ?1 WHERE rid = ?2",
        params![envelope, rid],
    )?;
    if affected == 0 {
        return Err(NexxError::RecordNotFound);
    }
    Ok(())
}

pub fn delete_envelope(conn: &Connection, rid: i64) -> Result<(), NexxError> {
    let affected = conn.execute("DELETE FROM records WHERE rid = ?1", params![rid])?;
    if affected == 0 {
        return Err(NexxError::RecordNotFound);
    }
    Ok(())
}

pub fn load_all_envelopes(conn: &Connection) -> Result<Vec<RawEnvelopeRecord>, NexxError> {
    let mut stmt = conn.prepare("SELECT rid, envelope FROM records")?;
    let rows = stmt
        .query_map([], |row| {
            Ok(RawEnvelopeRecord {
                rid: row.get(0)?,
                envelope: row.get(1)?,
            })
        })?
        .collect::<Result<Vec<_>, _>>()?;
    Ok(rows)
}

pub fn load_envelope(conn: &Connection, rid: i64) -> Result<RawEnvelopeRecord, NexxError> {
    conn.query_row(
        "SELECT rid, envelope FROM records WHERE rid = ?1",
        params![rid],
        |row| {
            Ok(RawEnvelopeRecord {
                rid: row.get(0)?,
                envelope: row.get(1)?,
            })
        },
    )
    .map_err(|_| NexxError::RecordNotFound)
}

// ── folders (v2) ─────────────────────────────────────────────────────────────

/// Insert an empty placeholder folder envelope, returning the new stable `fid`.
pub fn insert_folder(conn: &Connection, envelope: &[u8]) -> Result<i64, NexxError> {
    conn.execute(
        "INSERT INTO folders (envelope) VALUES (?1)",
        params![envelope],
    )?;
    Ok(conn.last_insert_rowid())
}

pub fn update_folder(conn: &Connection, fid: i64, envelope: &[u8]) -> Result<(), NexxError> {
    let affected = conn.execute(
        "UPDATE folders SET envelope = ?1 WHERE fid = ?2",
        params![envelope, fid],
    )?;
    if affected == 0 {
        return Err(NexxError::FolderNotFound);
    }
    Ok(())
}

pub fn delete_folder_row(conn: &Connection, fid: i64) -> Result<(), NexxError> {
    let affected = conn.execute("DELETE FROM folders WHERE fid = ?1", params![fid])?;
    if affected == 0 {
        return Err(NexxError::FolderNotFound);
    }
    Ok(())
}

pub fn load_all_folders(conn: &Connection) -> Result<Vec<RawFolderRecord>, NexxError> {
    let mut stmt = conn.prepare("SELECT fid, envelope FROM folders")?;
    let rows = stmt
        .query_map([], |row| {
            Ok(RawFolderRecord {
                fid: row.get(0)?,
                envelope: row.get(1)?,
            })
        })?
        .collect::<Result<Vec<_>, _>>()?;
    Ok(rows)
}

// ── attachments (v2) ─────────────────────────────────────────────────────────

/// Insert an empty placeholder attachment envelope, returning the new `aid`.
pub fn insert_attachment(conn: &Connection, envelope: &[u8]) -> Result<i64, NexxError> {
    conn.execute(
        "INSERT INTO attachments (envelope) VALUES (?1)",
        params![envelope],
    )?;
    Ok(conn.last_insert_rowid())
}

pub fn update_attachment(conn: &Connection, aid: i64, envelope: &[u8]) -> Result<(), NexxError> {
    let affected = conn.execute(
        "UPDATE attachments SET envelope = ?1 WHERE aid = ?2",
        params![envelope, aid],
    )?;
    if affected == 0 {
        return Err(NexxError::AttachmentNotFound);
    }
    Ok(())
}

pub fn delete_attachment_row(conn: &Connection, aid: i64) -> Result<(), NexxError> {
    conn.execute("DELETE FROM attachments WHERE aid = ?1", params![aid])?;
    Ok(())
}

pub fn load_all_attachments(conn: &Connection) -> Result<Vec<RawAttachmentRecord>, NexxError> {
    let mut stmt = conn.prepare("SELECT aid, envelope FROM attachments")?;
    let rows = stmt
        .query_map([], |row| {
            Ok(RawAttachmentRecord {
                aid: row.get(0)?,
                envelope: row.get(1)?,
            })
        })?
        .collect::<Result<Vec<_>, _>>()?;
    Ok(rows)
}

/// Stream attachment rows one at a time and compute `(aid, blake3_hex)` without
/// holding every attachment blob in memory simultaneously.
pub fn load_attachment_hashes(
    conn: &Connection,
) -> Result<std::collections::HashMap<u64, String>, NexxError> {
    let mut stmt = conn.prepare("SELECT aid, envelope FROM attachments")?;
    let mut rows = stmt.query([])?;
    let mut hashes = std::collections::HashMap::new();
    while let Some(row) = rows.next()? {
        let aid: i64 = row.get(0)?;
        let envelope: Vec<u8> = row.get(1)?;
        let hash = blake3::hash(&envelope).to_hex().to_string();
        hashes.insert(aid as u64, hash);
    }
    Ok(hashes)
}

/// Load the envelope of one attachment, or `None` when the row is gone.
pub fn load_attachment(conn: &Connection, aid: i64) -> Result<Option<Vec<u8>>, NexxError> {
    let mut stmt = conn.prepare("SELECT envelope FROM attachments WHERE aid = ?1")?;
    let mut rows = stmt.query(params![aid])?;
    if let Some(row) = rows.next()? {
        Ok(Some(row.get(0)?))
    } else {
        Ok(None)
    }
}

// ── manifest (v1) ────────────────────────────────────────────────────────────

pub fn save_manifest(
    conn: &Connection,
    manifest_version: i64,
    nonce: &[u8],
    ciphertext: &[u8],
) -> Result<(), NexxError> {
    conn.execute(
        "INSERT OR REPLACE INTO manifest
            (id, manifest_version, nonce, ciphertext)
         VALUES (1, ?1, ?2, ?3)",
        params![manifest_version, nonce, ciphertext],
    )?;
    Ok(())
}

pub fn load_manifest(conn: &Connection) -> Result<(i64, Vec<u8>, Vec<u8>), NexxError> {
    conn.query_row(
        "SELECT manifest_version, nonce, ciphertext FROM manifest WHERE id = 1",
        [],
        |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
    )
    .map_err(|_| NexxError::VaultIntegrityError {
        kind: crate::errors::IntegrityFailureKind::MissingRecord,
    })
}

// ── manifest (v2) ────────────────────────────────────────────────────────────

pub fn save_manifest_v2(
    conn: &Connection,
    nonce: &[u8],
    ciphertext: &[u8],
) -> Result<(), NexxError> {
    conn.execute(
        "INSERT OR REPLACE INTO manifest (id, nonce, ciphertext) VALUES (1, ?1, ?2)",
        params![nonce, ciphertext],
    )?;
    Ok(())
}

pub fn load_manifest_v2(conn: &Connection) -> Result<(Vec<u8>, Vec<u8>), NexxError> {
    conn.query_row(
        "SELECT nonce, ciphertext FROM manifest WHERE id = 1",
        [],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )
    .map_err(|_| NexxError::VaultIntegrityError {
        kind: crate::errors::IntegrityFailureKind::MissingRecord,
    })
}
