//! SQLite storage layer (AGENTS2 §5).
//!
//! Schema:
//!   vault_meta      — stores the single encrypted vault header
//!   records         — per-record encrypted ciphertexts
//!   manifest        — encrypted manifest for rollback/deletion protection
//!   app_meta        — single non-secret settings row (re-verification
//!                     interval, device-PIN fallback flag, last master unlock)
//!   biometric_meta  — single row holding the non-secret Keystore-wrapped
//!                     biometric secret blob (useless without the Keystore key)

use crate::errors::NexxError;
use rusqlite::{params, Connection};

/// Raw record row as stored in the `records` table.
#[derive(Debug, Clone)]
pub struct RawRecord {
    pub uuid: String,
    pub nonce: Vec<u8>,
    pub ciphertext: Vec<u8>,
    pub record_version: i64,
    pub updated_at: i64,
}

/// Non-secret application settings for master-password re-verification.
#[derive(Debug, Clone)]
pub struct AppMeta {
    /// Unix seconds of the last successful master-password unlock. 0 = never.
    pub last_master_unlock_at: i64,
    /// Re-verification interval in days (default 14).
    pub reverify_interval_days: i64,
    /// Whether the device credential (PIN/pattern) may gate the Keystore key.
    pub pin_fallback_enabled: i64,
}

impl Default for AppMeta {
    fn default() -> Self {
        AppMeta {
            last_master_unlock_at: 0,
            reverify_interval_days: 14,
            pin_fallback_enabled: 0,
        }
    }
}

/// The non-secret Keystore-wrapped biometric secret blob.
///
/// All fields are opaque to Rust — they are bytes Kotlin produced with an
/// AES-256-GCM key that lives only in the Android Keystore. The row is
/// deliberately NOT encrypted by Rust: it is useless without the Keystore key.
#[derive(Debug, Clone)]
pub struct BiometricMetaRow {
    pub key_alias: String,
    pub gcm_iv: Vec<u8>,
    pub wrapped_secret: Vec<u8>,
    pub enrolled_at: i64,
    pub backing: String,
}

/// Open (or create) the SQLite database at `path` and initialise schema.
pub fn open_db(path: &str) -> Result<Connection, NexxError> {
    let conn = Connection::open(path)?;
    // WAL mode for crash safety
    conn.execute_batch("PRAGMA journal_mode=WAL;")?;
    conn.execute_batch("PRAGMA foreign_keys=ON;")?;
    create_schema(&conn)?;
    Ok(conn)
}

fn create_schema(conn: &Connection) -> Result<(), NexxError> {
    conn.execute_batch(
        "
        CREATE TABLE IF NOT EXISTS vault_meta (
            id      INTEGER PRIMARY KEY CHECK (id = 1),
            header  BLOB NOT NULL
        );

        CREATE TABLE IF NOT EXISTS records (
            uuid            TEXT PRIMARY KEY,
            nonce           BLOB NOT NULL,
            ciphertext      BLOB NOT NULL,
            record_version  INTEGER NOT NULL,
            updated_at      INTEGER NOT NULL
        );

        CREATE TABLE IF NOT EXISTS manifest (
            id                INTEGER PRIMARY KEY CHECK (id = 1),
            manifest_version  INTEGER NOT NULL,
            nonce             BLOB NOT NULL,
            ciphertext        BLOB NOT NULL
        );

        CREATE TABLE IF NOT EXISTS app_meta (
            id                      INTEGER PRIMARY KEY CHECK (id = 1),
            last_master_unlock_at   INTEGER NOT NULL DEFAULT 0,
            reverify_interval_days  INTEGER NOT NULL DEFAULT 14,
            pin_fallback_enabled    INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE IF NOT EXISTS biometric_meta (
            id             INTEGER PRIMARY KEY CHECK (id = 1),
            key_alias      TEXT NOT NULL,
            gcm_iv         BLOB NOT NULL,
            wrapped_secret BLOB NOT NULL,
            enrolled_at    INTEGER NOT NULL,
            backing        TEXT NOT NULL
        );
        ",
    )?;
    Ok(())
}

// ── vault_meta ──────────────────────────────────────────────────────────────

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

// ── records ──────────────────────────────────────────────────────────────────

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

// ── manifest ─────────────────────────────────────────────────────────────────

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

// ── app_meta ────────────────────────────────────────────────────────────────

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
        "SELECT last_master_unlock_at, reverify_interval_days, pin_fallback_enabled
         FROM app_meta WHERE id = 1",
        [],
        |row| {
            Ok(AppMeta {
                last_master_unlock_at: row.get(0)?,
                reverify_interval_days: row.get(1)?,
                pin_fallback_enabled: row.get(2)?,
            })
        },
    )?;
    Ok(meta)
}

/// Persist the app settings row.
pub fn save_app_meta(conn: &Connection, meta: &AppMeta) -> Result<(), NexxError> {
    conn.execute(
        "INSERT OR REPLACE INTO app_meta
            (id, last_master_unlock_at, reverify_interval_days, pin_fallback_enabled)
         VALUES (1, ?1, ?2, ?3)",
        params![
            meta.last_master_unlock_at,
            meta.reverify_interval_days,
            meta.pin_fallback_enabled,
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
