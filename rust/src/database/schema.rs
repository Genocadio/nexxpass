//! Opening connections and creating / migrating the v1 and v2 schemas.

use super::*;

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

pub(super) fn create_shared_schema(conn: &Connection) -> Result<(), NexxError> {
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
            sync_seed_state            TEXT NOT NULL DEFAULT 'needed',
            local_recording            INTEGER NOT NULL DEFAULT 0,
            account_id                 TEXT NOT NULL DEFAULT ''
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

        -- Items that never sync (conflict copies), so a write made with no
        -- Dart running still leaves them out. Written through by Dart.
        CREATE TABLE IF NOT EXISTS sync_local_only (
            item_id TEXT PRIMARY KEY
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
            // Whether local writes are recorded for upload, and the account
            // they are encrypted for: Rust reads both, so a write with no
            // Dart running still knows. Off until Dart writes them through.
            ("local_recording", "INTEGER NOT NULL DEFAULT 0".to_string()),
            ("account_id", "TEXT NOT NULL DEFAULT ''".to_string()),
        ],
    )?;
    Ok(())
}

/// `INTEGER NOT NULL DEFAULT <n>`, the column declaration shape
/// [`add_missing_columns`] expects.
pub(super) fn int_default(default: impl std::fmt::Display) -> String {
    format!("INTEGER NOT NULL DEFAULT {}", default)
}

/// Add each `(name, declaration)` column to `table` when it is missing.
///
/// Idempotent: the existing columns are read from `PRAGMA table_info` first, so
/// this is safe to run on every open. Table and column names are compile-time
/// constants (a `PRAGMA` cannot take bound parameters), and only the bound
/// values would ever be user-supplied.
pub(super) fn add_missing_columns(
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

pub(super) fn create_v1_schema(conn: &Connection) -> Result<(), NexxError> {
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

/// Begin a transaction that writes. It takes the write lock up front
/// (`BEGIN IMMEDIATE`), so a busy database waits for the busy timeout. A
/// default (deferred) transaction starts as a read and fails at once with
/// "database is locked" when it later tries to write after another
/// connection has written: SQLite does not wait in that case.
pub fn write_tx(conn: &mut Connection) -> rusqlite::Result<rusqlite::Transaction<'_>> {
    conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
}
