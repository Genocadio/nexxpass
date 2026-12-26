//! Printing a stage's variables for other tools.

use serde_json::{Map, Value};

/// `KEY=value`, double-quoted when needed: what NexxPass and most dotenv
/// libraries read back unchanged.
pub fn dotenv(vars: &[(String, String, bool)]) -> String {
    let mut out = String::new();
    for (k, v, _) in vars {
        out.push_str(k);
        out.push('=');
        out.push_str(&dotenv_quote(v));
        out.push('\n');
    }
    out
}

fn dotenv_quote(v: &str) -> String {
    let plain = !v.is_empty()
        && v.chars()
            .all(|c| c.is_ascii_alphanumeric() || "-_./:@+,%=".contains(c));
    if plain {
        return v.to_string();
    }
    let mut out = String::from("\"");
    for c in v.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '$' => out.push_str("\\$"),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

/// `export KEY='value'` lines for `eval "$(nxp export --format shell)"`.
pub fn shell(vars: &[(String, String, bool)]) -> String {
    vars.iter()
        .map(|(k, v, _)| format!("export {k}='{}'\n", v.replace('\'', r"'\''")))
        .collect()
}

pub fn json(vars: &[(String, String, bool)]) -> String {
    let map: Map<String, Value> = vars
        .iter()
        .map(|(k, v, _)| (k.clone(), Value::String(v.clone())))
        .collect();
    let mut s = serde_json::to_string_pretty(&Value::Object(map)).unwrap_or_default();
    s.push('\n');
    s
}

#[cfg(test)]
mod tests {
    use super::*;

    fn v(k: &str, val: &str) -> (String, String, bool) {
        (k.into(), val.into(), true)
    }

    #[test]
    fn dotenv_quotes_only_when_needed() {
        let out = dotenv(&[v("A", "plain-1"), v("B", "has space \"q\" $x\nz")]);
        assert_eq!(out, "A=plain-1\nB=\"has space \\\"q\\\" \\$x\\nz\"\n");
    }

    #[test]
    fn shell_escapes_single_quotes() {
        assert_eq!(shell(&[v("A", "it's")]), "export A='it'\\''s'\n");
    }
}
