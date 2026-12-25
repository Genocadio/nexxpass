//! App metadata, biometric metadata, sealed sync secrets and usage stats.

use super::*;

/// Ensure the single `app_meta` row exists (with defaults).
pub fn ensure_app_meta(conn: &Connection) -> Result<(), NexxError> {
    conn.execute(
        "INSERT OR IGNORE INTO app_meta (id, last_master_unlock_at, reverify_interval_days, pin_fallback_enabled)
         VALUES (1, 0, 14, 0)",
        [],
    )?;
    Ok(())
}

/// Load the app settings row, creating it with defaults if missing.
pub fn load_app_meta(conn: &Connection) -> Result<AppMeta, NexxError> {
    ensure_app_meta(conn)?;
    let meta = conn.query_row(
        "SELECT last_master_unlock_at, reverify_interval_days, pin_fallback_enabled,
                unlock_fail_count, unlock_locked_until,
                throttle_free_attempts, throttle_base_delay_secs, throttle_max_delay_secs
         FROM app_meta WHERE id = 1",
        [],
        |row| {
            Ok(AppMeta {
                last_master_unlock_at: row.get(0)?,
                reverify_interval_days: row.get(1)?,
                pin_fallback_enabled: row.get(2)?,
                unlock_fail_count: row.get(3)?,
                unlock_locked_until: row.get(4)?,
                throttle_free_attempts: row.get(5)?,
                throttle_base_delay_secs: row.get(6)?,
                throttle_max_delay_secs: row.get(7)?,
            })
        },
    )?;
    Ok(meta)
}

/// Persist the app settings row.
pub fn save_app_meta(conn: &Connection, meta: &AppMeta) -> Result<(), NexxError> {
    conn.execute(
        "INSERT OR REPLACE INTO app_meta
            (id, last_master_unlock_at, reverify_interval_days, pin_fallback_enabled,
             unlock_fail_count, unlock_locked_until,
             throttle_free_attempts, throttle_base_delay_secs, throttle_max_delay_secs)
         VALUES (1, ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
        params![
            meta.last_master_unlock_at,
            meta.reverify_interval_days,
            meta.pin_fallback_enabled,
            meta.unlock_fail_count,
            meta.unlock_locked_until,
            meta.throttle_free_attempts,
            meta.throttle_base_delay_secs,
            meta.throttle_max_delay_secs,
        ],
    )?;
    Ok(())
}

// ── biometric_meta ──────────────────────────────────────────────────────────

/// Persist (or replace) the single biometric blob row.
pub fn save_biometric_meta(conn: &Connection, meta: &BiometricMetaRow) -> Result<(), NexxError> {
    conn.execute(
        "INSERT OR REPLACE INTO biometric_meta
            (id, key_alias, gcm_iv, wrapped_secret, enrolled_at, backing)
         VALUES (1, ?1, ?2, ?3, ?4, ?5)",
        params![
            meta.key_alias,
            meta.gcm_iv,
            meta.wrapped_secret,
            meta.enrolled_at,
            meta.backing,
        ],
    )?;
    Ok(())
}

/// Load the biometric blob row, if enrolled.
pub fn load_biometric_meta(conn: &Connection) -> Result<Option<BiometricMetaRow>, NexxError> {
    let mut stmt = conn.prepare(
        "SELECT key_alias, gcm_iv, wrapped_secret, enrolled_at, backing
         FROM biometric_meta WHERE id = 1",
    )?;
    let mut rows = stmt.query([])?;
    if let Some(row) = rows.next()? {
        let meta = BiometricMetaRow {
            key_alias: row.get(0)?,
            gcm_iv: row.get(1)?,
            wrapped_secret: row.get(2)?,
            enrolled_at: row.get(3)?,
            backing: row.get(4)?,
        };
        return Ok(Some(meta));
    }
    Ok(None)
}

/// Remove the biometric blob row.
pub fn clear_biometric_meta(conn: &Connection) -> Result<(), NexxError> {
    conn.execute("DELETE FROM biometric_meta WHERE id = 1", [])?;
    Ok(())
}

pub fn sync_secrets_set(
    conn: &Connection,
    nonce: &[u8],
    ciphertext: &[u8],
) -> Result<(), NexxError> {
    conn.execute(
        "INSERT INTO sync_secrets (id, nonce, ciphertext) VALUES (1, ?1, ?2)
         ON CONFLICT(id) DO UPDATE SET nonce = excluded.nonce, ciphertext = excluded.ciphertext",
        params![nonce, ciphertext],
    )?;
    Ok(())
}

#[allow(clippy::type_complexity)]
pub fn sync_secrets_get(conn: &Connection) -> Result<Option<(Vec<u8>, Vec<u8>)>, NexxError> {
    let mut stmt = conn.prepare("SELECT nonce, ciphertext FROM sync_secrets WHERE id = 1")?;
    let mut rows = stmt.query([])?;
    if let Some(row) = rows.next()? {
        Ok(Some((row.get(0)?, row.get(1)?)))
    } else {
        Ok(None)
    }
}

pub fn sync_secrets_clear(conn: &Connection) -> Result<(), NexxError> {
    conn.execute("DELETE FROM sync_secrets WHERE id = 1", [])?;
    Ok(())
}

pub fn usage_stats_set(
    conn: &Connection,
    nonce: &[u8],
    ciphertext: &[u8],
) -> Result<(), NexxError> {
    conn.execute(
        "INSERT INTO usage_stats (id, nonce, ciphertext) VALUES (1, ?1, ?2)
         ON CONFLICT(id) DO UPDATE SET nonce = excluded.nonce, ciphertext = excluded.ciphertext",
        params![nonce, ciphertext],
    )?;
    Ok(())
}

#[allow(clippy::type_complexity)]
pub fn usage_stats_get(conn: &Connection) -> Result<Option<(Vec<u8>, Vec<u8>)>, NexxError> {
    let mut stmt = conn.prepare("SELECT nonce, ciphertext FROM usage_stats WHERE id = 1")?;
    let mut rows = stmt.query([])?;
    if let Some(row) = rows.next()? {
        Ok(Some((row.get(0)?, row.get(1)?)))
    } else {
        Ok(None)
    }
}

pub fn usage_stats_clear(conn: &Connection) -> Result<(), NexxError> {
    conn.execute("DELETE FROM usage_stats WHERE id = 1", [])?;
    Ok(())
}
