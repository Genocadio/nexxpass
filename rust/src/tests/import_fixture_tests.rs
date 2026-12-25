//! Runs the import pipeline (parse → build_import_login → validate) against a
//! real export file on disk. Opt-in: set `NEXXPASS_IMPORT_FIXTURE` to the path
//! of a `.1pux` / `.json` / `.csv` export. Skipped when unset so CI stays hermetic.

use crate::api::import::{
    apply_import, import_vault_records, scan_import, ImportAction, ImportPlanEntry,
};

use crate::api::types::{ImportFormat, ImportResult};
use crate::vault::importers;

#[test]
fn test_real_export_fixture_end_to_end() {
    let path = match std::env::var("NEXXPASS_IMPORT_FIXTURE") {
        Ok(p) if !p.is_empty() => p,
        _ => {
            eprintln!("NEXXPASS_IMPORT_FIXTURE not set; skipping real-export test");
            return;
        }
    };
    let payload = std::fs::read(&path).expect("read fixture");

    let (parsed, fmt) =
        match importers::parse_import_payload(&payload, importers::ImportFormat::AutoDetect) {
            Ok(v) => v,
            Err(e) => panic!("parse failed: {e}"),
        };
    eprintln!("parsed {} records as {:?}", parsed.len(), fmt);

    // Mirror what import_vault_records does for each record, then validate.
    let mut failures: Vec<String> = Vec::new();
    for rec in &parsed {
        let login = crate::api::internal::build_import_login(rec);
        let pt = crate::vault::records::RecordPlaintext {
            schema_version: crate::vault::records::RECORD_SCHEMA_VERSION,
            uuid: uuid::Uuid::new_v4().to_string(),
            title: rec.title.clone(),
            notes: rec.notes.clone(),
            url: rec.url.clone(),
            tags: rec.tags.clone(),
            favorite: rec.favorite,
            archived: rec.archived,
            created_at: rec.created_at.unwrap_or(0),
            updated_at: rec.updated_at.unwrap_or(0),
            record_type: rec.record_type,
            login,
            uris: rec.uris.clone(),
            secure_note: rec.secure_note.clone(),
            card: rec.card.clone(),
            identity: rec.identity.clone(),
            ssh_key: rec.ssh_key.clone(),
            wifi: rec.wifi.clone(),
            database: rec.database.clone(),
            api_credential: rec.api_credential.clone(),
            environment: rec.environment.clone(),
            passkey: rec.passkey.clone(),
            custom_fields: rec.custom_fields.clone(),
            security_questions: rec.security_questions.clone(),
            password_history: rec.password_history.clone(),
            linked_records: rec.linked_records.clone(),
            folder_uuid: None,
            attachments: Vec::new(),
            trashed_at: None,
        };
        if let Err(e) = crate::api::convert::validate_record_payload(&pt) {
            failures.push(format!(
                "{:?} | type={:?} | {e}",
                pt.title.chars().take(40).collect::<String>(),
                pt.record_type
            ));
        }
    }

    eprintln!(
        "validated {} records, {} failures",
        parsed.len(),
        failures.len()
    );
    for f in failures.iter().take(30) {
        eprintln!("  FAIL {f}");
    }
    assert!(
        failures.is_empty(),
        "{} of {} records failed validation",
        failures.len(),
        parsed.len()
    );

    // Also exercise the real entry point (requires an unlocked vault; only
    // meaningful when a test session is active — tolerate the no-session error).
    match import_vault_records(payload, ImportFormat::AutoDetect) {
        Ok(ImportResult {
            total_found,
            imported_count,
            merged_count,
            skipped_count,
            errors,
        }) => eprintln!(
            "import_vault_records: found={total_found} imported={imported_count} \
             merged={merged_count} skipped={skipped_count} errors={:?}",
            errors.iter().take(10).collect::<Vec<_>>()
        ),
        Err(e) => eprintln!("import_vault_records (expected without session): {e}"),
    }
}

/// Imports the *same* export into one fresh vault, twice over.
///
/// Round 1 uses the legacy insert-everything path, which still gives N× records
/// when you ask for it. Rounds 2-4 go through the new scan → plan → apply
/// pipeline: the scan must flag every record as a duplicate, and the plan must
/// be able to skip or merge all of them without changing the vault's count.
#[test]
fn test_repeated_import_duplicates_every_record() {
    let path = match std::env::var("NEXXPASS_IMPORT_FIXTURE") {
        Ok(p) if !p.is_empty() => p,
        _ => {
            eprintln!("NEXXPASS_IMPORT_FIXTURE not set; skipping duplicate-import test");
            return;
        }
    };
    let payload = std::fs::read(&path).expect("read fixture");

    let f = tempfile::NamedTempFile::new().expect("tmp db");
    let db = f.path().to_str().unwrap().to_string();
    std::fs::remove_file(&db).ok();

    let guard = crate::api::internal::TEST_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    crate::api::vault::set_db_path(db.clone());
    crate::api::vault::create_vault(db.clone(), b"dup-test-pass".to_vec()).expect("create vault");
    crate::api::vault::unlock_vault(db.clone(), b"dup-test-pass".to_vec()).expect("unlock vault");

    let plan_for = |scan: &crate::api::import::ImportScan, action| -> Vec<ImportPlanEntry> {
        scan.candidates
            .iter()
            .map(|c| ImportPlanEntry {
                index: c.index,
                action,
                merge_uuid: if action == ImportAction::Merge {
                    c.existing.as_ref().map(|e| e.uuid.clone())
                } else {
                    None
                },
            })
            .collect()
    };

    // Round 1 — legacy path: everything inserted under a fresh uuid.
    let first = import_vault_records(payload.clone(), ImportFormat::AutoDetect).expect("import");
    let after_first = crate::api::records::list_records().expect("list").len();
    eprintln!(
        "[dup] import #1: found={} imported={} -> vault total={after_first}",
        first.total_found, first.imported_count
    );
    let found = first.total_found;

    // Round 2 — scan must flag every single record as already present.
    let scan = scan_import(payload.clone(), ImportFormat::AutoDetect).expect("scan");
    eprintln!(
        "[dup] scan: found={} duplicates={}",
        scan.total_found, scan.duplicate_count
    );
    assert_eq!(scan.total_found, found, "scan must see the same records");
    assert_eq!(
        scan.duplicate_count, scan.total_found,
        "re-importing should flag every record as a duplicate"
    );
    assert!(
        scan.candidates.iter().all(|c| c
            .existing
            .as_ref()
            .map(|e| !e.uuid.is_empty())
            .unwrap_or(false)),
        "every duplicate candidate should carry the uuid it collides with"
    );

    // Round 3 — plan all Skip: nothing changes.
    let skipped = apply_import(
        payload.clone(),
        ImportFormat::AutoDetect,
        plan_for(&scan, ImportAction::Skip),
        None,
        true,
    )
    .expect("skip plan");
    let after_skip = crate::api::records::list_records().expect("list").len();
    eprintln!(
        "[dup] apply(skip): imported={} merged={} skipped={} -> vault total={after_skip}",
        skipped.imported_count, skipped.merged_count, skipped.skipped_count
    );
    assert_eq!(skipped.imported_count, 0);
    assert_eq!(skipped.merged_count, 0);
    assert_eq!(skipped.skipped_count, found);
    assert_eq!(after_skip, after_first, "skip must not touch the vault");

    // Round 4 — plan all Merge: same records, each folded into its twin.
    let merged = apply_import(
        payload.clone(),
        ImportFormat::AutoDetect,
        plan_for(&scan, ImportAction::Merge),
        None,
        true,
    )
    .expect("merge plan");
    let after_merge = crate::api::records::list_records().expect("list").len();
    eprintln!(
        "[dup] apply(merge): imported={} merged={} skipped={} -> vault total={after_merge}",
        merged.imported_count, merged.merged_count, merged.skipped_count
    );
    assert_eq!(merged.imported_count, 0, "merge must not insert new rows");
    assert_eq!(merged.merged_count, found, "every duplicate should merge");
    assert_eq!(after_merge, after_first, "merge must not change the count");
    assert_eq!(
        merged.errors,
        Vec::<String>::new(),
        "merge errors: {:?}",
        merged.errors
    );

    // Duplicate fingerprint: how many records share (title, username).
    let titles: std::collections::HashMap<(String, String), usize> = {
        let mut m: std::collections::HashMap<(String, String), usize> =
            std::collections::HashMap::new();
        for r in crate::api::records::list_records().expect("list") {
            *m.entry((r.title.clone(), r.username.clone())).or_insert(0) += 1;
        }
        m
    };
    let groups = titles.len();
    let copies: usize = titles.values().copied().sum();
    let max_copies = titles.values().copied().max().unwrap_or(0);
    eprintln!(
        "[dup] distinct (title, username) pairs={groups}, records={copies}, max copies of one pair={max_copies}"
    );

    drop(guard);

    assert!(
        first.imported_count > 0,
        "fixture imported nothing; check NEXXPASS_IMPORT_FIXTURE"
    );
    assert_eq!(
        after_first, found as usize,
        "round 1 should leave exactly one copy of each record"
    );
    assert!(
        max_copies >= 1,
        "expected at least one record, got max {max_copies}"
    );
}

/// A tiny Bitwarden export: two logins, one of them filed under "From Export".
fn folder_fixture_payload() -> Vec<u8> {
    br#"{
      "folders": [{ "id": "f-export", "name": "From Export" }],
      "items": [
        { "type": 1, "name": "Site A", "folderId": "f-export",
          "login": { "username": "a@example.com", "password": "pw" } },
        { "type": 1, "name": "Site B",
          "login": { "username": "b@example.com", "password": "pw" } }
      ]
    }"#
    .to_vec()
}

/// Where an import lands is the caller's call, not the export's.
///
/// A destination the vault actually holds wins for every record, and — since
/// the batch has a home — the export's own folder names are not invented. An
/// unknown destination strands the records, so it falls back to those names.
#[test]
fn test_apply_import_files_records_into_the_chosen_folder() {
    let payload = folder_fixture_payload();

    let f = tempfile::NamedTempFile::new().expect("tmp db");
    let db = f.path().to_str().unwrap().to_string();
    std::fs::remove_file(&db).ok();

    let guard = crate::api::internal::TEST_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    crate::api::vault::set_db_path(db.clone());
    crate::api::vault::create_vault(db.clone(), b"folder-test-pass".to_vec())
        .expect("create vault");
    crate::api::vault::unlock_vault(db.clone(), b"folder-test-pass".to_vec())
        .expect("unlock vault");

    let chosen = crate::api::folders::add_folder("Chosen".to_string(), None).expect("folder");

    // Round 1 — a real destination: both records go there, no folder invented.
    let first = apply_import(
        payload.clone(),
        ImportFormat::AutoDetect,
        Vec::new(),
        Some(chosen.clone()),
        false,
    )
    .expect("apply with destination");
    assert_eq!(first.imported_count, 2, "{first:?}");

    let into_chosen: Vec<_> = crate::api::records::list_records()
        .expect("list")
        .into_iter()
        .filter(|r| r.folder_uuid.as_deref() == Some(chosen.as_str()))
        .collect();
    assert_eq!(
        into_chosen.len(),
        2,
        "every import should land in the chosen folder"
    );

    let names = folder_names();
    assert!(
        !names.iter().any(|n| n == "From Export"),
        "a chosen destination means the export's folder is not invented: {names:?}"
    );

    // Round 2 — a destination the vault does not hold falls back to the
    // export's own folder names rather than stranding the records.
    let second = apply_import(
        payload.clone(),
        ImportFormat::AutoDetect,
        Vec::new(),
        Some("does-not-exist".to_string()),
        false,
    )
    .expect("apply with unknown destination");
    assert_eq!(second.imported_count, 2, "{second:?}");

    let names = folder_names();
    assert!(
        names.iter().any(|n| n == "From Export"),
        "unknown destination should fall back to the export's folder: {names:?}"
    );

    drop(guard);
}

fn folder_names() -> Vec<String> {
    crate::api::folders::list_folders()
        .expect("list folders")
        .into_iter()
        .map(|f| f.name)
        .collect()
}

/// The other half of the destination question: keeping the export's own
/// grouping, with a default folder for the records it did not file.
#[test]
fn test_apply_import_can_match_the_exports_folders() {
    let payload = folder_fixture_payload();

    let f = tempfile::NamedTempFile::new().expect("tmp db");
    let db = f.path().to_str().unwrap().to_string();
    std::fs::remove_file(&db).ok();

    let guard = crate::api::internal::TEST_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    crate::api::vault::set_db_path(db.clone());
    crate::api::vault::create_vault(db.clone(), b"folder-test-pass".to_vec())
        .expect("create vault");
    crate::api::vault::unlock_vault(db.clone(), b"folder-test-pass".to_vec())
        .expect("unlock vault");

    let personal = crate::api::folders::add_folder("Personal".to_string(), None).expect("folder");

    let res = apply_import(
        payload.clone(),
        ImportFormat::AutoDetect,
        Vec::new(),
        Some(personal.clone()),
        true,
    )
    .expect("apply grouping on");
    assert_eq!(res.imported_count, 2, "{res:?}");

    // The folder the export asked for now exists in the vault…
    let names = folder_names();
    assert!(
        names.iter().any(|n| n == "From Export"),
        "grouping on must invent the export's folder: {names:?}"
    );

    // …the record it filed went there, and the one it left loose went to the
    // default folder instead of the root.
    let folders = crate::api::folders::list_folders().expect("list folders");
    let export_uuid = folders
        .iter()
        .find(|f| f.name == "From Export")
        .map(|f| f.uuid.clone())
        .expect("export folder");

    let records = crate::api::records::list_records().expect("list");
    let filed: Vec<_> = records
        .iter()
        .filter(|r| r.folder_uuid.as_deref() == Some(export_uuid.as_str()))
        .collect();
    assert_eq!(
        filed.len(),
        1,
        "exactly the record the export filed: {records:?}"
    );
    assert_eq!(filed[0].title, "Site A");

    let loose: Vec<_> = records
        .iter()
        .filter(|r| r.folder_uuid.as_deref() == Some(personal.as_str()))
        .collect();
    assert_eq!(
        loose.len(),
        1,
        "unfiled record should use the default: {records:?}"
    );
    assert_eq!(loose[0].title, "Site B");

    drop(guard);
}
