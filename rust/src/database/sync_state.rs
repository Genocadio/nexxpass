//! Sync state: watermark, pull commit / finalize, checkpoint digest and
//! last-synced time.

use super::*;

pub fn sync_meta_get(conn: &Connection) -> Result<(i64, i64), NexxError> {
    let state = sync_state_get(conn)?;
    Ok((state.watermark_seq, state.last_synced_at))
}

pub fn sync_state_get(conn: &Connection) -> Result<SyncStateRow, NexxError> {
    let mut stmt = conn.prepare(
        "SELECT watermark_seq, last_synced_at, pull_checkpoint_seq,
                pull_continuation_token, pull_progress, checkpoint_digest,
                checkpoint_mac, sync_seed_state
         FROM sync_meta WHERE id = 1",
    )?;
    let mut rows = stmt.query([])?;
    if let Some(row) = rows.next()? {
        Ok(SyncStateRow {
            watermark_seq: row.get(0)?,
            last_synced_at: row.get(1)?,
            pull_checkpoint_seq: row.get(2)?,
            pull_continuation_token: row.get(3)?,
            pull_progress: row.get(4)?,
            checkpoint_digest: row.get(5)?,
            checkpoint_mac: row.get(6)?,
            sync_seed_state: row.get(7)?,
        })
    } else {
        Ok(SyncStateRow {
            watermark_seq: 0,
            last_synced_at: 0,
            pull_checkpoint_seq: 0,
            pull_continuation_token: String::new(),
            pull_progress: 0,
            checkpoint_digest: String::new(),
            checkpoint_mac: String::new(),
            sync_seed_state: "needed".to_string(),
        })
    }
}

/// Persists the page cursor, continuation token and progress in the caller's
/// transaction. The final verified watermark is deliberately untouched.
pub fn sync_state_commit_pull(
    conn: &Connection,
    checkpoint_seq: i64,
    continuation_token: &str,
    pull_progress: i64,
    checkpoint_digest: &str,
) -> Result<(), NexxError> {
    conn.execute(
        "INSERT INTO sync_meta
            (id, watermark_seq, last_synced_at, pull_checkpoint_seq,
             pull_continuation_token, pull_progress, checkpoint_digest)
         VALUES (1, 0, 0, ?1, ?2, ?3, ?4)
         ON CONFLICT(id) DO UPDATE SET
             pull_checkpoint_seq = excluded.pull_checkpoint_seq,
             pull_continuation_token = excluded.pull_continuation_token,
             pull_progress = excluded.pull_progress,
             checkpoint_digest = excluded.checkpoint_digest",
        params![
            checkpoint_seq,
            continuation_token,
            pull_progress,
            checkpoint_digest
        ],
    )?;
    Ok(())
}

/// Finalizes a contiguous pulled range. Returns `false` when the committed
/// checkpoint or digest does not match the requested target, so the caller can
/// repair or resnapshot instead of silently advancing the watermark.
pub fn sync_state_finalize(
    conn: &Connection,
    target_seq: i64,
    expected_digest: &str,
) -> Result<bool, NexxError> {
    let state = sync_state_get(conn)?;
    if state.pull_checkpoint_seq != target_seq {
        return Ok(false);
    }
    if !expected_digest.is_empty() && state.checkpoint_digest != expected_digest {
        return Ok(false);
    }
    if target_seq < state.watermark_seq {
        return Ok(false);
    }
    conn.execute(
        "INSERT INTO sync_meta (id, watermark_seq, last_synced_at)
         VALUES (1, ?1, 0)
         ON CONFLICT(id) DO UPDATE SET watermark_seq = excluded.watermark_seq",
        params![target_seq],
    )?;
    Ok(true)
}

/// Copies legacy SharedPreferences state into SQLite once. Pre-existing
/// non-default SQLite values win so replaying the migration is harmless.
pub fn sync_state_migrate_from_prefs(
    conn: &Connection,
    watermark_seq: i64,
    pull_checkpoint_seq: i64,
    pull_continuation_token: &str,
    pull_progress: i64,
    sync_seed_state: &str,
) -> Result<(), NexxError> {
    let mut state = sync_state_get(conn)?;
    if watermark_seq > state.watermark_seq {
        state.watermark_seq = watermark_seq;
    }
    if state.pull_checkpoint_seq == 0 && pull_checkpoint_seq > 0 {
        state.pull_checkpoint_seq = pull_checkpoint_seq;
    }
    if state.pull_continuation_token.is_empty() && !pull_continuation_token.is_empty() {
        state.pull_continuation_token = pull_continuation_token.to_string();
    }
    if state.pull_progress == 0 && pull_progress > 0 {
        state.pull_progress = pull_progress;
    }
    if state.sync_seed_state == "needed" && sync_seed_state != "needed" {
        state.sync_seed_state = sync_seed_state.to_string();
    }
    conn.execute(
        "INSERT INTO sync_meta
            (id, watermark_seq, last_synced_at, pull_checkpoint_seq,
             pull_continuation_token, pull_progress, sync_seed_state)
         VALUES (1, ?1, ?2, ?3, ?4, ?5, ?6)
         ON CONFLICT(id) DO UPDATE SET
             watermark_seq = excluded.watermark_seq,
             pull_checkpoint_seq = excluded.pull_checkpoint_seq,
             pull_continuation_token = excluded.pull_continuation_token,
             pull_progress = excluded.pull_progress,
             sync_seed_state = excluded.sync_seed_state",
        params![
            state.watermark_seq,
            state.last_synced_at,
            state.pull_checkpoint_seq,
            state.pull_continuation_token,
            state.pull_progress,
            state.sync_seed_state
        ],
    )?;
    Ok(())
}

pub fn sync_meta_set_watermark(conn: &Connection, watermark_seq: i64) -> Result<(), NexxError> {
    let mut state = sync_state_get(conn)?;
    state.watermark_seq = watermark_seq;
    conn.execute(
        "INSERT INTO sync_meta
            (id, watermark_seq, last_synced_at, pull_checkpoint_seq,
             pull_continuation_token, pull_progress, checkpoint_digest,
             checkpoint_mac, sync_seed_state)
         VALUES (1, ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
         ON CONFLICT(id) DO UPDATE SET watermark_seq = excluded.watermark_seq",
        params![
            state.watermark_seq,
            state.last_synced_at,
            state.pull_checkpoint_seq,
            state.pull_continuation_token,
            state.pull_progress,
            state.checkpoint_digest,
            state.checkpoint_mac,
            state.sync_seed_state
        ],
    )?;
    Ok(())
}

/// Reads the persisted checkpoint digest accumulator (hex).
pub fn sync_digest_get(conn: &Connection) -> Result<String, NexxError> {
    let state = sync_state_get(conn)?;
    Ok(state.checkpoint_digest)
}

pub(super) fn sync_digest_store(conn: &Connection, digest_hex: &str) -> Result<(), NexxError> {
    let state = sync_state_get(conn)?;
    conn.execute(
        "INSERT INTO sync_meta
            (id, watermark_seq, last_synced_at, pull_checkpoint_seq,
             pull_continuation_token, pull_progress, checkpoint_digest,
             checkpoint_mac, sync_seed_state)
         VALUES (1, ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
         ON CONFLICT(id) DO UPDATE SET checkpoint_digest = excluded.checkpoint_digest",
        params![
            state.watermark_seq,
            state.last_synced_at,
            state.pull_checkpoint_seq,
            state.pull_continuation_token,
            state.pull_progress,
            digest_hex,
            state.checkpoint_mac,
            state.sync_seed_state
        ],
    )?;
    Ok(())
}

/// Applies live-item state updates to the digest accumulator and per-item
/// state table inside the caller's transaction. Returns the new digest hex.
pub fn sync_digest_apply(
    conn: &Connection,
    updates: &[(String, i64, bool)],
) -> Result<String, NexxError> {
    let current_hex = sync_digest_get(conn)?;
    let mut accumulator = crate::sync_digest::parse_digest_hex(&current_hex)
        .unwrap_or_else(crate::sync_digest::zero_digest);
    for (item_id, version, live) in updates {
        let uuid = uuid::Uuid::parse_str(item_id)
            .map_err(|_| NexxError::StorageError("Invalid sync digest item id".into()))?;
        if uuid.to_string() != *item_id {
            return Err(NexxError::StorageError(
                "Invalid canonical sync digest item id".into(),
            ));
        }
        let previous: Option<(i64, i64)> = {
            let mut stmt =
                conn.prepare("SELECT version, live FROM sync_digest_items WHERE item_id = ?1")?;
            let mut rows = stmt.query(params![item_id])?;
            if let Some(row) = rows.next()? {
                Some((row.get(0)?, row.get(1)?))
            } else {
                None
            }
        };
        if let Some((old_version, old_live)) = previous {
            if old_live != 0 {
                crate::sync_digest::apply_delete(&mut accumulator, &uuid, old_version);
            }
        }
        if *live {
            crate::sync_digest::apply_put(&mut accumulator, &uuid, None, *version);
            conn.execute(
                "INSERT INTO sync_digest_items (item_id, version, live)
                 VALUES (?1, ?2, 1)
                 ON CONFLICT(item_id) DO UPDATE SET
                    version = excluded.version, live = 1",
                params![item_id, version],
            )?;
        } else {
            conn.execute(
                "DELETE FROM sync_digest_items WHERE item_id = ?1",
                params![item_id],
            )?;
        }
    }
    let hex = crate::sync_digest::digest_hex(&accumulator);
    sync_digest_store(conn, &hex)?;
    Ok(hex)
}

/// Clears the local digest baseline so the next full snapshot rebuilds it.
pub fn sync_digest_reset(conn: &Connection) -> Result<(), NexxError> {
    conn.execute("DELETE FROM sync_digest_items", [])?;
    sync_digest_store(conn, "")?;
    Ok(())
}

pub fn sync_meta_set_last_synced(conn: &Connection, last_synced_at: i64) -> Result<(), NexxError> {
    let mut state = sync_state_get(conn)?;
    state.last_synced_at = last_synced_at;
    conn.execute(
        "INSERT INTO sync_meta
            (id, watermark_seq, last_synced_at, pull_checkpoint_seq,
             pull_continuation_token, pull_progress, checkpoint_digest,
             checkpoint_mac, sync_seed_state)
         VALUES (1, ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
         ON CONFLICT(id) DO UPDATE SET last_synced_at = excluded.last_synced_at",
        params![
            state.watermark_seq,
            state.last_synced_at,
            state.pull_checkpoint_seq,
            state.pull_continuation_token,
            state.pull_progress,
            state.checkpoint_digest,
            state.checkpoint_mac,
            state.sync_seed_state
        ],
    )?;
    Ok(())
}

/// Whether local writes are recorded for upload, and the sync account id
/// (base64url, empty when no account is linked).
pub fn sync_local_config_get(conn: &Connection) -> Result<(bool, String), NexxError> {
    let mut stmt =
        conn.prepare("SELECT local_recording, account_id FROM sync_meta WHERE id = 1")?;
    let mut rows = stmt.query([])?;
    match rows.next()? {
        Some(row) => Ok((row.get::<_, i64>(0)? != 0, row.get(1)?)),
        None => Ok((false, String::new())),
    }
}

pub fn sync_local_config_set(
    conn: &Connection,
    recording: bool,
    account_id: &str,
) -> Result<(), NexxError> {
    conn.execute(
        "INSERT INTO sync_meta (id, local_recording, account_id) VALUES (1, ?1, ?2)
         ON CONFLICT(id) DO UPDATE SET
            local_recording = excluded.local_recording,
            account_id = excluded.account_id",
        params![recording as i64, account_id],
    )?;
    Ok(())
}

/// Replace the set of items that never sync.
pub fn sync_local_only_set(conn: &mut Connection, item_ids: &[String]) -> Result<(), NexxError> {
    let tx = write_tx(conn)?;
    tx.execute("DELETE FROM sync_local_only", [])?;
    for id in item_ids {
        tx.execute(
            "INSERT OR IGNORE INTO sync_local_only (item_id) VALUES (?1)",
            params![id],
        )?;
    }
    tx.commit()?;
    Ok(())
}

pub fn sync_local_only_contains(conn: &Connection, item_id: &str) -> Result<bool, NexxError> {
    Ok(conn
        .query_row(
            "SELECT 1 FROM sync_local_only WHERE item_id = ?1",
            params![item_id],
            |_| Ok(()),
        )
        .optional()?
        .is_some())
}
