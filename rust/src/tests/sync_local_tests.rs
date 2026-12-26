//! Local writes recorded for upload entirely in Rust (phase 2a): no Dart, no
//! sync key passed in.

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;

use crate::api::folders::add_folder;
use crate::api::records::add_record;
use crate::api::sync::{
    sync_outbox_get_pending, sync_secrets_clear, sync_secrets_set, sync_version_set,
    SyncMutationItem,
};
use crate::api::sync_local::{sync_local_config_set, sync_record_local_put};
use crate::api::types::NewRecord;
use crate::api::usage::decrypt_sync_item_json;
use crate::api::vault::{create_vault, lock_vault, set_db_path, unlock_vault};
use crate::errors::NexxError;

const PASS: &[u8] = b"sync-local-test";
const ACCOUNT: [u8; 32] = [5; 32];
const ACTIVE: [u8; 32] = [9; 32];
const PENDING: [u8; 32] = [8; 32];

fn b64(bytes: &[u8]) -> String {
    URL_SAFE_NO_PAD.encode(bytes)
}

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

fn link(secrets: &str) {
    sync_secrets_set(secrets.as_bytes().to_vec()).unwrap();
    sync_local_config_set(true, b64(&ACCOUNT)).unwrap();
}

fn active_only() -> String {
    format!(
        r#"{{"device_private_key":"d","vault_key":"{}"}}"#,
        b64(&ACTIVE)
    )
}

fn login() -> String {
    add_record(NewRecord {
        title: "Mail".into(),
        username: "me".into(),
        password: "pw".into(),
        ..NewRecord::default()
    })
    .unwrap()
}

fn only_row() -> SyncMutationItem {
    let mut rows = sync_outbox_get_pending().unwrap();
    assert_eq!(rows.len(), 1, "one outbox row");
    rows.remove(0)
}

fn open(row: &SyncMutationItem, key: &[u8; 32]) -> serde_json::Value {
    let json = decrypt_sync_item_json(
        &row.item_id,
        row.base_version + 1,
        row.key_version,
        row.blob.as_deref().unwrap(),
        &ACCOUNT,
        key,
    )
    .expect("blob opens with the expected key");
    serde_json::from_slice(&json).unwrap()
}

#[test]
fn nothing_is_recorded_while_recording_is_off() {
    with_vault(|| {
        sync_secrets_set(active_only().into_bytes()).unwrap();
        let uuid = login();
        assert!(!sync_record_local_put(uuid).unwrap());
        assert!(sync_outbox_get_pending().unwrap().is_empty());
    });
}

#[test]
fn a_put_is_encrypted_for_the_next_version_under_the_active_key() {
    with_vault(|| {
        link(&active_only());
        let uuid = login();
        sync_version_set(uuid.clone(), 4).unwrap();

        assert!(sync_record_local_put(uuid.clone()).unwrap());
        let row = only_row();
        assert_eq!(
            (row.op.as_str(), row.base_version, row.key_version),
            ("put", 4, 1)
        );
        let item = open(&row, &ACTIVE);
        assert_eq!(item["uuid"], uuid.as_str());
        assert_eq!(item["title"], "Mail");
    });
}

#[test]
fn mid_rotation_a_put_is_written_under_the_pending_key() {
    with_vault(|| {
        link(&format!(
            r#"{{"vault_key":"{}","vault_key_version":"2","pending_key":"{}","pending_key_version":"3"}}"#,
            b64(&ACTIVE),
            b64(&PENDING)
        ));
        let uuid = login();
        sync_record_local_put(uuid).unwrap();
        let row = only_row();
        assert_eq!(row.key_version, 3);
        open(&row, &PENDING);
    });
}

#[test]
fn new_secrets_take_effect_without_a_lock() {
    with_vault(|| {
        link(&active_only());
        let uuid = login();
        sync_record_local_put(uuid.clone()).unwrap(); // loads the keyring

        // A rotation starts mid-session.
        sync_secrets_set(
            format!(
                r#"{{"vault_key":"{}","pending_key":"{}","pending_key_version":"2"}}"#,
                b64(&ACTIVE),
                b64(&PENDING)
            )
            .into_bytes(),
        )
        .unwrap();
        sync_record_local_put(uuid.clone()).unwrap();
        let row = only_row(); // the newer put replaced the first
        assert_eq!(row.key_version, 2);
        open(&row, &PENDING);

        sync_secrets_clear().unwrap();
        assert!(sync_record_local_put(uuid).is_err(), "no key, no blob");
    });
}

#[test]
fn a_folder_is_sent_as_a_folder_payload() {
    with_vault(|| {
        link(&active_only());
        let folder = add_folder("Work".into(), None).unwrap();
        sync_record_local_put(folder.clone()).unwrap();
        let item = open(&only_row(), &ACTIVE);
        assert_eq!(item["item_type"], "folder");
        assert_eq!(item["uuid"], folder.as_str());
        assert_eq!(item["name"], "Work");
    });
}

#[test]
fn it_fails_closed_without_a_key_an_account_or_an_unlocked_vault() {
    with_vault(|| {
        let uuid = login();
        sync_local_config_set(true, b64(&ACCOUNT)).unwrap();
        assert!(sync_record_local_put(uuid.clone()).is_err(), "no secrets");

        sync_secrets_set(active_only().into_bytes()).unwrap();
        sync_local_config_set(true, String::new()).unwrap();
        assert!(sync_record_local_put(uuid.clone()).is_err(), "no account");
        assert!(sync_local_config_set(true, "short".into()).is_err());

        sync_local_config_set(true, b64(&ACCOUNT)).unwrap();
        assert!(sync_record_local_put("not-a-uuid".into()).is_err());
        assert!(sync_record_local_put(uuid::Uuid::new_v4().to_string()).is_err());
        assert!(sync_outbox_get_pending().unwrap().is_empty());

        lock_vault().unwrap();
        assert!(matches!(
            sync_record_local_put(uuid),
            Err(NexxError::VaultLocked)
        ));
    });
}

#[test]
fn a_second_device_imports_what_rust_recorded() {
    use crate::api::folders::list_folders;
    use crate::api::records::get_record;
    use crate::api::sync::SyncPullItem;
    use crate::api::sync_pull::sync_decrypt_and_import_batch;

    with_vault(|| {
        link(&active_only());
        let folder = add_folder("Work".into(), None).unwrap();
        let uuid = login();
        sync_record_local_put(folder.clone()).unwrap();
        sync_record_local_put(uuid.clone()).unwrap();
        let rows = sync_outbox_get_pending().unwrap();
        let items: Vec<SyncPullItem> = rows
            .iter()
            .map(|r| SyncPullItem {
                item_id: r.item_id.clone(),
                version: r.base_version + 1,
                key_version: r.key_version,
                blob: r.blob.clone().unwrap(),
            })
            .collect();

        // Device 2: a fresh vault.
        let tmp = tempfile::NamedTempFile::new().expect("tmp db");
        let db = tmp.path().to_str().unwrap().to_string();
        std::fs::remove_file(&db).ok();
        set_db_path(db.clone());
        create_vault(db.clone(), PASS.to_vec()).unwrap();
        unlock_vault(db, PASS.to_vec()).unwrap();
        let keys = vec![ACTIVE.to_vec(); items.len()]; // one per item
        sync_decrypt_and_import_batch(items, ACCOUNT.to_vec(), keys).unwrap();

        assert_eq!(get_record(uuid).unwrap().title, "Mail");
        assert!(list_folders().unwrap().iter().any(|f| f.uuid == folder));
    });
}

// ── Step 2: the vault's own saves record themselves ─────────────────────────

type Save = Box<dyn Fn()>;

fn outbox_ids() -> Vec<String> {
    let mut ids: Vec<String> = sync_outbox_get_pending()
        .unwrap()
        .into_iter()
        .map(|r| r.item_id)
        .collect();
    ids.sort();
    ids
}

fn sorted(mut ids: Vec<String>) -> Vec<String> {
    ids.sort();
    ids
}

#[test]
fn saving_records_and_folders_records_them_for_upload() {
    use crate::api::folders::{set_folder_favorite, update_folder};
    use crate::api::records::{get_record, update_record, update_record_tags};
    use crate::api::sync::sync_outbox_clear;
    use crate::api::trash::{restore_record, trash_record};

    with_vault(|| {
        link(&active_only());
        let folder = add_folder("Work".into(), None).unwrap();
        let uuid = login();
        assert_eq!(outbox_ids(), sorted(vec![folder.clone(), uuid.clone()]));

        let saves: Vec<(&str, Save)> = vec![
            ("update_record", {
                let u = uuid.clone();
                Box::new(move || {
                    let mut r = get_record(u.clone()).unwrap();
                    r.notes = Some("edited".into());
                    update_record(r).unwrap();
                })
            }),
            ("update_record_tags", {
                let u = uuid.clone();
                Box::new(move || update_record_tags(u.clone(), vec!["t".into()]).unwrap())
            }),
            ("trash_record", {
                let u = uuid.clone();
                Box::new(move || trash_record(u.clone()).unwrap())
            }),
            ("restore_record", {
                let u = uuid.clone();
                Box::new(move || restore_record(u.clone()).unwrap())
            }),
            ("update_folder", {
                let f = folder.clone();
                Box::new(move || update_folder(f.clone(), "Office".into(), None).unwrap())
            }),
            ("set_folder_favorite", {
                let f = folder.clone();
                Box::new(move || set_folder_favorite(f.clone(), true).unwrap())
            }),
        ];
        for (name, save) in saves {
            sync_outbox_clear().unwrap();
            save();
            assert_eq!(outbox_ids().len(), 1, "{name} recorded one put");
        }

        // The latest edit is what goes up.
        sync_outbox_clear().unwrap();
        let mut r = get_record(uuid.clone()).unwrap();
        r.notes = Some("final".into());
        update_record(r).unwrap();
        assert_eq!(open(&only_row(), &ACTIVE)["notes"], "final");
    });
}

#[test]
fn a_new_passkey_is_recorded_for_upload() {
    use crate::api::fido2::register_passkey;
    with_vault(|| {
        let folder = add_folder("Passkeys".into(), None).unwrap();
        link(&active_only());
        let opts = serde_json::json!({
            "rp": { "id": "example.com", "name": "Example RP" },
            "user": { "id": URL_SAFE_NO_PAD.encode(b"user-1"), "name": "u", "displayName": "U" },
            "challenge": URL_SAFE_NO_PAD.encode(b"c1"),
            "pubKeyCredParams": [{ "type": "public-key", "alg": -7 }],
        });
        let reg = register_passkey(
            "https://example.com".into(),
            opts.to_string(),
            None,
            Some(folder),
        )
        .unwrap();
        assert_eq!(outbox_ids(), vec![reg.record_uuid]);
    });
}

#[test]
fn conflict_copies_are_never_recorded() {
    use crate::api::records::{get_record, update_record};
    use crate::api::sync_local::sync_local_only_set;
    with_vault(|| {
        link(&active_only());
        let copy = login();
        crate::api::sync::sync_outbox_clear().unwrap();
        sync_local_only_set(vec![copy.clone()]).unwrap();

        let mut r = get_record(copy.clone()).unwrap();
        r.notes = Some("edited".into());
        update_record(r).unwrap();
        assert!(!sync_record_local_put(copy.clone()).unwrap());
        assert!(outbox_ids().is_empty());

        sync_local_only_set(vec![]).unwrap(); // resolved: syncs again
        assert!(sync_record_local_put(copy).unwrap());
    });
}

#[test]
fn a_hold_stops_saves_recording_but_not_explicit_puts() {
    use crate::api::sync_local::{sync_local_suppress_begin, sync_local_suppress_end};
    with_vault(|| {
        link(&active_only());
        let token = sync_local_suppress_begin();
        let uuid = login();
        let held = outbox_ids();
        assert!(sync_record_local_put(uuid.clone()).unwrap(), "explicit put");
        sync_local_suppress_end(token);
        assert!(held.is_empty(), "the save was not recorded during the hold");
        assert_eq!(outbox_ids(), vec![uuid]);

        crate::api::sync::sync_outbox_clear().unwrap();
        let after = login();
        assert_eq!(
            outbox_ids(),
            vec![after],
            "recording resumes after the hold"
        );
    });
}

#[test]
fn saves_record_nothing_while_recording_is_off() {
    with_vault(|| {
        sync_secrets_set(active_only().into_bytes()).unwrap();
        login();
        add_folder("Work".into(), None).unwrap();
        assert!(outbox_ids().is_empty());
    });
}

// ── 2b: deletions ───────────────────────────────────────────────────────────

fn version_of(item_id: &str) -> i64 {
    crate::api::sync::sync_version_get_all()
        .unwrap()
        .into_iter()
        .find(|e| e.item_id == item_id)
        .map(|e| e.version)
        .unwrap_or(0)
}

#[test]
fn deleting_a_record_or_folder_records_a_delete_and_moves_the_version_on() {
    use crate::api::folders::delete_folder;
    use crate::api::records::delete_record;
    use crate::api::sync::sync_outbox_clear;
    with_vault(|| {
        link(&active_only());
        let uuid = login();
        let folder = add_folder("Old".into(), None).unwrap();
        sync_version_set(uuid.clone(), 3).unwrap();
        sync_outbox_clear().unwrap();

        delete_record(uuid.clone()).unwrap();
        let row = only_row();
        assert_eq!(
            (row.op.as_str(), row.base_version, row.blob.as_deref()),
            ("delete", 3, None)
        );
        assert_eq!(version_of(&uuid), 4);

        sync_outbox_clear().unwrap();
        delete_folder(folder.clone()).unwrap();
        let row = only_row();
        assert_eq!(
            (row.op.as_str(), row.item_id.as_str()),
            ("delete", folder.as_str())
        );
    });
}

#[test]
fn purging_from_the_trash_records_a_delete() {
    use crate::api::sync::sync_outbox_clear;
    use crate::api::trash::{purge_record, trash_record};
    with_vault(|| {
        link(&active_only());
        let uuid = login();
        trash_record(uuid.clone()).unwrap();
        sync_outbox_clear().unwrap();
        purge_record(uuid.clone()).unwrap();
        assert_eq!(only_row().op, "delete");
    });
}

#[test]
fn deletions_follow_the_same_skip_rules() {
    use crate::api::records::delete_record;
    use crate::api::sync::sync_outbox_clear;
    use crate::api::sync_local::{
        sync_local_only_set, sync_local_suppress_begin, sync_local_suppress_end,
        sync_record_local_delete,
    };
    with_vault(|| {
        link(&active_only());
        let copy = login();
        let held = login();
        let explicit = login();
        sync_outbox_clear().unwrap();

        sync_local_only_set(vec![copy.clone()]).unwrap();
        delete_record(copy.clone()).unwrap();
        assert!(outbox_ids().is_empty(), "a conflict copy never syncs");
        assert_eq!(version_of(&copy), 0);

        let token = sync_local_suppress_begin();
        delete_record(held.clone()).unwrap();
        assert!(
            outbox_ids().is_empty(),
            "held off: a pull applying a tombstone"
        );
        assert!(
            sync_record_local_delete(explicit.clone()).unwrap(),
            "explicit"
        );
        sync_local_suppress_end(token);
        assert_eq!(outbox_ids(), vec![explicit]);

        sync_local_config_set(false, b64(&ACCOUNT)).unwrap();
        sync_outbox_clear().unwrap();
        let off = login();
        delete_record(off).unwrap();
        assert!(outbox_ids().is_empty(), "recording off");
    });
}

#[test]
fn a_delete_is_recorded_for_any_id_the_vault_holds() {
    use crate::api::sync::sync_outbox_clear;
    use crate::api::sync_local::sync_record_local_delete;
    with_vault(|| {
        link(&active_only());
        sync_outbox_clear().unwrap();
        // Ids written before UUIDs were canonical (or by another client)
        // must still reach the server, or the item comes back elsewhere.
        let legacy = "6F9619FF-8B86-D011-B42D-00C04FC964FF".to_string();
        assert!(sync_record_local_delete(legacy.clone()).unwrap());
        assert_eq!(outbox_ids(), vec![legacy]);
        assert!(sync_record_local_delete(String::new()).is_err());
    });
}
