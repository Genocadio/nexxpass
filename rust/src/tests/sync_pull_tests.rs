use crate::api::core::{
    add_record, create_vault, delete_record, get_record, set_db_path,
    sync_decrypt_and_import_batch, sync_encrypt_record, sync_record_conflicts, unlock_vault,
    NewRecord, SyncPullItem,
};

const PASS: &[u8] = b"sync-pull-test";

fn with_vault(f: impl FnOnce()) {
    let tmp = tempfile::NamedTempFile::new().expect("tmp db");
    let db = tmp.path().to_str().unwrap().to_string();
    std::fs::remove_file(&db).ok();
    let _guard = crate::api::core::TEST_LOCK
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
        crate::api::core::update_record(remote).expect("write remote fixture");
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
        crate::api::core::update_record(local).expect("restore local fixture");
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
        assert!(sync_decrypt_and_import_batch(
            vec![
                SyncPullItem {
                    item_id: record_id.clone(),
                    version: 2,
                    key_version: 1,
                    blob: blob.clone(),
                },
                invalid,
            ],
            account_id.clone(),
            vec![sync_key.clone(), sync_key.clone()],
        )
        .is_err());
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
