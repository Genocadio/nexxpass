//! Vault Importers: Bitwarden JSON, Chrome / Universal CSV, 1Password (.1pux & JSON).
//!
//! Provides high-throughput, memory-safe parsing and batch ingestion of external
//! password manager export formats into NexxPass `NewRecord` structs.

use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::io::{Cursor, Read};

use crate::vault::records::{
    ApiCredentialData, CardData, CustomField, CustomFieldValue, DatabaseData, EnvironmentData,
    IdentityData, LinkedRecordRef, LoginData, PasskeyData, PasswordHistoryEntry, RecordPlaintext,
    RecordType, RecordUri, SecureNoteData, SecureNoteFormat, SecurityQuestion, SshKeyData,
    UriMatchMode, WifiData,
};

macro_rules! debug_eprintln {
    ($($arg:tt)*) => {
        if cfg!(debug_assertions) {
            eprintln!($($arg)*);
        }
    };
}

mod bitwarden;
mod common;
mod nexxpass;
mod onepassword;
mod universal_csv;

use bitwarden::*;
use common::*;
use nexxpass::*;
use onepassword::*;
use universal_csv::*;

pub(crate) use bitwarden::normalize_b64_to_b64u;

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
    pub environment: Option<EnvironmentData>,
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

#[cfg(test)]
mod tests;
