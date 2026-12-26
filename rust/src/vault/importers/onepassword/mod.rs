//! 1Password: `.1pux` archives and their `export.data` JSON.

use super::*;

mod card_identity;
mod credentials;

use card_identity::{card, identity};
use credentials::{api_credential, database, login, secure_note, ssh_key, unhandled, wifi};

/// What the category builders read from one 1Password item.
pub(super) struct Item<'a> {
    /// Normalised category (`LOGIN`, `CREDIT_CARD`, …).
    pub category: &'static str,
    pub title: String,
    pub notes: Option<String>,
    pub uris: Vec<RecordUri>,
    pub fields: Vec<SourceField<'a>>,
    /// Field ids already filed into a typed payload.
    pub consumed: Vec<&'a str>,
    pub security_questions: Vec<SecurityQuestion>,
    pub password_history: Vec<PasswordHistoryEntry>,
}

/// Every field of a 1Password item, in export order: the titled `sections`,
/// then the legacy `details.fields`, then `details.loginFields`.
pub(super) fn one_password_fields<'a>(
    details: Option<&'a serde_json::Value>,
) -> Vec<SourceField<'a>> {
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

/// `details.passwordHistory` — 1Password's own record of a login's previous
/// passwords, which used to be dropped on the floor.
pub(super) fn one_password_password_history(
    details: Option<&serde_json::Value>,
) -> Vec<PasswordHistoryEntry> {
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
pub(super) fn one_password_security_questions<'a>(
    fields: &[SourceField<'a>],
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

pub(super) fn parse_1password_1pux(payload: &[u8]) -> Result<Vec<ImportedRecord>, String> {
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

pub(super) fn parse_1password_json(payload: &[u8]) -> Result<Vec<ImportedRecord>, String> {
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

        let item = Item {
            category,
            title,
            notes,
            uris,
            fields,
            consumed,
            security_questions,
            password_history: password_history.clone(),
        };
        match category {
            "SECURE_NOTE" | "NOTE" => secure_note(item, &mut out),
            "API_CREDENTIAL" | "API_KEY" | "API_TOKEN" => api_credential(item, &mut out),
            "SSH_KEY" | "SSH" => ssh_key(item, &mut out),
            "DATABASE" | "DATABASE_CREDENTIAL" | "DATABASE_SERVER" => database(item, &mut out),
            "WIFI" | "WI_FI" | "WIRELESS_ROUTER" => wifi(item, &mut out),
            "LOGIN" | "PASSWORD" | "EMAIL_ACCOUNT" => login(item, &mut out),
            "CREDIT_CARD" => card(item, &mut out),
            "IDENTITY" => identity(item, &mut out),
            _ => unhandled(item, &mut out),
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
