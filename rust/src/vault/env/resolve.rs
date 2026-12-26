//! `${VAR}` expansion within one stage.
//!
//! `${NAME}` and `$NAME` take the stage's own variable (expanded in turn),
//! `${NAME:-default}` falls back when it is missing or empty, and `\$` is a
//! literal dollar. A name the stage does not have expands to nothing and is
//! reported; a loop is refused. Nothing reaches outside the stage: values
//! never pull from other records or the process environment.

use std::collections::HashMap;

use crate::errors::NexxError;
use crate::vault::records::EnvVar;

/// How deep `${A}` → `${B}` → … may go.
const MAX_DEPTH: usize = 16;

/// The resolved variables, in order, and the names that were missing.
#[derive(Debug, Default)]
pub struct Resolved {
    pub vars: Vec<(String, String)>,
    pub missing: Vec<String>,
}

/// Expands every enabled variable of a stage.
pub fn resolve(entries: &[EnvVar]) -> Result<Resolved, NexxError> {
    let raw: HashMap<&str, &str> = entries
        .iter()
        .filter(|e| !e.disabled)
        .map(|e| (e.key.as_str(), e.value.as_str()))
        .collect();
    let mut out = Resolved::default();
    let mut cache: HashMap<String, String> = HashMap::new();
    for e in entries.iter().filter(|e| !e.disabled) {
        let mut stack = Vec::new();
        let value = expand_key(&e.key, &raw, &mut cache, &mut stack, &mut out.missing)?;
        out.vars.push((e.key.clone(), value));
    }
    out.missing.sort();
    out.missing.dedup();
    Ok(out)
}

fn expand_key(
    key: &str,
    raw: &HashMap<&str, &str>,
    cache: &mut HashMap<String, String>,
    stack: &mut Vec<String>,
    missing: &mut Vec<String>,
) -> Result<String, NexxError> {
    if let Some(v) = cache.get(key) {
        return Ok(v.clone());
    }
    if stack.iter().any(|k| k == key) {
        stack.push(key.to_string());
        return Err(NexxError::InvalidRecord(format!(
            "Variables refer to each other in a loop: {}",
            stack.join(" → ")
        )));
    }
    if stack.len() >= MAX_DEPTH {
        return Err(NexxError::InvalidRecord(format!(
            "Variables nest more than {MAX_DEPTH} deep at {key}"
        )));
    }
    let Some(template) = raw.get(key) else {
        missing.push(key.to_string());
        return Ok(String::new());
    };
    stack.push(key.to_string());
    let value = expand(template, raw, cache, stack, missing)?;
    stack.pop();
    cache.insert(key.to_string(), value.clone());
    Ok(value)
}

fn expand(
    template: &str,
    raw: &HashMap<&str, &str>,
    cache: &mut HashMap<String, String>,
    stack: &mut Vec<String>,
    missing: &mut Vec<String>,
) -> Result<String, NexxError> {
    let mut out = String::with_capacity(template.len());
    let chars: Vec<char> = template.chars().collect();
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        if c == '\\' && chars.get(i + 1) == Some(&'$') {
            out.push('$');
            i += 2;
            continue;
        }
        if c != '$' {
            out.push(c);
            i += 1;
            continue;
        }
        if chars.get(i + 1) == Some(&'{') {
            let Some(close) = chars[i + 2..].iter().position(|&c| c == '}') else {
                out.push(c);
                i += 1;
                continue;
            };
            let inner: String = chars[i + 2..i + 2 + close].iter().collect();
            let (name, default) = match inner.split_once(":-") {
                Some((n, d)) => (n.to_string(), Some(d.to_string())),
                None => (inner.clone(), None),
            };
            if !super::is_valid_key(&name) {
                out.push_str(&format!("${{{inner}}}"));
            } else {
                let has = raw.contains_key(name.as_str());
                let value = if has {
                    expand_key(&name, raw, cache, stack, missing)?
                } else {
                    String::new()
                };
                match default {
                    Some(d) if value.is_empty() => {
                        out.push_str(&expand(&d, raw, cache, stack, missing)?)
                    }
                    Some(_) => out.push_str(&value),
                    None => {
                        if !has {
                            missing.push(name);
                        }
                        out.push_str(&value);
                    }
                }
            }
            i += 3 + close;
            continue;
        }
        let name_len = chars[i + 1..]
            .iter()
            .take_while(|c| c.is_ascii_alphanumeric() || **c == '_')
            .count();
        let name: String = chars[i + 1..i + 1 + name_len].iter().collect();
        if name_len == 0 || !super::is_valid_key(&name) {
            out.push('$');
            i += 1;
            continue;
        }
        out.push_str(&expand_key(&name, raw, cache, stack, missing)?);
        i += 1 + name_len;
    }
    Ok(out)
}
