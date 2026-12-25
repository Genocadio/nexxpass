//! Environment records: validation, `.env` files, `${VAR}` expansion and
//! stage diffs (`docs/cli-env.md`). Pure functions; no storage, no I/O.

pub mod dotenv;
pub mod resolve;

use crate::errors::NexxError;
use crate::vault::records::{EnvVar, EnvironmentData};

/// Most variables one stage may hold.
pub const MAX_ENTRIES: usize = 1000;
/// Longest project or stage name.
pub const MAX_NAME_LEN: usize = 64;

/// Whether `key` is a POSIX environment variable name.
pub fn is_valid_key(key: &str) -> bool {
    let mut chars = key.chars();
    matches!(chars.next(), Some(c) if c == '_' || c.is_ascii_alphabetic())
        && chars.all(|c| c == '_' || c.is_ascii_alphanumeric())
}

/// Whether `name` is a usable project or stage name: letters, digits,
/// `-`, `_` and `.`, starting with a letter or digit.
pub fn is_valid_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= MAX_NAME_LEN
        && name
            .chars()
            .next()
            .is_some_and(|c| c.is_ascii_alphanumeric())
        && name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.'))
}

/// Stage names that default to `protected`.
pub fn looks_like_production(stage: &str) -> bool {
    matches!(
        stage.to_ascii_lowercase().as_str(),
        "prod" | "production" | "live" | "prd" | "main"
    )
}

/// Checks names, keys and duplicates. Values are not inspected.
pub fn validate(env: Option<&EnvironmentData>) -> Result<(), NexxError> {
    let Some(env) = env else {
        return Ok(());
    };
    if !is_valid_name(&env.project) {
        return Err(NexxError::InvalidRecord(format!(
            "Project name {:?} must be 1–{MAX_NAME_LEN} letters, digits, '-', '_' or '.'",
            env.project
        )));
    }
    if !is_valid_name(&env.stage) {
        return Err(NexxError::InvalidRecord(format!(
            "Stage name {:?} must be 1–{MAX_NAME_LEN} letters, digits, '-', '_' or '.'",
            env.stage
        )));
    }
    if env.entries.len() > MAX_ENTRIES {
        return Err(NexxError::InvalidRecord(format!(
            "A stage holds at most {MAX_ENTRIES} variables"
        )));
    }
    let mut seen = std::collections::HashSet::new();
    for e in &env.entries {
        if !is_valid_key(&e.key) {
            return Err(NexxError::InvalidRecord(format!(
                "{:?} is not a valid variable name",
                e.key
            )));
        }
        if !seen.insert(e.key.as_str()) {
            return Err(NexxError::InvalidRecord(format!(
                "{} appears more than once",
                e.key
            )));
        }
    }
    Ok(())
}

/// How two stages differ, by variable name. Values are compared but never
/// returned.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct EnvDiff {
    pub only_in_a: Vec<String>,
    pub only_in_b: Vec<String>,
    pub different: Vec<String>,
    pub same: Vec<String>,
}

/// Compares the enabled variables of two stages.
pub fn diff(a: &[EnvVar], b: &[EnvVar]) -> EnvDiff {
    let enabled = |list: &[EnvVar]| -> Vec<(String, String)> {
        list.iter()
            .filter(|e| !e.disabled)
            .map(|e| (e.key.clone(), e.value.clone()))
            .collect()
    };
    let (a, b) = (enabled(a), enabled(b));
    let mut out = EnvDiff::default();
    for (key, value) in &a {
        match b.iter().find(|(k, _)| k == key) {
            None => out.only_in_a.push(key.clone()),
            Some((_, v)) if v == value => out.same.push(key.clone()),
            Some(_) => out.different.push(key.clone()),
        }
    }
    for (key, _) in &b {
        if !a.iter().any(|(k, _)| k == key) {
            out.only_in_b.push(key.clone());
        }
    }
    out
}
