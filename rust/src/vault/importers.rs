//! Vault Importers: Bitwarden JSON, Chrome / Universal CSV, 1Password (.1pux & JSON).
//!
//! Provides high-throughput, memory-safe parsing and batch ingestion of external
//! password manager export formats into NexxPass `NewRecord` structs.

use serde::{Deserialize, Serialize};
use std::io::{Cursor, Read};

use crate::vault::records::{CardData, IdentityData, RecordType, RecordUri, UriMatchMode};

/// Supported import format targets.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum ImportFormat {
    AutoDetect,
    BitwardenJson,
    ChromeCsv,
    OnePassword1Pux,
    OnePasswordJson,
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
}

/// Result summary of an import operation.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct ImportSummary {
    pub total_found: u32,
    pub imported_count: u32,
    pub skipped_count: u32,
    pub errors: Vec<String>,
}

/// Parses raw input bytes according to the specified or auto-detected format.
pub fn parse_import_payload(
    payload: &[u8],
    format: ImportFormat,
) -> Result<(Vec<ImportedRecord>, ImportFormat), String> {
    if payload.is_empty() {
        return Err("Import payload is empty".to_string());
    }

    let detected_format = match format {
        ImportFormat::AutoDetect => detect_format(payload)?,
        other => other,
    };

    let records = match detected_format {
        ImportFormat::BitwardenJson => parse_bitwarden_json(payload)?,
        ImportFormat::ChromeCsv => parse_universal_csv(payload)?,
        ImportFormat::OnePassword1Pux => parse_1password_1pux(payload)?,
        ImportFormat::OnePasswordJson => parse_1password_json(payload)?,
        ImportFormat::AutoDetect => unreachable!(),
    };

    Ok((records, detected_format))
}

/// Auto-detects the import format from magic bytes and payload content.
fn detect_format(payload: &[u8]) -> Result<ImportFormat, String> {
    // 1Password .1pux files are zip archives starting with 'PK\x03\x04'
    if payload.len() >= 4 && payload[0..4] == [0x50, 0x4B, 0x03, 0x04] {
        return Ok(ImportFormat::OnePassword1Pux);
    }

    if let Ok(text) = std::str::from_utf8(payload) {
        let trimmed = text.trim();
        if trimmed.starts_with('{') || trimmed.starts_with('[') {
            if let Ok(v) = serde_json::from_str::<serde_json::Value>(trimmed) {
                if v.get("accounts").is_some()
                    || (v.get("vaults").is_some() && v.get("items").is_none())
                {
                    return Ok(ImportFormat::OnePasswordJson);
                }
                if v.get("items").is_some()
                    || v.get("folders").is_some()
                    || v.get("encrypted").is_some()
                {
                    return Ok(ImportFormat::BitwardenJson);
                }
                // Fallback for generic JSON items array
                if v.is_array() {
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

// ── Bitwarden JSON ──────────────────────────────────────────────────────────

fn parse_bitwarden_json(payload: &[u8]) -> Result<Vec<ImportedRecord>, String> {
    let text = std::str::from_utf8(payload).map_err(|e| format!("Invalid UTF-8: {e}"))?;
    let root: serde_json::Value =
        serde_json::from_str(text).map_err(|e| format!("Invalid JSON: {e}"))?;

    let items = if let Some(arr) = root.get("items").and_then(|v| v.as_array()) {
        arr
    } else if let Some(arr) = root.as_array() {
        arr
    } else {
        return Err("Bitwarden JSON must contain an 'items' array".to_string());
    };

    let mut out = Vec::new();
    for item in items {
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

        match item_type {
            1 => {
                // Login
                let login = item.get("login");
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
                });
            }
            2 => {
                // Secure Note
                out.push(ImportedRecord {
                    title,
                    username: String::new(),
                    password: String::new(),
                    url: None,
                    notes,
                    totp_secret: None,
                    tags: Vec::new(),
                    record_type: RecordType::Login,
                    card: None,
                    identity: None,
                    uris: Vec::new(),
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
                });
            }
            _ => {}
        }
    }

    Ok(out)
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

    let mut out = Vec::new();
    for result in rdr.records() {
        let record = match result {
            Ok(r) => r,
            Err(_) => continue,
        };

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
        });
    }

    Ok(out)
}

// ── 1Password (.1pux & JSON) ────────────────────────────────────────────────

fn parse_1password_1pux(payload: &[u8]) -> Result<Vec<ImportedRecord>, String> {
    let reader = Cursor::new(payload);
    let mut archive = zip::ZipArchive::new(reader)
        .map_err(|e| format!("Failed to read 1PUX zip archive: {e}"))?;

    for i in 0..archive.len() {
        let mut file = archive
            .by_index(i)
            .map_err(|e| format!("Error extracting zip file: {e}"))?;
        if file.name().ends_with("export.json") || file.name().ends_with(".json") {
            let mut contents = Vec::new();
            file.read_to_end(&mut contents)
                .map_err(|e| format!("Error reading export.json: {e}"))?;
            return parse_1password_json(&contents);
        }
    }

    Err("1PUX archive does not contain an export.json file".to_string())
}

fn parse_1password_json(payload: &[u8]) -> Result<Vec<ImportedRecord>, String> {
    let text = std::str::from_utf8(payload).map_err(|e| format!("Invalid UTF-8: {e}"))?;
    let root: serde_json::Value =
        serde_json::from_str(text).map_err(|e| format!("Invalid JSON: {e}"))?;

    let mut raw_items = Vec::new();
    if let Some(accounts) = root.get("accounts").and_then(|a| a.as_array()) {
        for acc in accounts {
            if let Some(vaults) = acc.get("vaults").and_then(|v| v.as_array()) {
                for vault in vaults {
                    if let Some(items) = vault.get("items").and_then(|i| i.as_array()) {
                        raw_items.extend(items.iter());
                    }
                }
            }
        }
    } else if let Some(vaults) = root.get("vaults").and_then(|v| v.as_array()) {
        for vault in vaults {
            if let Some(items) = vault.get("items").and_then(|i| i.as_array()) {
                raw_items.extend(items.iter());
            }
        }
    } else if let Some(items) = root.get("items").and_then(|i| i.as_array()) {
        raw_items.extend(items.iter());
    } else if let Some(arr) = root.as_array() {
        raw_items.extend(arr.iter());
    } else {
        return Err("No valid 1Password accounts or items found in JSON".to_string());
    }

    let mut out = Vec::new();
    for item in raw_items {
        let overview = item.get("overview");
        let details = item.get("details");
        let category = item
            .get("category")
            .and_then(|v| v.as_str())
            .unwrap_or("LOGIN");

        let title = overview
            .and_then(|o| o.get("title"))
            .and_then(|v| v.as_str())
            .unwrap_or("Untitled")
            .trim()
            .to_string();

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
            .and_then(|o| o.get("URLs"))
            .and_then(|v| v.as_array())
        {
            for u_obj in urls {
                if let Some(u_str) = u_obj
                    .get("u")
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

        match category {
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
                        let val = f.get("value").and_then(|v| v.as_str()).unwrap_or("");
                        if designation == "username" && username.is_empty() {
                            username = val.to_string();
                        } else if designation == "password" && password.is_empty() {
                            password = val.to_string();
                        }
                    }
                }

                if let Some(fields) = details
                    .and_then(|d| d.get("fields"))
                    .and_then(|v| v.as_array())
                {
                    for f in fields {
                        let id = f
                            .get("id")
                            .or_else(|| f.get("name"))
                            .and_then(|v| v.as_str())
                            .unwrap_or("");
                        let designation =
                            f.get("designation").and_then(|v| v.as_str()).unwrap_or("");
                        if (designation == "username" || id == "username") && username.is_empty() {
                            if let Some(v) = f.get("value").and_then(|v| v.as_str()) {
                                username = v.to_string();
                            }
                        } else if (designation == "password" || id == "password")
                            && password.is_empty()
                        {
                            if let Some(v) = f.get("value").and_then(|v| v.as_str()) {
                                password = v.to_string();
                            }
                        } else if id == "totp" || id == "one-time password" || id == "OTP" {
                            if let Some(v) = f.get("value").and_then(|v| v.as_str()) {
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
                });
            }
            "CREDIT_CARD" => {
                let mut cardholder_name = String::new();
                let mut number = String::new();
                let mut exp_month = None;
                let mut exp_year = None;
                let mut code = String::new();
                let mut brand = None;

                if let Some(fields) = details
                    .and_then(|d| d.get("fields"))
                    .and_then(|v| v.as_array())
                {
                    for f in fields {
                        let id = f
                            .get("id")
                            .or_else(|| f.get("name"))
                            .and_then(|v| v.as_str())
                            .unwrap_or("");
                        let val = f.get("value").and_then(|v| v.as_str()).unwrap_or("");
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
                    uris: Vec::new(),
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

                if let Some(fields) = details
                    .and_then(|d| d.get("fields"))
                    .and_then(|v| v.as_array())
                {
                    for f in fields {
                        let id = f
                            .get("id")
                            .or_else(|| f.get("name"))
                            .and_then(|v| v.as_str())
                            .unwrap_or("");
                        let val = f.get("value").and_then(|v| v.as_str()).unwrap_or("");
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
                    uris: Vec::new(),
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
                });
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

        // Create in-memory zip containing export.json
        let mut zip_buf = Vec::new();
        {
            let mut zip = zip::ZipWriter::new(std::io::Cursor::new(&mut zip_buf));
            let options = zip::write::SimpleFileOptions::default()
                .compression_method(zip::CompressionMethod::Deflated);
            zip.start_file("export.json", options).unwrap();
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
}
