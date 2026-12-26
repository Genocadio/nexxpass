use crate::api::records::{add_record, delete_record, get_record, list_records};
use crate::api::sync::SyncPullItem;
use crate::api::sync_merge::{sync_materialize_conflict_copy, sync_record_conflicts};
use crate::api::sync_pull::sync_decrypt_and_import_batch;
use crate::api::types::NewRecord;
use crate::api::usage::sync_encrypt_record;
use crate::api::vault::set_db_path;
use crate::api::vault::{create_vault, unlock_vault};

const PASS: &[u8] = b"sync-pull-test";

fn with_vault(f: impl FnOnce()) {
    let tmp = tempfile::NamedTempFile::new().expect("tmp db");
    let db = tmp.path().to_str().unwrap().to_string();
    std::fs::remove_file(&db).ok();
    let _guard = crate::api::internal::TEST_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    set_db_path(db.clone());
    create_vault(db.clone(), PASS.to_vec()).expect("create vault");
    unlock_vault(db, PASS.to_vec()).expect("unlock vault");
    f();
}

#[test]
fn pull_batch_decrypts_compares_and_imports_without_returning_record_json() {
    with_vault(|| {
        let account_id = vec![3; 32];
        let sync_key = vec![7; 32];
        let record_id = add_record(NewRecord {
            title: "Local title".to_string(),
            ..NewRecord::default()
        })
        .expect("add record");

        let mut remote = get_record(record_id.clone()).expect("read local record");
        remote.title = "Remote title".to_string();
        crate::api::records::update_record(remote).expect("write remote fixture");
        let blob = sync_encrypt_record(
            record_id.clone(),
            account_id.clone(),
            2,
            1,
            sync_key.clone(),
        )
        .expect("encrypt remote fixture");

        let mut local = get_record(record_id.clone()).expect("read remote fixture");
        local.title = "Local title".to_string();
        crate::api::records::update_record(local).expect("restore local fixture");
        assert!(sync_record_conflicts(
            record_id.clone(),
            2,
            1,
            blob.clone(),
            account_id.clone(),
            sync_key.clone(),
        )
        .expect("compare remote fixture"));

        delete_record(record_id.clone()).expect("delete local record");
        let invalid = SyncPullItem {
            item_id: uuid::Uuid::new_v4().to_string(),
            version: 1,
            key_version: 1,
            blob: "!".to_string(),
        };
        // An unreadable item alone in a page fails it: nothing authenticated,
        // which points at a key problem rather than one corrupt item.
        let error = sync_decrypt_and_import_batch(
            vec![invalid],
            account_id.clone(),
            vec![sync_key.clone()],
        )
        .expect_err("a page where nothing decrypts must fail");
        assert!(matches!(
            error,
            crate::errors::NexxError::CryptoError(message)
                if message.contains("Sync batch item 1 (version 1, key version 1)")
                    && message.contains("Invalid sync item envelope")
        ));
        assert!(get_record(record_id.clone()).is_err());

        let imported = sync_decrypt_and_import_batch(
            vec![SyncPullItem {
                item_id: record_id.clone(),
                version: 2,
                key_version: 1,
                blob,
            }],
            account_id,
            vec![sync_key],
        )
        .expect("decrypt and import remote fixture");
        assert_eq!(imported.len(), 1);
        assert_eq!(imported[0].record_id, record_id);
        assert_eq!(
            get_record(record_id).expect("read imported record").title,
            "Remote title"
        );
    });
}

#[test]
fn conflict_copy_is_reused_instead_of_duplicated_on_repeated_conflicts() {
    with_vault(|| {
        let account_id = vec![4; 32];
        let sync_key = vec![8; 32];
        let record_id = add_record(NewRecord {
            title: "Reused conflict copy".to_string(),
            ..NewRecord::default()
        })
        .expect("add record");
        let blob = sync_encrypt_record(
            record_id.clone(),
            account_id.clone(),
            1,
            1,
            sync_key.clone(),
        )
        .expect("encrypt remote fixture");

        let first = sync_materialize_conflict_copy(
            record_id.clone(),
            1,
            1,
            blob.clone(),
            account_id.clone(),
            sync_key.clone(),
            "(Conflicted Copy)".to_string(),
        )
        .expect("first conflict copy")
        .expect("record copy uuid");
        let second = sync_materialize_conflict_copy(
            record_id,
            1,
            1,
            blob,
            account_id,
            sync_key,
            "(Conflicted Copy)".to_string(),
        )
        .expect("second conflict copy")
        .expect("record copy uuid");

        assert_eq!(first, second, "repeated conflicts must reuse the same copy");
        assert_eq!(list_records().expect("list records").len(), 2);
    });
}

#[test]
fn conflict_copy_does_not_stack_repeated_suffixes() {
    with_vault(|| {
        let account_id = vec![5; 32];
        let sync_key = vec![9; 32];
        let record_id = add_record(NewRecord {
            title: "Example (Conflicted Copy) (Conflicted Copy)".to_string(),
            ..NewRecord::default()
        })
        .expect("add record");
        let blob = sync_encrypt_record(
            record_id.clone(),
            account_id.clone(),
            1,
            1,
            sync_key.clone(),
        )
        .expect("encrypt remote fixture");
        // Delete original so materializer creates a fresh copy instead of reusing.
        delete_record(record_id.clone()).expect("delete original");

        let copy_uuid = sync_materialize_conflict_copy(
            record_id,
            1,
            1,
            blob,
            account_id,
            sync_key,
            "(Conflicted Copy)".to_string(),
        )
        .expect("materialize conflict copy")
        .expect("record copy uuid");

        let copy = get_record(copy_uuid).expect("read conflict copy");
        assert_eq!(copy.title, "Example (Conflicted Copy)");
    });
}

#[test]
fn pull_batch_overwrites_existing_record_despite_older_updated_at() {
    with_vault(|| {
        let account_id = vec![6; 32];
        let sync_key = vec![10; 32];
        let record_id = add_record(NewRecord {
            title: "Remote authoritative".to_string(),
            ..NewRecord::default()
        })
        .expect("add record");
        let remote_blob = sync_encrypt_record(
            record_id.clone(),
            account_id.clone(),
            2,
            1,
            sync_key.clone(),
        )
        .expect("encrypt remote fixture");

        // Advance local clock/content after encrypting the remote blob so
        // local.updated_at >= remote.updated_at (simulating clock skew).
        std::thread::sleep(std::time::Duration::from_secs(1));
        let mut local = get_record(record_id.clone()).expect("read local");
        local.title = "Local stale with newer clock".to_string();
        crate::api::records::update_record(local).expect("update local");

        sync_decrypt_and_import_batch(
            vec![SyncPullItem {
                item_id: record_id.clone(),
                version: 2,
                key_version: 1,
                blob: remote_blob,
            }],
            account_id,
            vec![sync_key],
        )
        .expect("authoritative sync pull");

        assert_eq!(
            get_record(record_id).expect("read synced record").title,
            "Remote authoritative"
        );
    });
}

#[test]
fn batch_duplicate_fingerprints_match_across_conflict_suffix_and_folder() {
    with_vault(|| {
        let folder_id =
            crate::api::folders::add_folder("Personal".to_string(), None).expect("add folder");
        let orig_id = add_record(NewRecord {
            title: "GitHub".to_string(),
            username: "octocat".to_string(),
            password: "s3cr3t-password".to_string(),
            folder_uuid: Some(folder_id),
            ..NewRecord::default()
        })
        .expect("add original");
        let copy_id = add_record(NewRecord {
            title: "GitHub (Conflicted Copy) (Conflicted Copy)".to_string(),
            username: "octocat".to_string(),
            password: "s3cr3t-password".to_string(),
            folder_uuid: None,
            ..NewRecord::default()
        })
        .expect("add copy");

        let fps = crate::api::sync_merge::sync_record_duplicate_fingerprints(
            "(Conflicted Copy)".to_string(),
        )
        .expect("batch fingerprints");
        assert_eq!(fps.len(), 2);
        let orig_fp = fps.iter().find(|f| f.uuid == orig_id).expect("orig fp");
        let copy_fp = fps.iter().find(|f| f.uuid == copy_id).expect("copy fp");
        assert_eq!(orig_fp.fingerprint, copy_fp.fingerprint);
        assert_eq!(orig_fp.fingerprint.len(), 64);
    });
}

/// Moving a record to Recently Deleted travels as an ordinary update: another
/// device that pulls it sees the record leave its list and enter its trash,
/// and its caches (warm before the pull) show that without a relock.
#[test]
fn trash_state_syncs_and_both_lists_follow() {
    with_vault(|| {
        let account_id = vec![8; 32];
        let sync_key = vec![12; 32];
        let record_id = add_record(NewRecord {
            title: "Goes to trash".to_string(),
            ..NewRecord::default()
        })
        .expect("add record");
        crate::api::trash::trash_record(record_id.clone()).expect("trash");
        let trashed_blob = sync_encrypt_record(
            record_id.clone(),
            account_id.clone(),
            2,
            1,
            sync_key.clone(),
        )
        .expect("encrypt trashed record");

        // The "other device": the same record, live again, caches warm.
        crate::api::trash::restore_record(record_id.clone()).expect("restore");
        assert!(list_records().unwrap().iter().any(|r| r.uuid == record_id));
        assert!(crate::api::trash::list_trashed_records()
            .unwrap()
            .is_empty());

        sync_decrypt_and_import_batch(
            vec![SyncPullItem {
                item_id: record_id.clone(),
                version: 2,
                key_version: 1,
                blob: trashed_blob,
            }],
            account_id,
            vec![sync_key],
        )
        .expect("pull trashed record");

        assert!(
            !list_records().unwrap().iter().any(|r| r.uuid == record_id),
            "a record trashed elsewhere leaves the list"
        );
        let trash = crate::api::trash::list_trashed_records().unwrap();
        assert_eq!(trash.len(), 1, "and shows in Recently Deleted");
        assert!(trash[0].trashed_at.is_some());
    });
}
