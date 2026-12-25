//! Import: duplicate scan and merge plan.

use std::collections::HashMap;

use super::import_apply::apply_import_inner;
use super::import_merge::{
    display_username, existing_key, incoming_key, incoming_url, incoming_username, record_url,
    title_user_key, user_url_key,
};
use super::internal::load_all_decrypted;
use super::records::record_type_name;
use super::types::{ImportFormat, ImportResult};
use crate::database::{self};
use crate::errors::NexxError;
use crate::vault::header::VaultHeader;
use crate::vault::importers::ImportedRecord;
use crate::vault::state::{self};

/// An already-stored record that collides with an incoming one.
#[derive(Debug, Clone)]
pub struct ExistingImportMatch {
    pub uuid: String,
    pub title: String,
    pub username: String,
    pub url: Option<String>,
    pub created_at: i64,
    pub updated_at: i64,
}

/// One parsed export record, flagged when the vault already holds its twin.
#[derive(Debug, Clone)]
pub struct ImportCandidate {
    pub index: u32,
    pub title: String,
    pub username: String,
    pub url: Option<String>,
    pub record_type: String,
    pub created_at: Option<i64>,
    pub updated_at: Option<i64>,
    /// Vault twin this candidate collides with, if any.
    pub existing: Option<ExistingImportMatch>,
}

/// Dry-run result: what the export holds and which of it already exists.
#[derive(Debug, Clone)]
pub struct ImportScan {
    pub format: String,
    pub total_found: u32,
    pub duplicate_count: u32,
    pub candidates: Vec<ImportCandidate>,
    /// Distinct folder names the export files its own records under, sorted.
    ///
    /// Empty when the source carries no grouping (Chrome CSV, 1Password),
    /// which is the signal for the UI to skip the "how should this be filed?"
    /// question entirely.
    pub folder_names: Vec<String>,
}

/// What should happen to a single incoming record.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ImportAction {
    Insert,
    Skip,
    Merge,
}

/// A per-record decision handed back to Rust by the import UI.
#[derive(Debug, Clone)]
pub struct ImportPlanEntry {
    pub index: u32,
    pub action: ImportAction,
    /// Existing uuid folded into when `action` is [`ImportAction::Merge`].
    pub merge_uuid: Option<String>,
}

fn to_stored_format(format: ImportFormat) -> crate::vault::importers::ImportFormat {
    use crate::vault::importers::ImportFormat as StoredImportFormat;
    match format {
        ImportFormat::AutoDetect => StoredImportFormat::AutoDetect,
        ImportFormat::BitwardenJson => StoredImportFormat::BitwardenJson,
        ImportFormat::ChromeCsv => StoredImportFormat::ChromeCsv,
        ImportFormat::OnePassword1Pux => StoredImportFormat::OnePassword1Pux,
        ImportFormat::OnePasswordJson => StoredImportFormat::OnePasswordJson,
        ImportFormat::NexxPassJson => StoredImportFormat::NexxPassJson,
        ImportFormat::Cxf => StoredImportFormat::Cxf,
    }
}

/// Parse an export into vault-ready records. Shared by [`scan_import`] and
/// [`apply_import`] so both agree on what the file contains.
pub(crate) fn parse_imported_records(
    payload: &[u8],
    format: ImportFormat,
) -> Result<(Vec<ImportedRecord>, crate::vault::importers::ImportFormat), NexxError> {
    use crate::vault::importers;
    let stored_format = to_stored_format(format);
    importers::parse_import_payload(payload, stored_format).map_err(NexxError::StorageError)
}

/// Dry-run an export: parse it and report which incoming records already have a
/// twin in the vault, so the UI can ask merge-or-skip before writing anything.
///
/// Nothing is written. Records the vault does not hold come back with
/// `existing = null` and are meant to be inserted as-is.
pub fn scan_import(payload: Vec<u8>, format: ImportFormat) -> Result<ImportScan, NexxError> {
    let (records, detected) = parse_imported_records(&payload, format)?;
    let total_found = records.len() as u32;

    // Three passes of duplicate detection, most specific first: the exact
    // type|title|username|url key, then title+username with the URL ignored,
    // then username+URL with the title ignored. A record the exact key
    // misses (renamed title, different URL spelling) would otherwise import
    // as a *second* copy beside the very record it matches — the review
    // screen never gets the chance to call it a duplicate.
    let mut existing_exact: HashMap<String, ExistingImportMatch> = HashMap::new();
    let mut existing_title_user: HashMap<String, ExistingImportMatch> = HashMap::new();
    let mut existing_user_url: HashMap<String, ExistingImportMatch> = HashMap::new();
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        for s in load_all_decrypted(&conn, &header, &header_bytes, &session.dek)? {
            let pt = &s.plaintext;
            let m = ExistingImportMatch {
                uuid: pt.uuid.clone(),
                title: pt.title.clone(),
                username: display_username(pt),
                url: record_url(pt),
                created_at: pt.created_at,
                updated_at: pt.updated_at,
            };
            existing_exact
                .entry(existing_key(pt))
                .or_insert_with(|| m.clone());
            existing_title_user
                .entry(title_user_key(
                    pt.record_type,
                    &pt.title,
                    &display_username(pt),
                ))
                .or_insert_with(|| m.clone());
            if let Some(key) = user_url_key(
                pt.record_type,
                &display_username(pt),
                record_url(pt).as_deref(),
            ) {
                existing_user_url.entry(key).or_insert_with(|| m);
            }
        }
        Ok(())
    })?;

    let mut duplicate_count: u32 = 0;
    let mut candidates = Vec::with_capacity(records.len());
    for (index, rec) in records.iter().enumerate() {
        let username = incoming_username(rec);
        let url = incoming_url(rec);
        let existing = existing_exact
            .get(&incoming_key(rec))
            .cloned()
            .or_else(|| {
                existing_title_user
                    .get(&title_user_key(rec.record_type, &rec.title, &username))
                    .cloned()
            })
            .or_else(|| {
                user_url_key(rec.record_type, &username, url.as_deref())
                    .and_then(|key| existing_user_url.get(&key).cloned())
            });
        if existing.is_some() {
            duplicate_count += 1;
        }
        candidates.push(ImportCandidate {
            index: index as u32,
            title: rec.title.clone(),
            username,
            url,
            record_type: record_type_name(rec.record_type).to_string(),
            created_at: rec.created_at,
            updated_at: rec.updated_at,
            existing,
        });
    }

    // What the export would call its folders, had the vault to put them in.
    let mut folder_names: Vec<String> = records
        .iter()
        .filter_map(|r| r.folder_name.clone())
        .filter(|n| !n.is_empty())
        .collect();
    folder_names.sort();
    folder_names.dedup();

    Ok(ImportScan {
        format: format!("{detected:?}"),
        total_found,
        duplicate_count,
        candidates,
        folder_names,
    })
}

/// Ingests and batch-imports records from raw payload bytes (JSON, CSV, or .1pux zip) into the active unlocked vault.
///
/// Shorthand for [`apply_import`] with an empty plan: every parsed record is
/// inserted, nothing is merged or skipped.
pub fn import_vault_records(
    payload: Vec<u8>,
    format: ImportFormat,
) -> Result<ImportResult, NexxError> {
    apply_import(payload, format, Vec::new(), None, true)
}

/// Writes an export into the vault, honouring the per-record decisions the UI
/// collected after [`scan_import`]. Records absent from `plan` are inserted.
///
/// # Folder destination
///
/// * `group_by_export_folder = true` — the export's own folder names win:
///   missing ones are created, records they name land in them, and records
///   the export did not file land in `folder_uuid` (the default folder).
/// * `group_by_export_folder = false` — the whole batch is folded into
///   `folder_uuid` and no folder is invented. `None` means the vault root.
///
/// Either way an `folder_uuid` the vault does not hold falls back to the
/// export's grouping rather than stranding the batch in a folder that no
/// longer exists. Merged records keep the folder they already lived in.
pub fn apply_import(
    payload: Vec<u8>,
    format: ImportFormat,
    plan: Vec<ImportPlanEntry>,
    folder_uuid: Option<String>,
    group_by_export_folder: bool,
) -> Result<ImportResult, NexxError> {
    apply_import_inner(
        payload,
        format,
        plan,
        folder_uuid,
        group_by_export_folder,
        &[],
        None,
        false,
    )
}
