//! Duplicate detection and merge semantics for imports that *update* the
//! record they collide with instead of filing a second copy beside it.
//!
//! Three properties the review screen depends on:
//! 1. A renamed title or a different URL spelling of the same account is
//!    still recognised as a duplicate (the fallback passes of the match).
//! 2. Merging folds in fields the existing record lacked — a password-only
//!    entry meets the passkey variant of itself and ends up with both.
//! 3. Several records of one export targeting the same existing record
//!    accumulate, instead of the last merge clobbering the earlier ones.

use crate::api::import::{apply_import, scan_import, ImportAction, ImportPlanEntry};

use crate::api::records::{get_record, list_records};

use crate::api::types::ImportFormat;

const PASS: &[u8] = b"import-update-test";

/// A plaintext Bitwarden export — the one format that carries both a
/// password and a `fido2Credentials` passkey on the same login shape.
fn bw_export(items: Vec<serde_json::Value>) -> Vec<u8> {
    serde_json::json!({
        "encrypted": false,
        "folders": [],
        "items": items,
    })
    .to_string()
    .into_bytes()
}

fn login_item(
    name: &str,
    username: &str,
    password: Option<&str>,
    uris: &[&str],
    revision_date: &str,
    passkey: bool,
) -> serde_json::Value {
    let mut login = serde_json::json!({
        "username": username,
        "password": password,
        "totp": null,
        "uris": uris
            .iter()
            .map(|u| serde_json::json!({ "uri": u, "match": null }))
            .collect::<Vec<_>>(),
    });
    if passkey {
        // Scalar 1 on P-256: a valid, fixed private key for the fixture.
        login["fido2Credentials"] = serde_json::json!([{
            "credentialId": "Y3JlZC0x",
            "rpId": "example.com",
            "rpName": "Example",
            "userHandle": "YWxpY2U",
            "userDisplayName": "Alice",
            "keyCurve": "P-256",
            "keyValue": "AQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
            "discoverable": true,
        }]);
    }
    serde_json::json!({
        "id": "item-1",
        "organizationId": null,
        "folderId": null,
        "type": 1,
        "name": name,
        "notes": null,
        "favorite": false,
        "login": login,
        "fields": [],
        "passwordHistory": [],
        "creationDate": "2026-01-01T00:00:00.000Z",
        "revisionDate": revision_date,
        "deletedDate": null,
        "reprompt": 0,
    })
}

/// What the importer parses a payload's single record's revision date into —
/// the tests compare stored timestamps against this rather than hardcoding
/// epoch constants that could drift from the date literals.
fn parsed_revision(payload: &[u8]) -> i64 {
    let scan = scan_import(payload.to_vec(), ImportFormat::AutoDetect).expect("scan");
    scan.candidates[0]
        .updated_at
        .expect("fixture revision date")
}

/// A fresh vault on a temp database, unlocked, serialized behind TEST_LOCK
/// like every other session-touching test.
fn with_vault(f: impl FnOnce()) {
    let tmp = tempfile::NamedTempFile::new().expect("tmp db");
    let db = tmp.path().to_str().unwrap().to_string();
    std::fs::remove_file(&db).ok();
    let _guard = crate::api::internal::TEST_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    crate::api::vault::set_db_path(db.clone());
    crate::api::vault::create_vault(db.clone(), PASS.to_vec()).expect("create vault");
    crate::api::vault::unlock_vault(db.clone(), PASS.to_vec()).expect("unlock vault");
    f();
    drop(_guard);
}

#[test]
fn scan_pairs_renamed_titles_and_url_variants() {
    with_vault(|| {
        let seed = bw_export(vec![login_item(
            "Example",
            "alice@example.com",
            Some("pw"),
            &["https://login.example.com"],
            "2026-01-01T00:00:00.000Z",
            false,
        )]);
        apply_import(seed, ImportFormat::AutoDetect, vec![], None, true).expect("seed");

        // Same title + username, different URL spelling of the same site:
        // the exact key splits them apart, the title+username pass pairs them.
        let url_variant = bw_export(vec![login_item(
            "Example",
            "alice@example.com",
            Some("pw"),
            &["https://example.com"],
            "2026-01-01T00:00:00.000Z",
            false,
        )]);
        let scan = scan_import(url_variant, ImportFormat::AutoDetect).expect("scan");
        assert_eq!(
            scan.duplicate_count, 1,
            "a different URL spelling must still pair with the existing record"
        );

        // Renamed title, same username + URL: the username+URL pass pairs them.
        let renamed = bw_export(vec![login_item(
            "Example SSO",
            "alice@example.com",
            Some("pw"),
            &["https://login.example.com"],
            "2026-01-01T00:00:00.000Z",
            false,
        )]);
        let scan = scan_import(renamed, ImportFormat::AutoDetect).expect("scan");
        assert_eq!(
            scan.duplicate_count, 1,
            "a renamed title must still find its twin"
        );

        // A second account on the same site shares neither username nor
        // title — the fallbacks must not drag it into the pair.
        let other_user = bw_export(vec![login_item(
            "Example",
            "bob@example.com",
            Some("pw2"),
            &["https://login.example.com"],
            "2026-01-01T00:00:00.000Z",
            false,
        )]);
        let scan = scan_import(other_user, ImportFormat::AutoDetect).expect("scan");
        assert_eq!(
            scan.duplicate_count, 0,
            "a different account must import as a new record, not merge"
        );
    });
}

#[test]
fn merge_incorporates_new_fields_without_dropping_the_old() {
    with_vault(|| {
        let seed = bw_export(vec![login_item(
            "Example",
            "alice@example.com",
            Some("old-secret"),
            &["https://example.com"],
            "2026-01-01T00:00:00.000Z",
            false,
        )]);
        apply_import(seed, ImportFormat::AutoDetect, vec![], None, true).expect("seed");
        let seeded = list_records().expect("list");
        assert_eq!(seeded.len(), 1);
        let uuid = seeded[0].uuid.clone();
        let t1 = seeded[0].updated_at;

        // The transfer brings the same account with a passkey and no
        // password of its own, under a newer revision date.
        let incoming = bw_export(vec![login_item(
            "Example",
            "alice@example.com",
            None,
            &["https://example.com"],
            "2026-06-01T00:00:00.000Z",
            true,
        )]);
        let t2 = parsed_revision(&incoming);
        assert!(t2 > t1, "the fixture must actually be newer than the seed");

        let scan = scan_import(incoming.clone(), ImportFormat::AutoDetect).expect("scan");
        assert_eq!(scan.duplicate_count, 1);
        let target = scan.candidates[0]
            .existing
            .as_ref()
            .expect("duplicate match")
            .uuid
            .clone();
        assert_eq!(target, uuid);

        let plan = vec![ImportPlanEntry {
            index: 0,
            action: ImportAction::Merge,
            merge_uuid: Some(target),
        }];
        let result =
            apply_import(incoming, ImportFormat::AutoDetect, plan, None, true).expect("merge");
        assert_eq!(
            result.imported_count, 0,
            "merge must not insert a second copy"
        );
        assert_eq!(result.merged_count, 1);
        assert_eq!(list_records().expect("list").len(), 1);

        let rec = get_record(uuid).expect("read merged record");
        assert_eq!(
            rec.password, "old-secret",
            "the password the export lacked must survive the merge"
        );
        assert!(
            rec.passkey.is_some(),
            "the passkey the export brought must be incorporated"
        );
        assert_eq!(rec.updated_at, t2, "the newer revision date must land");
    });
}

#[test]
fn two_records_merging_into_one_target_accumulate() {
    with_vault(|| {
        let seed = bw_export(vec![login_item(
            "Example",
            "alice@example.com",
            Some("old-secret"),
            &["https://example.com"],
            "2026-01-01T00:00:00.000Z",
            false,
        )]);
        apply_import(seed, ImportFormat::AutoDetect, vec![], None, true).expect("seed");
        let seeded = list_records().expect("list");
        let uuid = seeded[0].uuid.clone();

        // One export carries both variants of the account: a rotated
        // password on the exact key, and a passkey-only record filed under
        // a different URL spelling. Both target the same existing record.
        let incoming = bw_export(vec![
            login_item(
                "Example",
                "alice@example.com",
                Some("new-secret"),
                &["https://example.com"],
                "2026-09-01T00:00:00.000Z",
                false,
            ),
            login_item(
                "Example",
                "alice@example.com",
                None,
                &["https://sso.example.com"],
                "2026-06-01T00:00:00.000Z",
                true,
            ),
        ]);
        let scan = scan_import(incoming.clone(), ImportFormat::AutoDetect).expect("scan");
        assert_eq!(
            scan.duplicate_count, 2,
            "both variants are the same account"
        );
        for c in &scan.candidates {
            assert_eq!(
                c.existing.as_ref().expect("duplicate match").uuid,
                uuid,
                "both variants must target the one existing record"
            );
        }

        let plan: Vec<ImportPlanEntry> = scan
            .candidates
            .iter()
            .map(|c| ImportPlanEntry {
                index: c.index,
                action: ImportAction::Merge,
                merge_uuid: c.existing.as_ref().map(|e| e.uuid.clone()),
            })
            .collect();
        let result =
            apply_import(incoming, ImportFormat::AutoDetect, plan, None, true).expect("merge both");
        assert_eq!(result.imported_count, 0);
        assert_eq!(result.merged_count, 2);
        assert_eq!(result.errors, Vec::<String>::new(), "merge errors");
        assert_eq!(list_records().expect("list").len(), 1);

        let rec = get_record(uuid).expect("read merged record");
        assert_eq!(
            rec.password, "new-secret",
            "the second merge must continue from the first, not the stale snapshot"
        );
        assert!(
            rec.passkey.is_some(),
            "the passkey merged second must land on top of the first merge"
        );
    });
}
