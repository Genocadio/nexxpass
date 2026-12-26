//! `update_record_tags` — the narrow write behind the star.
//!
//! The bug this API exists to prevent: starring used to rebuild a whole
//! `Record` on the Dart side and hand it to `update_record`, which writes
//! *exactly* what it is given and does not merge with the stored row. Every
//! field the rebuild forgot was destroyed — the worst case being a login's
//! passkey, whose private key vanished on a single tap of the star.
//!
//! These tests pin the contract: a tag change replaces `tags`, re-derives
//! `favorite` from the reserved `fav` tag, and carries everything else over
//! verbatim — including through the manifest bookkeeping that unlock
//! re-verifies.

#[cfg(test)]
mod tests {
    use crate::api::{records::*, types::*, vault::*};
    use crate::errors::NexxError;
    use tempfile::NamedTempFile;

    fn temp_db_path() -> (NamedTempFile, String) {
        let f = NamedTempFile::new().expect("tmp file");
        let path = f.path().to_str().unwrap().to_string();
        std::fs::remove_file(&path).ok();
        (f, path)
    }

    /// Serialize access to the global vault session, as every other session
    /// test does. The guard must outlive the test body.
    fn lock_and_set_path(path: String) -> std::sync::MutexGuard<'static, ()> {
        let guard = crate::api::internal::TEST_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        set_db_path(path);
        guard
    }

    /// A fresh unlocked vault. The temp file keeps the path alive and the
    /// session guard must be bound by the caller so it outlives the test.
    fn fresh_vault(pw: &[u8]) -> (NamedTempFile, String, std::sync::MutexGuard<'static, ()>) {
        let (tmp, path) = temp_db_path();
        let guard = lock_and_set_path(path.clone());
        create_vault(path.clone(), pw.to_vec()).expect("create_vault");
        unlock_vault(path.clone(), pw.to_vec()).expect("unlock_vault");
        (tmp, path, guard)
    }

    /// Every field of a record *except* the ones a tag write is allowed to
    /// touch (`tags`, `favorite`, `updated_at`), rendered as one string.
    ///
    /// Comparing this before and after a star turns "the rebuild forgot a
    /// field" from a silent data loss into a diff. `Debug` is enough here:
    /// the point is that any difference shows up, not that it reads well.
    fn stable_fingerprint(r: &Record) -> String {
        format!(
            "title={:?} username={:?} password={:?} url={:?} totp={:?} uris={:?} \
             notes={:?} archived={} created={} type={:?} login={:?} note={:?} card={:?} \
             identity={:?} ssh={:?} wifi={:?} db={:?} api={:?} passkey={:?} fields={:?} \
             questions={:?} history={:?} linked={:?} folder={:?} attach={:?} trashed={:?}",
            r.title,
            r.username,
            r.password,
            r.url,
            r.totp_secret,
            r.uris,
            r.notes,
            r.archived,
            r.created_at,
            r.record_type,
            r.login,
            r.secure_note,
            r.card,
            r.identity,
            r.ssh_key,
            r.wifi,
            r.database,
            r.api_credential,
            r.passkey,
            r.custom_fields,
            r.security_questions,
            r.password_history,
            r.linked_records,
            r.folder_uuid,
            r.attachments,
            r.trashed_at,
        )
    }

    /// A passkey-shaped payload. `validate_record_payload` only checks that a
    /// credential is *present* on a login/passkey record, so the bytes here
    /// need to be plausible, not valid COSE — the ceremony tests own that.
    fn sample_passkey() -> PasskeyData {
        PasskeyData {
            credential_id: "Y3JlZGVudGlhbC1pZA".to_string(),
            rp_id: "github.com".to_string(),
            rp_name: Some("GitHub".to_string()),
            user_id: Some("dXNlci1oYW5kbGU".to_string()),
            user_name: Some("ada@example.com".to_string()),
            user_display_name: Some("Ada".to_string()),
            private_key: "cHJpdmF0ZS1rZXktaGVyZQ".to_string(),
            public_key_cose: "oQFB".to_string(),
            sign_count: 7,
            discoverable: true,
            transports: vec!["internal".to_string()],
        }
    }

    /// The exact record shape the detail screen used to destroy: a login
    /// carrying a passkey, custom fields, a security question, password
    /// history, a second password and non-empty tags.
    fn enrich_login(uuid: String) -> Record {
        let mut rec = get_record(uuid).expect("get login");
        rec.passkey = Some(sample_passkey());
        rec.custom_fields = vec![CustomField {
            name: "recovery code".to_string(),
            value: "RC-1234-5678".to_string(),
            field_type: "secret".to_string(),
            section: Some("Recovery".to_string()),
            sort_order: 0,
            source_type: None,
            raw_value_json: None,
        }];
        rec.security_questions = vec![SecurityQuestion {
            question: "First pet's name?".to_string(),
            answer: "Rex".to_string(),
        }];
        rec.password_history = vec![PasswordHistoryEntry {
            password: "older-password".to_string(),
            changed_at: 1_700_000_000,
        }];
        rec.notes = Some("store the recovery code offline".to_string());
        rec.url = Some("https://github.com".to_string());
        if let Some(login) = rec.login.as_mut() {
            login.second_password = Some("second-secret".to_string());
            login.password_changed_at = Some(1_700_000_100);
        }
        rec
    }

    fn add_plain_login() -> String {
        add_record(NewRecord {
            title: "GitHub".to_string(),
            username: "ada@example.com".to_string(),
            password: "hunter2".to_string(),
            url: Some("https://github.com".to_string()),
            tags: vec!["work".to_string()],
            ..Default::default()
        })
        .expect("add_record")
    }

    #[test]
    fn test_starring_keeps_the_passkey_and_every_other_payload() {
        let (_tmp, _path, _guard) = fresh_vault(b"pw1234567890");
        let uuid = add_plain_login();
        update_record(enrich_login(uuid.clone())).expect("attach payload");

        let before = get_record(uuid.clone()).expect("get before star");
        assert!(
            before.passkey.is_some(),
            "precondition: the login has a passkey"
        );
        let before_fp = stable_fingerprint(&before);

        // The write the detail screen makes.
        update_record_tags(
            uuid.clone(),
            vec!["work".to_string(), FAVORITE_TAG.to_string()],
        )
        .expect("star");

        let after = get_record(uuid.clone()).expect("get after star");
        assert_eq!(
            stable_fingerprint(&after),
            before_fp,
            "a star must not change a single field other than tags/favorite/updated_at"
        );
        assert_eq!(
            after.passkey.as_ref().map(|p| p.private_key.clone()),
            Some("cHJpdmF0ZS1rZXktaGVyZQ".to_string()),
            "the WebAuthn private key survives the star"
        );
        assert_eq!(
            after.login.as_ref().and_then(|l| l.second_password.clone()),
            Some("second-secret".to_string())
        );
        assert!(after.tags.contains(&"work".to_string()));
        assert!(after.tags.contains(&FAVORITE_TAG.to_string()));
        assert!(after.favorite, "the flag is derived from the reserved tag");
    }

    #[test]
    fn test_unstarring_only_removes_the_reserved_tag() {
        let (_tmp, _path, _guard) = fresh_vault(b"pw1234567890");
        let uuid = add_plain_login();
        update_record(enrich_login(uuid.clone())).expect("attach payload");
        update_record_tags(
            uuid.clone(),
            vec!["work".to_string(), FAVORITE_TAG.to_string()],
        )
        .expect("star");

        let starred = get_record(uuid.clone()).expect("get starred");
        update_record_tags(uuid.clone(), vec!["work".to_string()]).expect("unstar");

        let unstarred = get_record(uuid.clone()).expect("get unstarred");
        assert_eq!(
            stable_fingerprint(&unstarred),
            stable_fingerprint(&starred),
            "unstarring changes the tags and nothing else"
        );
        assert_eq!(unstarred.tags, vec!["work".to_string()]);
        assert!(
            !unstarred.favorite,
            "the derived flag clears with the tag, so autofill's \
             favourite tie-break cannot keep offering an unstarred record"
        );
    }

    #[test]
    fn test_starring_a_wifi_record_keeps_ssid_and_password() {
        let (_tmp, _path, _guard) = fresh_vault(b"pw1234567890");

        let uuid = add_record(NewRecord {
            title: "Home Wi-Fi".to_string(),
            username: String::new(),
            password: String::new(),
            record_type: RecordType::Wifi,
            wifi: Some(WifiData {
                ssid: "CasaWiFi".to_string(),
                security: "wpa3".to_string(),
                password: Some("router-secret".to_string()),
                hidden: true,
                ..Default::default()
            }),
            ..Default::default()
        })
        .expect("add wifi");

        let before = get_record(uuid.clone()).expect("get wifi");
        let before_fp = stable_fingerprint(&before);

        update_record_tags(uuid.clone(), vec![FAVORITE_TAG.to_string()]).expect("star");

        let after = get_record(uuid.clone()).expect("get after star");
        assert_eq!(
            stable_fingerprint(&after),
            before_fp,
            "the Wi-Fi payload is untouched by a star"
        );
        let wifi = after.wifi.expect("wifi payload still present");
        assert_eq!(wifi.ssid, "CasaWiFi");
        assert_eq!(wifi.password.as_deref(), Some("router-secret"));
        assert!(wifi.hidden);
    }

    #[test]
    fn test_tag_write_survives_a_lock_and_unlock() {
        let (_tmp, path, _guard) = fresh_vault(b"pw1234567890");
        let uuid = add_plain_login();
        update_record(enrich_login(uuid.clone())).expect("attach payload");
        let before = stable_fingerprint(&get_record(uuid.clone()).expect("get"));

        update_record_tags(
            uuid.clone(),
            vec!["work".to_string(), FAVORITE_TAG.to_string()],
        )
        .expect("star");

        // Unlock re-runs the manifest verification, so this fails loudly if
        // the narrow write forgot to keep the manifest in step with the row.
        lock_vault().expect("lock");
        unlock_vault(path, b"pw1234567890".to_vec()).expect("re-unlock");

        let after = get_record(uuid.clone()).expect("get after re-unlock");
        assert_eq!(stable_fingerprint(&after), before);
        assert!(after.favorite);
        assert!(after.tags.contains(&FAVORITE_TAG.to_string()));
    }

    #[test]
    fn test_the_list_projects_the_derived_favourite_flag() {
        let (_tmp, _path, _guard) = fresh_vault(b"pw1234567890");
        let uuid = add_plain_login();

        let flag = || {
            list_records()
                .expect("list")
                .into_iter()
                .find(|r| r.uuid == uuid)
                .expect("record in list")
                .favorite
        };
        assert!(!flag(), "an untagged record is not a favourite");

        update_record_tags(uuid.clone(), vec![FAVORITE_TAG.to_string()]).expect("star");
        assert!(flag(), "the star reaches the list projection");

        update_record_tags(uuid.clone(), vec![]).expect("unstar");
        assert!(!flag(), "and clears again");
    }

    #[test]
    fn test_update_record_tags_on_a_missing_record_is_not_found() {
        let (_tmp, _path, _guard) = fresh_vault(b"pw1234567890");
        let err = update_record_tags("does-not-exist".to_string(), vec![])
            .expect_err("a missing record cannot be tagged");
        assert!(
            matches!(err, NexxError::RecordNotFound),
            "expected RecordNotFound, got {err:?}"
        );
    }

    #[test]
    fn test_tag_write_leaves_the_manifest_verifiable_for_a_full_rewrite() {
        let (_tmp, _path, _guard) = fresh_vault(b"pw1234567890");
        let uuid = add_plain_login();

        // Star, then make a *full* edit through `update_record`. If the
        // narrow write had written the row without the manifest (or vice
        // versa) the second write would compound the drift.
        update_record_tags(uuid.clone(), vec![FAVORITE_TAG.to_string()]).expect("star");
        let mut rec = get_record(uuid.clone()).expect("get");
        rec.notes = Some("edited after the star".to_string());
        update_record(rec).expect("full edit after a star");

        let after = get_record(uuid.clone()).expect("get");
        assert_eq!(after.notes.as_deref(), Some("edited after the star"));
        assert!(after.favorite, "the star survives a subsequent full edit");
        assert!(after.tags.contains(&FAVORITE_TAG.to_string()));
    }
}
