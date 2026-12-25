//! Field classification and parsing helpers shared by every importer.

use super::*;

/// Lowercased, punctuation-stripped spelling of a name, so "Exp Date",
/// "exp_date" and "expdate" all compare as one field.
pub(super) fn norm(s: &str) -> String {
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
pub(super) struct SourceField<'a> {
    pub(super) field: &'a serde_json::Value,
    pub(super) section: Option<&'a str>,
}

impl<'a> SourceField<'a> {
    /// The machine id the source assigned the field.
    pub(super) fn id(&self) -> &'a str {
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
    pub(super) fn title(&self) -> Option<&'a str> {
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
    pub(super) fn name(&self) -> String {
        self.title().unwrap_or_else(|| self.id()).to_string()
    }

    /// Lowercased kind/type of the field: 1PUX `k`, Bitwarden's numeric
    /// `type` (1 = hidden, 2 = boolean), or 1Password JSON's `type` string.
    pub(super) fn kind(&self) -> String {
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
    pub(super) fn value(&self) -> (Option<String>, Option<String>) {
        self.field
            .get("value")
            .or_else(|| self.field.get("v"))
            .map(field_value)
            .unwrap_or_default()
    }

    /// True when the field's id or title is one of `names`, compared
    /// punctuation-insensitively so "Exp Date" matches "expirydate".
    pub(super) fn matches(&self, names: &[&str]) -> bool {
        let id = norm(self.id());
        let title = norm(self.title().unwrap_or(""));
        names.iter().any(|name| {
            let want = norm(name);
            !want.is_empty() && (id == want || title == want)
        })
    }

    /// True when the field looks like an authenticator secret: the kind says
    /// so (1PUX `k: "totp"`), or its name mentions a one-time password.
    pub(super) fn is_totp(&self) -> bool {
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
pub(super) fn typed_value_text(value: &serde_json::Value) -> Option<String> {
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
pub(super) fn field_value(value: &serde_json::Value) -> (Option<String>, Option<String>) {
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
pub(super) fn is_secret_field(field: &SourceField<'_>) -> bool {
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
pub(super) fn classify_field_value(
    field: &SourceField<'_>,
    text: Option<&str>,
) -> CustomFieldValue {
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
pub(super) fn fields_to_custom_fields<'a>(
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
pub(super) fn json_custom_fields(value: &serde_json::Value, source: &str) -> Vec<CustomField> {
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

/// The text of the first field named in `names`.
pub(super) fn field_text(fields: &[SourceField<'_>], names: &[&str]) -> Option<String> {
    fields
        .iter()
        .find(|f| f.matches(names))
        .and_then(|f| f.value().0)
}

/// Parses a card expiry / valid-from ("202812", "12/28", "12/2028",
/// "2028-12") into `(month, year)`. Anything unparseable yields
/// `(None, None)` rather than a plausible-but-wrong date.
pub(super) fn parse_expiry(text: &str) -> (Option<u32>, Option<u32>) {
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
pub(super) fn be_i64(bytes: &[u8], from: usize, to: usize) -> Option<i64> {
    std::str::from_utf8(bytes.get(from..to)?)
        .ok()?
        .trim()
        .parse()
        .ok()
}

/// RFC-3339 timestamp → Unix seconds. Only the shapes real exports emit
/// (`…Z`, `…±HH:MM`, optional fractional seconds); anything else is `None`,
/// so a malformed date never becomes a plausible-but-wrong one.
pub(super) fn parse_rfc3339_unix(raw: &str) -> Option<i64> {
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
pub(super) fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let mp = (m + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

/// Everything an item carries that this importer does not model, flattened
/// into readable fields. Used for source item types with no dedicated
/// payload — the old behaviour dumped the whole item as JSON into the note
/// body, which is unreadable in the app and impossible to fill from.
pub(super) fn flattened_custom_fields(item: &serde_json::Value, source: &str) -> Vec<CustomField> {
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

/// Files an item this importer cannot model as a secure note, keeping its
/// note text and flattening everything else into custom fields.
pub(super) fn push_as_note(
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
pub(super) fn json_u32(value: &serde_json::Value) -> Option<u32> {
    match value {
        serde_json::Value::Number(n) => n.as_u64().map(|n| n as u32),
        serde_json::Value::String(s) => s.trim().parse::<u32>().ok(),
        _ => None,
    }
}

pub(super) fn str_opt(v: &serde_json::Value, key: &str) -> Option<String> {
    v.get(key)
        .and_then(|x| x.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
}
