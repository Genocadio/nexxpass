//! SQLite storage layer (AGENTS2 §5).
//!
//! Schema (shared across formats):
//!   vault_meta      — stores the single encrypted vault header
//!   app_meta        — single non-secret settings row (re-verification
//!                     interval, device-PIN fallback flag, last master unlock,
//!                     and the unlock-attempt throttle state + policy)
//!   biometric_meta  — single row holding the non-secret Keystore-wrapped
//!                     biometric secret blob (useless without the Keystore key)
//!
//! Format-specific schema, selected by `PRAGMA user_version` (v1 = 0/1,
//! v2 = 2) and by the header's `format_version`:
//!
//!   v1 records  (uuid, nonce, ciphertext, record_version, updated_at) + manifest
//!   v2 records  (rid, envelope) + manifest (no plaintext version column)
//!   v2 folders  (fid, envelope) — hierarchical, encrypted name + parent link
//!   v2 attachments (aid, envelope) — encrypted file metadata + bytes
//!
//! The folder and attachment tables are created for every v2 vault on open,
//! so they are additive to an existing database (no schema-version bump).
//! Both are covered by the v2 manifest, which detects row deletion or
//! replacement exactly as it does for records.
//! Both formats use the same table names because a vault is exactly one format
//! at a time. Migration rebuilds the tables in a single transaction.

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};

use crate::errors::NexxError;
use crate::vault::throttle::{self, UnlockPolicy};
use rusqlite::{params, Connection};

/// Schema version stored in `PRAGMA user_version` for v2 vaults.
pub const SCHEMA_VERSION_V2: i64 = 2;

static INITIALIZED_DATABASES: OnceLock<Mutex<HashSet<PathBuf>>> = OnceLock::new();

/// Raw v1 record row as stored in the `records` table.
#[derive(Debug, Clone)]
pub struct RawRecord {
    pub uuid: String,
    pub nonce: Vec<u8>,
    pub ciphertext: Vec<u8>,
    pub record_version: i64,
    pub updated_at: i64,
}

/// Raw v2 record row: an opaque padded AEAD envelope keyed by a stable row id.
#[derive(Debug, Clone)]
pub struct RawEnvelopeRecord {
    pub rid: i64,
    pub envelope: Vec<u8>,
}

/// Raw v2 folder row: an opaque AEAD envelope keyed by a stable row id.
#[derive(Debug, Clone)]
pub struct RawFolderRecord {
    pub fid: i64,
    pub envelope: Vec<u8>,
}

/// Raw v2 attachment row: an opaque AEAD envelope keyed by a stable row id.
#[derive(Debug, Clone)]
pub struct RawAttachmentRecord {
    pub aid: i64,
    pub envelope: Vec<u8>,
}

/// Sync outbox mutation row stored in `sync_outbox`.
#[derive(Debug, Clone)]
pub struct SyncMutationRow {
    pub operation_id: String,
    pub op: String,
    pub item_id: String,
    pub base_version: i64,
    pub key_version: i64,
    pub blob: Option<String>,
    pub created_at: i64,
}

/// Version entry stored in `sync_version_store`.
#[derive(Debug, Clone)]
pub struct SyncVersionEntry {
    pub item_id: String,
    pub version: i64,
}

/// Durable sync cursor state. `watermark_seq` is the final verified checkpoint;
/// `pull_checkpoint_seq` may move ahead as each page is committed, before the
/// page is acknowledged.
#[derive(Debug, Clone)]
pub struct SyncStateRow {
    pub watermark_seq: i64,
    pub last_synced_at: i64,
    pub pull_checkpoint_seq: i64,
    pub pull_continuation_token: String,
    pub pull_progress: i64,
    pub checkpoint_digest: String,
    pub checkpoint_mac: String,
    pub sync_seed_state: String,
}

/// Non-secret application settings for master-password re-verification and
/// unlock-attempt throttling.
#[derive(Debug, Clone)]
pub struct AppMeta {
    /// Unix seconds of the last successful master-password unlock. 0 = never.
    pub last_master_unlock_at: i64,
    /// Re-verification interval in days (default 14).
    pub reverify_interval_days: i64,
    /// Whether the device credential (PIN/pattern) may gate the Keystore key.
    pub pin_fallback_enabled: i64,
    /// Consecutive failed master-password verifications. Reset on success.
    pub unlock_fail_count: i64,
    /// Unix seconds before which master-password attempts are refused.
    /// 0 means "not throttled".
    pub unlock_locked_until: i64,
    /// Throttling policy override: see [`crate::vault::throttle`].
    pub throttle_free_attempts: i64,
    /// Throttling policy override: delay after the grace window, in seconds.
    pub throttle_base_delay_secs: i64,
    /// Throttling policy override: ceiling for the backoff delay, in seconds.
    pub throttle_max_delay_secs: i64,
}

impl Default for AppMeta {
    fn default() -> Self {
        AppMeta {
            last_master_unlock_at: 0,
            reverify_interval_days: 14,
            pin_fallback_enabled: 0,
            unlock_fail_count: 0,
            unlock_locked_until: 0,
            throttle_free_attempts: i64::from(throttle::DEFAULT_FREE_ATTEMPTS),
            throttle_base_delay_secs: throttle::DEFAULT_BASE_DELAY_SECS as i64,
            throttle_max_delay_secs: throttle::DEFAULT_MAX_DELAY_SECS as i64,
        }
    }
}

impl AppMeta {
    /// The unlock policy this row configures, clamped into a valid range.
    pub fn unlock_policy(&self) -> UnlockPolicy {
        UnlockPolicy {
            free_attempts: self.throttle_free_attempts.max(0) as u32,
            base_delay_secs: self.throttle_base_delay_secs.max(0) as u64,
            max_delay_secs: self.throttle_max_delay_secs.max(0) as u64,
        }
        .normalized()
    }

    /// Overwrite the policy override fields from a validated policy.
    pub fn set_unlock_policy(&mut self, policy: UnlockPolicy) {
        let policy = policy.normalized();
        self.throttle_free_attempts = i64::from(policy.free_attempts);
        self.throttle_base_delay_secs = policy.base_delay_secs as i64;
        self.throttle_max_delay_secs = policy.max_delay_secs as i64;
    }

    /// Record a successful master-password verification: the grace window
    /// restarts and any open backoff window is cleared.
    pub fn clear_unlock_failures(&mut self) {
        self.unlock_fail_count = 0;
        self.unlock_locked_until = 0;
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

/// Open the SQLite database at `path`; initialize its schema once per path
/// during this process. Foreign-key enforcement and busy timeout are configured
/// per connection.
pub fn open_db(path: &str) -> Result<Connection, NexxError> {
    let conn = Connection::open(path)?;
    conn.busy_timeout(std::time::Duration::from_millis(5000))?;
    conn.execute_batch("PRAGMA foreign_keys=ON;")?;
    let initialized = INITIALIZED_DATABASES.get_or_init(|| Mutex::new(HashSet::new()));
    let mut initialized = initialized
        .lock()
        .map_err(|_| NexxError::StorageError("Database schema cache is unavailable".into()))?;
    if initialized.contains(Path::new(path)) {
        return Ok(conn);
    }

    conn.execute_batch("PRAGMA journal_mode=WAL;")?;
    create_shared_schema(&conn)?;
    if schema_version(&conn)? >= SCHEMA_VERSION_V2 {
        create_v2_schema(&conn)?;
    } else {
        create_v1_schema(&conn)?;
    }
    initialized.insert(PathBuf::from(path));
    Ok(conn)
}

/// Open (or create) a database as a v2 vault, setting the schema marker.
/// Used only when creating a brand-new vault.
pub fn open_db_v2(path: &str) -> Result<Connection, NexxError> {
    let conn = Connection::open(path)?;
    conn.busy_timeout(std::time::Duration::from_millis(5000))?;
    conn.execute_batch("PRAGMA journal_mode=WAL;")?;
    conn.execute_batch("PRAGMA foreign_keys=ON;")?;
    create_shared_schema(&conn)?;
    create_v2_schema(&conn)?;
    set_schema_version(&conn, SCHEMA_VERSION_V2)?;
    INITIALIZED_DATABASES
        .get_or_init(|| Mutex::new(HashSet::new()))
        .lock()
        .map_err(|_| NexxError::StorageError("Database schema cache is unavailable".into()))?
        .insert(PathBuf::from(path));
    Ok(conn)
}

fn create_shared_schema(conn: &Connection) -> Result<(), NexxError> {
    conn.execute_batch(&format!(
        "
        CREATE TABLE IF NOT EXISTS vault_meta (
            id      INTEGER PRIMARY KEY CHECK (id = 1),
            header  BLOB NOT NULL
        );

        CREATE TABLE IF NOT EXISTS app_meta (
            id                       INTEGER PRIMARY KEY CHECK (id = 1),
            last_master_unlock_at    INTEGER NOT NULL DEFAULT 0,
            reverify_interval_days   INTEGER NOT NULL DEFAULT 14,
            pin_fallback_enabled     INTEGER NOT NULL DEFAULT 0,
            unlock_fail_count        INTEGER NOT NULL DEFAULT 0,
            unlock_locked_until      INTEGER NOT NULL DEFAULT 0,
            throttle_free_attempts   INTEGER NOT NULL DEFAULT {free},
            throttle_base_delay_secs INTEGER NOT NULL DEFAULT {base},
            throttle_max_delay_secs  INTEGER NOT NULL DEFAULT {max}
        );

        CREATE TABLE IF NOT EXISTS biometric_meta (
            id             INTEGER PRIMARY KEY CHECK (id = 1),
            key_alias      TEXT NOT NULL,
            gcm_iv         BLOB NOT NULL,
            wrapped_secret BLOB NOT NULL,
            enrolled_at    INTEGER NOT NULL,
            backing        TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS sync_meta (
            id                         INTEGER PRIMARY KEY CHECK (id = 1),
            watermark_seq              INTEGER NOT NULL DEFAULT 0,
            last_synced_at             INTEGER NOT NULL DEFAULT 0,
            pull_checkpoint_seq        INTEGER NOT NULL DEFAULT 0,
            pull_continuation_token    TEXT NOT NULL DEFAULT '',
            pull_progress              INTEGER NOT NULL DEFAULT 0,
            checkpoint_digest          TEXT NOT NULL DEFAULT '',
            checkpoint_mac             TEXT NOT NULL DEFAULT '',
            sync_seed_state            TEXT NOT NULL DEFAULT 'needed'
        );

        CREATE TABLE IF NOT EXISTS sync_secrets (
            id         INTEGER PRIMARY KEY CHECK (id = 1),
            nonce      BLOB NOT NULL,
            ciphertext BLOB NOT NULL
        );

        CREATE TABLE IF NOT EXISTS sync_outbox (
            operation_id TEXT PRIMARY KEY,
            op           TEXT NOT NULL,
            item_id      TEXT NOT NULL UNIQUE,
            base_version INTEGER NOT NULL,
            key_version  INTEGER NOT NULL,
            blob         TEXT,
            created_at   INTEGER NOT NULL
        );

        CREATE TABLE IF NOT EXISTS sync_version_store (
            item_id    TEXT PRIMARY KEY,
            version    INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );

        CREATE TABLE IF NOT EXISTS sync_digest_items (
            item_id TEXT PRIMARY KEY,
            version INTEGER NOT NULL,
            live    INTEGER NOT NULL
        );

        -- Pulled items this device could not read, kept sealed exactly as they
        -- arrived so a later build (or a rescue) can still reach them. They are
        -- never imported, shown or pushed.
        CREATE TABLE IF NOT EXISTS sync_quarantine (
            item_id        TEXT NOT NULL,
            version        INTEGER NOT NULL,
            key_version    INTEGER NOT NULL,
            blob           TEXT NOT NULL,
            reason         TEXT NOT NULL,
            quarantined_at INTEGER NOT NULL,
            PRIMARY KEY (item_id, version)
        );

        -- Which records are used and how often (vault/usage.rs), sealed under
        -- the DEK. This device only: never synced or exported.
        CREATE TABLE IF NOT EXISTS usage_stats (
            id         INTEGER PRIMARY KEY CHECK (id = 1),
            nonce      BLOB NOT NULL,
            ciphertext BLOB NOT NULL
        );

        -- The last synced plaintext of a record that has unsynced local edits,
        -- sealed under the DEK. It is the common ancestor a pull merges local
        -- and remote edits against, field by field.
        CREATE TABLE IF NOT EXISTS sync_base (
            item_id    TEXT PRIMARY KEY,
            nonce      BLOB NOT NULL,
            ciphertext BLOB NOT NULL
        );
        ",
        free = throttle::DEFAULT_FREE_ATTEMPTS,
        base = throttle::DEFAULT_BASE_DELAY_SECS,
        max = throttle::DEFAULT_MAX_DELAY_SECS,
    ))?;

    // `CREATE TABLE IF NOT EXISTS` never alters a table that already exists, so
    // a vault created by a build that predates the throttle columns needs an
    // explicit `ALTER TABLE`. The default on each column back-fills the row the
    // vault already has, so an upgraded vault starts with the default policy
    // and a clean counter.
    add_missing_columns(
        conn,
        "app_meta",
        &[
            (
                "unlock_fail_count",
                "INTEGER NOT NULL DEFAULT 0".to_string(),
            ),
            (
                "unlock_locked_until",
                "INTEGER NOT NULL DEFAULT 0".to_string(),
            ),
            (
                "throttle_free_attempts",
                int_default(throttle::DEFAULT_FREE_ATTEMPTS),
            ),
            (
                "throttle_base_delay_secs",
                int_default(throttle::DEFAULT_BASE_DELAY_SECS),
            ),
            (
                "throttle_max_delay_secs",
                int_default(throttle::DEFAULT_MAX_DELAY_SECS),
            ),
        ],
    )?;

    // Existing vaults gain resumable pull state without losing the legacy
    // watermark. Defaults keep them on the safe path: checkpoint 0 and no
    // continuation token, so the next pull starts a clean full snapshot.
    add_missing_columns(
        conn,
        "sync_meta",
        &[
            (
                "pull_checkpoint_seq",
                "INTEGER NOT NULL DEFAULT 0".to_string(),
            ),
            (
                "pull_continuation_token",
                "TEXT NOT NULL DEFAULT ''".to_string(),
            ),
            ("pull_progress", "INTEGER NOT NULL DEFAULT 0".to_string()),
            ("checkpoint_digest", "TEXT NOT NULL DEFAULT ''".to_string()),
            ("checkpoint_mac", "TEXT NOT NULL DEFAULT ''".to_string()),
            (
                "sync_seed_state",
                "TEXT NOT NULL DEFAULT 'needed'".to_string(),
            ),
        ],
    )?;
    Ok(())
}

/// `INTEGER NOT NULL DEFAULT <n>`, the column declaration shape
/// [`add_missing_columns`] expects.
fn int_default(default: impl std::fmt::Display) -> String {
    format!("INTEGER NOT NULL DEFAULT {}", default)
}

/// Add each `(name, declaration)` column to `table` when it is missing.
///
/// Idempotent: the existing columns are read from `PRAGMA table_info` first, so
/// this is safe to run on every open. Table and column names are compile-time
/// constants (a `PRAGMA` cannot take bound parameters), and only the bound
/// values would ever be user-supplied.
fn add_missing_columns(
    conn: &Connection,
    table: &str,
    columns: &[(&str, String)],
) -> Result<(), NexxError> {
    let existing: Vec<String> = {
        let mut stmt = conn.prepare(&format!("PRAGMA table_info({});", table))?;
        let rows = stmt.query_map([], |row| row.get::<_, String>(1))?;
        rows.collect::<Result<Vec<_>, _>>()?
    };
    for (name, declaration) in columns {
        if !existing.iter().any(|column| column == name) {
            conn.execute_batch(&format!(
                "ALTER TABLE {} ADD COLUMN {} {};",
                table, name, declaration
            ))?;
        }
    }
    Ok(())
}

fn create_v1_schema(conn: &Connection) -> Result<(), NexxError> {
    conn.execute_batch(
        "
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

pub fn create_v2_schema(conn: &Connection) -> Result<(), NexxError> {
    conn.execute_batch(
        "
        CREATE TABLE IF NOT EXISTS records (
            rid       INTEGER PRIMARY KEY AUTOINCREMENT,
            envelope  BLOB NOT NULL
        );

        CREATE TABLE IF NOT EXISTS manifest (
            id         INTEGER PRIMARY KEY CHECK (id = 1),
            nonce      BLOB NOT NULL,
            ciphertext BLOB NOT NULL
        );

        -- Folders (hierarchical, encrypted name + parent link)
        CREATE TABLE IF NOT EXISTS folders (
            fid       INTEGER PRIMARY KEY AUTOINCREMENT,
            envelope  BLOB NOT NULL
        );

        -- Attachments (encrypted file name / MIME / bytes)
        CREATE TABLE IF NOT EXISTS attachments (
            aid       INTEGER PRIMARY KEY AUTOINCREMENT,
            envelope  BLOB NOT NULL
        );
        ",
    )?;
    Ok(())
}

/// Drop the format-specific tables (used inside a migration transaction).
pub fn drop_format_tables(conn: &Connection) -> Result<(), NexxError> {
    conn.execute_batch(
        "DROP TABLE IF EXISTS records;
         DROP TABLE IF EXISTS manifest;
         DROP TABLE IF EXISTS folders;
         DROP TABLE IF EXISTS attachments;",
    )?;
    Ok(())
}

/// Read `PRAGMA user_version`.
pub fn schema_version(conn: &Connection) -> Result<i64, NexxError> {
    let v: i64 = conn.query_row("PRAGMA user_version", [], |row| row.get(0))?;
    Ok(v)
}

/// Write `PRAGMA user_version` (values are validated and inlined; PRAGMA does
/// not accept bound parameters).
pub fn set_schema_version(conn: &Connection, version: i64) -> Result<(), NexxError> {
    conn.execute_batch(&format!("PRAGMA user_version = {};", version))?;
    Ok(())
}

/// Create a consistent backup copy of the database at `dest` using
/// `VACUUM INTO`. `dest` must not already exist.
pub fn backup_to(conn: &Connection, dest: &str) -> Result<(), NexxError> {
    conn.execute_batch(&format!("VACUUM INTO '{}';", dest.replace('\'', "''")))?;
    Ok(())
}

/// Rewrite the database file, reclaiming and overwriting freed pages left
/// behind by the v1 tables that migration dropped.
pub fn vacuum(conn: &Connection) -> Result<(), NexxError> {
    conn.execute_batch("VACUUM;")?;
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

// ── Persistent Sync State ──────────────────────────────────────────────────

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

fn sync_digest_store(conn: &Connection, digest_hex: &str) -> Result<(), NexxError> {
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

pub fn sync_secrets_clear(conn: &Connection) -> Result<(), NexxError> {
    conn.execute("DELETE FROM sync_secrets WHERE id = 1", [])?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::vault::crypto::{decrypt_with_dek, encrypt_with_dek};

    #[test]
    fn sync_outbox_batch_saves_all_rows_atomically() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("sync-outbox.sqlite");
        let mut connection = open_db(path.to_str().unwrap()).unwrap();
        let rows = vec![
            SyncMutationRow {
                operation_id: "operation-1".to_string(),
                op: "put".to_string(),
                item_id: "item-1".to_string(),
                base_version: 0,
                key_version: 1,
                blob: Some("ciphertext-1".to_string()),
                created_at: 1,
            },
            SyncMutationRow {
                operation_id: "operation-2".to_string(),
                op: "delete".to_string(),
                item_id: "item-2".to_string(),
                base_version: 3,
                key_version: 1,
                blob: None,
                created_at: 1,
            },
        ];

        sync_outbox_save_batch(&mut connection, &rows).unwrap();
        let pending = sync_outbox_get_all(&connection).unwrap();
        assert_eq!(pending.len(), 2);

        let failed_batch = vec![
            SyncMutationRow {
                operation_id: "operation-3".to_string(),
                op: "put".to_string(),
                item_id: "item-3".to_string(),
                base_version: 0,
                key_version: 1,
                blob: Some("ciphertext-3".to_string()),
                created_at: 2,
            },
            SyncMutationRow {
                operation_id: "operation-1".to_string(),
                op: "put".to_string(),
                item_id: "item-4".to_string(),
                base_version: 0,
                key_version: 1,
                blob: Some("ciphertext-4".to_string()),
                created_at: 2,
            },
        ];
        assert!(sync_outbox_save_batch(&mut connection, &failed_batch).is_err());
        assert_eq!(sync_outbox_get_all(&connection).unwrap().len(), 2);
    }

    #[test]
    fn sync_secrets_are_stored_as_dek_encrypted_ciphertext() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("sync-secrets.sqlite");
        let connection = open_db(path.to_str().unwrap()).unwrap();
        let dek = [0x51; 32];
        let plaintext = b"{\"vault_key\":\"sensitive\"}";
        let aad = b"NexxPass/SyncSecrets/v1";
        let (nonce, ciphertext) = encrypt_with_dek(&dek, plaintext, aad).unwrap();

        sync_secrets_set(&connection, &nonce, &ciphertext).unwrap();
        let (stored_nonce, stored_ciphertext) = sync_secrets_get(&connection).unwrap().unwrap();

        assert_ne!(stored_ciphertext, plaintext);
        assert_eq!(
            decrypt_with_dek(
                &dek,
                &stored_nonce.try_into().unwrap(),
                &stored_ciphertext,
                aad
            )
            .unwrap()
            .as_slice(),
            plaintext
        );
        sync_secrets_clear(&connection).unwrap();
        assert!(sync_secrets_get(&connection).unwrap().is_none());
    }

    #[test]
    fn pull_commit_and_finalize_require_contiguous_matching_digest() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("sync-state.sqlite");
        let connection = open_db(path.to_str().unwrap()).unwrap();
        let item_id = uuid::Uuid::new_v4().to_string();

        // Crash before page commit: finalize must reject and leave watermark.
        assert!(!sync_state_finalize(&connection, 5, "").unwrap());
        assert_eq!(sync_state_get(&connection).unwrap().watermark_seq, 0);

        let digest = sync_digest_apply(&connection, &[(item_id.clone(), 2, true)]).unwrap();
        sync_state_commit_pull(&connection, 5, "next-token", 1, &digest).unwrap();
        let state = sync_state_get(&connection).unwrap();
        assert_eq!(state.pull_checkpoint_seq, 5);
        assert_eq!(state.pull_continuation_token, "next-token");
        assert_eq!(state.checkpoint_digest, digest);

        // Wrong target or digest (tamper/rollback) must not advance watermark.
        assert!(!sync_state_finalize(&connection, 4, &digest).unwrap());
        assert!(!sync_state_finalize(&connection, 5, "0000").unwrap());
        assert_eq!(sync_state_get(&connection).unwrap().watermark_seq, 0);

        assert!(sync_state_finalize(&connection, 5, &digest).unwrap());
        let finalized = sync_state_get(&connection).unwrap();
        assert_eq!(finalized.watermark_seq, 5);
        assert_eq!(finalized.last_synced_at, 0);
    }

    #[test]
    fn digest_apply_updates_live_terms_and_reset_clears_state() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("sync-digest.sqlite");
        let connection = open_db(path.to_str().unwrap()).unwrap();
        let item_id = uuid::Uuid::new_v4().to_string();

        let v1 = sync_digest_apply(&connection, &[(item_id.clone(), 1, true)]).unwrap();
        let v1_again = sync_digest_apply(&connection, &[(item_id.clone(), 1, true)]).unwrap();
        assert_eq!(v1, v1_again, "replayed page must keep the same digest");

        let v2 = sync_digest_apply(&connection, &[(item_id.clone(), 2, true)]).unwrap();
        assert_ne!(v1, v2);
        let v2_replay = sync_digest_apply(&connection, &[(item_id.clone(), 2, true)]).unwrap();
        assert_eq!(v2, v2_replay, "replayed version must keep the same digest");

        let after_delete = sync_digest_apply(&connection, &[(item_id.clone(), 3, false)]).unwrap();
        assert_eq!(after_delete, "00000000000000000000000000000000");

        let recreated = sync_digest_apply(&connection, &[(item_id, 4, true)]).unwrap();
        let after_reset = sync_digest_reset(&connection);
        assert!(!recreated.is_empty());
        after_reset.unwrap();
        assert_eq!(sync_digest_get(&connection).unwrap(), "");
        let after_reset_apply =
            sync_digest_apply(&connection, &[(uuid::Uuid::new_v4().to_string(), 1, true)]).unwrap();
        assert_ne!(after_reset_apply, "00000000000000000000000000000000");
    }

    #[test]
    fn prefs_migration_replay_is_idempotent_and_preserves_newer_sqlite_state() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("sync-migrate.sqlite");
        let connection = open_db(path.to_str().unwrap()).unwrap();
        sync_meta_set_watermark(&connection, 9).unwrap();
        sync_state_migrate_from_prefs(&connection, 4, 3, "old-token", 2, "done").unwrap();
        let state = sync_state_get(&connection).unwrap();
        assert_eq!(state.watermark_seq, 9);
        assert_eq!(state.pull_checkpoint_seq, 3);
        assert_eq!(state.pull_continuation_token, "old-token");
        assert_eq!(state.sync_seed_state, "done");

        sync_state_migrate_from_prefs(&connection, 4, 3, "old-token", 2, "done").unwrap();
        let replayed = sync_state_get(&connection).unwrap();
        assert_eq!(replayed.watermark_seq, 9);
        assert_eq!(replayed.pull_checkpoint_seq, 3);
        assert_eq!(replayed.pull_continuation_token, "old-token");
        assert_eq!(replayed.sync_seed_state, "done");
    }
}
