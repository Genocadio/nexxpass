//! Runs the import pipeline (parse → build_import_login → validate) against a
//! real export file on disk. Opt-in: set `NEXXPASS_IMPORT_FIXTURE` to the path
//! of a `.1pux` / `.json` / `.csv` export. Skipped when unset so CI stays hermetic.

use crate::api::core::{import_vault_records, ImportFormat, ImportResult};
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

    let (parsed, fmt) = match importers::parse_import_payload(&payload, importers::ImportFormat::AutoDetect) {
        Ok(v) => v,
        Err(e) => panic!("parse failed: {e}"),
    };
    eprintln!("parsed {} records as {:?}", parsed.len(), fmt);

    // Mirror what import_vault_records does for each record, then validate.
    let mut failures: Vec<String> = Vec::new();
    for rec in &parsed {
        let login = crate::api::core::build_import_login(rec);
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
            custom_fields: rec.custom_fields.clone(),
            security_questions: rec.security_questions.clone(),
            password_history: rec.password_history.clone(),
            linked_records: rec.linked_records.clone(),
            folder_uuid: None,
            attachments: Vec::new(),
            trashed_at: None,
        };
        if let Err(e) = crate::api::core::validate_record_payload(&pt) {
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
            skipped_count,
            errors,
        }) => eprintln!(
            "import_vault_records: found={total_found} imported={imported_count} skipped={skipped_count} errors={:?}",
            errors.iter().take(10).collect::<Vec<_>>()
        ),
        Err(e) => eprintln!("import_vault_records (expected without session): {e}"),
    }
}

/// Imports the *same* export four times into one fresh vault.
///
/// Documents the current (nonexistent) duplicate handling: every parsed record
/// is inserted under a brand-new uuid, so N imports yield N× records.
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

    let guard = crate::api::core::TEST_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    crate::api::core::set_db_path(db.clone());
    crate::api::core::create_vault(db.clone(), b"dup-test-pass".to_vec()).expect("create vault");
    crate::api::core::unlock_vault(db.clone(), b"dup-test-pass".to_vec()).expect("unlock vault");

    let mut per_import: Vec<u32> = Vec::new();
    let mut counts: Vec<usize> = Vec::new();
    for round in 1..=4u32 {
        let res = crate::api::core::import_vault_records(
            payload.clone(),
            crate::api::core::ImportFormat::AutoDetect,
        )
        .expect("import");
        let total = crate::api::core::list_records().expect("list").len();
        eprintln!(
            "[dup] import #{round}: found={} imported={} skipped={} -> vault total={total}",
            res.total_found, res.imported_count, res.skipped_count
        );
        per_import.push(res.imported_count);
        counts.push(total);
    }

    // Duplicate fingerprint: how many records share (title, username).
    let titles: std::collections::HashMap<(String, String), usize> = {
        let mut m: std::collections::HashMap<(String, String), usize> =
            std::collections::HashMap::new();
        for r in crate::api::core::list_records().expect("list") {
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

    let first = per_import.first().copied().unwrap_or(0);
    assert!(
        first > 0,
        "fixture imported nothing; check NEXXPASS_IMPORT_FIXTURE"
    );
    assert!(
        per_import.iter().all(|&n| n == first),
        "expected identical import counts each round, got {per_import:?}"
    );
    let expected: Vec<usize> = (1..=4).map(|i| i * first as usize).collect();
    assert_eq!(
        counts, expected,
        "re-importing the same file should duplicate every record \
         (no dedupe today); counts={counts:?}"
    );
    assert!(
        max_copies >= 4,
        "expected at least 4 copies of each record, got max {max_copies}"
    );
}
