use super::*;
use crate::vault::crypto::{decrypt_with_dek, encrypt_with_dek};

#[test]
fn sync_outbox_batch_saves_all_rows_atomically() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("sync-outbox.sqlite");
    let mut connection = open_db(path.to_str().unwrap()).unwrap();
    let rows = vec![
        SyncMutationRow {
            operation_id: "operation-1".to_string(),
            op: "put".to_string(),
            item_id: "item-1".to_string(),
            base_version: 0,
            key_version: 1,
            blob: Some("ciphertext-1".to_string()),
            created_at: 1,
        },
        SyncMutationRow {
            operation_id: "operation-2".to_string(),
            op: "delete".to_string(),
            item_id: "item-2".to_string(),
            base_version: 3,
            key_version: 1,
            blob: None,
            created_at: 1,
        },
    ];

    sync_outbox_save_batch(&mut connection, &rows).unwrap();
    let pending = sync_outbox_get_all(&connection).unwrap();
    assert_eq!(pending.len(), 2);

    let failed_batch = vec![
        SyncMutationRow {
            operation_id: "operation-3".to_string(),
            op: "put".to_string(),
            item_id: "item-3".to_string(),
            base_version: 0,
            key_version: 1,
            blob: Some("ciphertext-3".to_string()),
            created_at: 2,
        },
        SyncMutationRow {
            operation_id: "operation-1".to_string(),
            op: "put".to_string(),
            item_id: "item-4".to_string(),
            base_version: 0,
            key_version: 1,
            blob: Some("ciphertext-4".to_string()),
            created_at: 2,
        },
    ];
    assert!(sync_outbox_save_batch(&mut connection, &failed_batch).is_err());
    assert_eq!(sync_outbox_get_all(&connection).unwrap().len(), 2);
}

#[test]
fn sync_secrets_are_stored_as_dek_encrypted_ciphertext() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("sync-secrets.sqlite");
    let connection = open_db(path.to_str().unwrap()).unwrap();
    let dek = [0x51; 32];
    let plaintext = b"{\"vault_key\":\"sensitive\"}";
    let aad = b"NexxPass/SyncSecrets/v1";
    let (nonce, ciphertext) = encrypt_with_dek(&dek, plaintext, aad).unwrap();

    sync_secrets_set(&connection, &nonce, &ciphertext).unwrap();
    let (stored_nonce, stored_ciphertext) = sync_secrets_get(&connection).unwrap().unwrap();

    assert_ne!(stored_ciphertext, plaintext);
    assert_eq!(
        decrypt_with_dek(
            &dek,
            &stored_nonce.try_into().unwrap(),
            &stored_ciphertext,
            aad
        )
        .unwrap()
        .as_slice(),
        plaintext
    );
    sync_secrets_clear(&connection).unwrap();
    assert!(sync_secrets_get(&connection).unwrap().is_none());
}

#[test]
fn pull_commit_and_finalize_require_contiguous_matching_digest() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("sync-state.sqlite");
    let connection = open_db(path.to_str().unwrap()).unwrap();
    let item_id = uuid::Uuid::new_v4().to_string();

    // Crash before page commit: finalize must reject and leave watermark.
    assert!(!sync_state_finalize(&connection, 5, "").unwrap());
    assert_eq!(sync_state_get(&connection).unwrap().watermark_seq, 0);

    let digest = sync_digest_apply(&connection, &[(item_id.clone(), 2, true)]).unwrap();
    sync_state_commit_pull(&connection, 5, "next-token", 1, &digest).unwrap();
    let state = sync_state_get(&connection).unwrap();
    assert_eq!(state.pull_checkpoint_seq, 5);
    assert_eq!(state.pull_continuation_token, "next-token");
    assert_eq!(state.checkpoint_digest, digest);

    // Wrong target or digest (tamper/rollback) must not advance watermark.
    assert!(!sync_state_finalize(&connection, 4, &digest).unwrap());
    assert!(!sync_state_finalize(&connection, 5, "0000").unwrap());
    assert_eq!(sync_state_get(&connection).unwrap().watermark_seq, 0);

    assert!(sync_state_finalize(&connection, 5, &digest).unwrap());
    let finalized = sync_state_get(&connection).unwrap();
    assert_eq!(finalized.watermark_seq, 5);
    assert_eq!(finalized.last_synced_at, 0);
}

#[test]
fn digest_apply_updates_live_terms_and_reset_clears_state() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("sync-digest.sqlite");
    let connection = open_db(path.to_str().unwrap()).unwrap();
    let item_id = uuid::Uuid::new_v4().to_string();

    let v1 = sync_digest_apply(&connection, &[(item_id.clone(), 1, true)]).unwrap();
    let v1_again = sync_digest_apply(&connection, &[(item_id.clone(), 1, true)]).unwrap();
    assert_eq!(v1, v1_again, "replayed page must keep the same digest");

    let v2 = sync_digest_apply(&connection, &[(item_id.clone(), 2, true)]).unwrap();
    assert_ne!(v1, v2);
    let v2_replay = sync_digest_apply(&connection, &[(item_id.clone(), 2, true)]).unwrap();
    assert_eq!(v2, v2_replay, "replayed version must keep the same digest");

    let after_delete = sync_digest_apply(&connection, &[(item_id.clone(), 3, false)]).unwrap();
    assert_eq!(after_delete, "00000000000000000000000000000000");

    let recreated = sync_digest_apply(&connection, &[(item_id, 4, true)]).unwrap();
    let after_reset = sync_digest_reset(&connection);
    assert!(!recreated.is_empty());
    after_reset.unwrap();
    assert_eq!(sync_digest_get(&connection).unwrap(), "");
    let after_reset_apply =
        sync_digest_apply(&connection, &[(uuid::Uuid::new_v4().to_string(), 1, true)]).unwrap();
    assert_ne!(after_reset_apply, "00000000000000000000000000000000");
}

#[test]
fn prefs_migration_replay_is_idempotent_and_preserves_newer_sqlite_state() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("sync-migrate.sqlite");
    let connection = open_db(path.to_str().unwrap()).unwrap();
    sync_meta_set_watermark(&connection, 9).unwrap();
    sync_state_migrate_from_prefs(&connection, 4, 3, "old-token", 2, "done").unwrap();
    let state = sync_state_get(&connection).unwrap();
    assert_eq!(state.watermark_seq, 9);
    assert_eq!(state.pull_checkpoint_seq, 3);
    assert_eq!(state.pull_continuation_token, "old-token");
    assert_eq!(state.sync_seed_state, "done");

    sync_state_migrate_from_prefs(&connection, 4, 3, "old-token", 2, "done").unwrap();
    let replayed = sync_state_get(&connection).unwrap();
    assert_eq!(replayed.watermark_seq, 9);
    assert_eq!(replayed.pull_checkpoint_seq, 3);
    assert_eq!(replayed.pull_continuation_token, "old-token");
    assert_eq!(replayed.sync_seed_state, "done");
}

/// A read-then-write transaction must not fail with "database is locked"
/// when another connection writes at the same time: a deferred transaction
/// does, because SQLite cannot upgrade a stale read to a write. With
/// [write_tx] the other writer waits for the busy timeout instead.
#[test]
fn write_transactions_wait_for_a_concurrent_writer() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("contention.sqlite");
    let path = path.to_str().unwrap().to_string();
    open_db(&path)
        .unwrap()
        .execute_batch("CREATE TABLE t (v INTEGER); INSERT INTO t VALUES (0);")
        .unwrap();

    let mut reader = open_db(&path).unwrap();
    let mut writer = open_db(&path).unwrap();
    std::thread::scope(|s| {
        let tx = write_tx(&mut reader).unwrap();
        let v: i64 = tx.query_row("SELECT v FROM t", [], |r| r.get(0)).unwrap();
        let other = s.spawn(|| {
            let w = write_tx(&mut writer)?;
            w.execute("UPDATE t SET v = v + 100", [])?;
            w.commit()
        });
        std::thread::sleep(std::time::Duration::from_millis(150));
        tx.execute("UPDATE t SET v = ?1", [v + 1]).unwrap();
        tx.commit().unwrap();
        other.join().unwrap().unwrap();
    });
    let v: i64 = open_db(&path)
        .unwrap()
        .query_row("SELECT v FROM t", [], |r| r.get(0))
        .unwrap();
    assert_eq!(v, 101);
}
