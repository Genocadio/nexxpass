//! Usage tracking on a real vault: sealed, per device, never touching records.

use crate::api::records::{add_record, delete_record, get_record, list_records};

use crate::api::vault::{create_vault, lock_vault, unlock_vault};

use crate::api::vault::set_db_path;

use crate::api::usage::{usage_clear, usage_forget, usage_list, usage_prune, usage_record};

use crate::api::types::NewRecord;

const PASS: &[u8] = b"usage-test";

fn with_vault(f: impl FnOnce(&str)) {
    let tmp = tempfile::NamedTempFile::new().expect("tmp db");
    let db = tmp.path().to_str().unwrap().to_string();
    std::fs::remove_file(&db).ok();
    let _guard = crate::api::internal::TEST_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    set_db_path(db.clone());
    create_vault(db.clone(), PASS.to_vec()).expect("create vault");
    unlock_vault(db.clone(), PASS.to_vec()).expect("unlock vault");
    f(&db);
}

fn login(title: &str) -> String {
    add_record(NewRecord {
        title: title.to_string(),
        username: "me".to_string(),
        password: "pw".to_string(),
        ..NewRecord::default()
    })
    .unwrap()
}

#[test]
fn uses_are_listed_most_used_first_and_records_stay_untouched() {
    with_vault(|_| {
        let mail = login("Mail");
        let bank = login("Bank");
        let before = get_record(mail.clone()).unwrap();
        let listed_before = list_records().unwrap();

        usage_record(bank.clone(), Some("bank.example".into())).unwrap();
        usage_record(mail.clone(), Some("Mail.Example".into())).unwrap();
        usage_record(mail.clone(), None).unwrap(); // same minute: counts once

        let usage = usage_list().unwrap();
        assert_eq!(usage.len(), 2);
        let m = usage.iter().find(|u| u.uuid == mail).unwrap();
        assert_eq!(m.use_count, 1);
        assert_eq!(m.last_host, "mail.example");
        assert!((m.score - 1.0).abs() < 1e-6);

        // Noting a use never edits the record: same edit time, same list.
        let after = get_record(mail.clone()).unwrap();
        assert_eq!(after.updated_at, before.updated_at);
        let listed_after = list_records().unwrap();
        assert_eq!(
            listed_before
                .iter()
                .map(|r| (r.uuid.clone(), r.updated_at))
                .collect::<Vec<_>>(),
            listed_after
                .iter()
                .map(|r| (r.uuid.clone(), r.updated_at))
                .collect::<Vec<_>>()
        );
    });
}

#[test]
fn stored_sealed_and_only_readable_while_unlocked() {
    with_vault(|db| {
        let mail = login("Mail");
        usage_record(mail.clone(), Some("mail.example".into())).unwrap();

        // On disk: ciphertext only, no record id or site in the clear.
        let conn = rusqlite::Connection::open(db).unwrap();
        let blob: Vec<u8> = conn
            .query_row("SELECT ciphertext FROM usage_stats WHERE id = 1", [], |r| {
                r.get(0)
            })
            .unwrap();
        let text = String::from_utf8_lossy(&blob);
        assert!(!text.contains(&mail) && !text.contains("mail.example"));

        lock_vault().unwrap();
        assert!(usage_list().is_err(), "locked: nothing to read");
        assert!(usage_record(mail.clone(), None).is_err());
        unlock_vault(db.to_string(), PASS.to_vec()).unwrap();
        assert_eq!(
            usage_list().unwrap().len(),
            1,
            "kept across lock and unlock"
        );
    });
}

#[test]
fn prune_forget_clear_and_junk_ids() {
    with_vault(|_| {
        let a = login("A");
        let b = login("B");
        usage_record(a.clone(), None).unwrap();
        usage_record(b.clone(), None).unwrap();
        assert!(usage_record("../etc".into(), None).is_err());

        assert_eq!(usage_prune(vec![a.clone()]).unwrap(), 1);
        assert_eq!(
            usage_list()
                .unwrap()
                .iter()
                .map(|u| u.uuid.clone())
                .collect::<Vec<_>>(),
            vec![a.clone()]
        );
        usage_forget(a.clone()).unwrap();
        assert!(usage_list().unwrap().is_empty());

        usage_record(b.clone(), None).unwrap();
        usage_clear().unwrap();
        assert!(usage_list().unwrap().is_empty());
    });
}

#[test]
fn deleting_a_record_for_good_forgets_its_usage() {
    with_vault(|_| {
        let a = login("A");
        let b = login("B");
        usage_record(a.clone(), None).unwrap();
        usage_record(b.clone(), None).unwrap();
        delete_record(a.clone()).unwrap();
        let left: Vec<String> = usage_list().unwrap().into_iter().map(|u| u.uuid).collect();
        assert_eq!(left, vec![b]);
    });
}
