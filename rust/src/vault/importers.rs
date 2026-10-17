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
}

/// Parsed record ready for batch vault insertion.
#[derive(Debug, Clone, Default)]
pub struct ImportedRecord {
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
}

/// Result summary of an import operation.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct ImportSummary {
    pub total_found: u32,
    pub imported_count: u32,
    pub skipped_count: u32,
    pub errors: Vec<String>,
}

fn custom_field(name: impl Into<String>, value: CustomFieldValue, source: &str) -> CustomField {
    CustomField {
        name: name.into(),
        value,
        section: None,
        sort_order: 0,
        source_type: Some(source.to_string()),
        raw_value_json: None,
    }
}

fn json_custom_fields(value: &serde_json::Value, source: &str) -> Vec<CustomField> {
    let Some(fields) = value.as_array() else {
        return Vec::new();
    };
    fields
        .iter()
        .filter_map(|field| {
            let name = field
                .get("name")
                .or_else(|| field.get("label"))
                .or_else(|| field.get("id"))
                .and_then(|v| v.as_str())
                .filter(|name| !name.trim().is_empty())?;
            let raw = field.get("value").or_else(|| field.get("v"))?;
            let field_type_int = field.get("type").and_then(|v| v.as_u64());
            let custom_value = if field_type_int == Some(2) {
                CustomFieldValue::Boolean(
                    raw.as_bool()
                        .or_else(|| raw.as_str().and_then(|s| s.parse().ok()))
                        .unwrap_or(false),
                )
            } else if raw.as_bool().is_some() {
                CustomFieldValue::Boolean(raw.as_bool().unwrap_or(false))
            } else if raw.as_i64().is_some() {
                CustomFieldValue::Number(raw.to_string())
            } else {
                let text = raw
                    .as_str()
                    .map(str::to_string)
                    .unwrap_or_else(|| raw.to_string());
                let field_type = field
                    .get("type")
                    .or_else(|| field.get("k"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_ascii_lowercase();
                if field_type_int == Some(1)
                    || field_type.contains("password")
                    || field_type.contains("secret")
                    || field_type.contains("concealed")
                {
                    CustomFieldValue::Secret(text)
                } else if text.starts_with("http://") || text.starts_with("https://") {
                    CustomFieldValue::Url(text)
                } else {
                    CustomFieldValue::Text(text)
                }
            };
            Some(custom_field(name, custom_value, source))
        })
        .collect()
}

fn typed_value_text(value: &serde_json::Value) -> Option<String> {
    if let Some(text) = value.as_str() {
        return Some(text.to_string());
    }
    for key in [
        "string",
        "concealed",
        "totp",
        "url",
        "phone",
        "creditCardNumber",
        "creditCardType",
        "email_address",
    ] {
        if let Some(text) = value.get(key).and_then(|v| v.as_str()) {
            return Some(text.to_string());
        }
    }
    value
        .get("monthYear")
        .and_then(|v| v.as_i64())
        .map(|number| number.to_string())
}

fn one_password_fields(details: Option<&serde_json::Value>) -> serde_json::Value {
    let mut fields = Vec::new();
    if let Some(details) = details {
        if let Some(sections) = details.get("sections").and_then(|v| v.as_array()) {
            for section in sections {
                if let Some(section_fields) = section.get("fields").and_then(|v| v.as_array()) {
                    fields.extend(section_fields.iter().cloned());
                }
            }
        }
        if let Some(legacy) = details.get("fields").and_then(|v| v.as_array()) {
            fields.extend(legacy.iter().cloned());
        }
    }
    serde_json::Value::Array(fields)
}

fn field_text(fields: Option<&serde_json::Value>, names: &[&str]) -> Option<String> {
    fields?.as_array()?.iter().find_map(|field| {
        let id = field
            .get("id")
            .or_else(|| field.get("name"))
            .or_else(|| field.get("designation"))
            .and_then(|v| v.as_str())?
            .to_ascii_lowercase();
        if names.iter().any(|name| id == *name) {
            field
                .get("value")
                .or_else(|| field.get("v"))
                .and_then(typed_value_text)
        } else {
            None
        }
    })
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
                .map(|file| file.name() == "export.data" || file.name() == "export.attributes")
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

        match item_type {
            1 => {
                // Login
                let login = item.get("login");
                let custom_fields = json_custom_fields(
                    item.get("fields").unwrap_or(&serde_json::Value::Null),
                    "bitwarden",
                );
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
                    custom_fields: json_custom_fields(
                        item.get("fields").unwrap_or(&serde_json::Value::Null),
                        "bitwarden",
                    ),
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
                let exp_month = card
                    .and_then(|c| c.get("expMonth"))
                    .and_then(|v| v.as_str())
                    .and_then(|s| s.parse::<u32>().ok());
                let exp_year = card
                    .and_then(|c| c.get("expYear"))
                    .and_then(|v| v.as_str())
                    .and_then(|s| s.parse::<u32>().ok());
                let code = card
                    .and_then(|c| c.get("code"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let brand = card
                    .and_then(|c| c.get("brand"))
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string());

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
                        pin: String::new(),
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
                    custom_fields: json_custom_fields(
                        item.get("fields").unwrap_or(&serde_json::Value::Null),
                        "bitwarden",
                    ),
                    ..Default::default()
                });
            }
            4 => {
                // Identity
                let id = item.get("identity");
                let first = id
                    .and_then(|i| i.get("firstName"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("");
                let middle = id
                    .and_then(|i| i.get("middleName"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("");
                let last = id
                    .and_then(|i| i.get("lastName"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("");
                let prefix = id
                    .and_then(|i| i.get("title"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let full_name = format!("{first} {middle} {last}")
                    .split_whitespace()
                    .collect::<Vec<_>>()
                    .join(" ");

                let street1 = id
                    .and_then(|i| i.get("address1"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let street2 = id
                    .and_then(|i| i.get("address2"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let city = id
                    .and_then(|i| i.get("city"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let region = id
                    .and_then(|i| i.get("state"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let postal_code = id
                    .and_then(|i| i.get("postalCode"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let country = id
                    .and_then(|i| i.get("country"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let company = id
                    .and_then(|i| i.get("company"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let email = id
                    .and_then(|i| i.get("email"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let phone = id
                    .and_then(|i| i.get("phone"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let ssn = id
                    .and_then(|i| i.get("ssn"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let passport_number = id
                    .and_then(|i| i.get("passportNumber"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let license_number = id
                    .and_then(|i| i.get("licenseNumber"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();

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
                        given_name: first.to_string(),
                        middle_name: middle.to_string(),
                        family_name: last.to_string(),
                        street_address: street1,
                        extended_address: street2,
                        address_line3: String::new(),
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
                        date_of_birth: String::new(),
                        gender: String::new(),
                        pronouns: String::new(),
                        passport_issuing_country: String::new(),
                        passport_issuing_authority: String::new(),
                        passport_issue_date: String::new(),
                        passport_expiry_date: String::new(),
                        license_issuing_region: String::new(),
                        license_issue_date: String::new(),
                        license_expiry_date: String::new(),
                        tax_id: String::new(),
                        emergency_contact_name: String::new(),
                        emergency_contact_relationship: String::new(),
                        emergency_contact_phone: String::new(),
                    }),
                    uris: Vec::new(),
                    custom_fields: json_custom_fields(
                        item.get("fields").unwrap_or(&serde_json::Value::Null),
                        "bitwarden",
                    ),
                    ..Default::default()
                });
            }
            5 => {
                let ssh = item.get("sshKey");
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
                    custom_fields: json_custom_fields(
                        item.get("fields").unwrap_or(&serde_json::Value::Null),
                        "bitwarden",
                    ),
                    ..Default::default()
                });
            }
            6..=8 => {
                let body = serde_json::to_string_pretty(item).unwrap_or_default();
                out.push(ImportedRecord {
                    title,
                    notes: Some(body.clone()),
                    record_type: RecordType::SecureNote,
                    secure_note: Some(SecureNoteData {
                        body,
                        format: SecureNoteFormat::PlainText,
                    }),
                    custom_fields: json_custom_fields(
                        item.get("fields").unwrap_or(&serde_json::Value::Null),
                        "bitwarden",
                    ),
                    ..Default::default()
                });
            }
            _ => {
                let body = serde_json::to_string_pretty(item).unwrap_or_default();
                out.push(ImportedRecord {
                    title,
                    notes: Some(body.clone()),
                    record_type: RecordType::SecureNote,
                    secure_note: Some(SecureNoteData {
                        body,
                        format: SecureNoteFormat::PlainText,
                    }),
                    ..Default::default()
                });
            }
        }
        for record in &mut out[item_start..] {
            record.favorite = favorite;
            record.folder_name = folder_name.clone();
        }
    }

    Ok(out)
}

/// Bitwarden files passkeys under `login.fido2Credentials` (plaintext JSON
/// exports — encrypted exports are rejected up front). Only the first
/// credential is taken: Bitwarden allows one passkey per login, and a
/// credential whose key material cannot be represented (wrong curve, still
/// encrypted) is skipped so the login itself still imports.
fn bitwarden_passkey(login: &serde_json::Value) -> Option<PasskeyData> {
    let creds = login.get("fido2Credentials")?.as_array()?;
    let c = creds.first()?;
    let rp_id = c.get("rpId")?.as_str()?.to_string();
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
    })
}

fn str_opt(v: &serde_json::Value, key: &str) -> Option<String> {
    v.get(key)
        .and_then(|x| x.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
}

/// Re-expresses an id Bitwarden exported as standard base64 into the
/// canonical base64url the vault stores — both alphabets decode to the same
/// bytes, but every consumer compares the encoded form. Anything that is
/// not base64 in either alphabet passes through untouched.
fn normalize_b64_to_b64u(raw: &str) -> String {
    use base64::engine::general_purpose::STANDARD_NO_PAD;
    use base64::Engine as _;
    let t = raw.trim();
    if let Ok(bytes) = crate::vault::fido2::b64u_decode(t) {
        return crate::vault::fido2::b64u_encode(&bytes);
    }
    match STANDARD_NO_PAD.decode(t.trim_end_matches('=')) {
        Ok(bytes) => crate::vault::fido2::b64u_encode(&bytes),
        Err(_) => t.to_string(),
    }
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
            && (name == "totp"
                || name == "otp"
                || name == "2fa"
                || name == "authenticator"
                || name == "secret")
        {
            totp_idx = Some(i);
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
            tags: Vec::new(),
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
        if file.name() == "export.data" || file.name().ends_with("/export.data") {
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

        let notes = details
            .and_then(|d| d.get("notesPlain"))
            .and_then(|v| v.as_str())
            .map(|s| s.to_string());
        let fields = one_password_fields(details);
        let fields_ref = Some(&fields);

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

        match category {
            "SECURE_NOTE" | "NOTE" => {
                out.push(ImportedRecord {
                    title,
                    notes: notes.clone(),
                    record_type: RecordType::SecureNote,
                    secure_note: Some(SecureNoteData {
                        body: notes.unwrap_or_default(),
                        format: SecureNoteFormat::PlainText,
                    }),
                    custom_fields: json_custom_fields(&fields, "1password"),
                    ..Default::default()
                });
            }
            "API_CREDENTIAL" | "API_KEY" | "API_TOKEN" => {
                let api = ApiCredentialData {
                    auth_type: field_text(fields_ref, &["authtype", "auth_type", "type"])
                        .unwrap_or_else(|| category.to_ascii_lowercase()),
                    base_url: field_text(fields_ref, &["baseurl", "base_url", "url"]),
                    header_name: field_text(fields_ref, &["header", "headername", "header_name"]),
                    scheme: field_text(fields_ref, &["scheme"]),
                    key_name: field_text(fields_ref, &["keyname", "key_name", "name"]),
                    key_value: field_text(fields_ref, &["key", "keyvalue", "key_value"]),
                    username: field_text(fields_ref, &["username", "user"]),
                    password: field_text(fields_ref, &["password"]),
                    token: field_text(fields_ref, &["token", "apikey", "api_key"]),
                    client_id: field_text(fields_ref, &["clientid", "client_id"]),
                    client_secret: field_text(fields_ref, &["clientsecret", "client_secret"]),
                    refresh_token: field_text(fields_ref, &["refreshtoken", "refresh_token"]),
                    scopes: field_text(fields_ref, &["scope", "scopes"])
                        .map(|v| v.split(',').map(|s| s.trim().to_string()).collect())
                        .unwrap_or_default(),
                    audience: field_text(fields_ref, &["audience"]),
                    token_url: field_text(fields_ref, &["tokenurl", "token_url"]),
                    expires_at: None,
                };
                out.push(ImportedRecord {
                    title,
                    notes,
                    record_type: RecordType::ApiCredential,
                    api_credential: Some(api),
                    custom_fields: json_custom_fields(&fields, "1password"),
                    ..Default::default()
                });
            }
            "SSH_KEY" | "SSH" => {
                let private_key =
                    field_text(fields_ref, &["privatekey", "private_key", "private key"])
                        .or_else(|| notes.clone())
                        .unwrap_or_default();
                out.push(ImportedRecord {
                    title,
                    notes,
                    record_type: RecordType::SshKey,
                    ssh_key: Some(SshKeyData {
                        private_key,
                        public_key: field_text(
                            fields_ref,
                            &["publickey", "public_key", "public key"],
                        ),
                        fingerprint: field_text(fields_ref, &["fingerprint"]),
                        key_type: field_text(fields_ref, &["keytype", "key_type", "type"]),
                        comment: field_text(fields_ref, &["comment", "username"]),
                        passphrase: field_text(fields_ref, &["passphrase", "password"]),
                    }),
                    custom_fields: json_custom_fields(&fields, "1password"),
                    ..Default::default()
                });
            }
            "DATABASE" | "DATABASE_CREDENTIAL" | "DATABASE_SERVER" => {
                let database = DatabaseData {
                    engine: field_text(fields_ref, &["engine", "type", "database_type"])
                        .unwrap_or_else(|| "unknown".to_string()),
                    host: field_text(fields_ref, &["host", "server"]),
                    port: field_text(fields_ref, &["port"]).and_then(|v| v.parse().ok()),
                    database: field_text(fields_ref, &["database", "dbname", "database_name"]),
                    username: field_text(fields_ref, &["username", "user"]),
                    password: field_text(fields_ref, &["password"]),
                    socket_path: field_text(fields_ref, &["socket", "socket_path"]),
                    ssl_mode: field_text(fields_ref, &["ssl", "sslmode", "ssl_mode"]),
                    connection_string: field_text(
                        fields_ref,
                        &["connectionstring", "connection_string", "connection"],
                    ),
                    options: Vec::new(),
                };
                out.push(ImportedRecord {
                    title,
                    notes,
                    record_type: RecordType::Database,
                    database: Some(database),
                    custom_fields: json_custom_fields(&fields, "1password"),
                    ..Default::default()
                });
            }
            "WIFI" | "WI_FI" | "WIRELESS_ROUTER" => {
                let wifi = WifiData {
                    ssid: field_text(fields_ref, &["ssid", "network", "network_name"])
                        .unwrap_or_else(|| title.clone()),
                    security: field_text(fields_ref, &["security", "encryption", "type"])
                        .unwrap_or_else(|| "unknown".to_string()),
                    password: field_text(fields_ref, &["password", "passphrase", "key"]),
                    hidden: false,
                    eap_method: field_text(fields_ref, &["eap", "eap_method"]),
                    phase2_method: field_text(fields_ref, &["phase2", "phase2_method"]),
                    identity: field_text(fields_ref, &["identity", "username"]),
                    anonymous_identity: field_text(fields_ref, &["anonymous_identity"]),
                    ca_certificate_attachment_uuid: None,
                    client_certificate_attachment_uuid: None,
                    private_key_attachment_uuid: None,
                };
                out.push(ImportedRecord {
                    title,
                    notes,
                    record_type: RecordType::Wifi,
                    wifi: Some(wifi),
                    custom_fields: json_custom_fields(&fields, "1password"),
                    ..Default::default()
                });
            }
            "LOGIN" | "PASSWORD" => {
                let mut username = String::new();
                let mut password = String::new();
                let mut totp_secret = None;

                if let Some(login_fields) = details
                    .and_then(|d| d.get("loginFields"))
                    .and_then(|v| v.as_array())
                {
                    for f in login_fields {
                        let designation =
                            f.get("designation").and_then(|v| v.as_str()).unwrap_or("");
                        let val = f
                            .get("value")
                            .and_then(typed_value_text)
                            .unwrap_or_default();
                        if designation == "username" && username.is_empty() {
                            username = val.to_string();
                        } else if designation == "password" && password.is_empty() {
                            password = val.to_string();
                        }
                    }
                }

                if let Some(fields_arr) = fields.as_array() {
                    for f in fields_arr {
                        let id = f
                            .get("id")
                            .or_else(|| f.get("name"))
                            .and_then(|v| v.as_str())
                            .unwrap_or("");
                        let designation =
                            f.get("designation").and_then(|v| v.as_str()).unwrap_or("");
                        if (designation == "username" || id == "username") && username.is_empty() {
                            if let Some(v) = f.get("value").and_then(typed_value_text) {
                                username = v.to_string();
                            }
                        } else if (designation == "password" || id == "password")
                            && password.is_empty()
                        {
                            if let Some(v) = f.get("value").and_then(typed_value_text) {
                                password = v.to_string();
                            }
                        } else if id == "totp" || id == "one-time password" || id == "OTP" {
                            if let Some(v) = f.get("value").and_then(typed_value_text) {
                                totp_secret = Some(v.to_string());
                            } else if let Some(totp_obj) = f
                                .get("value")
                                .and_then(|v| v.get("totp"))
                                .and_then(|v| v.as_str())
                            {
                                totp_secret = Some(totp_obj.to_string());
                            }
                        }
                    }
                }

                if let Some(sections) = details
                    .and_then(|d| d.get("sections"))
                    .and_then(|v| v.as_array())
                {
                    for sec in sections {
                        if let Some(fields) = sec.get("fields").and_then(|v| v.as_array()) {
                            for f in fields {
                                let id = f
                                    .get("id")
                                    .or_else(|| f.get("t"))
                                    .and_then(|v| v.as_str())
                                    .unwrap_or("");
                                if id.to_lowercase().contains("one-time")
                                    || id.to_lowercase() == "totp"
                                    || id.to_lowercase() == "otp"
                                {
                                    if let Some(v) = f
                                        .get("v")
                                        .or_else(|| f.get("value"))
                                        .and_then(|v| v.as_str())
                                    {
                                        totp_secret = Some(v.to_string());
                                    } else if let Some(v) = f
                                        .get("v")
                                        .or_else(|| f.get("value"))
                                        .and_then(|v| v.get("totp"))
                                        .and_then(|v| v.as_str())
                                    {
                                        totp_secret = Some(v.to_string());
                                    }
                                }
                            }
                        }
                    }
                }

                let primary_url = uris.first().map(|u| u.uri.clone());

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
                    custom_fields: json_custom_fields(&fields, "1password"),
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

                if let Some(fields_arr) = fields.as_array() {
                    for f in fields_arr {
                        let id = f
                            .get("id")
                            .or_else(|| f.get("name"))
                            .and_then(|v| v.as_str())
                            .unwrap_or("");
                        let val = f
                            .get("value")
                            .and_then(typed_value_text)
                            .unwrap_or_default();
                        if id == "cardholder" || id == "cardholderName" {
                            cardholder_name = val.to_string();
                        } else if id == "ccnum" || id == "number" {
                            number = val.to_string();
                        } else if id == "cvv" || id == "code" {
                            code = val.to_string();
                        } else if id == "type" || id == "brand" {
                            brand = Some(val.to_string());
                        } else if id == "expiry" || id == "exp" {
                            // 1Password often formats expiry as YYYYMM or MM/YY or MM/YYYY
                            if val.len() == 6 && val.chars().all(|c| c.is_ascii_digit()) {
                                exp_year = val[0..4].parse::<u32>().ok();
                                exp_month = val[4..6].parse::<u32>().ok();
                            } else if val.contains('/') {
                                let parts: Vec<&str> = val.split('/').collect();
                                if parts.len() == 2 {
                                    exp_month = parts[0].trim().parse::<u32>().ok();
                                    if let Ok(y) = parts[1].trim().parse::<u32>() {
                                        exp_year = Some(if y < 100 { 2000 + y } else { y });
                                    }
                                }
                            }
                        }
                    }
                }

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
                        pin: String::new(),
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
                    uris: uris.clone(),
                    custom_fields: json_custom_fields(&fields, "1password"),
                    ..Default::default()
                });
            }
            "IDENTITY" => {
                let mut first = String::new();
                let mut middle = String::new();
                let mut last = String::new();
                let mut prefix = String::new();
                let mut street1 = String::new();
                let mut city = String::new();
                let mut state = String::new();
                let mut zip = String::new();
                let mut country = String::new();
                let mut company = String::new();
                let mut emails = Vec::new();
                let mut phones = Vec::new();

                if let Some(fields_arr) = fields.as_array() {
                    for f in fields_arr {
                        let id = f
                            .get("id")
                            .or_else(|| f.get("name"))
                            .and_then(|v| v.as_str())
                            .unwrap_or("");
                        let val = f
                            .get("value")
                            .and_then(typed_value_text)
                            .unwrap_or_default();
                        if val.is_empty() {
                            continue;
                        }
                        match id {
                            "firstname" | "first_name" => first = val.to_string(),
                            "initial" | "middle_name" => middle = val.to_string(),
                            "lastname" | "last_name" => last = val.to_string(),
                            "title" | "prefix" => prefix = val.to_string(),
                            "street" | "address" => street1 = val.to_string(),
                            "city" => city = val.to_string(),
                            "state" | "province" => state = val.to_string(),
                            "zip" | "postal_code" => zip = val.to_string(),
                            "country" => country = val.to_string(),
                            "company" | "org" => company = val.to_string(),
                            "email" | "email_address" => emails.push(val.to_string()),
                            "phone" | "defphone" | "cellphone" | "homephone" | "workphone" => {
                                phones.push(val.to_string())
                            }
                            _ => {}
                        }
                    }
                }

                let full_name = format!("{first} {middle} {last}")
                    .split_whitespace()
                    .collect::<Vec<_>>()
                    .join(" ");
                let primary_email = emails.first().cloned().unwrap_or_default();
                let primary_phone = phones.first().cloned().unwrap_or_default();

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
                        extended_address: String::new(),
                        address_line3: String::new(),
                        full_address: String::new(),
                        locality: city,
                        region: state,
                        country,
                        postal_code: zip,
                        phone: primary_phone,
                        phones,
                        company,
                        ssn: String::new(),
                        passport_number: String::new(),
                        license_number: String::new(),
                        linked_card_uuid: None,
                        date_of_birth: String::new(),
                        gender: String::new(),
                        pronouns: String::new(),
                        passport_issuing_country: String::new(),
                        passport_issuing_authority: String::new(),
                        passport_issue_date: String::new(),
                        passport_expiry_date: String::new(),
                        license_issuing_region: String::new(),
                        license_issue_date: String::new(),
                        license_expiry_date: String::new(),
                        tax_id: String::new(),
                        emergency_contact_name: String::new(),
                        emergency_contact_relationship: String::new(),
                        emergency_contact_phone: String::new(),
                    }),
                    uris: uris.clone(),
                    ..Default::default()
                });
            }
            _ => {
                out.push(ImportedRecord {
                    title,
                    username: String::new(),
                    password: String::new(),
                    url: None,
                    notes: notes.or_else(|| Some(String::new())),
                    totp_secret: None,
                    tags: Vec::new(),
                    record_type: RecordType::Login,
                    card: None,
                    identity: None,
                    uris: Vec::new(),
                    ..Default::default()
                });
            }
        }
        for record in &mut out[item_start..] {
            record.favorite = favorite;
            record.archived = archived;
            record.tags = tags.clone();
            record.folder_name = folder_name.clone();
        }
    }

    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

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

    fn der_len(n: usize) -> Vec<u8> {
        if n < 128 {
            vec![n as u8]
        } else {
            vec![0x81, n as u8]
        }
    }

    fn der_tlv(tag: u8, contents: &[u8]) -> Vec<u8> {
        let mut v = vec![tag];
        v.extend(der_len(contents.len()));
        v.extend_from_slice(contents);
        v
    }

    /// A real unencrypted PKCS8 `ECPrivateKey` (P-256) around `scalar` —
    /// the shape WebAuthn's `exportKey("pkcs8")` produces and Bitwarden's
    /// plaintext exports carry as `keyValue`.
    fn pkcs8_p256(scalar: &[u8]) -> Vec<u8> {
        let sk = p256::SecretKey::from_slice(scalar).expect("scalar");
        let signing_key = p256::ecdsa::SigningKey::from(sk);
        let verifying_key = signing_key.verifying_key();
        let point = verifying_key.to_encoded_point(false);

        let mut ec_key = vec![0x02, 0x01, 0x00];
        ec_key.extend(der_tlv(0x04, scalar));
        let mut bit_string = vec![0x00]; // zero unused bits
        bit_string.extend_from_slice(point.as_bytes());
        let mut key_bit_string = der_tlv(0x03, &bit_string);
        let mut public_key_ctx = vec![0xa0];
        public_key_ctx.extend(der_len(key_bit_string.len()));
        public_key_ctx.append(&mut key_bit_string);
        ec_key.append(&mut public_key_ctx);
        let inner = der_tlv(0x30, &ec_key);

        let algorithm_id = der_tlv(
            0x30,
            &[
                0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, // id-ecPublicKey
                0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, // prime256v1
            ],
        );
        let mut content = vec![0x02, 0x01, 0x00];
        content.extend(algorithm_id);
        content.extend(der_tlv(0x04, &inner));
        der_tlv(0x30, &content)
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
}
