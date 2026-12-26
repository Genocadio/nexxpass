//! Pull-side merge of pending local edits, and quarantine of unreadable items.

use crate::api::records::{add_record, get_record, list_records, update_record};

use crate::api::vault::{create_vault, unlock_vault};

use crate::api::vault::set_db_path;

use crate::api::sync_pull::sync_decrypt_and_import_batch;

use crate::api::sync_merge::sync_quarantine_count;

use crate::api::usage::sync_encrypt_record;

use crate::api::sync::{
    sync_outbox_clear, sync_outbox_enqueue, sync_outbox_get_pending, sync_version_set, SyncPullItem,
};

use crate::api::types::NewRecord;

const PASS: &[u8] = b"sync-merge-test";
const ACCOUNT: [u8; 32] = [5; 32];
const KEY: [u8; 32] = [9; 32];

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

fn set_password(uuid: &str, pw: &str) {
    let mut r = get_record(uuid.to_string()).unwrap();
    r.password = pw.to_string();
    if let Some(login) = r.login.as_mut() {
        login.password = pw.to_string();
    }
    update_record(r).unwrap();
}

fn set_notes(uuid: &str, notes: &str) {
    let mut r = get_record(uuid.to_string()).unwrap();
    r.notes = Some(notes.to_string());
    update_record(r).unwrap();
}

fn password_of(uuid: &str) -> String {
    let r = get_record(uuid.to_string()).unwrap();
    r.login.map(|l| l.password.clone()).unwrap_or(r.password)
}

/// A record already synced at version 1, plus a remote version 2 built by
/// `remote_edit`. On return the local record is back at the synced state with
/// no pending edits and no merge base.
fn synced_record_with_remote(remote_edit: impl FnOnce(&str)) -> (String, String) {
    let uuid = add_record(NewRecord {
        title: "Mail".to_string(),
        username: "me".to_string(),
        password: "original".to_string(),
        ..NewRecord::default()
    })
    .unwrap();
    let original = get_record(uuid.clone()).unwrap();
    sync_version_set(uuid.clone(), 1).unwrap();

    remote_edit(&uuid);
    let blob = sync_encrypt_record(uuid.clone(), ACCOUNT.to_vec(), 2, 1, KEY.to_vec()).unwrap();

    update_record(original).unwrap();
    sync_outbox_clear().unwrap(); // also drops the base captured by the fixture edits
    (uuid, blob)
}

fn pull(uuid: &str, blob: &str) {
    sync_decrypt_and_import_batch(
        vec![SyncPullItem {
            item_id: uuid.to_string(),
            version: 2,
            key_version: 1,
            blob: blob.to_string(),
        }],
        ACCOUNT.to_vec(),
        vec![KEY.to_vec()],
    )
    .expect("pull");
}

fn enqueue_local_put(uuid: &str) {
    let blob = sync_encrypt_record(uuid.to_string(), ACCOUNT.to_vec(), 2, 1, KEY.to_vec()).unwrap();
    sync_outbox_enqueue("put".into(), uuid.to_string(), 1, 1, Some(blob)).unwrap();
}

#[test]
fn concurrent_edits_to_different_fields_both_survive() {
    with_vault(|| {
        let (uuid, remote_blob) = synced_record_with_remote(|u| set_notes(u, "remote note"));

        set_password(&uuid, "local-pw"); // captures the merge base
        enqueue_local_put(&uuid);

        pull(&uuid, &remote_blob);

        let r = get_record(uuid.clone()).unwrap();
        assert_eq!(password_of(&uuid), "local-pw", "local edit kept");
        assert_eq!(r.notes.as_deref(), Some("remote note"), "remote edit kept");
        assert_eq!(list_records().unwrap().len(), 1, "no conflict copy");

        let pending = sync_outbox_get_pending().unwrap();
        assert_eq!(pending.len(), 1);
        assert_eq!(pending[0].op, "put");
        assert_eq!(
            pending[0].base_version, 2,
            "push rebased onto the remote version"
        );
    });
}

#[test]
fn concurrent_edits_to_the_same_field_keep_local_and_copy_remote() {
    with_vault(|| {
        let (uuid, remote_blob) = synced_record_with_remote(|u| set_password(u, "remote-pw"));

        set_password(&uuid, "local-pw");
        enqueue_local_put(&uuid);

        pull(&uuid, &remote_blob);

        assert_eq!(password_of(&uuid), "local-pw");
        let r = get_record(uuid.clone()).unwrap();
        assert!(
            r.password_history.iter().any(|h| h.password == "remote-pw"),
            "remote password kept in history"
        );
        let all = list_records().unwrap();
        assert_eq!(all.len(), 2, "remote version preserved as a conflict copy");
        assert!(all.iter().any(|x| x.title.contains("(Conflicted Copy)")));
    });
}

#[test]
fn remote_edit_without_pending_local_edit_imports_normally() {
    with_vault(|| {
        let (uuid, remote_blob) = synced_record_with_remote(|u| set_password(u, "remote-pw"));
        pull(&uuid, &remote_blob);
        assert_eq!(password_of(&uuid), "remote-pw");
        assert!(sync_outbox_get_pending().unwrap().is_empty());
    });
}

#[test]
fn pending_edit_already_contained_in_remote_is_retired() {
    with_vault(|| {
        let (uuid, remote_blob) = synced_record_with_remote(|u| set_password(u, "same-pw"));
        set_password(&uuid, "same-pw");
        enqueue_local_put(&uuid);

        pull(&uuid, &remote_blob);

        assert_eq!(password_of(&uuid), "same-pw");
        assert!(
            sync_outbox_get_pending().unwrap().is_empty(),
            "nothing left to push"
        );
        assert_eq!(list_records().unwrap().len(), 1);
    });
}

#[test]
fn one_unreadable_item_is_quarantined_and_the_rest_import() {
    with_vault(|| {
        let (uuid, remote_blob) = synced_record_with_remote(|u| set_notes(u, "remote"));
        let bad = SyncPullItem {
            item_id: uuid::Uuid::new_v4().to_string(),
            version: 1,
            key_version: 1,
            blob: "!".to_string(),
        };
        let imported = sync_decrypt_and_import_batch(
            vec![
                SyncPullItem {
                    item_id: uuid.clone(),
                    version: 2,
                    key_version: 1,
                    blob: remote_blob,
                },
                bad,
            ],
            ACCOUNT.to_vec(),
            vec![KEY.to_vec(), KEY.to_vec()],
        )
        .expect("a single bad item must not fail the page");
        assert_eq!(imported.len(), 1);
        assert_eq!(get_record(uuid).unwrap().notes.as_deref(), Some("remote"));
        assert_eq!(sync_quarantine_count().unwrap(), 1);
    });
}

#[test]
fn a_page_where_nothing_decrypts_still_fails() {
    with_vault(|| {
        let (uuid, remote_blob) = synced_record_with_remote(|u| set_notes(u, "remote"));
        // Wrong key for every item: a key problem, not a corrupt item.
        let error = sync_decrypt_and_import_batch(
            vec![SyncPullItem {
                item_id: uuid,
                version: 2,
                key_version: 1,
                blob: remote_blob,
            }],
            ACCOUNT.to_vec(),
            vec![vec![1; 32]],
        )
        .expect_err("all-undecryptable page must fail");
        assert!(matches!(error, crate::errors::NexxError::CryptoError(_)));
        assert_eq!(sync_quarantine_count().unwrap(), 0);
    });
}
