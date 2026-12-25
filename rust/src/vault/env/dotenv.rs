//! `.env` files: a forgiving parser and a writer whose output it reads back.
//!
//! Accepted: `KEY=value`, `export KEY=value`, single quotes (literal),
//! double quotes (`\n`, `\t`, `\"`, `\\`, `\$` escapes, and real newlines
//! inside the quotes), unquoted values with a trailing ` # comment`, a
//! `# comment` line before a variable (kept as its note), `# KEY=value`
//! (kept, disabled), blank lines and a UTF-8 BOM. A key given twice keeps
//! the last value, as shells and dotenv libraries do, and is reported.

use crate::vault::records::EnvVar;

/// A parsed `.env`: variables in file order, and lines that were skipped or
/// merged, for the import summary.
#[derive(Debug, Default)]
pub struct ParsedDotenv {
    pub entries: Vec<EnvVar>,
    pub warnings: Vec<String>,
}

/// Parses `.env` text. New variables are marked secret unless the name looks
/// like plain configuration (see [`guess_secret`]).
pub fn parse(text: &str) -> ParsedDotenv {
    let text = text.strip_prefix('\u{feff}').unwrap_or(text);
    let mut out = ParsedDotenv::default();
    let mut pending_note: Vec<String> = Vec::new();
    let mut lines = text.lines().enumerate().peekable();

    while let Some((index, raw)) = lines.next() {
        let line_no = index + 1;
        let line = raw.trim();
        if line.is_empty() {
            pending_note.clear();
            continue;
        }
        let (disabled, body) = match line.strip_prefix('#') {
            Some(rest) => {
                let rest = rest.trim_start();
                if looks_like_assignment(rest) {
                    (true, rest)
                } else {
                    pending_note.push(rest.to_string());
                    continue;
                }
            }
            None => (false, line),
        };
        let body = body
            .strip_prefix("export ")
            .map(str::trim_start)
            .unwrap_or(body);
        let Some((key, rest)) = body.split_once('=') else {
            out.warnings
                .push(format!("line {line_no}: no '=', skipped"));
            pending_note.clear();
            continue;
        };
        let key = key.trim().to_string();
        if !super::is_valid_key(&key) {
            out.warnings.push(format!(
                "line {line_no}: {key:?} is not a valid name, skipped"
            ));
            pending_note.clear();
            continue;
        }
        let (value, inline_note) = match parse_value(rest.trim_start(), &mut lines) {
            Ok(v) => v,
            Err(e) => {
                out.warnings.push(format!("line {line_no}: {e}, skipped"));
                pending_note.clear();
                continue;
            }
        };
        let mut note = pending_note.join("\n");
        pending_note.clear();
        if let Some(n) = inline_note {
            if !note.is_empty() {
                note.push('\n');
            }
            note.push_str(&n);
        }
        let entry = EnvVar {
            secret: guess_secret(&key),
            key,
            value,
            note,
            disabled,
        };
        if let Some(existing) = out.entries.iter_mut().find(|e| e.key == entry.key) {
            out.warnings.push(format!(
                "line {line_no}: {} given again, the last value kept",
                entry.key
            ));
            *existing = entry;
        } else {
            out.entries.push(entry);
        }
    }
    out
}

fn looks_like_assignment(s: &str) -> bool {
    let s = s.strip_prefix("export ").unwrap_or(s);
    match s.split_once('=') {
        Some((k, _)) => super::is_valid_key(k.trim()) && !k.contains(' '),
        None => false,
    }
}

/// The value after `=`, and a trailing comment on an unquoted value.
fn parse_value<'a, I>(
    rest: &str,
    lines: &mut std::iter::Peekable<I>,
) -> Result<(String, Option<String>), String>
where
    I: Iterator<Item = (usize, &'a str)>,
{
    if let Some(body) = rest.strip_prefix('\'') {
        return match body.find('\'') {
            Some(end) => Ok((body[..end].to_string(), None)),
            None => Err("unclosed single quote".into()),
        };
    }
    if let Some(body) = rest.strip_prefix('"') {
        let mut text = body.to_string();
        loop {
            if let Some(v) = unescape_double(&text) {
                return Ok((v, None));
            }
            match lines.next() {
                Some((_, next)) => {
                    text.push('\n');
                    text.push_str(next);
                }
                None => return Err("unclosed double quote".into()),
            }
        }
    }
    match rest.find(" #") {
        Some(at) => Ok((
            rest[..at].trim_end().to_string(),
            Some(rest[at + 2..].trim().to_string()),
        )),
        None => Ok((rest.trim_end().to_string(), None)),
    }
}

/// The value of a double-quoted string up to its closing quote, or `None`
/// when the quote is not closed in `text`.
fn unescape_double(text: &str) -> Option<String> {
    let mut out = String::new();
    let mut chars = text.chars();
    while let Some(c) = chars.next() {
        match c {
            '"' => return Some(out),
            '\\' => match chars.next()? {
                'n' => out.push('\n'),
                'r' => out.push('\r'),
                't' => out.push('\t'),
                '"' => out.push('"'),
                '\\' => out.push('\\'),
                '$' => out.push_str("\\$"),
                other => {
                    out.push('\\');
                    out.push(other);
                }
            },
            c => out.push(c),
        }
    }
    None
}

/// Whether a new variable should start out secret. Only names that clearly
/// hold configuration (ports, hosts, modes, levels) start out plain; any
/// other name, and anything with KEY, SECRET, TOKEN, PASSWORD or a URL that
/// may carry credentials, stays secret.
pub fn guess_secret(key: &str) -> bool {
    let k = key.to_ascii_uppercase();
    const SECRET_HINTS: [&str; 9] = [
        "KEY",
        "SECRET",
        "TOKEN",
        "PASSWORD",
        "PASS",
        "PWD",
        "CREDENTIAL",
        "PRIVATE",
        "DSN",
    ];
    if SECRET_HINTS.iter().any(|h| k.contains(h)) || k.ends_with("_URL") || k.ends_with("_URI") {
        return true;
    }
    const PLAIN: [&str; 12] = [
        "PORT",
        "HOST",
        "HOSTNAME",
        "NODE_ENV",
        "ENV",
        "ENVIRONMENT",
        "LOG_LEVEL",
        "DEBUG",
        "TZ",
        "REGION",
        "APP_NAME",
        "MODE",
    ];
    !(PLAIN.contains(&k.as_str())
        || k.ends_with("_PORT")
        || k.ends_with("_HOST")
        || k.ends_with("_LEVEL")
        || k.ends_with("_ENABLED")
        || k.ends_with("_REGION"))
}

/// Writes variables as a `.env` file: notes become `#` lines, disabled
/// variables `# KEY=value`, and values are double-quoted when they need it.
pub fn format(entries: &[EnvVar]) -> String {
    let mut out = String::new();
    for e in entries {
        for line in e.note.lines() {
            out.push_str("# ");
            out.push_str(line);
            out.push('\n');
        }
        if e.disabled {
            out.push_str("# ");
        }
        out.push_str(&e.key);
        out.push('=');
        out.push_str(&quote(&e.value));
        out.push('\n');
    }
    out
}

fn quote(value: &str) -> String {
    let plain = !value.is_empty()
        && value
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "-_./:@+,%=".contains(c));
    if plain {
        return value.to_string();
    }
    let mut out = String::from("\"");
    for c in value.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}
