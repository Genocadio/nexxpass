//! Environment records for the app and the `nxp` CLI (`docs/cli-env.md`):
//! `.env` import and export, `${VAR}` expansion, stage diffs, and the
//! stages the vault holds.

use super::convert::to_stored_environment;
use super::internal::load_all_decrypted;
use super::types::{EnvVar, EnvironmentData};
use crate::database;
use crate::errors::NexxError;
use crate::vault::env;
use crate::vault::header::VaultHeader;
use crate::vault::records as stored;
use crate::vault::state;

/// A `.env` file read into variables, with what was skipped or merged.
#[derive(Debug, Clone, Default)]
pub struct DotenvImport {
    pub entries: Vec<EnvVar>,
    pub warnings: Vec<String>,
}

/// How two stages differ, by variable name only.
#[derive(Debug, Clone, Default)]
pub struct EnvDiffResult {
    pub only_in_a: Vec<String>,
    pub only_in_b: Vec<String>,
    pub different: Vec<String>,
    pub same: Vec<String>,
}

/// One stage the vault holds, without its values.
#[derive(Debug, Clone, Default)]
pub struct EnvStage {
    pub uuid: String,
    pub project: String,
    pub stage: String,
    pub protected: bool,
    pub variable_count: u32,
    pub updated_at: i64,
}

/// One resolved variable.
#[derive(Debug, Clone, Default)]
pub struct EnvPair {
    pub key: String,
    pub value: String,
    pub secret: bool,
}

/// A stage's variables with `${VAR}` expanded, and names that were missing.
#[derive(Debug, Clone, Default)]
pub struct ResolvedEnv {
    pub uuid: String,
    pub project: String,
    pub stage: String,
    pub protected: bool,
    pub vars: Vec<EnvPair>,
    pub missing: Vec<String>,
}

fn to_stored_vars(entries: &[EnvVar]) -> Vec<stored::EnvVar> {
    let data = EnvironmentData {
        entries: entries.to_vec(),
        ..Default::default()
    };
    to_stored_environment(&Some(data))
        .map(|d| d.entries.clone())
        .unwrap_or_default()
}

fn from_stored_var(e: &stored::EnvVar) -> EnvVar {
    EnvVar {
        key: e.key.clone(),
        value: e.value.clone(),
        secret: e.secret,
        note: e.note.clone(),
        disabled: e.disabled,
    }
}

/// Reads `.env` text.
#[flutter_rust_bridge::frb(sync)]
pub fn env_parse_dotenv(text: String) -> DotenvImport {
    let parsed = env::dotenv::parse(&text);
    DotenvImport {
        entries: parsed.entries.iter().map(from_stored_var).collect(),
        warnings: parsed.warnings.clone(),
    }
}

/// Writes variables as `.env` text.
#[flutter_rust_bridge::frb(sync)]
pub fn env_format_dotenv(entries: Vec<EnvVar>) -> String {
    env::dotenv::format(&to_stored_vars(&entries))
}

/// Compares two stages by variable name.
#[flutter_rust_bridge::frb(sync)]
pub fn env_diff(a: Vec<EnvVar>, b: Vec<EnvVar>) -> EnvDiffResult {
    let d = env::diff(&to_stored_vars(&a), &to_stored_vars(&b));
    EnvDiffResult {
        only_in_a: d.only_in_a,
        only_in_b: d.only_in_b,
        different: d.different,
        same: d.same,
    }
}

/// Whether `key` is a valid variable name.
#[flutter_rust_bridge::frb(sync)]
pub fn env_is_valid_key(key: String) -> bool {
    env::is_valid_key(&key)
}

/// Whether `name` is a valid project or stage name.
#[flutter_rust_bridge::frb(sync)]
pub fn env_is_valid_name(name: String) -> bool {
    env::is_valid_name(&name)
}

/// Whether a stage name should start out protected.
#[flutter_rust_bridge::frb(sync)]
pub fn env_looks_like_production(stage: String) -> bool {
    env::looks_like_production(&stage)
}

/// Whether a new variable should start out secret.
#[flutter_rust_bridge::frb(sync)]
pub fn env_guess_secret(key: String) -> bool {
    env::dotenv::guess_secret(&key)
}

fn live_environments() -> Result<Vec<(String, i64, stored::EnvironmentData)>, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let records = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
        Ok(records
            .into_iter()
            .filter(|r| r.plaintext.trashed_at.is_none())
            .filter_map(|r| {
                let pt = &r.plaintext;
                pt.environment
                    .clone()
                    .map(|e| (pt.uuid.clone(), pt.updated_at, e))
            })
            .collect())
    })
}

/// Every live stage, sorted by project then stage. Needs the vault unlocked.
pub fn env_list_stages() -> Result<Vec<EnvStage>, NexxError> {
    let mut out: Vec<EnvStage> = live_environments()?
        .into_iter()
        .map(|(uuid, updated_at, e)| EnvStage {
            uuid,
            project: e.project.clone(),
            stage: e.stage.clone(),
            protected: e.protected,
            variable_count: e.entries.iter().filter(|v| !v.disabled).count() as u32,
            updated_at,
        })
        .collect();
    out.sort_by(|a, b| (&a.project, &a.stage).cmp(&(&b.project, &b.stage)));
    Ok(out)
}

/// One stage's variables, expanded. Project and stage names match exactly;
/// when two records share them, the most recently updated wins.
pub fn env_resolve_stage(project: String, stage: String) -> Result<ResolvedEnv, NexxError> {
    let (uuid, _, data) = live_environments()?
        .into_iter()
        .filter(|(_, _, e)| e.project == project && e.stage == stage)
        .max_by_key(|(_, updated, _)| *updated)
        .ok_or(NexxError::RecordNotFound)?;
    let resolved = env::resolve::resolve(&data.entries)?;
    let secret_of = |k: &str| {
        data.entries
            .iter()
            .find(|e| e.key == k)
            .map(|e| e.secret)
            .unwrap_or(true)
    };
    Ok(ResolvedEnv {
        uuid,
        project: data.project.clone(),
        stage: data.stage.clone(),
        protected: data.protected,
        vars: resolved
            .vars
            .into_iter()
            .map(|(key, value)| EnvPair {
                secret: secret_of(&key),
                key,
                value,
            })
            .collect(),
        missing: resolved.missing,
    })
}
