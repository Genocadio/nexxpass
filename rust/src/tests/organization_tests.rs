//! Organization & system metadata tests: folders, attachments, trash, and
//! expiry reminders, plus the extended card/identity field sets.
//!
//! These exercise the public API only, exactly as Flutter drives it, and pin
//! the integrity guarantees: an attachment or folder row removed behind the
//! app's back must fail verification at the next unlock.

#[cfg(test)]
mod tests {
    use crate::api::{
        attachments::*, autofill::*, export::*, folders::*, import::*, organization::*,
        passwords::*, records::*, sync_attachments::*, trash::*, types::*, vault::*,
    };
    use crate::errors::NexxError;
    use crate::vault::blobs::MAX_ATTACHMENT_BYTES;
    use tempfile::NamedTempFile;

    fn temp_db_path() -> (NamedTempFile, String) {
        let f = NamedTempFile::new().expect("tmp file");
        let path = f.path().to_str().unwrap().to_string();
        std::fs::remove_file(&path).ok();
        (f, path)
    }

    fn lock_and_set_path(path: &str) -> std::sync::MutexGuard<'static, ()> {
        let guard = crate::api::internal::TEST_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        set_db_path(path.to_string());
        guard
    }

    fn open_vault() -> (NamedTempFile, String, std::sync::MutexGuard<'static, ()>) {
        let (tmp, path) = temp_db_path();
        let guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");
        (tmp, path, guard)
    }

    fn add_login(title: &str) -> String {
        add_record(NewRecord {
            title: title.to_string(),
            username: format!("{}@example.com", title.to_lowercase()),
            password: "hunter2".to_string(),
            ..Default::default()
        })
        .expect("add login")
    }

    // ── Extended card / identity fields ───────────────────────────────────

    #[test]
    fn test_card_extended_fields_roundtrip() {
        let (_tmp, _path, _guard) = open_vault();

        let uuid = add_record(NewRecord {
            title: "Corporate Visa".to_string(),
            record_type: RecordType::Card,
            card: Some(CardData {
                cardholder_name: "ADA LOVELACE".to_string(),
                number: "4111111111111111".to_string(),
                exp_month: Some(9),
                exp_year: Some(2030),
                code: "123".to_string(),
                brand: Some("Visa".to_string()),
                pin: Some("4321".to_string()),
                valid_from_month: Some(8),
                valid_from_year: Some(2025),
                card_type: Some("virtual".to_string()),
                billing_identity_uuid: None,
                billing_address_line1: Some("12 Analytical Engine Way".to_string()),
                billing_address_line2: Some("Apt 4".to_string()),
                billing_city: Some("London".to_string()),
                billing_region: Some("Greater London".to_string()),
                billing_postal_code: Some("EC1A 1BB".to_string()),
                billing_country: Some("United Kingdom".to_string()),
            }),
            ..Default::default()
        })
        .expect("add card");

        let card = get_record(uuid).expect("get").card.expect("card present");
        assert_eq!(
            card.pin.as_deref(),
            Some("4321"),
            "PIN is distinct from the CVV"
        );
        assert_eq!(card.code, "123");
        assert_eq!(card.valid_from_month, Some(8));
        assert_eq!(card.valid_from_year, Some(2025));
        assert_eq!(card.card_type.as_deref(), Some("virtual"));
        assert_eq!(card.billing_city.as_deref(), Some("London"));
        assert_eq!(card.billing_postal_code.as_deref(), Some("EC1A 1BB"));

        lock_vault().expect("lock");
    }

    #[test]
    fn test_identity_extended_fields_roundtrip() {
        let (_tmp, _path, _guard) = open_vault();

        let uuid = add_record(NewRecord {
            title: "Ada".to_string(),
            record_type: RecordType::Identity,
            identity: Some(IdentityData {
                full_name: "Ada Lovelace".to_string(),
                email: "ada@example.com".to_string(),
                date_of_birth: Some("1815-12-10".to_string()),
                gender: Some("Female".to_string()),
                pronouns: Some("she/her".to_string()),
                passport_number: "P1234567".to_string(),
                passport_issuing_country: Some("United Kingdom".to_string()),
                passport_issuing_authority: Some("HMPO".to_string()),
                passport_issue_date: Some("2020-01-15".to_string()),
                passport_expiry_date: Some("2030-01-14".to_string()),
                license_number: "LOVE 1234".to_string(),
                license_issuing_region: Some("Greater London".to_string()),
                license_issue_date: Some("2019-05-02".to_string()),
                license_expiry_date: Some("2029-05-01".to_string()),
                tax_id: Some("QQ123456C".to_string()),
                emergency_contact_name: Some("Charles Babbage".to_string()),
                emergency_contact_relationship: Some("Colleague".to_string()),
                emergency_contact_phone: Some("+44 20 7946 0000".to_string()),
                ..Default::default()
            }),
            ..Default::default()
        })
        .expect("add identity");

        let id = get_record(uuid)
            .expect("get")
            .identity
            .expect("identity present");
        assert_eq!(id.date_of_birth.as_deref(), Some("1815-12-10"));
        assert_eq!(id.pronouns.as_deref(), Some("she/her"));
        assert_eq!(
            id.passport_issuing_country.as_deref(),
            Some("United Kingdom")
        );
        assert_eq!(id.passport_issue_date.as_deref(), Some("2020-01-15"));
        assert_eq!(id.passport_expiry_date.as_deref(), Some("2030-01-14"));
        assert_eq!(id.license_issuing_region.as_deref(), Some("Greater London"));
        assert_eq!(id.license_expiry_date.as_deref(), Some("2029-05-01"));
        assert_eq!(id.tax_id.as_deref(), Some("QQ123456C"));
        assert_eq!(
            id.emergency_contact_name.as_deref(),
            Some("Charles Babbage")
        );
        assert_eq!(
            id.emergency_contact_phone.as_deref(),
            Some("+44 20 7946 0000")
        );

        lock_vault().expect("lock");
    }

    // ── Folders ───────────────────────────────────────────────────────────

    #[test]
    fn test_folder_tree_nesting_move_and_cycle_rejection() {
        let (_tmp, _path, _guard) = open_vault();

        let work = add_folder("Work".to_string(), None).expect("work");
        let aws = add_folder("AWS".to_string(), Some(work.clone())).expect("aws");
        let personal = add_folder("Personal".to_string(), None).expect("personal");

        let folders = list_folders().expect("list");
        assert_eq!(folders.len(), 3);
        let aws_row = folders.iter().find(|f| f.uuid == aws).expect("aws row");
        assert_eq!(aws_row.name, "AWS");
        assert_eq!(aws_row.parent_uuid.as_deref(), Some(work.as_str()));

        // Rename + move.
        update_folder(aws.clone(), "Cloud".to_string(), Some(personal.clone())).expect("move");
        let folders = list_folders().expect("list");
        let aws_row = folders.iter().find(|f| f.uuid == aws).unwrap();
        assert_eq!(aws_row.name, "Cloud");
        assert_eq!(aws_row.parent_uuid.as_deref(), Some(personal.as_str()));

        // A folder cannot be moved inside itself or its own descendant.
        assert!(matches!(
            update_folder(personal.clone(), "Personal".to_string(), Some(aws.clone())),
            Err(NexxError::FolderCycle)
        ));
        assert!(matches!(
            update_folder(
                personal.clone(),
                "Personal".to_string(),
                Some(personal.clone())
            ),
            Err(NexxError::FolderCycle)
        ));

        // Unknown parents and empty names are rejected.
        assert!(matches!(
            add_folder("Ghost".to_string(), Some("nope".to_string())),
            Err(NexxError::FolderNotFound)
        ));
        assert!(matches!(
            add_folder("   ".to_string(), None),
            Err(NexxError::StorageError(_))
        ));

        // Duplicate sibling names (case/whitespace-insensitive) return the
        // existing folder UUID instead of minting a duplicate folder.
        let personal_dup = add_folder("  personal  ".to_string(), None).expect("personal dup");
        assert_eq!(personal_dup, personal);
        assert_eq!(list_folders().expect("list").len(), 3);

        // Same name under a different parent is still allowed.
        let nested_work =
            add_folder("Work".to_string(), Some(personal.clone())).expect("nested work");
        assert_ne!(nested_work, work);
        assert_eq!(list_folders().expect("list").len(), 4);

        lock_vault().expect("lock");
    }

    #[test]
    fn test_record_folder_membership_and_delete_trashes_the_subtree() {
        let (_tmp, _path, _guard) = open_vault();

        let work = add_folder("Work".to_string(), None).expect("work");
        let aws = add_folder("AWS".to_string(), Some(work.clone())).expect("aws");

        let uuid = add_login("Console");
        let mut record = get_record(uuid.clone()).expect("get");
        record.folder_uuid = Some(aws.clone());
        update_record(record).expect("assign folder");

        let item = list_records()
            .expect("list")
            .into_iter()
            .find(|r| r.uuid == uuid)
            .expect("row");
        assert_eq!(item.folder_uuid.as_deref(), Some(aws.as_str()));

        // Deleting the folder trashes the record rather than reparenting it;
        // the record leaves the live list but stays recoverable in the trash.
        delete_folder(aws).expect("delete folder");
        assert!(
            !list_records().expect("list").iter().any(|r| r.uuid == uuid),
            "a record in a deleted folder leaves the live list"
        );
        let trashed = list_trashed_records().expect("trashed");
        assert_eq!(trashed.len(), 1);
        assert_eq!(trashed[0].uuid, uuid);
        assert!(
            trashed[0].folder_uuid.is_none(),
            "the trashed record no longer points at the deleted folder"
        );
        assert_eq!(list_folders().expect("list").len(), 1);

        // Restoring re-files it into the surviving folder rather than the root.
        restore_record(uuid.clone()).expect("restore");
        let item = list_records()
            .expect("list")
            .into_iter()
            .find(|r| r.uuid == uuid)
            .expect("row is back");
        assert_eq!(item.folder_uuid.as_deref(), Some(work.as_str()));

        // Assigning a record to a folder that does not exist is an error.
        let mut record = get_record(uuid).expect("get");
        record.folder_uuid = Some("missing".to_string());
        assert!(matches!(
            update_record(record),
            Err(NexxError::FolderNotFound)
        ));

        lock_vault().expect("lock");
    }

    #[test]
    fn test_starring_a_folder_clears_the_star_on_the_others() {
        let (_tmp, _path, _guard) = open_vault();

        let personal = add_folder("Personal".to_string(), None).expect("personal");
        let work = add_folder("Work".to_string(), None).expect("work");

        // Starring one folder retires the rest in the same call: the
        // "at most one default" rule is a vault invariant, not a UI habit.
        set_folder_favorite(personal.clone(), true).expect("star personal");
        assert!(
            list_folders()
                .expect("list")
                .iter()
                .find(|f| f.uuid == personal)
                .expect("personal")
                .favorite
        );
        assert!(
            !list_folders()
                .expect("list")
                .iter()
                .find(|f| f.uuid == work)
                .expect("work")
                .favorite
        );

        // Starring the other one moves the mark rather than doubling it.
        set_folder_favorite(work.clone(), true).expect("star work");
        let folders = list_folders().expect("list");
        assert!(
            !folders
                .iter()
                .find(|f| f.uuid == personal)
                .unwrap()
                .favorite,
            "starring work clears personal"
        );
        assert!(
            folders.iter().find(|f| f.uuid == work).unwrap().favorite,
            "work keeps its star"
        );
        assert_eq!(folders.iter().filter(|f| f.favorite).count(), 1);

        // Unstarring the current default leaves no star at all.
        set_folder_favorite(work, false).expect("unstar work");
        assert_eq!(
            list_folders()
                .expect("list")
                .iter()
                .filter(|f| f.favorite)
                .count(),
            0
        );

        lock_vault().expect("lock");
    }

    #[test]
    fn test_the_last_folder_can_be_deleted_and_the_vault_stays_sane() {
        let (_tmp, path, _guard) = open_vault();

        // The default folder, alone in the vault, holding one record.
        let personal = add_folder("Personal".to_string(), None).expect("personal");
        let uuid = add_login("Console");
        let mut record = get_record(uuid.clone()).expect("get");
        record.folder_uuid = Some(personal.clone());
        update_record(record).expect("assign folder");

        // Deleting it is allowed: the vault may hold zero folders. The record
        // goes to the trash — recoverable, not destroyed, not left outside a
        // folder in the live list.
        delete_folder(personal).expect("the only folder can be deleted");
        assert!(list_folders().expect("list").is_empty());
        assert!(list_records().expect("list").is_empty());
        let trashed = list_trashed_records().expect("trashed");
        assert_eq!(trashed.len(), 1);
        assert_eq!(trashed[0].uuid, uuid);

        // A zero-folder vault still locks and unlocks cleanly — the manifest
        // it writes and verifies simply carries no folder entries.
        lock_vault().expect("lock");
        unlock_vault(path, b"testpass".to_vec()).expect("unlock");
        assert!(list_folders().expect("list").is_empty());

        lock_vault().expect("lock");
    }

    #[test]
    fn test_removed_folder_row_is_detected_at_unlock() {
        let (_tmp, path, _guard) = open_vault();
        add_folder("Work".to_string(), None).expect("folder");
        lock_vault().expect("lock");

        // Delete the folder row behind the API's back.
        let conn = crate::database::open_db(&path).expect("open");
        let rows = crate::database::load_all_folders(&conn).expect("rows");
        assert_eq!(rows.len(), 1);
        crate::database::delete_folder_row(&conn, rows[0].fid).expect("delete row");
        drop(conn);

        assert!(matches!(
            unlock_vault(path.clone(), b"testpass".to_vec()),
            Err(NexxError::VaultIntegrityError { .. })
        ));
    }

    // ── Attachments ───────────────────────────────────────────────────────

    #[test]
    fn test_attachment_roundtrip_delete_and_limits() {
        let (_tmp, _path, _guard) = open_vault();
        let uuid = add_login("Passport scan");

        let payload: Vec<u8> = (0..3000u32).map(|i| (i % 251) as u8).collect();
        let info = add_attachment(
            uuid.clone(),
            "passport.pdf".to_string(),
            "application/pdf".to_string(),
            payload.clone(),
        )
        .expect("add attachment");
        assert_eq!(info.size, 3000);
        assert_eq!(info.filename, "passport.pdf");
        assert_eq!(info.mime, "application/pdf");

        // A path is stripped to its base name.
        let second = add_attachment(
            uuid.clone(),
            "C:\\Users\\ada\\recovery.key".to_string(),
            String::new(),
            b"key-material".to_vec(),
        )
        .expect("add second");
        assert_eq!(second.filename, "recovery.key");
        assert_eq!(second.mime, "application/octet-stream");

        let listed = list_attachments(uuid.clone()).expect("list attachments");
        assert_eq!(listed.len(), 2);
        let row = list_records()
            .expect("list")
            .into_iter()
            .find(|r| r.uuid == uuid)
            .expect("row");
        assert_eq!(row.attachment_count, 2);

        let bytes = read_attachment(uuid.clone(), info.aid).expect("read");
        assert_eq!(bytes, payload, "attachment bytes survive the roundtrip");

        // Round-trip the record through an edit: refs must be preserved.
        let mut record = get_record(uuid.clone()).expect("get");
        record.title = "Passport scan (updated)".to_string();
        update_record(record).expect("update");
        assert_eq!(list_attachments(uuid.clone()).expect("list").len(), 2);

        delete_attachment(uuid.clone(), info.aid).expect("delete attachment");
        assert_eq!(list_attachments(uuid.clone()).expect("list").len(), 1);
        assert!(matches!(
            read_attachment(uuid.clone(), info.aid),
            Err(NexxError::AttachmentNotFound)
        ));

        // Size cap.
        let too_big = vec![0u8; MAX_ATTACHMENT_BYTES + 1];
        assert!(matches!(
            add_attachment(uuid.clone(), "big.bin".to_string(), String::new(), too_big),
            Err(NexxError::AttachmentTooLarge { .. })
        ));
        assert!(matches!(
            add_attachment(uuid, "empty.bin".to_string(), String::new(), Vec::new()),
            Err(NexxError::StorageError(_))
        ));

        lock_vault().expect("lock");
    }

    #[test]
    fn test_conflicted_copy_clones_attachment_with_a_new_sync_id() {
        let (_tmp, _path, _guard) = open_vault();
        let source_id = add_login("Source with attachment");
        let target_id = add_login("Conflicted copy");
        let bytes = b"copy without sharing local row ids".to_vec();
        let source_attachment = add_attachment(
            source_id.clone(),
            "evidence.txt".to_string(),
            "text/plain".to_string(),
            bytes.clone(),
        )
        .expect("add source attachment");
        let source_manifest: Vec<serde_json::Value> = serde_json::from_str(
            &sync_attachment_manifest_json(source_id.clone()).expect("source manifest"),
        )
        .expect("parse source manifest");

        sync_clone_attachments(source_id.clone(), target_id.clone()).expect("clone attachment");
        let target_attachment = list_attachments(target_id.clone())
            .expect("target metadata")
            .remove(0);
        assert_ne!(source_attachment.aid, target_attachment.aid);
        assert_eq!(
            read_attachment(target_id.clone(), target_attachment.aid).expect("target bytes"),
            bytes
        );
        let target_manifest: Vec<serde_json::Value> = serde_json::from_str(
            &sync_attachment_manifest_json(target_id).expect("target manifest"),
        )
        .expect("parse target manifest");
        assert_ne!(
            source_manifest[0]["attachment_id"],
            target_manifest[0]["attachment_id"]
        );
        lock_vault().expect("lock");
    }

    #[test]
    fn test_imported_record_update_preserves_local_attachment_refs_and_blobs() {
        let (_tmp, _path, _guard) = open_vault();
        let uuid = add_login("Offline edit");
        let bytes = b"attachment bytes must remain local".to_vec();
        let attachment = add_attachment(
            uuid.clone(),
            "evidence.txt".to_string(),
            "text/plain".to_string(),
            bytes.clone(),
        )
        .expect("add attachment");

        let mut record: serde_json::Value =
            serde_json::from_str(&export_record_json(uuid.clone()).expect("export record"))
                .expect("parse record");
        record["title"] = serde_json::Value::String("Remote title".to_string());
        record["updated_at"] =
            serde_json::Value::from(record["updated_at"].as_i64().unwrap_or_default() + 1);
        let payload = serde_json::to_vec(&serde_json::json!({
            "format": "nexxpass",
            "version": 1,
            "records": [record],
        }))
        .expect("serialize sync import");

        let result =
            import_vault_records(payload, ImportFormat::AutoDetect).expect("import remote update");
        assert_eq!(result.imported_count, 1);
        assert_eq!(
            get_record(uuid.clone()).expect("get record").title,
            "Remote title"
        );
        assert_eq!(
            list_attachments(uuid.clone())
                .expect("list attachments")
                .len(),
            1
        );
        assert_eq!(
            read_attachment(uuid, attachment.aid).expect("read attachment"),
            bytes
        );

        lock_vault().expect("lock");
    }

    #[test]
    fn test_sync_attachment_roundtrips_between_independent_vaults() {
        let (_source_tmp, _source_path, _guard) = open_vault();
        let record_id = add_login("Synced attachment");
        let bytes = b"encrypted attachment transfer".to_vec();
        let local = add_attachment(
            record_id.clone(),
            "evidence.txt".to_string(),
            "text/plain".to_string(),
            bytes.clone(),
        )
        .expect("add source attachment");
        let source_record_json = export_record_json(record_id.clone()).expect("export record");
        let manifest: Vec<serde_json::Value> = serde_json::from_str(
            &sync_attachment_manifest_json(record_id.clone()).expect("source manifest"),
        )
        .expect("parse source manifest");
        assert_eq!(manifest.len(), 1);
        let source_ref = &manifest[0];
        let attachment_id = source_ref["attachment_id"]
            .as_str()
            .expect("stable sync id")
            .to_string();
        let sync_key = vec![9u8; 32];
        let account_id = vec![3u8; 32];
        let envelope = sync_encrypt_attachment(
            record_id.clone(),
            local.aid,
            attachment_id.clone(),
            account_id.clone(),
            1,
            sync_key.clone(),
        )
        .expect("encrypt for sync");
        assert_ne!(envelope, bytes);

        let (_target_tmp, target_path) = temp_db_path();
        lock_vault().expect("lock source vault");
        set_db_path(target_path.clone());
        create_vault(target_path.clone(), b"targetpass".to_vec()).expect("create target");
        unlock_vault(target_path, b"targetpass".to_vec()).expect("unlock target");
        let record: serde_json::Value =
            serde_json::from_str(&source_record_json).expect("parse record");
        let payload = serde_json::to_vec(&serde_json::json!({
            "format": "nexxpass",
            "version": 1,
            "records": [record],
        }))
        .expect("serialize record import");
        import_vault_records(payload, ImportFormat::AutoDetect).expect("import target record");

        let import = |filename: &str| {
            sync_import_attachment(
                record_id.clone(),
                attachment_id.clone(),
                account_id.clone(),
                1,
                sync_key.clone(),
                filename.to_string(),
                "text/plain".to_string(),
                bytes.len() as i64,
                source_ref["created_at"].as_i64().expect("creation time"),
                envelope.clone(),
            )
        };
        assert!(import("renamed.txt").is_err());
        import("evidence.txt").expect("decrypt and store under target DEK");

        let target_attachments = list_attachments(record_id.clone()).expect("target metadata");
        assert_eq!(target_attachments.len(), 1);
        assert_eq!(
            read_attachment(record_id.clone(), target_attachments[0].aid).expect("target bytes"),
            bytes
        );
        let target_manifest: Vec<serde_json::Value> = serde_json::from_str(
            &sync_attachment_manifest_json(record_id.clone()).expect("target manifest"),
        )
        .expect("parse target manifest");
        assert_eq!(target_manifest[0]["attachment_id"], attachment_id);

        sync_reconcile_attachments(record_id.clone(), Vec::new()).expect("remove stale refs");
        assert!(list_attachments(record_id)
            .expect("empty attachment list")
            .is_empty());
        lock_vault().expect("lock target vault");
    }

    #[test]
    fn test_removed_attachment_row_is_detected_at_unlock() {
        let (_tmp, path, _guard) = open_vault();
        let uuid = add_login("Recovery key");
        let info = add_attachment(
            uuid.clone(),
            "recovery.key".to_string(),
            String::new(),
            b"secret-bytes".to_vec(),
        )
        .expect("add attachment");
        lock_vault().expect("lock");

        let conn = crate::database::open_db(&path).expect("open");
        crate::database::delete_attachment_row(&conn, info.aid).expect("delete row");
        drop(conn);

        assert!(matches!(
            unlock_vault(path.clone(), b"testpass".to_vec()),
            Err(NexxError::VaultIntegrityError { .. })
        ));
    }

    // ── Trash ─────────────────────────────────────────────────────────────

    #[test]
    fn test_trash_restore_and_permanent_purge() {
        let (_tmp, _path, _guard) = open_vault();
        let uuid = add_login("Old account");
        add_attachment(
            uuid.clone(),
            "note.txt".to_string(),
            "text/plain".to_string(),
            b"notes".to_vec(),
        )
        .expect("attachment");

        trash_record(uuid.clone()).expect("trash");
        assert!(
            !list_records().expect("list").iter().any(|r| r.uuid == uuid),
            "a trashed record leaves the live list"
        );
        let trashed = list_trashed_records().expect("trashed");
        assert_eq!(trashed.len(), 1);
        assert_eq!(trashed[0].uuid, uuid);
        assert!(trashed[0].trashed_at.is_some());
        assert_eq!(trashed[0].attachment_count, 1);

        // A purge inside the retention window leaves it alone.
        assert_eq!(purge_expired_trash().expect("purge"), 0);
        assert_eq!(list_trashed_records().expect("trashed").len(), 1);

        // Restore brings it back with its attachment intact.
        restore_record(uuid.clone()).expect("restore");
        assert!(list_records().expect("list").iter().any(|r| r.uuid == uuid));
        assert_eq!(
            list_attachments(uuid.clone()).expect("attachments").len(),
            1
        );

        // Permanent delete removes the record and its blobs.
        trash_record(uuid.clone()).expect("trash again");
        purge_record(uuid.clone()).expect("purge");
        assert!(list_trashed_records().expect("trashed").is_empty());
        assert!(matches!(get_record(uuid), Err(NexxError::RecordNotFound)));

        lock_vault().expect("lock");
    }

    #[test]
    fn test_editing_a_trashed_record_does_not_untrash_it() {
        let (_tmp, _path, _guard) = open_vault();
        let uuid = add_login("Trashed");
        trash_record(uuid.clone()).expect("trash");

        let mut record = get_record(uuid.clone()).expect("get");
        record.notes = Some("edited from trash".to_string());
        update_record(record).expect("update");

        assert!(
            !list_records().expect("list").iter().any(|r| r.uuid == uuid),
            "an edit must not resurrect a trashed record"
        );
        assert_eq!(list_trashed_records().expect("trashed").len(), 1);

        lock_vault().expect("lock");
    }

    #[test]
    fn test_trash_requires_an_unlocked_vault() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        lock_vault().expect("lock");

        assert!(matches!(
            trash_record("whatever".to_string()),
            Err(NexxError::VaultLocked)
        ));
        assert!(matches!(list_folders(), Err(NexxError::VaultLocked)));
        assert!(matches!(
            list_attachments("whatever".to_string()),
            Err(NexxError::VaultLocked)
        ));
    }

    #[test]
    fn test_trashed_records_leave_autofill_health_and_expiry() {
        let (_tmp, _path, _guard) = open_vault();

        let login = add_record(NewRecord {
            title: "GitHub".to_string(),
            username: "octocat".to_string(),
            password: "hunter2".to_string(),
            url: Some("https://github.com".to_string()),
            ..Default::default()
        })
        .expect("login");
        let card = add_record(NewRecord {
            title: "Old card".to_string(),
            record_type: RecordType::Card,
            card: Some(CardData {
                exp_month: Some(1),
                exp_year: Some(1970),
                ..Default::default()
            }),
            ..Default::default()
        })
        .expect("card");

        // Baseline: the login is offered and audited, the card is expiring.
        assert_eq!(
            fill_records_for_domain("github.com".to_string(), String::new(), "login".to_string())
                .expect("fill")
                .len(),
            1
        );
        assert_eq!(password_health().expect("health").total, 1);
        assert_eq!(expiring_records(30).expect("expiring").len(), 1);

        trash_record(login.clone()).expect("trash login");
        trash_record(card.clone()).expect("trash card");

        assert!(
            fill_records_for_domain("github.com".to_string(), String::new(), "login".to_string())
                .expect("fill")
                .is_empty(),
            "a trashed login must never be offered to autofill"
        );
        assert!(
            matches!(
                fill_record_password(login.clone()),
                Err(NexxError::RecordNotFound)
            ),
            "a direct fill of a trashed login must fail closed"
        );
        assert!(
            matches!(
                fill_record_card(card.clone()),
                Err(NexxError::RecordNotFound)
            ),
            "a direct fill of a trashed card must fail closed"
        );
        assert_eq!(
            password_health().expect("health").total,
            0,
            "a trashed login must not be audited"
        );
        assert!(
            expiring_records(30).expect("expiring").is_empty(),
            "a trashed card must not raise an expiry reminder"
        );
        assert!(list_records().expect("list").is_empty());

        // Restoring brings all three surfaces back.
        restore_record(login.clone()).expect("restore login");
        restore_record(card.clone()).expect("restore card");
        assert_eq!(
            fill_records_for_domain("github.com".to_string(), String::new(), "login".to_string())
                .expect("fill")
                .len(),
            1
        );
        assert_eq!(password_health().expect("health").total, 1);
        assert_eq!(expiring_records(30).expect("expiring").len(), 1);

        lock_vault().expect("lock");
    }

    // ── Expiry reminders ──────────────────────────────────────────────────

    #[test]
    fn test_expiring_records_reports_cards_and_documents() {
        let (_tmp, _path, _guard) = open_vault();

        // Already expired card.
        let card = add_record(NewRecord {
            title: "Old card".to_string(),
            record_type: RecordType::Card,
            card: Some(CardData {
                exp_month: Some(1),
                exp_year: Some(1970),
                ..Default::default()
            }),
            ..Default::default()
        })
        .expect("card");

        // Expired passport.
        let passport = add_record(NewRecord {
            title: "Passport".to_string(),
            record_type: RecordType::Identity,
            identity: Some(IdentityData {
                passport_expiry_date: Some("2000-01-01".to_string()),
                license_expiry_date: Some("2999-12-31".to_string()),
                ..Default::default()
            }),
            ..Default::default()
        })
        .expect("passport");

        // A login has no expiry and must never appear.
        add_login("No dates");

        let items = expiring_records(30).expect("expiring");
        assert_eq!(items.len(), 2, "card + passport; licence is far away");
        assert!(
            items.iter().all(|i| i.days_left < 0),
            "both dates are in the past"
        );
        assert!(items.iter().any(|i| i.uuid == card && i.kind == "card"));
        assert!(items
            .iter()
            .any(|i| i.uuid == passport && i.kind == "passport"));
        assert!(
            items.windows(2).all(|w| w[0].days_left <= w[1].days_left),
            "soonest (most overdue) first"
        );

        // A narrow window cannot hide an already-expired item.
        assert_eq!(expiring_records(0).expect("expiring").len(), 2);

        lock_vault().expect("lock");
    }

    // ── Trash cache, preloaded envelopes & streaming attachment hash tests ──

    #[test]
    fn test_trash_cache_warmed_on_unlock_and_invalidated_on_mutations() {
        let (_tmp, path, _guard) = open_vault();

        let keep = add_login("Keep");
        let drop_id = add_login("Drop");
        trash_record(drop_id.clone()).expect("trash Drop");
        lock_vault().expect("lock");

        // Re-unlock: preloaded v2 envelopes must warm trash_cache immediately
        // before any caller invokes list_trashed_records().
        unlock_vault(path, b"testpass".to_vec()).expect("unlock");
        let cached_after_unlock = crate::vault::state::with_session(|s| {
            Ok(s.trash_cache.lock().unwrap().as_ref().map(|v| v.len()))
        })
        .expect("session");
        assert_eq!(
            cached_after_unlock,
            Some(1),
            "unlock_vault must warm trash_cache from preloaded envelopes"
        );

        let trashed = list_trashed_records().expect("list trashed");
        assert_eq!(trashed.len(), 1);
        assert_eq!(trashed[0].uuid, drop_id);

        // Trash, restore and purge keep the projections warm and correct:
        // no full-vault decrypt after each change.
        let cached = || {
            crate::vault::state::with_session(|s| {
                Ok((
                    s.trash_cache
                        .lock()
                        .unwrap()
                        .as_ref()
                        .map(|v| v.iter().map(|i| i.uuid.clone()).collect::<Vec<_>>()),
                    s.list_cache
                        .lock()
                        .unwrap()
                        .as_ref()
                        .map(|v| v.iter().map(|i| i.uuid.clone()).collect::<Vec<_>>()),
                ))
            })
            .expect("session")
        };

        trash_record(keep.clone()).expect("trash Keep");
        let (trash, live) = cached();
        let trash = trash.expect("trash_cache stays warm after trash_record");
        assert_eq!(trash.len(), 2);
        assert_eq!(trash[0], keep, "newest deletion first");
        assert!(!live.expect("list_cache stays warm").contains(&keep));
        assert_eq!(list_trashed_records().expect("list trashed 2").len(), 2);

        restore_record(keep.clone()).expect("restore Keep");
        let (trash, live) = cached();
        assert_eq!(trash.expect("warm after restore"), vec![drop_id.clone()]);
        assert!(live.expect("warm after restore").contains(&keep));

        purge_record(drop_id).expect("purge Drop");
        let (trash, _) = cached();
        assert!(trash.expect("warm after purge").is_empty());
        assert!(list_trashed_records().expect("list trashed 0").is_empty());
        assert_eq!(purge_expired_trash().expect("purge expired"), 0);

        lock_vault().expect("lock");
    }

    #[test]
    fn test_unlock_preloaded_envelopes_matches_fresh_db_load() {
        let (_tmp, path, _guard) = open_vault();

        let live_login = add_login("Live Login");
        let trashed_login = add_login("Trashed Login");
        let expiring_card = add_record(NewRecord {
            title: "Expiring Card".to_string(),
            record_type: RecordType::Card,
            card: Some(CardData {
                exp_month: Some(1),
                exp_year: Some(2001),
                ..Default::default()
            }),
            ..Default::default()
        })
        .expect("add card");
        trash_record(trashed_login.clone()).expect("trash");
        lock_vault().expect("lock");

        // Unlock warms list_cache, trash_cache, and expiry_cache from
        // the preloaded v2 envelopes read during verify_vault_integrity.
        unlock_vault(path, b"testpass".to_vec()).expect("unlock");
        let (has_list, has_trash, has_expiry) = crate::vault::state::with_session(|s| {
            Ok((
                s.list_cache.lock().unwrap().is_some(),
                s.trash_cache.lock().unwrap().is_some(),
                s.expiry_cache.lock().unwrap().is_some(),
            ))
        })
        .expect("session");
        assert!(has_list, "list_cache warmed on unlock");
        assert!(has_trash, "trash_cache warmed on unlock");
        assert!(has_expiry, "expiry_cache warmed on unlock");

        let preloaded_live: Vec<String> = list_records()
            .expect("live")
            .into_iter()
            .map(|r| r.uuid)
            .collect();
        let preloaded_trash: Vec<String> = list_trashed_records()
            .expect("trash")
            .into_iter()
            .map(|r| r.uuid)
            .collect();
        let preloaded_expiring: Vec<String> = expiring_records(30)
            .expect("expiring")
            .into_iter()
            .map(|r| r.uuid)
            .collect();

        // Force a fresh SQLite load and verify exact parity.
        crate::vault::state::invalidate_session_cache();
        let fresh_live: Vec<String> = list_records()
            .expect("fresh live")
            .into_iter()
            .map(|r| r.uuid)
            .collect();
        let fresh_trash: Vec<String> = list_trashed_records()
            .expect("fresh trash")
            .into_iter()
            .map(|r| r.uuid)
            .collect();
        let fresh_expiring: Vec<String> = expiring_records(30)
            .expect("fresh expiring")
            .into_iter()
            .map(|r| r.uuid)
            .collect();

        assert_eq!(preloaded_live, fresh_live);
        assert_eq!(preloaded_trash, fresh_trash);
        assert_eq!(preloaded_expiring, fresh_expiring);
        assert!(fresh_live.contains(&live_login));
        assert!(fresh_live.contains(&expiring_card));
        assert_eq!(fresh_trash, vec![trashed_login]);
        assert_eq!(fresh_expiring, vec![expiring_card]);

        lock_vault().expect("lock");
    }

    #[test]
    fn test_streaming_attachment_hash_unlock_detects_tampering_and_defers_aead() {
        let (_tmp, path, _guard) = open_vault();

        let rec_uuid = add_login("With PDF");
        let payload = vec![0x5Au8; 64 * 1024];
        let meta = add_attachment(
            rec_uuid.clone(),
            "statement.pdf".to_string(),
            "application/pdf".to_string(),
            payload.clone(),
        )
        .expect("add attachment");

        // Verify streaming load_attachment_hashes returns the exact BLAKE3 hash
        // of the stored attachment envelope.
        let conn = crate::database::open_db(&path).expect("open db");
        let hashes = crate::database::load_attachment_hashes(&conn).expect("load hashes");
        assert_eq!(hashes.len(), 1);
        assert!(
            hashes.contains_key(&(meta.aid as u64)),
            "streaming hash map must contain the attachment aid"
        );
        drop(conn);

        // Normal lock/unlock succeeds via streaming hash check and defers AEAD
        // decryption until read_attachment is called.
        lock_vault().expect("lock");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock intact");
        let decrypted = read_attachment(rec_uuid.clone(), meta.aid).expect("read attachment");
        assert_eq!(decrypted, payload);
        lock_vault().expect("lock");

        // Flip 1 byte in the attachment envelope directly in SQLite: unlock
        // must still reject the vault via the streaming BLAKE3 manifest check.
        {
            let conn = crate::database::open_db(&path).expect("open db");
            let mut env: Vec<u8> = conn
                .query_row(
                    "SELECT envelope FROM attachments WHERE aid = ?1",
                    [meta.aid],
                    |row| row.get(0),
                )
                .expect("read envelope");
            env[0] ^= 0x01;
            conn.execute(
                "UPDATE attachments SET envelope = ?1 WHERE aid = ?2",
                rusqlite::params![env, meta.aid],
            )
            .expect("corrupt envelope");
        }

        let err = unlock_vault(path, b"testpass".to_vec()).expect_err("must reject tamper");
        assert!(
            matches!(err, NexxError::VaultIntegrityError { .. }),
            "expected VaultIntegrityError on flipped attachment byte, got {err:?}"
        );
    }
}
