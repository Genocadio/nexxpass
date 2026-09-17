//! SQLite storage layer (AGENTS2 §5).
//!
//! Schema:
//!   vault_meta  — stores the single encrypted vault header
//!   records     — per-record encrypted ciphertexts
//!   manifest    — encrypted manifest for rollback/deletion protection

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
