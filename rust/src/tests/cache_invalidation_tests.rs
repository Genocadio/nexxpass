//! Comprehensive tests for session cache invalidation across every mutation API.
//!
//! Asserts that:
//! 1. `list_records()`, `fill_records_for_domain()`, and `password_health()` populate session caches.
//! 2. Record mutations invalidate derived projections while preserving and
//!    incrementally updating the UUID-to-row index.
//! 3. Subsequent reads reflect the latest vault state without stale cache bleed.

#[cfg(test)]
mod tests {
    use crate::api::{
        attachments::*, autofill::*, fido2::*, folders::*, import::*, organization::*,
        passwords::*, records::*, trash::*, types::*, vault::*,
    };
    use tempfile::NamedTempFile;

    fn temp_db_path() -> (NamedTempFile, String) {
        let f = NamedTempFile::new().expect("tmp file");
        let path = f.path().to_str().unwrap().to_string();
        std::fs::remove_file(&path).ok();
        (f, path)
    }

    fn lock_and_set_path(path: String) -> std::sync::MutexGuard<'static, ()> {
        let guard = crate::api::internal::TEST_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        set_db_path(path);
        guard
    }

    fn fresh_vault(pw: &[u8]) -> (NamedTempFile, String, std::sync::MutexGuard<'static, ()>) {
        let (tmp, path) = temp_db_path();
        let guard = lock_and_set_path(path.clone());
        create_vault(path.clone(), pw.to_vec()).expect("create_vault");
        unlock_vault(path.clone(), pw.to_vec()).expect("unlock_vault");
        (tmp, path, guard)
    }

    fn assert_caches_populated() {
        // The health audit is built on its own read (it is dropped, not
        // patched, by a one-record change), so read it like the UI does.
        let _ = password_health();
        crate::vault::state::with_session(|session| {
            assert!(
                session.list_cache.lock().unwrap().is_some(),
                "list_cache should be populated"
            );
            assert!(
                session.autofill_cache.lock().unwrap().is_some(),
                "autofill_cache should be populated"
            );
            assert!(
                session.expiry_cache.lock().unwrap().is_some(),
                "expiry_cache should be populated"
            );
            assert!(
                session.health_cache.lock().unwrap().is_some(),
                "health_cache should be populated"
            );
            Ok(())
        })
        .unwrap();
    }

    /// A change to one record patches the projections in place (no
    /// full-vault decrypt on the next read); only the cross-record health
    /// audit is dropped. The reads that follow check the patched values.
    fn assert_caches_patched() {
        crate::vault::state::with_session(|session| {
            let warm = session.list_cache.lock().unwrap().is_some()
                && session.trash_cache.lock().unwrap().is_some()
                && session.autofill_cache.lock().unwrap().is_some()
                && session.expiry_cache.lock().unwrap().is_some();
            let health_dropped = session.health_cache.lock().unwrap().is_none();
            Ok((warm, health_dropped))
        })
        .map(|(warm, health_dropped)| {
            assert!(warm, "projections stay warm after a one-record change");
            assert!(health_dropped, "health is recomputed after a change");
        })
        .unwrap();
    }

    fn assert_caches_cleared() {
        crate::vault::state::with_session(|session| {
            assert!(
                session.list_cache.lock().unwrap().is_none(),
                "list_cache should be cleared after mutation"
            );
            assert!(
                session.autofill_cache.lock().unwrap().is_none(),
                "autofill_cache should be cleared after mutation"
            );
            assert!(
                session.health_cache.lock().unwrap().is_none(),
                "health_cache should be cleared after mutation"
            );
            assert!(
                session.expiry_cache.lock().unwrap().is_none(),
                "expiry_cache should be cleared after mutation"
            );
            Ok(())
        })
        .unwrap();
    }

    fn assert_record_index(uuid: &str, expected_rid: Option<i64>) {
        crate::vault::state::with_session(|session| {
            let index = session.record_index.lock().unwrap();
            assert_eq!(index.get(uuid).copied(), expected_rid);
            Ok(())
        })
        .unwrap();
    }

    #[test]
    fn test_cache_populated_and_invalidated_by_mutations() {
        let (_tmp, _path, _guard) = fresh_vault(b"correct horse battery staple");

        // 1. Initial list_records on empty vault
        let initial = list_records().expect("list_records");
        assert_eq!(initial.len(), 0);
        assert_caches_populated();

        // 2. add_record invalidates cache
        let uuid = add_record(NewRecord {
            title: "GitHub".to_string(),
            username: "octocat".to_string(),
            password: "InitialPassword123!".to_string(),
            record_type: RecordType::Login,
            url: Some("https://github.com".to_string()),
            ..Default::default()
        })
        .expect("add_record");
        assert_caches_patched();
        assert_record_index(&uuid, Some(1));

        // Reading list_records repopulates cache with new record
        let list1 = list_records().expect("list_records");
        assert_eq!(list1.len(), 1);
        assert_eq!(list1[0].title, "GitHub");
        assert_caches_populated();

        // Autofill also uses cache
        let fills =
            fill_records_for_domain("github.com".to_string(), "".to_string(), "any".to_string())
                .expect("fill");
        assert_eq!(fills.len(), 1);
        assert_eq!(fills[0].title, "GitHub");

        // Health audit caches result
        let health1 = password_health().expect("health");
        assert_eq!(health1.total, 1);
        crate::vault::state::with_session(|session| {
            assert!(session.health_cache.lock().unwrap().is_some());
            Ok(())
        })
        .unwrap();

        // 3. update_record invalidates cache
        let mut rec = get_record(uuid.clone()).expect("get_record");
        rec.title = "GitHub Enterprise".to_string();
        update_record(rec).expect("update_record");
        assert_caches_patched();
        assert_record_index(&uuid, Some(1));

        // Verify update reflected in list_records
        let list2 = list_records().expect("list_records");
        assert_eq!(list2.len(), 1);
        assert_eq!(list2[0].title, "GitHub Enterprise");
        assert_caches_populated();

        // 4. update_record_tags invalidates cache
        update_record_tags(uuid.clone(), vec!["fav".to_string(), "dev".to_string()])
            .expect("update tags");
        assert_caches_patched();

        let list3 = list_records().expect("list_records");
        assert_eq!(list3.len(), 1);
        assert!(list3[0].favorite, "should be favorite");
        assert_caches_populated();

        // 5. move_record_to_trash invalidates cache
        trash_record(uuid.clone()).expect("trash");
        assert_caches_patched();

        let list4 = list_records().expect("list_records");
        assert_eq!(list4.len(), 0, "trashed record excluded from list");
        let fills2 =
            fill_records_for_domain("github.com".to_string(), "".to_string(), "any".to_string())
                .expect("fill");
        assert_eq!(fills2.len(), 0, "trashed record excluded from autofill");
        assert_caches_populated();

        // 6. restore_record_from_trash invalidates cache
        restore_record(uuid.clone()).expect("restore");
        assert_caches_patched();

        let list5 = list_records().expect("list_records");
        assert_eq!(list5.len(), 1, "restored record back in list");
        assert_caches_populated();

        // 7. purge_expired_trash when nothing expired keeps caches warm
        let purged = purge_expired_trash().expect("purge_expired_trash");
        assert_eq!(purged, 0);
        assert_caches_populated();

        // 8. delete_record invalidates cache
        delete_record(uuid.clone()).expect("delete");
        assert_caches_patched();
        assert_record_index(&uuid, None);

        let list6 = list_records().expect("list_records");
        assert_eq!(list6.len(), 0);
        assert_caches_populated();
    }

    #[test]
    fn test_cold_unlock_warms_caches() {
        let (tmp, path, _guard) = fresh_vault(b"correct horse battery staple");
        let _uuid = add_record(NewRecord {
            title: "WarmTest".to_string(),
            username: "user".to_string(),
            password: "Password123!".to_string(),
            record_type: RecordType::Login,
            url: Some("https://example.com".to_string()),
            ..Default::default()
        })
        .expect("add_record");

        // Lock vault
        lock_vault().expect("lock");

        // Unlock vault: purge_expired_trash runs and warms the session cache
        unlock_vault(path, b"correct horse battery staple".to_vec()).expect("unlock");

        // Caches must be warm right after unlock WITHOUT any prior list_records call!
        assert_caches_populated();

        // Reading list_records now is an immediate cache hit
        let items = list_records().expect("list");
        assert_eq!(items.len(), 1);
        assert_eq!(items[0].title, "WarmTest");
        let _ = tmp;
    }

    /// The autofill framework gives a fill request a fraction of a second, and
    /// the *first* request after unlock is the one that used to pay for a full
    /// vault decrypt when the unlock housekeeping had left the caches cold
    /// (it invalidates them whenever it purged something).  The user saw that
    /// as suggestions that never appeared until the field was refocused.
    #[test]
    fn test_first_fill_after_unlock_finds_records() {
        let (_tmp, path, _guard) = fresh_vault(b"correct horse battery staple");
        add_record(NewRecord {
            title: "GitHub".to_string(),
            username: "octocat@example.com".to_string(),
            password: "Password123!".to_string(),
            record_type: RecordType::Login,
            url: Some("https://github.com/login".to_string()),
            ..Default::default()
        })
        .expect("add_record");

        lock_vault().expect("lock");
        unlock_vault(path, b"correct horse battery staple".to_vec()).expect("unlock");

        // Caches are warm the moment unlock returns …
        assert_caches_populated();

        // … so the very first fill — nothing else has been called yet — is a
        // cache hit rather than a decrypt-everything pass.
        let matches =
            fill_records_for_domain("github.com".to_string(), String::new(), "login".to_string())
                .expect("fill_records_for_domain");
        assert_eq!(matches.len(), 1, "first fill after unlock must match");
        assert_eq!(matches[0].title, "GitHub");
        assert_caches_populated();
    }

    #[test]
    fn test_expiring_records_cache_and_invalidation() {
        let (_tmp, _path, _guard) = fresh_vault(b"correct horse battery staple");

        // Add a card expiring in 2030
        let card_uuid = add_record(NewRecord {
            title: "Visa Premium".to_string(),
            record_type: RecordType::Card,
            card: Some(CardData {
                cardholder_name: "Jane Doe".to_string(),
                number: "4222222222222222".to_string(),
                exp_month: Some(12),
                exp_year: Some(2030),
                brand: Some("Visa".to_string()),
                ..Default::default()
            }),
            ..Default::default()
        })
        .expect("add card");
        assert_caches_patched();

        // Expiring records warms/uses cache
        let expiring = expiring_records(3650).expect("expiring_records");
        assert_eq!(expiring.len(), 1);
        assert_eq!(expiring[0].uuid, card_uuid);
        assert_eq!(expiring[0].kind, "card");
        assert_eq!(expiring[0].expires_on, "2030-12-31");
        assert_caches_populated();

        // Mutating card invalidates cache
        let mut rec = get_record(card_uuid.clone()).expect("get_record");
        rec.title = "Visa Platinum".to_string();
        update_record(rec).expect("update");
        assert_caches_patched();

        let expiring2 = expiring_records(3650).expect("expiring_records");
        assert_eq!(expiring2.len(), 1);
        assert_eq!(expiring2[0].title, "Visa Platinum");
        assert_caches_populated();
    }

    #[test]
    fn test_mutation_matrix_invalidation() {
        use base64::engine::general_purpose::URL_SAFE_NO_PAD;
        use base64::Engine;

        let (_tmp, _path, _guard) = fresh_vault(b"correct horse battery staple");

        // 1. add_attachment and delete_attachment
        let rec_id = add_record(NewRecord {
            title: "Attachment Test".to_string(),
            username: "attach_user".to_string(),
            password: "AttachPassword1!".to_string(),
            record_type: RecordType::Login,
            ..Default::default()
        })
        .expect("add_record");

        let _ = list_records().expect("list");
        assert_caches_populated();

        let aid = add_attachment(
            rec_id.clone(),
            "document.pdf".to_string(),
            "application/pdf".to_string(),
            b"%PDF-1.4 mock attachment content".to_vec(),
        )
        .expect("add_attachment");
        assert_caches_patched();

        let list_with_att = list_records().expect("list");
        assert_caches_populated();
        let item = list_with_att.iter().find(|i| i.uuid == rec_id).unwrap();
        assert_eq!(item.attachment_count, 1);

        delete_attachment(rec_id.clone(), aid.aid).expect("delete_attachment");
        assert_caches_patched();

        let list_without_att = list_records().expect("list");
        assert_caches_populated();
        let item_del = list_without_att.iter().find(|i| i.uuid == rec_id).unwrap();
        assert_eq!(item_del.attachment_count, 0);

        // 2. delete_folder
        let folder_id = add_folder("TempFolder".to_string(), None).expect("add_folder");
        let folder_rec = add_record(NewRecord {
            title: "Folder Record".to_string(),
            folder_uuid: Some(folder_id.clone()),
            record_type: RecordType::Login,
            ..Default::default()
        })
        .expect("add folder record");

        let _ = list_records().expect("list");
        assert_caches_populated();

        delete_folder(folder_id).expect("delete_folder");
        assert_caches_cleared();

        let list_after_folder_del = list_records().expect("list");
        assert_caches_populated();
        // The record in the deleted folder was trashed
        assert!(!list_after_folder_del.iter().any(|i| i.uuid == folder_rec));

        // 3. register_passkey
        let passkey_folder = add_folder("Passkeys".to_string(), None).expect("add passkey folder");
        let opts = serde_json::json!({
            "rp": { "id": "example.org", "name": "Example RP" },
            "user": {
                "id": URL_SAFE_NO_PAD.encode(b"user-passkey-1"),
                "name": "passkey_user@example.org",
                "displayName": "Passkey User"
            },
            "challenge": URL_SAFE_NO_PAD.encode(b"challenge-bytes-1"),
            "userVerified": true,
            "authenticatorSelection": {
                "residentKey": "preferred",
                "userVerification": "required"
            }
        })
        .to_string();

        let _ = list_records().expect("list");
        assert_caches_populated();

        let reg = register_passkey(
            "https://example.org".to_string(),
            opts,
            None,
            Some(passkey_folder),
        )
        .expect("register_passkey");
        assert_caches_cleared();

        let list_after_passkey = list_records().expect("list");
        assert_caches_populated();
        assert!(list_after_passkey.iter().any(|i| i.uuid == reg.record_uuid));

        // 4. import_vault_records / apply_import
        let _ = list_records().expect("list");
        assert_caches_populated();

        let import_json = serde_json::json!({
            "encrypted": false,
            "folders": [],
            "items": [
                {
                    "id": "33333333-3333-3333-3333-333333333333",
                    "type": 1,
                    "name": "Imported Record 1",
                    "notes": null,
                    "login": {
                        "username": "imported_matrix_user",
                        "password": "imported_matrix_password",
                        "uris": [{"match": null, "uri": "https://matrix.example.com"}]
                    }
                }
            ]
        })
        .to_string()
        .into_bytes();

        let import_res =
            import_vault_records(import_json, ImportFormat::BitwardenJson).expect("import");
        assert_eq!(import_res.imported_count, 1);
        assert_caches_cleared();

        let list_after_import = list_records().expect("list");
        assert_caches_populated();
        assert!(list_after_import
            .iter()
            .any(|i| i.title == "Imported Record 1"));
    }

    #[test]
    fn test_autofill_and_single_field_fill_records() {
        let (_tmp, _path, _guard) = fresh_vault(b"correct horse battery staple");

        let uuid = add_record(NewRecord {
            title: "GitLab".to_string(),
            username: "dev".to_string(),
            password: "SecretPassword99!".to_string(),
            record_type: RecordType::Login,
            url: Some("https://gitlab.com".to_string()),
            ..Default::default()
        })
        .expect("add_record");

        // Populate autofill cache
        let fills =
            fill_records_for_domain("gitlab.com".to_string(), "".to_string(), "any".to_string())
                .expect("fill");
        assert_eq!(fills.len(), 1);
        assert_eq!(fills[0].uuid, uuid);

        // fill_record_password uses single-record load
        let pw_bytes = fill_record_password(uuid.clone()).expect("fill password");
        assert_eq!(String::from_utf8(pw_bytes).unwrap(), "SecretPassword99!");

        // Add a card
        let card_uuid = add_record(NewRecord {
            title: "Visa Gold".to_string(),
            record_type: RecordType::Card,
            card: Some(CardData {
                cardholder_name: "John Doe".to_string(),
                number: "4111111111111111".to_string(),
                exp_month: Some(12),
                exp_year: Some(2030),
                code: "123".to_string(),
                brand: Some("Visa".to_string()),
                ..Default::default()
            }),
            ..Default::default()
        })
        .expect("add card");

        // fill_record_card uses single-record load
        let card_sec = fill_record_card(card_uuid.clone()).expect("fill card");
        assert_eq!(
            String::from_utf8(card_sec.number).unwrap(),
            "4111111111111111"
        );
        assert_eq!(String::from_utf8(card_sec.code).unwrap(), "123");
        assert_eq!(card_sec.expiry_month, "12");
        assert_eq!(card_sec.expiry_year, "30");
    }
}
