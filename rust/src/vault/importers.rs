//! Vault Importers: Bitwarden JSON, Chrome / Universal CSV, 1Password (.1pux & JSON).
//!
//! Provides high-throughput, memory-safe parsing and batch ingestion of external
//! password manager export formats into NexxPass `NewRecord` structs.

use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::io::{Cursor, Read};

use crate::vault::records::{
    ApiCredentialData, CardData, CustomField, CustomFieldValue, DatabaseData, IdentityData,
    LinkedRecordRef, LoginData, PasskeyData, PasswordHistoryEntry, RecordPlaintext, RecordType,
    RecordUri, SecureNoteData, SecureNoteFormat, SecurityQuestion, SshKeyData, UriMatchMode,
    WifiData,
};

macro_rules! debug_eprintln {
    ($($arg:tt)*) => {
        if cfg!(debug_assertions) {
            eprintln!($($arg)*);
        }
    };
}

/// Supported import format targets.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum ImportFormat {
    AutoDetect,
    BitwardenJson,
    ChromeCsv,
    OnePassword1Pux,
    OnePasswordJson,
    NexxPassJson,
    /// FIDO Credential Exchange Format (CXF 1.0) — the document Android's
    /// Credentials Transfer APIs move between credential providers. Also
    /// accepted as a plain file, since the shape is the published spec.
    Cxf,
}

/// Parsed record ready for batch vault insertion.
#[derive(Debug, Clone, Default)]
pub struct ImportedRecord {
    pub uuid: Option<String>,
    pub title: String,
    pub username: String,
    pub password: String,
    pub url: Option<String>,
    pub notes: Option<String>,
    pub totp_secret: Option<String>,
    pub tags: Vec<String>,
    pub record_type: RecordType,
    pub card: Option<CardData>,
    pub identity: Option<IdentityData>,
    pub uris: Vec<RecordUri>,
    pub folder_name: Option<String>,
    pub favorite: bool,
    pub archived: bool,
    pub created_at: Option<i64>,
    pub updated_at: Option<i64>,
    pub login: Option<LoginData>,
    pub secure_note: Option<SecureNoteData>,
    pub ssh_key: Option<SshKeyData>,
    pub wifi: Option<WifiData>,
    pub database: Option<DatabaseData>,
    pub api_credential: Option<ApiCredentialData>,
    /// Passkey rides alongside the login it belongs to (Bitwarden files its
    /// credentials under `login.fido2Credentials`).
    pub passkey: Option<PasskeyData>,
    pub custom_fields: Vec<CustomField>,
    pub security_questions: Vec<SecurityQuestion>,
    pub password_history: Vec<PasswordHistoryEntry>,
    pub linked_records: Vec<LinkedRecordRef>,
    pub trashed_at: Option<i64>,
}

/// Result summary of an import operation.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct ImportSummary {
    pub total_found: u32,
    pub imported_count: u32,
    pub skipped_count: u32,
    pub errors: Vec<String>,
}

// ── Field helpers (shared by the JSON importers) ───────────────────────────

/// Lowercased, punctuation-stripped spelling of a name, so "Exp Date",
/// "exp_date" and "expdate" all compare as one field.
fn norm(s: &str) -> String {
    s.chars()
        .filter(|c| c.is_ascii_alphanumeric())
        .map(|c| c.to_ascii_lowercase())
        .collect()
}

/// One source field, together with the section it sat under.
///
/// 1Password groups fields into titled `sections`; Bitwarden does not, so
/// `section` stays `None` there.
#[derive(Debug, Clone, Copy)]
struct SourceField<'a> {
    field: &'a serde_json::Value,
    section: Option<&'a str>,
}

impl<'a> SourceField<'a> {
    /// The machine id the source assigned the field.
    fn id(&self) -> &'a str {
        for key in ["id", "name", "t"] {
            if let Some(s) = self
                .field
                .get(key)
                .and_then(|v| v.as_str())
                .map(str::trim)
                .filter(|s| !s.is_empty())
            {
                return s;
            }
        }
        ""
    }

    /// The human title the source gave the field, when it has one.
    fn title(&self) -> Option<&'a str> {
        for key in ["t", "title", "name", "label"] {
            if let Some(s) = self
                .field
                .get(key)
                .and_then(|v| v.as_str())
                .map(str::trim)
                .filter(|s| !s.is_empty())
            {
                return Some(s);
            }
        }
        None
    }

    /// The name a custom field should show: the title when the export
    /// bothered to write one, otherwise the raw id.
    fn name(&self) -> String {
        self.title().unwrap_or_else(|| self.id()).to_string()
    }

    /// Lowercased kind/type of the field: 1PUX `k`, Bitwarden's numeric
    /// `type` (1 = hidden, 2 = boolean), or 1Password JSON's `type` string.
    fn kind(&self) -> String {
        if let Some(k) = self.field.get("k").and_then(|v| v.as_str()) {
            return k.to_ascii_lowercase();
        }
        match self.field.get("type") {
            Some(serde_json::Value::String(s)) => s.to_ascii_lowercase(),
            Some(serde_json::Value::Number(n)) => n.to_string(),
            _ => String::new(),
        }
    }

    /// (display text, raw JSON) for the field's value. See [`field_value`].
    fn value(&self) -> (Option<String>, Option<String>) {
        self.field
            .get("value")
            .or_else(|| self.field.get("v"))
            .map(field_value)
            .unwrap_or_default()
    }

    /// True when the field's id or title is one of `names`, compared
    /// punctuation-insensitively so "Exp Date" matches "expirydate".
    fn matches(&self, names: &[&str]) -> bool {
        let id = norm(self.id());
        let title = norm(self.title().unwrap_or(""));
        names.iter().any(|name| {
            let want = norm(name);
            !want.is_empty() && (id == want || title == want)
        })
    }

    /// True when the field looks like an authenticator secret: the kind says
    /// so (1PUX `k: "totp"`), or its name mentions a one-time password.
    fn is_totp(&self) -> bool {
        if self.kind().contains("totp") {
            return true;
        }
        let name = norm(&self.name());
        name.contains("totp")
            || name.contains("otp")
            || name.contains("onetimepassword")
            || name.contains("2fa")
    }
}

/// The display text of a 1Password *typed* value object:
/// `{"string": "…"}`, `{"concealed": "…"}`, `{"monthYear": 202812}`,
/// `{"creditCardNumber": "…"}` …
fn typed_value_text(value: &serde_json::Value) -> Option<String> {
    if let Some(text) = value.as_str() {
        return Some(text.to_string());
    }
    for key in [
        "string",
        "concealed",
        "totp",
        "url",
        "URL",
        "phone",
        "email_address",
        "email",
        "creditCardNumber",
        "creditCardType",
        "date",
        "monthYear",
        "boolean",
    ] {
        match value.get(key) {
            Some(serde_json::Value::String(s)) => return Some(s.clone()),
            Some(serde_json::Value::Number(n)) => return Some(n.to_string()),
            Some(serde_json::Value::Bool(b)) => return Some(b.to_string()),
            _ => {}
        }
    }
    None
}

/// (display text, raw JSON) for any field value.
///
/// An object the importer does not understand is never flattened into the
/// display text: writing `{"creditCardNumber":"4111…"}` into a password or
/// a custom field is exactly the "imported as plain JSON" failure these
/// helpers exist to prevent. Such a value comes back as raw JSON for
/// [`CustomField::raw_value_json`], with no display text at all.
fn field_value(value: &serde_json::Value) -> (Option<String>, Option<String>) {
    match value {
        serde_json::Value::Null => (None, None),
        serde_json::Value::Bool(b) => (Some(b.to_string()), None),
        serde_json::Value::Number(n) => (Some(n.to_string()), None),
        serde_json::Value::String(s) => (Some(s.clone()), None),
        other => match typed_value_text(other) {
            Some(text) => (Some(text), None),
            None => (None, Some(other.to_string())),
        },
    }
}

/// Fields whose value is a secret, in whichever spelling the source used:
/// Bitwarden's numeric type 1, 1PUX's `concealed`, or a name that can only
/// mean one ("PIN", "CVV", "API Key").
fn is_secret_field(field: &SourceField<'_>) -> bool {
    let kind = field.kind();
    if kind == "1"
        || kind.contains("concealed")
        || kind.contains("secret")
        || kind.contains("password")
    {
        return true;
    }
    const SECRET_NAMES: &[&str] = &[
        "pin",
        "cvv",
        "cvc",
        "cvv2",
        "cvc2",
        "securitycode",
        "secret",
        "password",
        "passphrase",
        "token",
        "apikey",
        "privatekey",
        "clientsecret",
        "refreshtoken",
        "masterpassword",
        "key",
    ];
    SECRET_NAMES.contains(&norm(&field.name()).as_str())
}

/// Types a field's value into the vault's custom-field kind.
fn classify_field_value(field: &SourceField<'_>, text: Option<&str>) -> CustomFieldValue {
    use serde_json::Value;
    let raw = field.field.get("value").or_else(|| field.field.get("v"));
    let text = text.unwrap_or_default().to_string();

    if matches!(raw, Some(Value::Bool(_)))
        || matches!(raw, Some(Value::Object(o)) if o.contains_key("boolean"))
    {
        return CustomFieldValue::Boolean(text.parse().unwrap_or(false));
    }
    if matches!(raw, Some(Value::Number(_))) {
        return CustomFieldValue::Number(text);
    }
    if is_secret_field(field) {
        return CustomFieldValue::Secret(text);
    }
    let kind = field.kind();
    if kind.contains("date") && !kind.contains("monthyear") {
        return CustomFieldValue::Date(text);
    }
    if kind.contains("email") {
        return CustomFieldValue::Email(text);
    }
    if kind.contains("phone") {
        return CustomFieldValue::Phone(text);
    }
    if text.starts_with("http://") || text.starts_with("https://") {
        return CustomFieldValue::Url(text);
    }
    CustomFieldValue::Text(text)
}

/// Turns source fields into vault custom fields, dropping any the caller has
/// already filed into a typed payload (`consumed`) and any it cannot read.
///
/// A value that is an object the importer does not understand is kept in
/// [`CustomField::raw_value_json`] instead of being stringified into the
/// field itself.
fn fields_to_custom_fields<'a>(
    fields: impl IntoIterator<Item = SourceField<'a>>,
    consumed: &[&str],
    source: &str,
) -> Vec<CustomField> {
    let mut out = Vec::new();
    let mut sort_order = 0u32;
    for field in fields {
        if field.matches(consumed) {
            continue;
        }
        let name = field.name();
        if name.trim().is_empty() {
            continue;
        }
        let (text, raw_json) = field.value();
        let text = text.filter(|t| !t.trim().is_empty());
        // Neither display text nor raw JSON means there is nothing to keep.
        if text.is_none() && raw_json.is_none() {
            continue;
        }
        out.push(CustomField {
            name,
            value: classify_field_value(&field, text.as_deref()),
            section: field.section.map(str::to_string),
            sort_order,
            source_type: Some(source.to_string()),
            raw_value_json: raw_json,
        });
        sort_order += 1;
    }
    out
}

/// Bitwarden's `fields[]` → custom fields (that format has no sections).
fn json_custom_fields(value: &serde_json::Value, source: &str) -> Vec<CustomField> {
    let empty = Vec::new();
    let fields = value.as_array().unwrap_or(&empty);
    fields_to_custom_fields(
        fields.iter().map(|f| SourceField {
            field: f,
            section: None,
        }),
        &[],
        source,
    )
}

/// Every field of a 1Password item, in export order: the titled `sections`,
/// then the legacy `details.fields`, then `details.loginFields`.
fn one_password_fields<'a>(details: Option<&'a serde_json::Value>) -> Vec<SourceField<'a>> {
    let mut out = Vec::new();
    let Some(details) = details else {
        return out;
    };
    if let Some(sections) = details.get("sections").and_then(|v| v.as_array()) {
        for section in sections {
            let title = section
                .get("title")
                .and_then(|v| v.as_str())
                .map(str::trim)
                .filter(|t| !t.is_empty());
            if let Some(section_fields) = section.get("fields").and_then(|v| v.as_array()) {
                out.extend(section_fields.iter().map(|f| SourceField {
                    field: f,
                    section: title,
                }));
            }
        }
    }
    for key in ["fields", "loginFields"] {
        if let Some(fields) = details.get(key).and_then(|v| v.as_array()) {
            out.extend(fields.iter().map(|f| SourceField {
                field: f,
                section: None,
            }));
        }
    }
    out
}

/// The text of the first field named in `names`.
fn field_text(fields: &[SourceField<'_>], names: &[&str]) -> Option<String> {
    fields
        .iter()
        .find(|f| f.matches(names))
        .and_then(|f| f.value().0)
}

/// Parses a card expiry / valid-from ("202812", "12/28", "12/2028",
/// "2028-12") into `(month, year)`. Anything unparseable yields
/// `(None, None)` rather than a plausible-but-wrong date.
fn parse_expiry(text: &str) -> (Option<u32>, Option<u32>) {
    let t = text.trim();
    let (month, year) = if t.len() == 6 && t.bytes().all(|b| b.is_ascii_digit()) {
        // 1Password's monthYear: YYYYMM.
        let (year, month) = t.split_at(4);
        (month.to_string(), year.to_string())
    } else if let Some((month, year)) = t.split_once('/') {
        (month.trim().to_string(), year.trim().to_string())
    } else if let Some((year, month)) = t.split_once('-') {
        if year.len() == 4 && year.bytes().all(|b| b.is_ascii_digit()) {
            (month.trim().to_string(), year.trim().to_string())
        } else {
            return (None, None);
        }
    } else {
        return (None, None);
    };

    let Ok(month) = month.parse::<u32>() else {
        return (None, None);
    };
    let Ok(mut year) = year.parse::<u32>() else {
        return (None, None);
    };
    if !(1..=12).contains(&month) || year > 9999 {
        return (None, None);
    }
    if year < 100 {
        year += 2000;
    }
    (Some(month), Some(year))
}

/// Reads bytes `[from, to)` of a mostly-ASCII timestamp as an integer, never
/// panicking on a multi-byte character at a boundary.
fn be_i64(bytes: &[u8], from: usize, to: usize) -> Option<i64> {
    std::str::from_utf8(bytes.get(from..to)?)
        .ok()?
        .trim()
        .parse()
        .ok()
}

/// RFC-3339 timestamp → Unix seconds. Only the shapes real exports emit
/// (`…Z`, `…±HH:MM`, optional fractional seconds); anything else is `None`,
/// so a malformed date never becomes a plausible-but-wrong one.
fn parse_rfc3339_unix(raw: &str) -> Option<i64> {
    let s = raw.trim();
    let b = s.as_bytes();
    if b.len() < 20 || b[4] != b'-' || b[7] != b'-' {
        return None;
    }
    if !matches!(b[10], b'T' | b't' | b' ') || b[13] != b':' || b[16] != b':' {
        return None;
    }
    let year = be_i64(b, 0, 4)?;
    let month = be_i64(b, 5, 7)?;
    let day = be_i64(b, 8, 10)?;
    let hour = be_i64(b, 11, 13)?;
    let minute = be_i64(b, 14, 16)?;
    let second = be_i64(b, 17, 19)?;
    if !(1..=12).contains(&month)
        || !(1..=31).contains(&day)
        || hour > 23
        || minute > 59
        || second > 60
    {
        return None;
    }

    let mut rest = &s[19..];
    if let Some(after) = rest.strip_prefix('.') {
        let digits = after.bytes().take_while(|b| b.is_ascii_digit()).count();
        rest = &after[digits..];
    }
    let offset_minutes = if rest.is_empty() || rest.eq_ignore_ascii_case("Z") {
        0
    } else {
        let ob = rest.as_bytes();
        if ob.len() != 6 || ob[3] != b':' {
            return None;
        }
        let sign = match ob[0] {
            b'+' => 1,
            b'-' => -1,
            _ => return None,
        };
        let hours = be_i64(ob, 1, 3)?;
        let minutes = be_i64(ob, 4, 6)?;
        if hours > 23 || minutes > 59 {
            return None;
        }
        sign * (hours * 60 + minutes)
    };

    Some(
        days_from_civil(year, month, day) * 86_400 + hour * 3600 + minute * 60 + second
            - offset_minutes * 60,
    )
}

/// Days since 1970-01-01 for a proleptic Gregorian date
/// (Howard Hinnant's `days_from_civil`).
fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let mp = (m + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

/// `details.passwordHistory` — 1Password's own record of a login's previous
/// passwords, which used to be dropped on the floor.
fn one_password_password_history(details: Option<&serde_json::Value>) -> Vec<PasswordHistoryEntry> {
    let Some(entries) = details
        .and_then(|d| d.get("passwordHistory"))
        .and_then(|v| v.as_array())
    else {
        return Vec::new();
    };
    entries
        .iter()
        .filter_map(|entry| {
            let password = entry.get("password").and_then(|v| v.as_str())?;
            if password.is_empty() {
                return None;
            }
            let changed_at = entry
                .get("time")
                .and_then(|v| v.as_str())
                .and_then(parse_rfc3339_unix)
                .unwrap_or(0);
            Some(PasswordHistoryEntry {
                password: password.to_string(),
                changed_at,
            })
        })
        .collect()
}

/// Security questions 1Password stored as a question/answer pair of custom
/// fields. Only a field naming a question that is actually followed (within
/// three fields) by one naming an answer is paired; anything less certain
/// stays an ordinary custom field, because a mis-pairing would silently
/// swallow the user's own text.
///
/// Returns the pairs and the ids of the fields they consumed.
fn one_password_security_questions<'a>(
    fields: &'a [SourceField<'_>],
) -> (Vec<SecurityQuestion>, Vec<&'a str>) {
    let mut pairs = Vec::new();
    let mut consumed: Vec<&str> = Vec::new();
    for (i, field) in fields.iter().enumerate() {
        if pairs.len() >= 8 {
            break;
        }
        if !norm(&field.name()).contains("question") {
            continue;
        }
        let Some(question) = field.value().0 else {
            continue;
        };
        if question.trim().is_empty() {
            continue;
        }
        let Some(offset) = fields
            .iter()
            .skip(i + 1)
            .take(3)
            .position(|next| norm(&next.name()).contains("answer"))
        else {
            continue;
        };
        let answer_field = &fields[i + 1 + offset];
        let Some(answer) = answer_field.value().0 else {
            continue;
        };
        consumed.push(field.id());
        consumed.push(answer_field.id());
        pairs.push(SecurityQuestion { question, answer });
    }
    (pairs, consumed)
}

/// Everything an item carries that this importer does not model, flattened
/// into readable fields. Used for source item types with no dedicated
/// payload — the old behaviour dumped the whole item as JSON into the note
/// body, which is unreadable in the app and impossible to fill from.
fn flattened_custom_fields(item: &serde_json::Value, source: &str) -> Vec<CustomField> {
    const STRUCTURED: &[&str] = &[
        "id",
        "uuid",
        "organizationId",
        "folderId",
        "collectionIds",
        "type",
        "category",
        "categoryUuid",
        "name",
        "notes",
        "notesPlain",
        "favorite",
        "favIndex",
        "state",
        "reprompt",
        "fields",
        "sections",
        "loginFields",
        "passwordHistory",
        "creationDate",
        "revisionDate",
        "deletedDate",
        "createdAt",
        "updatedAt",
        "key",
        "overview",
        "details",
        "attachments",
        "uris",
        "tags",
    ];
    let Some(map) = item.as_object() else {
        return Vec::new();
    };
    // Built as owned values first: the SourceField view below borrows them.
    let mut owned: Vec<serde_json::Value> = Vec::new();
    for (key, value) in map {
        if STRUCTURED.contains(&key.as_str()) {
            continue;
        }
        match value {
            serde_json::Value::Object(nested) => {
                for (nested_key, nested_value) in nested {
                    if matches!(
                        nested_value,
                        serde_json::Value::Object(_) | serde_json::Value::Array(_)
                    ) {
                        continue;
                    }
                    owned.push(serde_json::json!({ "name": nested_key, "value": nested_value }));
                }
            }
            serde_json::Value::Array(_) => {}
            _ => owned.push(serde_json::json!({ "name": key, "value": value })),
        }
    }
    fields_to_custom_fields(
        owned.iter().map(|f| SourceField {
            field: f,
            section: None,
        }),
        &[],
        source,
    )
}

/// Parses raw input bytes according to the specified or auto-detected format.
pub fn parse_import_payload(
    payload: &[u8],
    format: ImportFormat,
) -> Result<(Vec<ImportedRecord>, ImportFormat), String> {
    if payload.is_empty() {
        return Err("Import payload is empty".to_string());
    }
    const MAX_IMPORT_BYTES: usize = 100 * 1024 * 1024;
    if payload.len() > MAX_IMPORT_BYTES {
        return Err("Import file is too large. The maximum supported size is 100 MB.".to_string());
    }

    let detected_format = match format {
        ImportFormat::AutoDetect => detect_format(payload)?,
        other => other,
    };
    debug_eprintln!(
        "[import] detected format {:?} ({} bytes)",
        detected_format,
        payload.len()
    );

    let records = match detected_format {
        ImportFormat::BitwardenJson => parse_bitwarden_json(payload)?,
        ImportFormat::ChromeCsv => parse_universal_csv(payload)?,
        ImportFormat::OnePassword1Pux => parse_1password_1pux(payload)?,
        ImportFormat::OnePasswordJson => parse_1password_json(payload)?,
        ImportFormat::NexxPassJson => parse_nexxpass_json(payload)?,
        ImportFormat::Cxf => crate::vault::cxf::parse(payload)?,
        ImportFormat::AutoDetect => unreachable!(),
    };
    debug_eprintln!("[import] parser produced {} records", records.len());

    Ok((records, detected_format))
}

/// Auto-detects the import format from magic bytes and payload content.
fn detect_format(payload: &[u8]) -> Result<ImportFormat, String> {
    // Inspect ZIP contents instead of classifying every ZIP as 1PUX.
    if payload.len() >= 4 && payload[0..4] == [0x50, 0x4B, 0x03, 0x04] {
        let mut archive = zip::ZipArchive::new(Cursor::new(payload))
            .map_err(|e| format!("Invalid ZIP archive: {e}"))?;
        let has_1pux_data = (0..archive.len()).any(|i| {
            archive
                .by_index(i)
                .map(|file| {
                    matches!(
                        file.name().as_deref(),
                        Ok("export.data") | Ok("export.attributes")
                    )
                })
                .unwrap_or(false)
        });
        if has_1pux_data {
            return Ok(ImportFormat::OnePassword1Pux);
        }
        return Err(
            "This ZIP archive is not a supported 1Password export. Proton Pass and Bitwarden ZIP exports are not supported yet."
                .to_string(),
        );
    }

    if let Ok(text) = std::str::from_utf8(payload) {
        let trimmed = text.trim();
        if trimmed.starts_with('{') || trimmed.starts_with('[') {
            if let Ok(v) = serde_json::from_str::<serde_json::Value>(trimmed) {
                if v.get("format").and_then(|f| f.as_str()) == Some("nexxpass")
                    || (v.get("records").is_some() && v.get("folders").is_some())
                {
                    return Ok(ImportFormat::NexxPassJson);
                }
                // CXF first: it shares the top-level `accounts` array with
                // 1Password JSON, but only CXF has the exporter header.
                if crate::vault::cxf::looks_like_cxf(&v) {
                    return Ok(ImportFormat::Cxf);
                }
                if v.get("accounts").is_some()
                    || v.get("vaults")
                        .and_then(|vaults| vaults.as_array())
                        .is_some()
                {
                    return Ok(ImportFormat::OnePasswordJson);
                }
                if v.get("items").is_some()
                    || v.get("folders").is_some()
                    || v.get("encrypted").is_some()
                {
                    return Ok(ImportFormat::BitwardenJson);
                }
            }
        }
        // Check for CSV headers
        let first_line = trimmed.lines().next().unwrap_or("").to_lowercase();
        if first_line.contains(',')
            && (first_line.contains("name")
                || first_line.contains("title")
                || first_line.contains("url")
                || first_line.contains("username")
                || first_line.contains("password"))
        {
            return Ok(ImportFormat::ChromeCsv);
        }
    }

    Err("Could not automatically identify the import file format. Please select the format explicitly.".to_string())
}

// ── NexxPass JSON ──────────────────────────────────────────────────────────

fn parse_nexxpass_json(payload: &[u8]) -> Result<Vec<ImportedRecord>, String> {
    let text = std::str::from_utf8(payload).map_err(|e| format!("Invalid UTF-8: {e}"))?;
    let root: serde_json::Value =
        serde_json::from_str(text).map_err(|e| format!("Invalid JSON: {e}"))?;

    let mut folder_names: HashMap<String, String> = HashMap::new();
    if let Some(folders) = root.get("folders").and_then(|v| v.as_array()) {
        for f in folders {
            if let (Some(uuid), Some(name)) = (
                f.get("uuid").and_then(|v| v.as_str()),
                f.get("name").and_then(|v| v.as_str()),
            ) {
                folder_names.insert(uuid.to_string(), name.to_string());
            }
        }
    }

    let records_val = root
        .get("records")
        .and_then(|v| v.as_array())
        .ok_or_else(|| "NexxPass export is missing 'records' array".to_string())?;

    let mut imported = Vec::with_capacity(records_val.len());
    for val in records_val {
        let pt: RecordPlaintext = serde_json::from_value(val.clone())
            .map_err(|e| format!("Invalid record in NexxPass export: {e}"))?;

        let folder_name = pt
            .folder_uuid
            .as_ref()
            .and_then(|id| folder_names.get(id).cloned());

        let username = pt
            .login
            .as_ref()
            .map(|l| l.username.clone())
            .or_else(|| {
                if pt.record_type == RecordType::Identity {
                    pt.identity.as_ref().map(|i| {
                        if !i.email.is_empty() {
                            i.email.clone()
                        } else {
                            i.full_name.clone()
                        }
                    })
                } else {
                    None
                }
            })
            .unwrap_or_default();

        let password = pt
            .login
            .as_ref()
            .map(|l| l.password.clone())
            .unwrap_or_default();

        let totp_secret = pt.login.as_ref().and_then(|l| l.totp.clone());

        imported.push(ImportedRecord {
            uuid: Some(pt.uuid.clone()),
            title: pt.title.clone(),
            username,
            password,
            url: pt.url.clone(),
            notes: pt.notes.clone(),
            totp_secret,
            tags: pt.tags.clone(),
            record_type: pt.record_type,
            card: pt.card.clone(),
            identity: pt.identity.clone(),
            uris: pt.uris.clone(),
            folder_name,
            favorite: pt.favorite,
            archived: pt.archived,
            created_at: Some(pt.created_at),
            updated_at: Some(pt.updated_at),
            login: pt.login.clone(),
            secure_note: pt.secure_note.clone(),
            ssh_key: pt.ssh_key.clone(),
            wifi: pt.wifi.clone(),
            database: pt.database.clone(),
            api_credential: pt.api_credential.clone(),
            passkey: pt.passkey.clone(),
            custom_fields: pt.custom_fields.clone(),
            security_questions: pt.security_questions.clone(),
            password_history: pt.password_history.clone(),
            linked_records: pt.linked_records.clone(),
            trashed_at: pt.trashed_at,
        });
    }

    Ok(imported)
}

// ── Bitwarden JSON ──────────────────────────────────────────────────────────

fn parse_bitwarden_json(payload: &[u8]) -> Result<Vec<ImportedRecord>, String> {
    let text = std::str::from_utf8(payload).map_err(|e| format!("Invalid UTF-8: {e}"))?;
    let root: serde_json::Value =
        serde_json::from_str(text).map_err(|e| format!("Invalid JSON: {e}"))?;
    if root.get("encrypted").and_then(|v| v.as_bool()) == Some(true) {
        return Err(
            "Encrypted Bitwarden exports are not supported. Export unencrypted JSON and try again."
                .to_string(),
        );
    }

    let items = if let Some(arr) = root.get("items").and_then(|v| v.as_array()) {
        arr
    } else if let Some(arr) = root.as_array() {
        arr
    } else {
        return Err("Bitwarden JSON must contain an 'items' array".to_string());
    };

    let folder_names: HashMap<String, String> = root
        .get("folders")
        .and_then(|v| v.as_array())
        .map(|folders| {
            folders
                .iter()
                .filter_map(|folder| {
                    Some((
                        folder.get("id")?.as_str()?.to_string(),
                        folder.get("name")?.as_str()?.to_string(),
                    ))
                })
                .collect()
        })
        .unwrap_or_default();

    let mut out = Vec::new();
    for item in items {
        let item_start = out.len();
        let title = item
            .get("name")
            .and_then(|v| v.as_str())
            .unwrap_or("Untitled")
            .trim()
            .to_string();
        let notes = item
            .get("notes")
            .and_then(|v| v.as_str())
            .map(|s| s.to_string());
        let item_type = item.get("type").and_then(|v| v.as_u64()).unwrap_or(1);

        let favorite = item
            .get("favorite")
            .and_then(|v| v.as_bool())
            .unwrap_or(false);
        let folder_name = item
            .get("folderId")
            .and_then(|v| v.as_str())
            .and_then(|id| folder_names.get(id))
            .cloned();
        let created_at = item
            .get("creationDate")
            .and_then(|v| v.as_str())
            .and_then(parse_rfc3339_unix);
        let updated_at = item
            .get("revisionDate")
            .and_then(|v| v.as_str())
            .and_then(parse_rfc3339_unix);
        let password_history = bitwarden_password_history(item);
        let item_fields = || {
            json_custom_fields(
                item.get("fields").unwrap_or(&serde_json::Value::Null),
                "bitwarden",
            )
        };

        match item_type {
            1 => {
                // Login
                let login = item.get("login");
                let custom_fields = item_fields();
                let username = login
                    .and_then(|l| l.get("username"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let password = login
                    .and_then(|l| l.get("password"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let totp = login
                    .and_then(|l| l.get("totp"))
                    .and_then(|v| v.as_str())
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty());

                let mut uris = Vec::new();
                if let Some(uri_arr) = login.and_then(|l| l.get("uris")).and_then(|v| v.as_array())
                {
                    for u in uri_arr {
                        if let Some(uri_str) = u
                            .get("uri")
                            .and_then(|v| v.as_str())
                            .map(|s| s.trim())
                            .filter(|s| !s.is_empty())
                        {
                            let match_mode = match u.get("match").and_then(|v| v.as_u64()) {
                                Some(1) => UriMatchMode::Host,
                                Some(2) => UriMatchMode::StartsWith,
                                Some(3) => UriMatchMode::Exact,
                                Some(4) => UriMatchMode::Regex,
                                Some(5) => UriMatchMode::Never,
                                _ => UriMatchMode::Domain,
                            };
                            uris.push(RecordUri {
                                uri: uri_str.to_string(),
                                match_mode,
                                pattern: if match_mode == UriMatchMode::Regex {
                                    uri_str.to_string()
                                } else {
                                    String::new()
                                },
                            });
                        }
                    }
                }
                let primary_url = uris.first().map(|u| u.uri.clone());
                let passkey = login.and_then(bitwarden_passkey);

                out.push(ImportedRecord {
                    title,
                    username,
                    password,
                    url: primary_url,
                    notes,
                    totp_secret: totp,
                    tags: Vec::new(),
                    record_type: RecordType::Login,
                    card: None,
                    identity: None,
                    uris,
                    passkey,
                    custom_fields,
                    password_history: password_history.clone(),
                    ..Default::default()
                });
            }
            2 => {
                // Secure Note
                let body = notes.clone().unwrap_or_default();
                out.push(ImportedRecord {
                    title,
                    username: String::new(),
                    password: String::new(),
                    url: None,
                    notes,
                    totp_secret: None,
                    tags: Vec::new(),
                    record_type: RecordType::SecureNote,
                    card: None,
                    identity: None,
                    uris: Vec::new(),
                    secure_note: Some(SecureNoteData {
                        body,
                        format: SecureNoteFormat::PlainText,
                    }),
                    custom_fields: item_fields(),
                    ..Default::default()
                });
            }
            3 => {
                // Card
                let card = item.get("card");
                let cardholder_name = card
                    .and_then(|c| c.get("cardholderName"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let number = card
                    .and_then(|c| c.get("number"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                // Bitwarden writes these as strings, but hand-edited files and
                // some third-party exporters write numbers — accept both.
                let exp_month = card.and_then(|c| c.get("expMonth")).and_then(json_u32);
                let exp_year = card.and_then(|c| c.get("expYear")).and_then(json_u32);
                let code = card
                    .and_then(|c| c.get("code"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let brand = card
                    .and_then(|c| c.get("brand"))
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string());
                let pin = card
                    .and_then(|c| c.get("pin"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();

                out.push(ImportedRecord {
                    title,
                    username: String::new(),
                    password: String::new(),
                    url: None,
                    notes,
                    totp_secret: None,
                    tags: Vec::new(),
                    record_type: RecordType::Card,
                    card: Some(CardData {
                        cardholder_name,
                        number,
                        exp_month,
                        exp_year,
                        code,
                        brand,
                        pin,
                        valid_from_month: None,
                        valid_from_year: None,
                        card_type: String::new(),
                        billing_identity_uuid: None,
                        billing_address_line1: String::new(),
                        billing_address_line2: String::new(),
                        billing_city: String::new(),
                        billing_region: String::new(),
                        billing_postal_code: String::new(),
                        billing_country: String::new(),
                    }),
                    identity: None,
                    uris: Vec::new(),
                    custom_fields: item_fields(),
                    ..Default::default()
                });
            }
            4 => {
                // Identity
                let id = item.get("identity");
                let get = |keys: &[&str]| -> String {
                    keys.iter()
                        .find_map(|k| id.and_then(|i| i.get(*k)).and_then(|v| v.as_str()))
                        .unwrap_or("")
                        .to_string()
                };
                let first = get(&["firstName"]);
                let middle = get(&["middleName"]);
                let last = get(&["lastName"]);
                let prefix = get(&["title"]);
                let full_name = format!("{first} {middle} {last}")
                    .split_whitespace()
                    .collect::<Vec<_>>()
                    .join(" ");

                let street1 = get(&["address1"]);
                let street2 = get(&["address2"]);
                let street3 = get(&["address3"]);
                let city = get(&["city"]);
                let region = get(&["state"]);
                let postal_code = get(&["postalCode"]);
                let country = get(&["country"]);
                let company = get(&["company"]);
                let email = get(&["email"]);
                let phone = get(&["phone"]);
                let ssn = get(&["ssn"]);
                let passport_number = get(&["passportNumber"]);
                let passport_expiry = get(&["passportExpiryDate"]);
                let license_number = get(&["licenseNumber"]);
                let license_expiry = get(&["licenseExpiryDate"]);

                let emails = if email.is_empty() {
                    Vec::new()
                } else {
                    vec![email.clone()]
                };
                let phones = if phone.is_empty() {
                    Vec::new()
                } else {
                    vec![phone.clone()]
                };

                out.push(ImportedRecord {
                    title,
                    username: String::new(),
                    password: String::new(),
                    url: None,
                    notes,
                    totp_secret: None,
                    tags: Vec::new(),
                    record_type: RecordType::Identity,
                    card: None,
                    identity: Some(IdentityData {
                        email,
                        emails,
                        prefix,
                        full_name,
                        given_name: first,
                        middle_name: middle,
                        family_name: last,
                        street_address: street1,
                        extended_address: street2,
                        address_line3: street3,
                        full_address: String::new(),
                        locality: city,
                        region,
                        country,
                        postal_code,
                        phone,
                        phones,
                        company,
                        ssn,
                        passport_number,
                        license_number,
                        linked_card_uuid: None,
                        date_of_birth: get(&["dateOfBirth", "birthdate"]),
                        gender: get(&["gender"]),
                        pronouns: String::new(),
                        passport_issuing_country: String::new(),
                        passport_issuing_authority: String::new(),
                        passport_issue_date: String::new(),
                        passport_expiry_date: passport_expiry,
                        license_issuing_region: String::new(),
                        license_issue_date: String::new(),
                        license_expiry_date: license_expiry,
                        tax_id: String::new(),
                        emergency_contact_name: String::new(),
                        emergency_contact_relationship: String::new(),
                        emergency_contact_phone: String::new(),
                    }),
                    uris: Vec::new(),
                    custom_fields: item_fields(),
                    ..Default::default()
                });
            }
            5 => {
                let ssh = item.get("sshKey");
                if ssh.is_none() {
                    // A type-5 item without key material still has to survive.
                    push_as_note(&mut out, title, notes, item);
                } else {
                    out.push(ImportedRecord {
                        title,
                        notes,
                        record_type: RecordType::SshKey,
                        ssh_key: Some(SshKeyData {
                            private_key: ssh
                                .and_then(|v| v.get("privateKey"))
                                .and_then(|v| v.as_str())
                                .unwrap_or("")
                                .to_string(),
                            public_key: ssh
                                .and_then(|v| v.get("publicKey"))
                                .and_then(|v| v.as_str())
                                .map(str::to_string),
                            fingerprint: ssh
                                .and_then(|v| v.get("fingerprint"))
                                .and_then(|v| v.as_str())
                                .map(str::to_string),
                            key_type: ssh
                                .and_then(|v| v.get("keyType"))
                                .and_then(|v| v.as_str())
                                .map(str::to_string),
                            comment: ssh
                                .and_then(|v| v.get("comment"))
                                .and_then(|v| v.as_str())
                                .map(str::to_string),
                            passphrase: ssh
                                .and_then(|v| v.get("passphrase"))
                                .and_then(|v| v.as_str())
                                .map(str::to_string),
                        }),
                        custom_fields: item_fields(),
                        ..Default::default()
                    });
                }
            }
            // Item types this importer has no payload for (licenses,
            // anything a newer Bitwarden invents) arrive as a secure note
            // holding the item's own note plus every field it carried —
            // never the raw JSON blob this used to write into the note body.
            _ => push_as_note(&mut out, title, notes, item),
        }
        let record = &mut out[item_start];
        record.favorite = favorite;
        record.folder_name = folder_name.clone();
        if created_at.is_some() {
            record.created_at = created_at;
        }
        if updated_at.is_some() {
            record.updated_at = updated_at;
        }
        if record.password_history.is_empty() {
            record.password_history = password_history.clone();
        }
    }

    Ok(out)
}

/// Files an item this importer cannot model as a secure note, keeping its
/// note text and flattening everything else into custom fields.
fn push_as_note(
    out: &mut Vec<ImportedRecord>,
    title: String,
    notes: Option<String>,
    item: &serde_json::Value,
) {
    let mut custom_fields = json_custom_fields(
        item.get("fields").unwrap_or(&serde_json::Value::Null),
        "bitwarden",
    );
    custom_fields.extend(flattened_custom_fields(item, "bitwarden"));
    let body = notes.clone().unwrap_or_default();
    out.push(ImportedRecord {
        title,
        notes,
        record_type: RecordType::SecureNote,
        secure_note: Some(SecureNoteData {
            body,
            format: SecureNoteFormat::PlainText,
        }),
        custom_fields,
        ..Default::default()
    });
}

/// Bitwarden writes card expiry months/years as strings, but hand-edited
/// files and some third-party exporters write numbers — accept both.
fn json_u32(value: &serde_json::Value) -> Option<u32> {
    match value {
        serde_json::Value::Number(n) => n.as_u64().map(|n| n as u32),
        serde_json::Value::String(s) => s.trim().parse::<u32>().ok(),
        _ => None,
    }
}

/// `item.passwordHistory` — the previous passwords Bitwarden kept for a
/// login, dropped by the importer until now.
fn bitwarden_password_history(item: &serde_json::Value) -> Vec<PasswordHistoryEntry> {
    let Some(entries) = item.get("passwordHistory").and_then(|v| v.as_array()) else {
        return Vec::new();
    };
    entries
        .iter()
        .filter_map(|entry| {
            let password = entry.get("password").and_then(|v| v.as_str())?;
            if password.is_empty() {
                return None;
            }
            let changed_at = entry
                .get("lastUsedDate")
                .and_then(|v| v.as_str())
                .and_then(parse_rfc3339_unix)
                .unwrap_or(0);
            Some(PasswordHistoryEntry {
                password: password.to_string(),
                changed_at,
            })
        })
        .collect()
}

/// Bitwarden files passkeys under `login.fido2Credentials` (plaintext JSON
/// exports — encrypted exports are rejected up front). Only the first
/// credential is taken: Bitwarden allows one passkey per login, and a
/// credential whose key material cannot be represented (wrong curve, still
/// encrypted) is skipped so the login itself still imports.
fn bitwarden_passkey(login: &serde_json::Value) -> Option<PasskeyData> {
    let creds = login.get("fido2Credentials")?.as_array()?;
    let c = creds.first()?;
    let rp_id = crate::vault::fido2::canonical_rp_id(c.get("rpId")?.as_str()?);
    let credential_id = c.get("credentialId")?.as_str()?;

    let curve = c
        .get("keyCurve")
        .and_then(|v| v.as_str())
        .unwrap_or("P-256");
    if !curve.eq_ignore_ascii_case("P-256") {
        debug_eprintln!("[import] bitwarden passkey skipped: unsupported curve {curve}");
        return None;
    }
    let key_encoded = c
        .get("keyValue")
        .or_else(|| c.get("encryptedPrivateKey"))
        .and_then(|v| v.as_str())?;
    let scalar = match crate::vault::fido2::import_p256_scalar(key_encoded) {
        Ok(s) => s,
        Err(e) => {
            debug_eprintln!("[import] bitwarden passkey skipped: {e}");
            return None;
        }
    };
    let cose = match crate::vault::fido2::cose_from_scalar(&scalar) {
        Ok(c) => c,
        Err(e) => {
            debug_eprintln!("[import] bitwarden passkey skipped: {e}");
            return None;
        }
    };

    let sign_count = c
        .get("counter")
        .and_then(|v| v.as_str())
        .and_then(|s| s.parse::<i64>().ok())
        .or_else(|| c.get("counter").and_then(|v| v.as_i64()))
        .unwrap_or(0);
    let discoverable = match c.get("discoverable") {
        Some(serde_json::Value::Bool(b)) => *b,
        Some(serde_json::Value::String(s)) => s.eq_ignore_ascii_case("true"),
        _ => false,
    };

    Some(PasskeyData {
        credential_id: normalize_b64_to_b64u(credential_id),
        rp_id,
        rp_name: str_opt(c, "rpName"),
        user_id: c
            .get("userHandle")
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
            .map(normalize_b64_to_b64u),
        user_name: str_opt(c, "userName"),
        user_display_name: str_opt(c, "userDisplayName"),
        private_key: crate::vault::fido2::b64u_encode(&scalar),
        public_key_cose: crate::vault::fido2::b64u_encode(&cose),
        sign_count,
        discoverable,
        transports: vec!["internal".to_string()],
        // This format carries no PRF secrets; PRF stays off for the passkey.
        prf_cred_with_uv: None,
        prf_cred_without_uv: None,
    })
}

fn str_opt(v: &serde_json::Value, key: &str) -> Option<String> {
    v.get(key)
        .and_then(|x| x.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
}

/// Re-expresses an id exported as standard base64 (Bitwarden, CXF producers
/// that stray from the spec) into the canonical base64url the vault stores —
/// both alphabets decode to the same bytes, but every consumer compares the
/// encoded form. Anything that is not base64 in either alphabet passes
/// through untouched.
pub(crate) fn normalize_b64_to_b64u(raw: &str) -> String {
    use base64::engine::general_purpose::STANDARD_NO_PAD;
    use base64::Engine as _;
    let t = raw.trim();
    let out = if let Ok(bytes) = crate::vault::fido2::b64u_decode(t) {
        crate::vault::fido2::b64u_encode(&bytes)
    } else {
        match STANDARD_NO_PAD.decode(t.trim_end_matches('=')) {
            Ok(bytes) => crate::vault::fido2::b64u_encode(&bytes),
            Err(_) => t.to_string(),
        }
    };
    if out != t {
        // Trace: a stored id that only matches after normalization points at
        // the export side of a credential-id mismatch (see docs/status.md).
        debug_eprintln!("[import] credential id normalized: {t} -> {out}");
    }
    out
}

// ── Chrome & Universal CSV ──────────────────────────────────────────────────

fn parse_universal_csv(payload: &[u8]) -> Result<Vec<ImportedRecord>, String> {
    let mut rdr = csv::ReaderBuilder::new()
        .flexible(true)
        .has_headers(true)
        .trim(csv::Trim::All)
        .from_reader(payload);

    let headers = rdr
        .headers()
        .map_err(|e| format!("Failed to read CSV headers: {e}"))?
        .clone();

    // Map column names to indices
    let mut title_idx = None;
    let mut url_idx = None;
    let mut username_idx = None;
    let mut password_idx = None;
    let mut notes_idx = None;
    let mut totp_idx = None;
    let mut folder_idx = None;
    let mut tags_idx = None;
    let mut favorite_idx = None;

    for (i, h) in headers.iter().enumerate() {
        let name = h.trim().to_lowercase();
        if title_idx.is_none()
            && (name == "name" || name == "title" || name == "entry name" || name == "account")
        {
            title_idx = Some(i);
        } else if url_idx.is_none()
            && (name == "url"
                || name == "uri"
                || name == "website"
                || name == "login_uri"
                || name == "login_url")
        {
            url_idx = Some(i);
        } else if username_idx.is_none()
            && (name == "username"
                || name == "login_username"
                || name == "user"
                || name == "login"
                || name == "email")
        {
            username_idx = Some(i);
        } else if password_idx.is_none()
            && (name == "password" || name == "login_password" || name == "pass")
        {
            password_idx = Some(i);
        } else if notes_idx.is_none()
            && (name == "notes"
                || name == "note"
                || name == "comment"
                || name == "comments"
                || name == "extra")
        {
            notes_idx = Some(i);
        } else if totp_idx.is_none()
            && (name.contains("totp")
                || name.contains("otp")
                || name == "2fa"
                || name == "2fa code"
                || name == "authenticator"
                || name == "secret")
        {
            // `contains`, not equality: Bitwarden's own CSV names the column
            // `login_totp`, and 1Password's `OTPAuth` — exact matching used
            // to drop every 2FA code those exports carried.
            totp_idx = Some(i);
        } else if folder_idx.is_none() && (name == "folder" || name == "collection") {
            folder_idx = Some(i);
        } else if tags_idx.is_none() && (name == "tags" || name == "tag") {
            tags_idx = Some(i);
        } else if favorite_idx.is_none()
            && (name == "favorite" || name == "favourite" || name == "fav")
        {
            favorite_idx = Some(i);
        }
    }
    if title_idx.is_none()
        || (url_idx.is_none() && username_idx.is_none() && password_idx.is_none())
    {
        return Err(
            "Unsupported CSV format. Expected a Google Chrome export with name, url, username, or password columns."
                .to_string(),
        );
    }

    let mut out = Vec::new();
    for result in rdr.records() {
        let record = result.map_err(|e| format!("Invalid CSV row: {e}"))?;

        let raw_title = title_idx
            .and_then(|i| record.get(i))
            .unwrap_or("")
            .trim()
            .to_string();
        let url = url_idx
            .and_then(|i| record.get(i))
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());
        let username = username_idx
            .and_then(|i| record.get(i))
            .unwrap_or("")
            .trim()
            .to_string();
        let password = password_idx
            .and_then(|i| record.get(i))
            .unwrap_or("")
            .to_string();
        let notes = notes_idx
            .and_then(|i| record.get(i))
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());
        let totp_secret = totp_idx
            .and_then(|i| record.get(i))
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());
        let folder_name = folder_idx
            .and_then(|i| record.get(i))
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());
        let tags = tags_idx
            .and_then(|i| record.get(i))
            .map(|s| {
                s.split([',', ';'])
                    .map(|t| t.trim().to_string())
                    .filter(|t| !t.is_empty())
                    .collect::<Vec<_>>()
            })
            .unwrap_or_default();
        let favorite = favorite_idx
            .and_then(|i| record.get(i))
            .map(|s| {
                let v = s.trim().to_lowercase();
                v == "1" || v == "true" || v == "yes"
            })
            .unwrap_or(false);

        let title = if raw_title.is_empty() {
            if let Some(u) = &url {
                u.clone()
            } else if !username.is_empty() {
                username.clone()
            } else {
                "Imported Entry".to_string()
            }
        } else {
            raw_title
        };

        let uris = if let Some(u) = &url {
            vec![RecordUri {
                uri: u.clone(),
                match_mode: UriMatchMode::Domain,
                pattern: String::new(),
            }]
        } else {
            Vec::new()
        };

        out.push(ImportedRecord {
            title,
            username,
            password,
            url,
            notes,
            totp_secret,
            tags,
            folder_name,
            favorite,
            record_type: RecordType::Login,
            card: None,
            identity: None,
            uris,
            ..Default::default()
        });
    }

    if out.is_empty() {
        return Err("The CSV contains no importable password records.".to_string());
    }

    Ok(out)
}

// ── 1Password (.1pux & JSON) ────────────────────────────────────────────────

fn parse_1password_1pux(payload: &[u8]) -> Result<Vec<ImportedRecord>, String> {
    let reader = Cursor::new(payload);
    let mut archive = zip::ZipArchive::new(reader)
        .map_err(|e| format!("Failed to read 1PUX zip archive: {e}"))?;

    for i in 0..archive.len() {
        let file = archive
            .by_index(i)
            .map_err(|e| format!("Error extracting zip file: {e}"))?;
        if file
            .name()
            .map(|n| n == "export.data" || n.ends_with("/export.data"))
            .unwrap_or(false)
        {
            const MAX_DECOMPRESSED_BYTES: u64 = 100 * 1024 * 1024; // 100 MB decompressed limit
            let mut contents = Vec::new();
            file.take(MAX_DECOMPRESSED_BYTES + 1)
                .read_to_end(&mut contents)
                .map_err(|e| format!("Error reading export.data: {e}"))?;
            if contents.len() > MAX_DECOMPRESSED_BYTES as usize {
                return Err(
                    "1PUX export.data exceeds maximum allowed decompressed size (100 MB)"
                        .to_string(),
                );
            }
            return parse_1password_json(&contents);
        }
    }

    Err("1PUX archive does not contain export.data".to_string())
}

fn parse_1password_json(payload: &[u8]) -> Result<Vec<ImportedRecord>, String> {
    let text = std::str::from_utf8(payload).map_err(|e| format!("Invalid UTF-8: {e}"))?;
    let root: serde_json::Value =
        serde_json::from_str(text).map_err(|e| format!("Invalid JSON: {e}"))?;

    let mut raw_items: Vec<(&serde_json::Value, Option<String>)> = Vec::new();
    if let Some(accounts) = root.get("accounts").and_then(|a| a.as_array()) {
        for acc in accounts {
            if let Some(vaults) = acc.get("vaults").and_then(|v| v.as_array()) {
                for vault in vaults {
                    if let Some(items) = vault.get("items").and_then(|i| i.as_array()) {
                        let folder = vault
                            .get("name")
                            .and_then(|v| v.as_str())
                            .map(str::trim)
                            .filter(|name| !name.is_empty())
                            .map(str::to_string);
                        raw_items.extend(items.iter().map(|item| (item, folder.clone())));
                    }
                }
            }
        }
    } else if let Some(vaults) = root.get("vaults").and_then(|v| v.as_array()) {
        for vault in vaults {
            if let Some(items) = vault.get("items").and_then(|i| i.as_array()) {
                let folder = vault
                    .get("name")
                    .and_then(|v| v.as_str())
                    .map(str::trim)
                    .filter(|name| !name.is_empty())
                    .map(str::to_string);
                raw_items.extend(items.iter().map(|item| (item, folder.clone())));
            }
        }
    } else if let Some(items) = root.get("items").and_then(|i| i.as_array()) {
        raw_items.extend(items.iter().map(|item| (item, None)));
    } else if let Some(arr) = root.as_array() {
        raw_items.extend(arr.iter().map(|item| (item, None)));
    } else {
        return Err("No valid 1Password accounts or items found in JSON".to_string());
    }

    let mut out = Vec::new();
    for (item, folder_name) in raw_items {
        let item_start = out.len();
        let overview = item.get("overview");
        let details = item.get("details");
        let category = match item
            .get("category")
            .or_else(|| item.get("categoryUuid"))
            .and_then(|v| v.as_str())
            .unwrap_or("001")
        {
            "002" | "CREDIT_CARD" => "CREDIT_CARD",
            "003" | "SECURE_NOTE" | "NOTE" => "SECURE_NOTE",
            "004" | "IDENTITY" => "IDENTITY",
            "102" | "DATABASE" | "DATABASE_CREDENTIAL" | "DATABASE_SERVER" => "DATABASE",
            "109" | "WIFI" | "WI_FI" | "WIRELESS_ROUTER" => "WIFI",
            "110" | "SERVER" => "DATABASE",
            "112" | "API_CREDENTIAL" | "API_KEY" | "API_TOKEN" => "API_CREDENTIAL",
            "114" | "SSH_KEY" | "SSH" => "SSH_KEY",
            "005" | "001" | "LOGIN" | "PASSWORD" | "111" | "EMAIL_ACCOUNT" => "LOGIN",
            "100" | "101" | "103" | "104" | "105" | "106" | "107" | "108" | "113" | "115" => {
                "SECURE_NOTE"
            }
            // Anything else still has to survive the import. It lands as a
            // secure note carrying every field the export held, rather than
            // the old empty Login, which silently threw the item away.
            _ => "SECURE_NOTE",
        };

        let title = overview
            .and_then(|o| o.get("title"))
            .and_then(|v| v.as_str())
            .unwrap_or("Untitled")
            .trim()
            .to_string();

        let raw_cat = item
            .get("category")
            .or_else(|| item.get("categoryUuid"))
            .and_then(|v| v.as_str())
            .unwrap_or("<missing>");
        debug_eprintln!(
            "[1pux] item raw_category={raw_cat} -> normalized={category} title={title:?}"
        );

        let mut uris = Vec::new();
        if let Some(u) = overview
            .and_then(|o| o.get("url"))
            .and_then(|v| v.as_str())
            .map(|s| s.trim())
            .filter(|s| !s.is_empty())
        {
            uris.push(RecordUri {
                uri: u.to_string(),
                match_mode: UriMatchMode::Domain,
                pattern: String::new(),
            });
        }
        if let Some(urls) = overview
            .and_then(|o| o.get("urls").or_else(|| o.get("URLs")))
            .and_then(|v| v.as_array())
        {
            for u_obj in urls {
                if let Some(u_str) = u_obj
                    .get("url")
                    .or_else(|| u_obj.get("u"))
                    .and_then(|v| v.as_str())
                    .map(|s| s.trim())
                    .filter(|s| !s.is_empty())
                {
                    if !uris.iter().any(|r| r.uri == u_str) {
                        uris.push(RecordUri {
                            uri: u_str.to_string(),
                            match_mode: UriMatchMode::Domain,
                            pattern: String::new(),
                        });
                    }
                }
            }
        }

        // Older interchange exports carry the note in `overview.notes`;
        // 1PUX puts it in `details.notesPlain`. Accept either.
        let notes = details
            .and_then(|d| d.get("notesPlain"))
            .and_then(|v| v.as_str())
            .or_else(|| {
                overview
                    .and_then(|o| o.get("notes"))
                    .and_then(|v| v.as_str())
            })
            .map(str::to_string);

        let fields = one_password_fields(details);

        let favorite = item
            .get("favIndex")
            .and_then(|v| v.as_i64())
            .map(|v| v > 0)
            .unwrap_or(false);
        let archived = item
            .get("state")
            .and_then(|v| v.as_str())
            .map(|v| v.eq_ignore_ascii_case("archived"))
            .unwrap_or(false);
        let tags = overview
            .and_then(|v| v.get("tags"))
            .and_then(|v| v.as_array())
            .map(|values| {
                values
                    .iter()
                    .filter_map(|v| v.as_str().map(str::to_string))
                    .collect::<Vec<_>>()
            })
            .unwrap_or_default();
        let created_at = item
            .get("createdAt")
            .and_then(|v| v.as_str())
            .and_then(parse_rfc3339_unix);
        let updated_at = item
            .get("updatedAt")
            .and_then(|v| v.as_str())
            .and_then(parse_rfc3339_unix);
        let password_history = one_password_password_history(details);
        let (security_questions, question_field_ids) = one_password_security_questions(&fields);

        // Fields already filed into a typed payload must not reappear as
        // custom fields — that is what used to leave a card holding a second,
        // raw-JSON copy of its own number and expiry.
        let consumed: Vec<&str> = question_field_ids;

        match category {
            "SECURE_NOTE" | "NOTE" => {
                let body = notes.clone().unwrap_or_default();
                out.push(ImportedRecord {
                    title,
                    notes: notes.clone(),
                    record_type: RecordType::SecureNote,
                    secure_note: Some(SecureNoteData {
                        body,
                        format: SecureNoteFormat::PlainText,
                    }),
                    custom_fields: fields_to_custom_fields(
                        fields.iter().copied(),
                        &consumed,
                        "1password",
                    ),
                    security_questions,
                    ..Default::default()
                });
            }
            "API_CREDENTIAL" | "API_KEY" | "API_TOKEN" => {
                const API_FIELDS: &[&str] = &[
                    "authtype",
                    "type",
                    "baseurl",
                    "base_url",
                    "url",
                    "header",
                    "headername",
                    "header_name",
                    "scheme",
                    "keyname",
                    "key_name",
                    "name",
                    "key",
                    "keyvalue",
                    "key_value",
                    "username",
                    "user",
                    "password",
                    "token",
                    "apikey",
                    "api_key",
                    "clientid",
                    "client_id",
                    "clientsecret",
                    "client_secret",
                    "refreshtoken",
                    "refresh_token",
                    "scope",
                    "scopes",
                    "audience",
                    "tokenurl",
                    "token_url",
                ];
                let api = ApiCredentialData {
                    auth_type: field_text(&fields, &["authtype", "type"])
                        .unwrap_or_else(|| category.to_ascii_lowercase()),
                    base_url: field_text(&fields, &["baseurl", "base_url", "url"]),
                    header_name: field_text(&fields, &["header", "headername", "header_name"]),
                    scheme: field_text(&fields, &["scheme"]),
                    key_name: field_text(&fields, &["keyname", "key_name", "name"]),
                    key_value: field_text(&fields, &["key", "keyvalue", "key_value"]),
                    username: field_text(&fields, &["username", "user"]),
                    password: field_text(&fields, &["password"]),
                    token: field_text(&fields, &["token", "apikey", "api_key"]),
                    client_id: field_text(&fields, &["clientid", "client_id"]),
                    client_secret: field_text(&fields, &["clientsecret", "client_secret"]),
                    refresh_token: field_text(&fields, &["refreshtoken", "refresh_token"]),
                    scopes: field_text(&fields, &["scope", "scopes"])
                        .map(|v| v.split(',').map(|s| s.trim().to_string()).collect())
                        .unwrap_or_default(),
                    audience: field_text(&fields, &["audience"]),
                    token_url: field_text(&fields, &["tokenurl", "token_url"]),
                    expires_at: None,
                };
                let mut all: Vec<&str> = API_FIELDS.to_vec();
                all.extend_from_slice(&consumed);
                out.push(ImportedRecord {
                    title,
                    notes,
                    record_type: RecordType::ApiCredential,
                    api_credential: Some(api),
                    custom_fields: fields_to_custom_fields(
                        fields.iter().copied(),
                        &all,
                        "1password",
                    ),
                    security_questions,
                    ..Default::default()
                });
            }
            "SSH_KEY" | "SSH" => {
                const SSH_FIELDS: &[&str] = &[
                    "privatekey",
                    "publickey",
                    "fingerprint",
                    "keytype",
                    "type",
                    "comment",
                    "username",
                    "passphrase",
                    "password",
                ];
                let private_key = field_text(&fields, &["privatekey"])
                    .or_else(|| notes.clone())
                    .unwrap_or_default();
                let mut all: Vec<&str> = SSH_FIELDS.to_vec();
                all.extend_from_slice(&consumed);
                out.push(ImportedRecord {
                    title,
                    notes,
                    record_type: RecordType::SshKey,
                    ssh_key: Some(SshKeyData {
                        private_key,
                        public_key: field_text(&fields, &["publickey"]),
                        fingerprint: field_text(&fields, &["fingerprint"]),
                        key_type: field_text(&fields, &["keytype", "type"]),
                        comment: field_text(&fields, &["comment", "username"]),
                        passphrase: field_text(&fields, &["passphrase", "password"]),
                    }),
                    custom_fields: fields_to_custom_fields(
                        fields.iter().copied(),
                        &all,
                        "1password",
                    ),
                    security_questions,
                    ..Default::default()
                });
            }
            "DATABASE" | "DATABASE_CREDENTIAL" | "DATABASE_SERVER" => {
                const DB_FIELDS: &[&str] = &[
                    "engine",
                    "type",
                    "database_type",
                    "host",
                    "server",
                    "port",
                    "database",
                    "dbname",
                    "database_name",
                    "username",
                    "user",
                    "password",
                    "socket",
                    "socket_path",
                    "ssl",
                    "sslmode",
                    "ssl_mode",
                    "connectionstring",
                    "connection_string",
                    "connection",
                ];
                let database = DatabaseData {
                    engine: field_text(&fields, &["engine", "type", "database_type"])
                        .unwrap_or_else(|| "unknown".to_string()),
                    host: field_text(&fields, &["host", "server"]),
                    port: field_text(&fields, &["port"]).and_then(|v| v.parse().ok()),
                    database: field_text(&fields, &["database", "dbname", "database_name"]),
                    username: field_text(&fields, &["username", "user"]),
                    password: field_text(&fields, &["password"]),
                    socket_path: field_text(&fields, &["socket", "socket_path"]),
                    ssl_mode: field_text(&fields, &["ssl", "sslmode", "ssl_mode"]),
                    connection_string: field_text(
                        &fields,
                        &["connectionstring", "connection_string", "connection"],
                    ),
                    options: Vec::new(),
                };
                let mut all: Vec<&str> = DB_FIELDS.to_vec();
                all.extend_from_slice(&consumed);
                out.push(ImportedRecord {
                    title,
                    notes,
                    record_type: RecordType::Database,
                    database: Some(database),
                    custom_fields: fields_to_custom_fields(
                        fields.iter().copied(),
                        &all,
                        "1password",
                    ),
                    security_questions,
                    ..Default::default()
                });
            }
            "WIFI" | "WI_FI" | "WIRELESS_ROUTER" => {
                const WIFI_FIELDS: &[&str] = &[
                    "ssid",
                    "network",
                    "network_name",
                    "security",
                    "encryption",
                    "type",
                    "password",
                    "passphrase",
                    "key",
                    "eap",
                    "eap_method",
                    "phase2",
                    "phase2_method",
                    "identity",
                    "username",
                    "anonymous_identity",
                    "hidden",
                ];
                let wifi = WifiData {
                    ssid: field_text(&fields, &["ssid", "network", "network_name"])
                        .unwrap_or_else(|| title.clone()),
                    security: field_text(&fields, &["security", "encryption", "type"])
                        .unwrap_or_else(|| "unknown".to_string()),
                    password: field_text(&fields, &["password", "passphrase", "key"]),
                    hidden: false,
                    eap_method: field_text(&fields, &["eap", "eap_method"]),
                    phase2_method: field_text(&fields, &["phase2", "phase2_method"]),
                    identity: field_text(&fields, &["identity", "username"]),
                    anonymous_identity: field_text(&fields, &["anonymous_identity"]),
                    ca_certificate_attachment_uuid: None,
                    client_certificate_attachment_uuid: None,
                    private_key_attachment_uuid: None,
                };
                let mut all: Vec<&str> = WIFI_FIELDS.to_vec();
                all.extend_from_slice(&consumed);
                out.push(ImportedRecord {
                    title,
                    notes,
                    record_type: RecordType::Wifi,
                    wifi: Some(wifi),
                    custom_fields: fields_to_custom_fields(
                        fields.iter().copied(),
                        &all,
                        "1password",
                    ),
                    security_questions,
                    ..Default::default()
                });
            }
            "LOGIN" | "PASSWORD" | "EMAIL_ACCOUNT" => {
                // One pass over the whole field pool: `loginFields` (1PUX),
                // `details.fields` (legacy interchange) and any section field
                // all carry the same `designation` / `id` markers.
                let mut username = String::new();
                let mut password = String::new();
                let mut totp_secret = None;

                for f in &fields {
                    let designation = f
                        .field
                        .get("designation")
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_ascii_lowercase();
                    let Some(val) = f.value().0 else { continue };
                    match designation.as_str() {
                        "username" if username.is_empty() => username = val,
                        "password" if password.is_empty() => password = val,
                        "totp" | "otp" | "one-time password" if totp_secret.is_none() => {
                            totp_secret = Some(val)
                        }
                        _ => {
                            if f.matches(&["username"]) && username.is_empty() {
                                username = val;
                            } else if f.matches(&["password"]) && password.is_empty() {
                                password = val;
                            } else if f.is_totp() && totp_secret.is_none() {
                                totp_secret = Some(val);
                            }
                        }
                    }
                }

                let primary_url = uris.first().map(|u| u.uri.clone());
                let mut all: Vec<&str> = vec!["username", "password", "totp", "otp"];
                all.extend_from_slice(&consumed);

                out.push(ImportedRecord {
                    title,
                    username,
                    password,
                    url: primary_url,
                    notes,
                    totp_secret,
                    tags: Vec::new(),
                    record_type: RecordType::Login,
                    card: None,
                    identity: None,
                    uris,
                    custom_fields: fields_to_custom_fields(
                        fields.iter().copied(),
                        &all,
                        "1password",
                    ),
                    security_questions,
                    password_history: password_history.clone(),
                    ..Default::default()
                });
            }
            "CREDIT_CARD" => {
                let mut cardholder_name = String::new();
                let mut number = String::new();
                let mut exp_month = None;
                let mut exp_year = None;
                let mut code = String::new();
                let mut brand = None;
                let mut pin = String::new();
                let mut valid_from_month = None;
                let mut valid_from_year = None;

                for f in &fields {
                    let Some(val) = f.value().0 else { continue };
                    if f.matches(&["cardholder", "cardholdername"]) && cardholder_name.is_empty() {
                        cardholder_name = val;
                    } else if f.matches(&["ccnum", "number", "cardnumber"]) && number.is_empty() {
                        number = val;
                    } else if f.matches(&["cvv", "cvc", "code", "cid", "securitycode"])
                        && code.is_empty()
                    {
                        code = val;
                    } else if f.matches(&["type", "brand", "cardtype"]) && brand.is_none() {
                        brand = Some(val);
                    } else if f.matches(&["pin"]) && pin.is_empty() {
                        pin = val;
                    } else if f.matches(&["validfrom", "starts", "startdate"]) {
                        let (m, y) = parse_expiry(&val);
                        valid_from_month = m;
                        valid_from_year = y;
                    } else if f.matches(&[
                        "expiry",
                        "exp",
                        "expirydate",
                        "expiration",
                        "expirationdate",
                        "validuntil",
                    ]) && exp_month.is_none()
                        && exp_year.is_none()
                    {
                        let (m, y) = parse_expiry(&val);
                        exp_month = m;
                        exp_year = y;
                    }
                }

                const CARD_FIELDS: &[&str] = &[
                    "cardholder",
                    "cardholdername",
                    "ccnum",
                    "number",
                    "cardnumber",
                    "cvv",
                    "cvc",
                    "code",
                    "cid",
                    "securitycode",
                    "type",
                    "brand",
                    "cardtype",
                    "pin",
                    "validfrom",
                    "starts",
                    "startdate",
                    "expiry",
                    "exp",
                    "expirydate",
                    "expiration",
                    "expirationdate",
                    "validuntil",
                ];
                let mut all: Vec<&str> = CARD_FIELDS.to_vec();
                all.extend_from_slice(&consumed);

                out.push(ImportedRecord {
                    title,
                    username: String::new(),
                    password: String::new(),
                    url: None,
                    notes,
                    totp_secret: None,
                    tags: Vec::new(),
                    record_type: RecordType::Card,
                    card: Some(CardData {
                        cardholder_name,
                        number,
                        exp_month,
                        exp_year,
                        code,
                        brand,
                        pin,
                        valid_from_month,
                        valid_from_year,
                        card_type: String::new(),
                        billing_identity_uuid: None,
                        billing_address_line1: String::new(),
                        billing_address_line2: String::new(),
                        billing_city: String::new(),
                        billing_region: String::new(),
                        billing_postal_code: String::new(),
                        billing_country: String::new(),
                    }),
                    identity: None,
                    uris: uris.clone(),
                    custom_fields: fields_to_custom_fields(
                        fields.iter().copied(),
                        &all,
                        "1password",
                    ),
                    security_questions,
                    ..Default::default()
                });
            }
            "IDENTITY" => {
                let mut first = String::new();
                let mut middle = String::new();
                let mut last = String::new();
                let mut prefix = String::new();
                let mut street1 = String::new();
                let mut street2 = String::new();
                let mut street3 = String::new();
                let mut city = String::new();
                let mut state = String::new();
                let mut zip = String::new();
                let mut country = String::new();
                let mut company = String::new();
                let mut emails = Vec::new();
                let mut phones = Vec::new();
                let mut ssn = String::new();
                let mut passport_number = String::new();
                let mut passport_expiry = String::new();
                let mut license_number = String::new();
                let mut license_expiry = String::new();
                let mut date_of_birth = String::new();
                let mut gender = String::new();
                let mut tax_id = String::new();

                for f in &fields {
                    let Some(val) = f.value().0 else { continue };
                    if f.matches(&["firstname", "first_name"]) && first.is_empty() {
                        first = val;
                    } else if f.matches(&["initial", "middlename", "middle_name"])
                        && middle.is_empty()
                    {
                        middle = val;
                    } else if f.matches(&["lastname", "last_name"]) && last.is_empty() {
                        last = val;
                    } else if f.matches(&["title", "prefix"]) && prefix.is_empty() {
                        prefix = val;
                    } else if f.matches(&["street", "address", "address1"]) && street1.is_empty() {
                        street1 = val;
                    } else if f.matches(&[
                        "address2",
                        "address_2",
                        "addressline2",
                        "extendedaddress",
                    ]) && street2.is_empty()
                    {
                        street2 = val;
                    } else if f.matches(&["address3", "addressline3"]) && street3.is_empty() {
                        street3 = val;
                    } else if f.matches(&["city", "locality"]) && city.is_empty() {
                        city = val;
                    } else if f.matches(&["state", "province", "region"]) && state.is_empty() {
                        state = val;
                    } else if f.matches(&["zip", "postalcode", "postal_code", "zipcode"])
                        && zip.is_empty()
                    {
                        zip = val;
                    } else if f.matches(&["country"]) && country.is_empty() {
                        country = val;
                    } else if f.matches(&["company", "org", "organisation", "organization"])
                        && company.is_empty()
                    {
                        company = val;
                    } else if f.matches(&["email", "email_address"]) {
                        if emails.len() < 8 && !emails.contains(&val) {
                            emails.push(val);
                        }
                    } else if f.matches(&[
                        "phone",
                        "defphone",
                        "cellphone",
                        "homephone",
                        "workphone",
                        "mobilephone",
                        "facsimile",
                        "fax",
                    ]) {
                        if phones.len() < 8 && !phones.contains(&val) {
                            phones.push(val);
                        }
                    } else if f.matches(&["ssn", "socialsecurity", "social_security"])
                        && ssn.is_empty()
                    {
                        ssn = val;
                    } else if f.matches(&["tax", "taxid", "tax_id", "ein"]) && tax_id.is_empty() {
                        tax_id = val;
                    } else if f.matches(&["passport", "passportnumber", "passport_number"])
                        && passport_number.is_empty()
                    {
                        passport_number = val;
                    } else if f.matches(&[
                        "passportexpiry",
                        "passportexpirydate",
                        "passport_expiry",
                        "passportexpires",
                    ]) && passport_expiry.is_empty()
                    {
                        passport_expiry = val;
                    } else if f.matches(&["license", "licensenumber", "licence", "drivinglicense"])
                        && license_number.is_empty()
                    {
                        license_number = val;
                    } else if f.matches(&[
                        "licenseexpiry",
                        "licenseexpirydate",
                        "licenceexpiry",
                        "licenseexpirydate",
                    ]) && license_expiry.is_empty()
                    {
                        license_expiry = val;
                    } else if f.matches(&["birthday", "dateofbirth", "dob", "birthdate"])
                        && date_of_birth.is_empty()
                    {
                        date_of_birth = val;
                    } else if f.matches(&["sex", "gender"]) && gender.is_empty() {
                        gender = val;
                    }
                }

                let full_name = format!("{first} {middle} {last}")
                    .split_whitespace()
                    .collect::<Vec<_>>()
                    .join(" ");
                let primary_email = emails.first().cloned().unwrap_or_default();
                let primary_phone = phones.first().cloned().unwrap_or_default();

                const IDENTITY_FIELDS: &[&str] = &[
                    "firstname",
                    "first_name",
                    "initial",
                    "middlename",
                    "middle_name",
                    "lastname",
                    "last_name",
                    "title",
                    "prefix",
                    "street",
                    "address",
                    "address1",
                    "address2",
                    "address_2",
                    "addressline2",
                    "extendedaddress",
                    "address3",
                    "addressline3",
                    "city",
                    "locality",
                    "state",
                    "province",
                    "region",
                    "zip",
                    "postalcode",
                    "postal_code",
                    "zipcode",
                    "country",
                    "company",
                    "org",
                    "organisation",
                    "organization",
                    "email",
                    "email_address",
                    "phone",
                    "defphone",
                    "cellphone",
                    "homephone",
                    "workphone",
                    "mobilephone",
                    "facsimile",
                    "fax",
                    "ssn",
                    "socialsecurity",
                    "social_security",
                    "tax",
                    "taxid",
                    "tax_id",
                    "ein",
                    "passport",
                    "passportnumber",
                    "passport_number",
                    "passportexpiry",
                    "passportexpirydate",
                    "passport_expiry",
                    "passportexpires",
                    "license",
                    "licensenumber",
                    "licence",
                    "drivinglicense",
                    "licenseexpiry",
                    "licenseexpirydate",
                    "licenceexpiry",
                    "birthday",
                    "dateofbirth",
                    "dob",
                    "birthdate",
                    "sex",
                    "gender",
                ];
                let mut all: Vec<&str> = IDENTITY_FIELDS.to_vec();
                all.extend_from_slice(&consumed);

                out.push(ImportedRecord {
                    title,
                    username: String::new(),
                    password: String::new(),
                    url: None,
                    notes,
                    totp_secret: None,
                    tags: Vec::new(),
                    record_type: RecordType::Identity,
                    card: None,
                    identity: Some(IdentityData {
                        email: primary_email,
                        emails,
                        prefix,
                        full_name,
                        given_name: first,
                        middle_name: middle,
                        family_name: last,
                        street_address: street1,
                        extended_address: street2,
                        address_line3: street3,
                        full_address: String::new(),
                        locality: city,
                        region: state,
                        country,
                        postal_code: zip,
                        phone: primary_phone,
                        phones,
                        company,
                        ssn,
                        passport_number,
                        license_number,
                        linked_card_uuid: None,
                        date_of_birth,
                        gender,
                        pronouns: String::new(),
                        passport_issuing_country: String::new(),
                        passport_issuing_authority: String::new(),
                        passport_issue_date: String::new(),
                        passport_expiry_date: passport_expiry,
                        license_issuing_region: String::new(),
                        license_issue_date: String::new(),
                        license_expiry_date: license_expiry,
                        tax_id,
                        emergency_contact_name: String::new(),
                        emergency_contact_relationship: String::new(),
                        emergency_contact_phone: String::new(),
                    }),
                    uris: uris.clone(),
                    custom_fields: fields_to_custom_fields(
                        fields.iter().copied(),
                        &all,
                        "1password",
                    ),
                    security_questions,
                    ..Default::default()
                });
            }
            // Unreachable today — the category is normalised to one of the
            // arms above — but a new mapping must never fall through to an
            // empty record and lose the item's fields.
            other => {
                debug_eprintln!("[1pux] unhandled category {other:?}, filing as a secure note");
                let body = notes.clone().unwrap_or_default();
                out.push(ImportedRecord {
                    title,
                    notes: notes.clone(),
                    record_type: RecordType::SecureNote,
                    secure_note: Some(SecureNoteData {
                        body,
                        format: SecureNoteFormat::PlainText,
                    }),
                    custom_fields: fields_to_custom_fields(
                        fields.iter().copied(),
                        &consumed,
                        "1password",
                    ),
                    security_questions,
                    ..Default::default()
                });
            }
        }
        for record in &mut out[item_start..] {
            record.favorite = favorite;
            record.archived = archived;
            record.tags = tags.clone();
            record.folder_name = folder_name.clone();
            if created_at.is_some() {
                record.created_at = created_at;
            }
            if updated_at.is_some() {
                record.updated_at = updated_at;
            }
            if record.password_history.is_empty() {
                record.password_history = password_history.clone();
            }
        }
    }

    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    #[test]
    fn test_parse_nexxpass_json_preserves_uuid() {
        let nexx_json = r#"{
            "format": "nexxpass",
            "version": 1,
            "records": [
                {
                    "schema_version": 2,
                    "uuid": "test-uuid-12345",
                    "title": "Sync Test",
                    "notes": null,
                    "url": "https://example.com",
                    "tags": [],
                    "favorite": false,
                    "archived": false,
                    "created_at": 1000,
                    "updated_at": 2000,
                    "record_type": "login",
                    "login": {
                        "username": "user",
                        "password": "pass",
                        "totp": null,
                        "uris": []
                    },
                    "uris": [],
                    "custom_fields": [],
                    "security_questions": [],
                    "password_history": [],
                    "linked_records": [],
                    "attachments": []
                }
            ]
        }"#;
        let records = parse_nexxpass_json(nexx_json.as_bytes()).expect("parse nexxpass");
        assert_eq!(records.len(), 1);
        assert_eq!(records[0].uuid.as_deref(), Some("test-uuid-12345"));
        assert_eq!(records[0].title, "Sync Test");
    }

    #[test]
    fn test_parse_bitwarden_json() {
        let bw_json = r#"{
            "encrypted": false,
            "items": [
                {
                    "type": 1,
                    "name": "GitHub Account",
                    "notes": "Work git account",
                    "login": {
                        "username": "octocat",
                        "password": "supersecretpassword",
                        "totp": "otpauth://totp/GitHub:octocat?secret=JBSWY3DPEHPK3PXP",
                        "uris": [
                            { "uri": "https://github.com/login", "match": 0 },
                            { "uri": "https://gist.github.com", "match": null }
                        ]
                    }
                },
                {
                    "type": 3,
                    "name": "Corporate Visa",
                    "notes": "Company card",
                    "card": {
                        "cardholderName": "Octo Cat",
                        "brand": "Visa",
                        "number": "4111111111111111",
                        "expMonth": "12",
                        "expYear": "2028",
                        "code": "123"
                    }
                },
                {
                    "type": 4,
                    "name": "Work Profile",
                    "identity": {
                        "title": "Mr",
                        "firstName": "Octo",
                        "middleName": "The",
                        "lastName": "Cat",
                        "address1": "123 Octo Lane",
                        "city": "San Francisco",
                        "state": "CA",
                        "postalCode": "94107",
                        "country": "US",
                        "company": "GitHub Inc",
                        "email": "octo@github.com",
                        "phone": "555-0199",
                        "ssn": "000-00-0000"
                    }
                },
                {
                    "type": 2,
                    "name": "Server SSH Keys Note",
                    "notes": "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGitHubTestKey"
                }
            ]
        }"#;

        let records =
            parse_bitwarden_json(bw_json.as_bytes()).expect("Bitwarden JSON parse failed");
        assert_eq!(records.len(), 4);

        // Record 1: Login
        assert_eq!(records[0].title, "GitHub Account");
        assert_eq!(records[0].username, "octocat");
        assert_eq!(records[0].password, "supersecretpassword");
        assert_eq!(records[0].url.as_deref(), Some("https://github.com/login"));
        assert_eq!(records[0].uris.len(), 2);
        assert_eq!(
            records[0].totp_secret.as_deref(),
            Some("otpauth://totp/GitHub:octocat?secret=JBSWY3DPEHPK3PXP")
        );
        assert_eq!(records[0].record_type, RecordType::Login);

        // Record 2: Card
        assert_eq!(records[1].title, "Corporate Visa");
        assert_eq!(records[1].record_type, RecordType::Card);
        let card = records[1].card.as_ref().unwrap();
        assert_eq!(card.cardholder_name, "Octo Cat");
        assert_eq!(card.brand.as_deref(), Some("Visa"));
        assert_eq!(card.number, "4111111111111111");
        assert_eq!(card.exp_month, Some(12));
        assert_eq!(card.exp_year, Some(2028));
        assert_eq!(card.code, "123");

        // Record 3: Identity
        assert_eq!(records[2].title, "Work Profile");
        assert_eq!(records[2].record_type, RecordType::Identity);
        let id = records[2].identity.as_ref().unwrap();
        assert_eq!(id.given_name, "Octo");
        assert_eq!(id.family_name, "Cat");
        assert_eq!(id.full_name, "Octo The Cat");
        assert_eq!(id.email, "octo@github.com");
        assert_eq!(id.street_address, "123 Octo Lane");
        assert_eq!(id.locality, "San Francisco");
        assert_eq!(id.region, "CA");
        assert_eq!(id.postal_code, "94107");
        assert_eq!(id.company, "GitHub Inc");
        assert_eq!(id.ssn, "000-00-0000");

        // Record 4: Secure Note
        assert_eq!(records[3].title, "Server SSH Keys Note");
        assert_eq!(records[3].record_type, RecordType::SecureNote);
        assert_eq!(
            records[3]
                .secure_note
                .as_ref()
                .map(|note| note.body.as_str()),
            Some("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGitHubTestKey")
        );
        assert_eq!(
            records[3].notes.as_deref(),
            Some("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGitHubTestKey")
        );
    }

    #[test]
    fn test_parse_universal_csv() {
        let csv_data = "\
name,url,username,password,note,totp
Google Account,https://accounts.google.com,user@gmail.com,secret123,\"Personal Google account\",JBSWY3DPEHPK3PXP
Netflix,https://netflix.com,netflix_fan,stream99,,
";
        let records = parse_universal_csv(csv_data.as_bytes()).expect("CSV parse failed");
        assert_eq!(records.len(), 2);

        assert_eq!(records[0].title, "Google Account");
        assert_eq!(
            records[0].url.as_deref(),
            Some("https://accounts.google.com")
        );
        assert_eq!(records[0].username, "user@gmail.com");
        assert_eq!(records[0].password, "secret123");
        assert_eq!(records[0].notes.as_deref(), Some("Personal Google account"));
        assert_eq!(records[0].totp_secret.as_deref(), Some("JBSWY3DPEHPK3PXP"));

        assert_eq!(records[1].title, "Netflix");
        assert_eq!(records[1].url.as_deref(), Some("https://netflix.com"));
        assert_eq!(records[1].username, "netflix_fan");
        assert_eq!(records[1].password, "stream99");
    }

    #[test]
    fn test_rejects_unrelated_csv() {
        let result = parse_universal_csv(b"first,last,department\nAda,Lovelace,Engineering\n");
        assert!(result
            .expect_err("unrelated CSV must be rejected")
            .contains("Unsupported CSV format"));
    }

    #[test]
    fn test_rejects_empty_supported_csv() {
        let result = parse_universal_csv(b"name,url,username,password\n");
        assert!(result
            .expect_err("empty password CSV must be rejected")
            .contains("no importable"));
    }

    #[test]
    fn test_parse_1password_json() {
        let op_json = r#"{
            "accounts": [
                {
                    "vaults": [
                        {
                            "items": [
                                {
                                    "category": "LOGIN",
                                    "overview": {
                                        "title": "Stripe Dashboard",
                                        "url": "https://dashboard.stripe.com/login",
                                        "notes": "Stripe production"
                                    },
                                    "details": {
                                        "fields": [
                                            { "designation": "username", "value": "admin@stripe.com" },
                                            { "designation": "password", "value": "p@ssword123!" },
                                            { "id": "totp", "value": "otpauth://totp/Stripe:admin@stripe.com?secret=HXDMVJECJJWSRB3HWIZR4IFUGFTMXBOZ" }
                                        ]
                                    }
                                },
                                {
                                    "category": "CREDIT_CARD",
                                    "overview": { "title": "Corporate Amex" },
                                    "details": {
                                        "fields": [
                                            { "id": "cardholder", "value": "Jane Developer" },
                                            { "id": "ccnum", "value": "378282246310005" },
                                            { "id": "expiry", "value": "202711" },
                                            { "id": "cvv", "value": "1234" },
                                            { "id": "type", "value": "Amex" }
                                        ]
                                    }
                                }
                            ]
                        }
                    ]
                }
            ]
        }"#;

        let records =
            parse_1password_json(op_json.as_bytes()).expect("1Password JSON parse failed");
        assert_eq!(records.len(), 2);

        assert_eq!(records[0].title, "Stripe Dashboard");
        assert_eq!(records[0].username, "admin@stripe.com");
        assert_eq!(records[0].password, "p@ssword123!");
        assert_eq!(
            records[0].url.as_deref(),
            Some("https://dashboard.stripe.com/login")
        );
        assert_eq!(
            records[0].totp_secret.as_deref(),
            Some("otpauth://totp/Stripe:admin@stripe.com?secret=HXDMVJECJJWSRB3HWIZR4IFUGFTMXBOZ")
        );

        assert_eq!(records[1].title, "Corporate Amex");
        assert_eq!(records[1].record_type, RecordType::Card);
        let card = records[1].card.as_ref().unwrap();
        assert_eq!(card.cardholder_name, "Jane Developer");
        assert_eq!(card.number, "378282246310005");
        assert_eq!(card.exp_year, Some(2027));
        assert_eq!(card.exp_month, Some(11));
        assert_eq!(card.code, "1234");
        assert_eq!(card.brand.as_deref(), Some("Amex"));
    }

    #[test]
    fn test_parse_1password_typed_credentials() {
        let json = br#"{
            "items": [
                {
                    "category": "SECURE_NOTE",
                    "overview": {"title": "Recovery codes"},
                    "details": {"notesPlain": "one\ntwo"}
                },
                {
                    "category": "API_KEY",
                    "overview": {"title": "Deploy API"},
                    "details": {"fields": [
                        {"id": "base_url", "value": "https://api.example.test"},
                        {"id": "key", "value": "secret-key", "type": "concealed"}
                    ]}
                },
                {
                    "category": "SSH_KEY",
                    "overview": {"title": "Production SSH"},
                    "details": {"fields": [
                        {"id": "private_key", "value": "PRIVATE KEY"},
                        {"id": "passphrase", "value": "pass"}
                    ]}
                },
                {
                    "category": "DATABASE",
                    "overview": {"title": "Production DB"},
                    "details": {"fields": [
                        {"id": "engine", "value": "postgresql"},
                        {"id": "host", "value": "db.example.test"},
                        {"id": "port", "value": "5432"},
                        {"id": "username", "value": "app"}
                    ]}
                },
                {
                    "category": "WIFI",
                    "overview": {"title": "Office Wi-Fi"},
                    "details": {"fields": [
                        {"id": "ssid", "value": "Office"},
                        {"id": "password", "value": "wifi-pass"},
                        {"id": "security", "value": "WPA2"}
                    ]}
                }
            ]
        }"#;

        let records = parse_1password_json(json).expect("typed 1Password JSON parse failed");
        assert_eq!(records.len(), 5);
        assert_eq!(records[0].record_type, RecordType::SecureNote);
        assert_eq!(
            records[0]
                .secure_note
                .as_ref()
                .map(|note| note.body.as_str()),
            Some("one\ntwo")
        );
        assert_eq!(records[1].record_type, RecordType::ApiCredential);
        assert_eq!(
            records[1]
                .api_credential
                .as_ref()
                .and_then(|api| api.base_url.as_deref()),
            Some("https://api.example.test")
        );
        assert_eq!(records[2].record_type, RecordType::SshKey);
        assert_eq!(records[3].record_type, RecordType::Database);
        assert_eq!(records[4].record_type, RecordType::Wifi);
        assert_eq!(
            records[4].wifi.as_ref().map(|wifi| wifi.ssid.as_str()),
            Some("Office")
        );
    }

    #[test]
    fn test_parse_1password_1pux_zip() {
        let op_json = r#"{
            "accounts": [{
                "vaults": [{
                    "items": [{
                        "category": "LOGIN",
                        "overview": { "title": "Amazon", "url": "https://amazon.com" },
                        "details": {
                            "loginFields": [
                                { "designation": "username", "value": "buyer@amazon.com" },
                                { "designation": "password", "value": "prime123" }
                            ]
                        }
                    }]
                }]
            }]
        }"#;

        // Create a structurally accurate minimal 1PUX archive.
        let mut zip_buf = Vec::new();
        {
            let mut zip = zip::ZipWriter::new(std::io::Cursor::new(&mut zip_buf));
            let options = zip::write::SimpleFileOptions::default()
                .compression_method(zip::CompressionMethod::Deflated);
            zip.start_file("export.data", options).unwrap();
            zip.write_all(op_json.as_bytes()).unwrap();
            zip.finish().unwrap();
        }

        // Auto-detect format
        let detected = detect_format(&zip_buf);
        assert_eq!(detected, Ok(ImportFormat::OnePassword1Pux));

        let records = parse_1password_1pux(&zip_buf).expect("1PUX zip parse failed");
        assert_eq!(records.len(), 1);
        assert_eq!(records[0].title, "Amazon");
        assert_eq!(records[0].username, "buyer@amazon.com");
        assert_eq!(records[0].password, "prime123");
        assert_eq!(records[0].url.as_deref(), Some("https://amazon.com"));
    }

    #[test]
    fn test_detect_format_tells_cxf_from_1password_json() {
        // Both documents carry a top-level `accounts` array; only CXF has
        // the exporter header, and the CXF probe must run first.
        let cxf = br#"{
            "version": { "major": 1, "minor": 0 },
            "exporterRpId": "source.example.com",
            "exporterDisplayName": "Source Manager",
            "timestamp": 1705228800,
            "accounts": [{ "id": "abc", "username": "", "email": "", "items": [] }]
        }"#;
        assert_eq!(detect_format(cxf), Ok(ImportFormat::Cxf));

        let one_password = br#"{
            "accounts": [{ "vaults": [] }],
            "encrypted": false
        }"#;
        assert_eq!(
            detect_format(one_password),
            Ok(ImportFormat::OnePasswordJson)
        );

        // And the dispatch runs the CXF parser, not the 1Password one.
        let (records, detected) =
            parse_import_payload(cxf, ImportFormat::AutoDetect).expect("cxf parse");
        assert_eq!(detected, ImportFormat::Cxf);
        assert!(records.is_empty());
    }

    #[test]
    fn test_parse_realistic_1password_category_and_typed_fields() {
        let json = br#"{
            "accounts": [{
                "vaults": [{
                    "items": [{
                        "categoryUuid": "002",
                        "favIndex": 1,
                        "overview": {
                            "title": "Corporate Visa",
                            "urls": [{"url": "https://payments.example.test", "label": "Portal"}],
                            "tags": ["work", "finance"]
                        },
                        "details": {
                            "sections": [{
                                "fields": [
                                    {"id": "cardholder", "value": {"string": "Ada Lovelace"}},
                                    {"id": "ccnum", "value": {"creditCardNumber": "4111111111111111"}},
                                    {"id": "cvv", "value": {"concealed": "123"}},
                                    {"id": "expiry", "value": {"monthYear": 202812}}
                                ]
                            }]
                        }
                    }]
                }]
            }]
        }"#;

        let records = parse_1password_json(json).expect("realistic 1Password parse failed");
        assert_eq!(records.len(), 1);
        assert_eq!(records[0].record_type, RecordType::Card);
        assert!(records[0].favorite);
        assert_eq!(records[0].tags, vec!["work", "finance"]);
        assert_eq!(records[0].uris[0].uri, "https://payments.example.test");
        let card = records[0].card.as_ref().unwrap();
        assert_eq!(card.cardholder_name, "Ada Lovelace");
        assert_eq!(card.number, "4111111111111111");
        assert_eq!(card.code, "123");
        assert_eq!(card.exp_month, Some(12));
        assert_eq!(card.exp_year, Some(2028));
    }

    // ── Bitwarden passkeys (fido2Credentials) ────────────────────────────────

    /// A real unencrypted PKCS8 `ECPrivateKey` (P-256) around `scalar` —
    /// the shape WebAuthn's `exportKey("pkcs8")` produces and Bitwarden's
    /// plaintext exports carry as `keyValue`. Delegates to the production
    /// encoder so the two can never drift.
    fn pkcs8_p256(scalar: &[u8]) -> Vec<u8> {
        crate::vault::fido2::pkcs8_from_scalar(scalar).expect("scalar")
    }

    #[test]
    fn test_bitwarden_json_imports_passkey_on_login() {
        use base64::engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD};
        use base64::Engine as _;

        let scalar = [7u8; 32];
        let pkcs8 = pkcs8_p256(&scalar);
        // Bytes whose standard base64 uses '+', '/' and '=' padding — the
        // alphabet mismatch the normaliser must erase.
        let credential_bytes = [0xff, 0xee, 0xdd, 0xcc, 0x05];
        let user_handle_bytes = [0x01, 0x02, 0x03, 0x04, 0x05, 0x06];

        let json = serde_json::json!({
            "encrypted": false,
            "items": [{
                "type": 1,
                "name": "GitHub Account",
                "login": {
                    "username": "octocat",
                    "password": "supersecretpassword",
                    "uris": [{ "uri": "https://github.com" }],
                    "fido2Credentials": [{
                        "credentialId": STANDARD.encode(credential_bytes),
                        "keyType": "public-key",
                        "keyAlgorithm": "ECDSA",
                        "keyCurve": "P-256",
                        "keyValue": STANDARD.encode(&pkcs8),
                        "rpId": "github.com",
                        "rpName": "GitHub",
                        "userHandle": STANDARD.encode(user_handle_bytes),
                        "userName": "octocat@example.com",
                        "userDisplayName": "Octo Cat",
                        "counter": "7",
                        "discoverable": "true"
                    }]
                }
            }]
        })
        .to_string();

        let records = parse_bitwarden_json(json.as_bytes()).expect("parse");
        assert_eq!(records.len(), 1);
        let rec = &records[0];
        // The login itself is untouched by the credential.
        assert_eq!(rec.record_type, RecordType::Login);
        assert_eq!(rec.username, "octocat");
        assert_eq!(rec.password, "supersecretpassword");

        let pk = rec.passkey.as_ref().expect("passkey imported");
        assert_eq!(pk.rp_id, "github.com");
        assert_eq!(pk.rp_name.as_deref(), Some("GitHub"));
        assert_eq!(pk.user_name.as_deref(), Some("octocat@example.com"));
        assert_eq!(pk.user_display_name.as_deref(), Some("Octo Cat"));
        assert_eq!(pk.sign_count, 7);
        assert!(pk.discoverable);
        // Standard base64 comes out as canonical base64url…
        assert_eq!(pk.credential_id, URL_SAFE_NO_PAD.encode(credential_bytes));
        assert_ne!(pk.credential_id, STANDARD.encode(credential_bytes));
        assert_eq!(
            pk.user_id.as_deref(),
            Some(URL_SAFE_NO_PAD.encode(user_handle_bytes).as_str())
        );
        // …and the key round-trips to the raw scalar with a matching COSE.
        assert_eq!(pk.private_key, crate::vault::fido2::b64u_encode(&scalar));
        assert_eq!(
            pk.public_key_cose,
            crate::vault::fido2::b64u_encode(
                &crate::vault::fido2::cose_from_scalar(&scalar).expect("cose")
            )
        );
    }

    #[test]
    fn test_bitwarden_json_unusable_passkey_key_keeps_login() {
        for (key_value, label) in [
            ("2.abc|still-encrypted", "encrypted blob"),
            ("not base64 !!", "invalid base64"),
        ] {
            let json = serde_json::json!({
                "encrypted": false,
                "items": [{
                    "type": 1,
                    "name": "Example",
                    "login": {
                        "username": "ada",
                        "password": "pw",
                        "fido2Credentials": [{
                            "credentialId": "AQID",
                            "keyCurve": "P-256",
                            "keyValue": key_value,
                            "rpId": "example.com"
                        }]
                    }
                }]
            })
            .to_string();

            let records = parse_bitwarden_json(json.as_bytes()).expect("parse");
            assert_eq!(records.len(), 1, "{label}");
            assert!(
                records[0].passkey.is_none(),
                "unusable key ({label}) must not produce a credential"
            );
            assert_eq!(records[0].password, "pw", "{label}");
        }
    }

    #[test]
    fn test_bitwarden_json_non_p256_curve_is_skipped() {
        let scalar = [9u8; 32];
        let json = serde_json::json!({
            "encrypted": false,
            "items": [{
                "type": 1,
                "name": "Example",
                "login": {
                    "username": "ada",
                    "password": "pw",
                    "fido2Credentials": [{
                        "credentialId": "AQID",
                        "keyCurve": "K-256",
                        "keyValue": crate::vault::fido2::b64u_encode(&scalar),
                        "rpId": "example.com"
                    }]
                }
            }]
        })
        .to_string();

        let records = parse_bitwarden_json(json.as_bytes()).expect("parse");
        assert_eq!(records.len(), 1);
        assert!(records[0].passkey.is_none());
        assert_eq!(records[0].password, "pw");
    }

    // ── Import fidelity: typed payloads must not leak back as raw JSON ──────

    /// Collects every custom-field value as text, so a test can assert none
    /// of them is a stringified JSON object.
    fn custom_field_values(records: &[ImportedRecord]) -> Vec<String> {
        records
            .iter()
            .flat_map(|r| r.custom_fields.iter())
            .map(|f| match &f.value {
                CustomFieldValue::Text(v)
                | CustomFieldValue::Secret(v)
                | CustomFieldValue::Url(v)
                | CustomFieldValue::Email(v)
                | CustomFieldValue::Date(v)
                | CustomFieldValue::Phone(v)
                | CustomFieldValue::Number(v) => v.clone(),
                CustomFieldValue::Boolean(v) => v.to_string(),
            })
            .collect()
    }

    #[test]
    fn test_1pux_card_does_not_duplicate_itself_as_raw_json() {
        // The exact shape a real 1PUX export writes: typed value objects,
        // field ids that are not human names, and titled sections.
        let json = br#"{
            "accounts": [{
                "vaults": [{
                    "name": "Private",
                    "items": [{
                        "categoryUuid": "002",
                        "overview": {"title": "Corporate Visa"},
                        "details": {
                            "notesPlain": "shared team card",
                            "sections": [
                                {
                                    "id": "1",
                                    "title": "card details",
                                    "fields": [
                                        {"id": "cardholder", "t": "cardholder", "v": {"string": "Ada Lovelace"}, "k": "string"},
                                        {"id": "ccnum", "t": "number", "v": {"creditCardNumber": "4111111111111111"}, "k": "creditCardNumber"},
                                        {"id": "exp", "t": "expiry", "v": {"monthYear": 202812}, "k": "monthYear"},
                                        {"id": "cvv", "t": "CVV", "v": {"concealed": "123"}, "k": "concealed"},
                                        {"id": "type", "t": "type", "v": {"creditCardType": "visa"}, "k": "creditCardType"}
                                    ]
                                },
                                {
                                    "id": "2",
                                    "title": "billing",
                                    "fields": [
                                        {"id": "address", "t": "billing address", "v": {"string": "1 Infinite Loop"}, "k": "string"},
                                        {"id": "weird", "t": "weird", "v": {"blob": {"a": 1}}, "k": "string"}
                                    ]
                                }
                            ]
                        }
                    }]
                }]
            }]
        }"#;

        let records = parse_1password_json(json).expect("1PUX card parse failed");
        assert_eq!(records.len(), 1);
        let card = records[0].card.as_ref().expect("card payload");
        assert_eq!(card.cardholder_name, "Ada Lovelace");
        assert_eq!(card.number, "4111111111111111");
        assert_eq!(card.exp_month, Some(12));
        assert_eq!(card.exp_year, Some(2028));
        assert_eq!(card.code, "123");
        assert_eq!(card.brand.as_deref(), Some("visa"));
        assert_eq!(records[0].notes.as_deref(), Some("shared team card"));
        assert_eq!(records[0].folder_name.as_deref(), Some("Private"));

        // The card's own fields must not reappear as custom fields…
        let names: Vec<String> = records[0]
            .custom_fields
            .iter()
            .map(|f| norm(&f.name))
            .collect();
        for consumed in ["cardholder", "number", "cvv", "expiry", "type"] {
            assert!(
                !names.contains(&norm(consumed)),
                "card field {consumed:?} leaked into custom fields: {names:?}"
            );
        }

        // …and the one field that is *not* card data survives, named by its
        // human title and filed under its section.
        assert_eq!(records[0].custom_fields.len(), 2);
        let address = records[0]
            .custom_fields
            .iter()
            .find(|f| f.name == "billing address")
            .expect("billing address custom field");
        assert_eq!(address.section.as_deref(), Some("billing"));
        assert!(matches!(address.value, CustomFieldValue::Text(ref v) if v == "1 Infinite Loop"));

        // An object the importer cannot read is kept as raw JSON metadata —
        // never stringified into the field a user would read or copy.
        let weird = records[0]
            .custom_fields
            .iter()
            .find(|f| f.name == "weird")
            .expect("unrecognised object field");
        assert!(weird
            .raw_value_json
            .as_deref()
            .is_some_and(|r| r.contains("blob")));

        // Nothing anywhere in this record may read as a JSON blob.
        for value in custom_field_values(&records) {
            assert!(
                !value.trim_start().starts_with('{') && !value.trim_start().starts_with('['),
                "custom field value is raw JSON: {value:?}"
            );
        }
    }

    #[test]
    fn test_1pux_login_keeps_totp_history_and_section_fields() {
        let json = br#"{
            "items": [{
                "category": "LOGIN",
                "overview": {"title": "GitHub", "url": "https://github.com"},
                "details": {
                    "loginFields": [
                        {"id": "username", "designation": "username", "type": "T", "value": {"string": "ada@example.com"}},
                        {"id": "password", "designation": "password", "type": "P", "value": {"concealed": "hunter2"}},
                        {"id": "totp", "designation": "otp", "type": "concealed", "value": {"totp": "JBSWY3DPEHPK3PXP"}}
                    ],
                    "sections": [{
                        "id": "s1",
                        "title": "work details",
                        "fields": [{"id": "team", "t": "team", "v": {"string": "platform"}, "k": "string"}]
                    }],
                    "passwordHistory": [
                        {"time": "2024-03-01T12:30:00Z", "password": "old-pw"},
                        {"time": "not-a-date", "password": "older-pw"}
                    ]
                }
            }]
        }"#;

        let records = parse_1password_json(json).expect("1PUX login parse failed");
        let login = &records[0];
        assert_eq!(login.username, "ada@example.com");
        assert_eq!(login.password, "hunter2");
        assert_eq!(login.totp_secret.as_deref(), Some("JBSWY3DPEHPK3PXP"));

        // Previous passwords are imported, and an unparseable timestamp
        // becomes 0 rather than a wrong-but-plausible date.
        assert_eq!(login.password_history.len(), 2);
        assert_eq!(login.password_history[0].password, "old-pw");
        assert!(login.password_history[0].changed_at > 1_700_000_000);
        assert_eq!(login.password_history[1].password, "older-pw");
        assert_eq!(login.password_history[1].changed_at, 0);

        // Credentials are consumed; the section field survives with its title
        // and its section name.
        let field = login
            .custom_fields
            .iter()
            .find(|f| f.name == "team")
            .expect("team custom field");
        assert_eq!(field.section.as_deref(), Some("work details"));
        assert!(matches!(field.value, CustomFieldValue::Text(ref v) if v == "platform"));
        let names: Vec<String> = login.custom_fields.iter().map(|f| norm(&f.name)).collect();
        for consumed in ["username", "password", "totp"] {
            assert!(
                !names.contains(&norm(consumed)),
                "{consumed} leaked: {names:?}"
            );
        }
    }

    #[test]
    fn test_1pux_unknown_category_keeps_its_fields() {
        let json = br#"{
            "items": [{
                "categoryUuid": "199",
                "overview": {"title": "Loyalty card"},
                "details": {
                    "notesPlain": "points balance 1200",
                    "sections": [{
                        "id": "1",
                        "title": "reward",
                        "fields": [{"id": "member", "t": "member number", "v": {"string": "NL-42"}, "k": "string"}]
                    }]
                }
            }]
        }"#;

        let records = parse_1password_json(json).expect("unknown category parse failed");
        assert_eq!(records[0].record_type, RecordType::SecureNote);
        assert_eq!(records[0].notes.as_deref(), Some("points balance 1200"));
        assert_eq!(
            records[0].secure_note.as_ref().map(|n| n.body.as_str()),
            Some("points balance 1200")
        );
        assert!(
            records[0]
                .custom_fields
                .iter()
                .any(|f| f.name == "member number"
                    && matches!(f.value, CustomFieldValue::Text(ref v) if v == "NL-42")),
            "unknown-category item lost its fields: {:?}",
            records[0].custom_fields
        );
    }

    #[test]
    fn test_1pux_security_questions_are_paired_not_dumped() {
        let json = br#"{
            "items": [{
                "category": "LOGIN",
                "overview": {"title": "Bank"},
                "details": {
                    "loginFields": [
                        {"id": "username", "designation": "username", "value": {"string": "ada"}},
                        {"id": "password", "designation": "password", "value": {"concealed": "pw"}}
                    ],
                    "sections": [{
                        "id": "1",
                        "title": "security",
                        "fields": [
                            {"id": "sec1", "t": "Question 1", "v": {"string": "First school?"}, "k": "string"},
                            {"id": "sec2", "t": "Answer 1", "v": {"concealed": "St Marys"}, "k": "concealed"}
                        ]
                    }]
                }
            }]
        }"#;

        let records = parse_1password_json(json).expect("security question parse failed");
        assert_eq!(records[0].security_questions.len(), 1);
        assert_eq!(records[0].security_questions[0].question, "First school?");
        assert_eq!(records[0].security_questions[0].answer, "St Marys");
        let names: Vec<String> = records[0]
            .custom_fields
            .iter()
            .map(|f| norm(&f.name))
            .collect();
        assert!(!names.contains(&"question1".to_string()), "{names:?}");
        assert!(!names.contains(&"answer1".to_string()), "{names:?}");
    }

    #[test]
    fn test_1pux_created_and_updated_timestamps_are_imported() {
        let json = br#"{
            "items": [{
                "category": "SECURE_NOTE",
                "createdAt": "2023-05-04T10:20:30Z",
                "updatedAt": "2024-06-05T11:22:33Z",
                "overview": {"title": "Note"},
                "details": {"notesPlain": "body"}
            }]
        }"#;

        let records = parse_1password_json(json).expect("timestamp parse failed");
        let created = records[0].created_at.expect("created_at");
        let updated = records[0].updated_at.expect("updated_at");
        assert!(
            created > 1_680_000_000 && created < 1_700_000_000,
            "{created}"
        );
        assert!(
            updated > 1_717_000_000 && updated < 1_720_000_000,
            "{updated}"
        );
    }

    // ── Bitwarden fidelity ──────────────────────────────────────────────────

    #[test]
    fn test_bitwarden_card_keeps_pin_and_numeric_expiry() {
        let json = br#"{
            "encrypted": false,
            "items": [{
                "type": 3,
                "name": "Team Visa",
                "card": {
                    "cardholderName": "Ada Lovelace",
                    "number": "4111111111111111",
                    "expMonth": 12,
                    "expYear": 2030,
                    "code": "987",
                    "brand": "Visa",
                    "pin": "4321"
                }
            }]
        }"#;

        let records = parse_bitwarden_json(json).expect("bitwarden card parse failed");
        let card = records[0].card.as_ref().expect("card payload");
        assert_eq!(card.exp_month, Some(12));
        assert_eq!(card.exp_year, Some(2030));
        assert_eq!(card.pin, "4321");
        assert_eq!(card.brand.as_deref(), Some("Visa"));
    }

    #[test]
    fn test_bitwarden_card_string_expiry_still_parses() {
        let json = br#"{
            "encrypted": false,
            "items": [{
                "type": 3,
                "name": "Card",
                "card": {"number": "4111", "expMonth": "3", "expYear": "2031"}
            }]
        }"#;
        let records = parse_bitwarden_json(json).expect("bitwarden card parse failed");
        let card = records[0].card.as_ref().expect("card payload");
        assert_eq!(card.exp_month, Some(3));
        assert_eq!(card.exp_year, Some(2031));
    }

    #[test]
    fn test_bitwarden_identity_keeps_third_address_line_and_expiry_dates() {
        let json = br#"{
            "encrypted": false,
            "items": [{
                "type": 4,
                "name": "Ada Lovelace",
                "identity": {
                    "firstName": "Ada",
                    "lastName": "Lovelace",
                    "address1": "1 Main St",
                    "address2": "Apt 4",
                    "address3": "Block C",
                    "city": "London",
                    "state": "Greater London",
                    "postalCode": "N1 7GU",
                    "country": "GB",
                    "email": "ada@example.com",
                    "phone": "555-0100",
                    "passportNumber": "P1234567",
                    "passportExpiryDate": "2030-01-31",
                    "licenseNumber": "L9876",
                    "licenseExpiryDate": "2029-12-31",
                    "dateOfBirth": "1815-12-10"
                }
            }]
        }"#;

        let records = parse_bitwarden_json(json).expect("bitwarden identity parse failed");
        let id = records[0].identity.as_ref().expect("identity payload");
        assert_eq!(id.address_line3, "Block C");
        assert_eq!(id.extended_address, "Apt 4");
        assert_eq!(id.passport_expiry_date, "2030-01-31");
        assert_eq!(id.license_expiry_date, "2029-12-31");
        assert_eq!(id.date_of_birth, "1815-12-10");
    }

    #[test]
    fn test_bitwarden_unknown_type_keeps_fields_without_json_blob() {
        let json = br#"{
            "encrypted": false,
            "items": [{
                "type": 9,
                "name": "Loyalty card",
                "notes": "keep this note",
                "favorite": true,
                "fields": [{"name": "tier", "value": "gold", "type": 0}],
                "license": {"licenseKey": "ABCD-1234", "productVersion": "2.0"}
            }]
        }"#;

        let records = parse_bitwarden_json(json).expect("bitwarden unknown type parse failed");
        let rec = &records[0];
        assert_eq!(rec.record_type, RecordType::SecureNote);
        assert_eq!(rec.notes.as_deref(), Some("keep this note"));
        assert_eq!(
            rec.secure_note.as_ref().map(|n| n.body.as_str()),
            Some("keep this note")
        );
        assert!(rec.favorite, "favorite flag lost on the fallback record");

        let field = |name: &str| {
            rec.custom_fields
                .iter()
                .find(|f| f.name == name)
                .unwrap_or_else(|| panic!("{name} missing from {:?}", rec.custom_fields))
        };
        assert!(matches!(field("tier").value, CustomFieldValue::Text(ref v) if v == "gold"));
        assert!(
            matches!(field("licenseKey").value, CustomFieldValue::Text(ref v) if v == "ABCD-1234")
        );
        assert!(
            matches!(field("productVersion").value, CustomFieldValue::Text(ref v) if v == "2.0")
        );

        // The old behaviour dumped the whole item into the note body.
        assert!(!rec.notes.as_deref().unwrap_or("").contains("\"type\": 9"));
        for value in custom_field_values(&records) {
            assert!(!value.trim_start().starts_with('{'), "raw JSON: {value:?}");
        }
    }

    #[test]
    fn test_bitwarden_password_history_and_timestamps_are_imported() {
        let json = br#"{
            "encrypted": false,
            "items": [{
                "type": 1,
                "name": "Site",
                "creationDate": "2023-01-02T03:04:05.000Z",
                "revisionDate": "2024-02-03T04:05:06+02:00",
                "login": {"username": "ada", "password": "current"},
                "passwordHistory": [
                    {"lastUsedDate": "2023-06-01T00:00:00Z", "password": "previous"},
                    {"lastUsedDate": "broken", "password": "ancient"}
                ]
            }]
        }"#;

        let records = parse_bitwarden_json(json).expect("bitwarden history parse failed");
        let rec = &records[0];
        assert!(rec.created_at.is_some(), "creationDate dropped");
        assert!(rec.updated_at.is_some(), "revisionDate dropped");
        assert!(rec.created_at.unwrap() < rec.updated_at.unwrap());
        assert_eq!(rec.password_history.len(), 2);
        assert_eq!(rec.password_history[0].password, "previous");
        assert!(rec.password_history[0].changed_at > 1_680_000_000);
        assert_eq!(rec.password_history[1].changed_at, 0);
    }

    #[test]
    fn test_bitwarden_ssh_item_without_key_material_becomes_a_note() {
        let json = br#"{
            "encrypted": false,
            "items": [{
                "type": 5,
                "name": "Broken SSH item",
                "notes": "exported without keys",
                "favorite": true
            }]
        }"#;
        let records = parse_bitwarden_json(json).expect("parse");
        assert_eq!(records[0].record_type, RecordType::SecureNote);
        assert!(records[0].ssh_key.is_none());
        assert!(records[0].secure_note.is_some());
        assert!(records[0].favorite, "favorite flag dropped by the fallback");
        assert_eq!(records[0].notes.as_deref(), Some("exported without keys"));
    }

    // ── CSV fidelity ────────────────────────────────────────────────────────

    #[test]
    fn test_csv_imports_bitwarden_columns() {
        // Bitwarden's own CSV export: `login_totp` (not `totp`), a folder
        // column, tags and a favourite flag — all three used to be dropped.
        let csv = "folder,favorite,type,name,notes,login_uri,login_username,login_password,login_totp,tags\r\n\
                   Work,1,1,GitHub,work account,https://github.com,ada@example.com,hunter2,JBSWY3DPEHPK3PXP,\"work;dev\"\r\n";

        let records = parse_universal_csv(csv.as_bytes()).expect("bitwarden csv parse failed");
        assert_eq!(records.len(), 1);
        let rec = &records[0];
        assert_eq!(rec.title, "GitHub");
        assert_eq!(rec.totp_secret.as_deref(), Some("JBSWY3DPEHPK3PXP"));
        assert_eq!(rec.folder_name.as_deref(), Some("Work"));
        assert!(rec.favorite);
        assert_eq!(rec.tags, vec!["work", "dev"]);
    }

    #[test]
    fn test_csv_imports_1password_columns() {
        // 1Password's CSV export: `OTPAuth` for 2FA, plus folder/tags.
        let csv = "Title,Url,Username,Password,OTPAuth,Notes,Folder,Tags,Favorite\n\
                   Bank,https://bank.example,ada,secret,otpauth://totp/Bank:ada?secret=JBSWY3DPEHPK3PXP,n,Finance,finance,true\n";

        let records = parse_universal_csv(csv.as_bytes()).expect("1password csv parse failed");
        let rec = &records[0];
        assert!(rec.totp_secret.is_some(), "OTPAuth column dropped");
        assert_eq!(rec.folder_name.as_deref(), Some("Finance"));
        assert!(rec.favorite);
        assert_eq!(rec.tags, vec!["finance"]);
    }

    // ── Low-level import helpers ────────────────────────────────────────────

    #[test]
    fn test_parse_expiry_accepts_every_shape_exports_use() {
        assert_eq!(parse_expiry("202812"), (Some(12), Some(2028)));
        assert_eq!(parse_expiry("12/28"), (Some(12), Some(2028)));
        assert_eq!(parse_expiry("12/2028"), (Some(12), Some(2028)));
        assert_eq!(parse_expiry("2028-12"), (Some(12), Some(2028)));
        assert_eq!(parse_expiry(" 12 / 2028 "), (Some(12), Some(2028)));
        // Nonsense must not become a plausible-but-wrong date.
        assert_eq!(parse_expiry("13/2028"), (None, None));
        assert_eq!(parse_expiry("soon"), (None, None));
        assert_eq!(parse_expiry(""), (None, None));
    }

    #[test]
    fn test_parse_rfc3339_unix_shapes() {
        // 2024-03-01T00:00:00Z is 1709251200.
        assert_eq!(
            parse_rfc3339_unix("2024-03-01T00:00:00Z"),
            Some(1_709_251_200)
        );
        assert_eq!(
            parse_rfc3339_unix("2024-03-01T00:00:00.000Z"),
            Some(1_709_251_200)
        );
        assert_eq!(
            parse_rfc3339_unix("2024-03-01T02:00:00+02:00"),
            Some(1_709_251_200)
        );
        assert_eq!(
            parse_rfc3339_unix("2024-02-29T23:00:00-01:00"),
            Some(1_709_251_200)
        );
        assert_eq!(parse_rfc3339_unix("not-a-date"), None);
        assert_eq!(parse_rfc3339_unix("2024-13-01T00:00:00Z"), None);
        assert_eq!(parse_rfc3339_unix("2024-03-01"), None);
        // Must never panic on short or multi-byte input.
        assert_eq!(parse_rfc3339_unix("2024-03-01T00:00:00"), None);
        assert_eq!(
            parse_rfc3339_unix("日本日本日本日本日本日本日本日本日本日本"),
            None
        );
    }
}
