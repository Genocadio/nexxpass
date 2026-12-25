//! Sync outbox, quarantine, merge bases and per-item versions.

use super::*;

pub fn sync_outbox_save(conn: &Connection, mutation: &SyncMutationRow) -> Result<(), NexxError> {
    conn.execute(
        "INSERT INTO sync_outbox (operation_id, op, item_id, base_version, key_version, blob, created_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
         ON CONFLICT(item_id) DO UPDATE SET
            operation_id = excluded.operation_id,
            op = excluded.op,
            base_version = excluded.base_version,
            key_version = excluded.key_version,
            blob = excluded.blob,
            created_at = excluded.created_at",
        params![
            mutation.operation_id,
            mutation.op,
            mutation.item_id,
            mutation.base_version,
            mutation.key_version,
            mutation.blob,
            mutation.created_at,
        ],
    )?;
    Ok(())
}

pub fn sync_outbox_save_batch(
    conn: &mut Connection,
    mutations: &[SyncMutationRow],
) -> Result<(), NexxError> {
    let tx = conn.transaction()?;
    for mutation in mutations {
        sync_outbox_save(&tx, mutation)?;
    }
    tx.commit()?;
    Ok(())
}

pub fn sync_outbox_get_all(conn: &Connection) -> Result<Vec<SyncMutationRow>, NexxError> {
    let mut stmt = conn.prepare(
        "SELECT operation_id, op, item_id, base_version, key_version, blob, created_at
         FROM sync_outbox ORDER BY created_at ASC",
    )?;
    let rows = stmt.query_map([], |row| {
        Ok(SyncMutationRow {
            operation_id: row.get(0)?,
            op: row.get(1)?,
            item_id: row.get(2)?,
            base_version: row.get(3)?,
            key_version: row.get(4)?,
            blob: row.get(5)?,
            created_at: row.get(6)?,
        })
    })?;
    let mut result = Vec::new();
    for r in rows {
        result.push(r?);
    }
    Ok(result)
}

pub fn sync_outbox_acknowledge(
    conn: &Connection,
    operation_ids: &[String],
) -> Result<(), NexxError> {
    for op_id in operation_ids {
        conn.execute(
            "DELETE FROM sync_outbox WHERE operation_id = ?1",
            params![op_id],
        )?;
    }
    Ok(())
}

pub fn sync_outbox_clear(conn: &Connection) -> Result<(), NexxError> {
    conn.execute("DELETE FROM sync_outbox", [])?;
    conn.execute("DELETE FROM sync_base", [])?;
    Ok(())
}

/// The pending outbox row for one item, if any.
pub fn sync_outbox_get_for_item(
    conn: &Connection,
    item_id: &str,
) -> Result<Option<SyncMutationRow>, NexxError> {
    let mut stmt = conn.prepare(
        "SELECT operation_id, op, item_id, base_version, key_version, blob, created_at
         FROM sync_outbox WHERE item_id = ?1",
    )?;
    let mut rows = stmt.query(params![item_id])?;
    if let Some(row) = rows.next()? {
        Ok(Some(SyncMutationRow {
            operation_id: row.get(0)?,
            op: row.get(1)?,
            item_id: row.get(2)?,
            base_version: row.get(3)?,
            key_version: row.get(4)?,
            blob: row.get(5)?,
            created_at: row.get(6)?,
        }))
    } else {
        Ok(None)
    }
}

/// Item ids of the outbox rows with these operation ids (rows that exist).
pub fn sync_outbox_item_ids_for_operations(
    conn: &Connection,
    operation_ids: &[String],
) -> Result<Vec<String>, NexxError> {
    let mut out = Vec::new();
    let mut stmt = conn.prepare("SELECT item_id FROM sync_outbox WHERE operation_id = ?1")?;
    for op_id in operation_ids {
        let mut rows = stmt.query(params![op_id])?;
        if let Some(row) = rows.next()? {
            out.push(row.get(0)?);
        }
    }
    Ok(out)
}

// ── Sync quarantine ───────────────────────────────────────────────────────

pub fn sync_quarantine_add(
    conn: &Connection,
    item_id: &str,
    version: i64,
    key_version: i64,
    blob: &str,
    reason: &str,
    now: i64,
) -> Result<(), NexxError> {
    conn.execute(
        "INSERT OR REPLACE INTO sync_quarantine
            (item_id, version, key_version, blob, reason, quarantined_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        params![item_id, version, key_version, blob, reason, now],
    )?;
    Ok(())
}

pub fn sync_quarantine_count(conn: &Connection) -> Result<i64, NexxError> {
    Ok(conn.query_row("SELECT COUNT(*) FROM sync_quarantine", [], |r| r.get(0))?)
}

/// A newer readable version of an item supersedes every quarantined one.
pub fn sync_quarantine_remove_item(conn: &Connection, item_id: &str) -> Result<(), NexxError> {
    conn.execute(
        "DELETE FROM sync_quarantine WHERE item_id = ?1",
        params![item_id],
    )?;
    Ok(())
}

// ── Sync merge base ───────────────────────────────────────────────────────

pub fn sync_base_exists(conn: &Connection, item_id: &str) -> Result<bool, NexxError> {
    let n: i64 = conn.query_row(
        "SELECT COUNT(*) FROM sync_base WHERE item_id = ?1",
        params![item_id],
        |r| r.get(0),
    )?;
    Ok(n > 0)
}

/// A sealed merge base: `(nonce, ciphertext)`.
pub type SealedSyncBase = (Vec<u8>, Vec<u8>);

pub fn sync_base_load(
    conn: &Connection,
    item_id: &str,
) -> Result<Option<SealedSyncBase>, NexxError> {
    let mut stmt = conn.prepare("SELECT nonce, ciphertext FROM sync_base WHERE item_id = ?1")?;
    let mut rows = stmt.query(params![item_id])?;
    if let Some(row) = rows.next()? {
        Ok(Some((row.get(0)?, row.get(1)?)))
    } else {
        Ok(None)
    }
}

pub fn sync_base_save(
    conn: &Connection,
    item_id: &str,
    nonce: &[u8],
    ciphertext: &[u8],
) -> Result<(), NexxError> {
    conn.execute(
        "INSERT OR REPLACE INTO sync_base (item_id, nonce, ciphertext) VALUES (?1, ?2, ?3)",
        params![item_id, nonce, ciphertext],
    )?;
    Ok(())
}

pub fn sync_base_remove(conn: &Connection, item_id: &str) -> Result<(), NexxError> {
    conn.execute("DELETE FROM sync_base WHERE item_id = ?1", params![item_id])?;
    Ok(())
}

pub fn sync_version_get(conn: &Connection, item_id: &str) -> Result<i64, NexxError> {
    let mut stmt = conn.prepare("SELECT version FROM sync_version_store WHERE item_id = ?1")?;
    let mut rows = stmt.query(params![item_id])?;
    if let Some(row) = rows.next()? {
        Ok(row.get(0)?)
    } else {
        Ok(0)
    }
}

pub fn sync_version_set(
    conn: &Connection,
    item_id: &str,
    version: i64,
    updated_at: i64,
) -> Result<(), NexxError> {
    conn.execute(
        "INSERT INTO sync_version_store (item_id, version, updated_at)
         VALUES (?1, ?2, ?3)
         ON CONFLICT(item_id) DO UPDATE SET
            version = excluded.version,
            updated_at = excluded.updated_at",
        params![item_id, version, updated_at],
    )?;
    Ok(())
}

pub fn sync_version_remove(conn: &Connection, item_id: &str) -> Result<(), NexxError> {
    conn.execute(
        "DELETE FROM sync_version_store WHERE item_id = ?1",
        params![item_id],
    )?;
    Ok(())
}

pub fn sync_version_get_all(conn: &Connection) -> Result<Vec<SyncVersionEntry>, NexxError> {
    let mut stmt = conn.prepare("SELECT item_id, version FROM sync_version_store")?;
    let rows = stmt.query_map([], |row| {
        Ok(SyncVersionEntry {
            item_id: row.get(0)?,
            version: row.get(1)?,
        })
    })?;
    let mut result = Vec::new();
    for r in rows {
        result.push(r?);
    }
    Ok(result)
}
