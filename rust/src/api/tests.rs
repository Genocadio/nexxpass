//! Tests for the bridge API.

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;

use super::{
    convert::*, export::*, import_merge::*, internal::*, organization::*, sync::*, vault::*,
};
use crate::errors::NexxError;
use crate::vault::crypto::decrypt_with_dek;
use crate::vault::records as stored;
use crate::vault::records::RecordPlaintext;

#[test]
fn account_recovery_v3_round_trip_and_wrong_password() {
    let payload = br#"{"accountId":"test","secret":"sensitive"}"#.to_vec();
    let encrypted =
        encrypt_account_recovery_v3(payload.clone(), "correct-password".to_string(), 8192, 1, 1)
            .unwrap();

    assert_eq!(&encrypted[..8], ACCOUNT_RECOVERY_MAGIC);
    assert_eq!(encrypted[8], ACCOUNT_RECOVERY_VERSION);
    assert_eq!(
        decrypt_account_recovery_v3(
            encrypted.clone(),
            "correct-password".to_string(),
            8192,
            1,
            1,
        )
        .unwrap(),
        payload
    );
    assert!(matches!(
        decrypt_account_recovery_v3(encrypted, "wrong-password".to_string(), 8192, 1, 1,),
        Err(NexxError::InvalidMasterPassword)
    ));
}

#[test]
fn test_core_version() {
    assert_eq!(core_version(), "NexxPass Rust Core 0.1.0");
}

#[test]
fn sync_record_blob_uses_npssv1_envelope_and_binds_versions() {
    let account_id = [0x31; 32];
    let item_id = uuid::Uuid::parse_str("c6ea9a34-770d-4c62-9c33-9ffb5041f0a3").unwrap();
    let key = [0x72; 32];
    let json = br#"{"password":"secret"}"#;
    let blob = encrypt_sync_blob_payload(&account_id, &item_id, 9, 1, &key, json).unwrap();
    let envelope = URL_SAFE_NO_PAD.decode(blob).unwrap();
    assert!(envelope.len() >= 552);
    assert!(!envelope.windows(json.len()).any(|window| window == json));

    let nonce: [u8; 24] = envelope[..24].try_into().unwrap();
    let aad = [
        b"NexxPass/SyncBlob/v1".as_slice(),
        account_id.as_slice(),
        item_id.as_bytes(),
        &9u32.to_be_bytes(),
        &1u32.to_be_bytes(),
    ]
    .concat();
    let plaintext = decrypt_with_dek(&key, &nonce, &envelope[24..], &aad).unwrap();
    let json_len = u32::from_le_bytes(plaintext[..4].try_into().unwrap()) as usize;
    assert_eq!(&plaintext[4..4 + json_len], json);
    assert!(plaintext[4 + json_len..].iter().all(|byte| *byte == 0));

    let mut wrong_aad = aad;
    let last = wrong_aad.len() - 1;
    wrong_aad[last] = 2;
    assert!(decrypt_with_dek(&key, &nonce, &envelope[24..], &wrong_aad).is_err());
}

#[test]
fn test_import_records_validate_after_login_build() {
    use crate::vault::importers;

    // Realistic 1PUX export.data JSON covering every category the parser handles.
    let json = r#"{
        "accounts": [{
            "vaults": [{
                "items": [
                    {
                        "categoryUuid": "001",
                        "overview": {"title": "GitHub", "url": "https://github.com"},
                        "details": {
                            "loginFields": [
                                {"designation": "username", "value": {"string": "octocat"}},
                                {"designation": "password", "value": {"concealed": "hunter2"}}
                            ]
                        }
                    },
                    {
                        "categoryUuid": "003",
                        "overview": {"title": "WiFi Note"},
                        "details": {"notesPlain": "home network note"}
                    },
                    {
                        "categoryUuid": "002",
                        "overview": {"title": "Corporate Visa"},
                        "details": {"sections": [{"fields": [
                            {"id": "ccnum", "value": {"string": "4111111111111111"}},
                            {"id": "cardholder", "value": {"string": "Octo Cat"}}
                        ]}]}
                    },
                    {
                        "categoryUuid": "004",
                        "overview": {"title": "My Identity"},
                        "details": {"sections": [{"fields": [
                            {"id": "firstname", "value": {"string": "Octo"}},
                            {"id": "lastname", "value": {"string": "Cat"}}
                        ]}]}
                    },
                    {
                        "categoryUuid": "102",
                        "overview": {"title": "Prod DB"},
                        "details": {"sections": [{"fields": [
                            {"id": "host", "value": {"string": "db.example.com"}},
                            {"id": "password", "value": {"concealed": "pw"}}
                        ]}]}
                    },
                    {
                        "categoryUuid": "109",
                        "overview": {"title": "Home WiFi"},
                        "details": {"sections": [{"fields": [
                            {"id": "ssid", "value": {"string": "MyNetwork"}},
                            {"id": "password", "value": {"concealed": "wifipw"}}
                        ]}]}
                    }
                ]
            }]
        }]
    }"#;

    let (records, _) =
        importers::parse_import_payload(json.as_bytes(), importers::ImportFormat::AutoDetect)
            .expect("parse failed");
    assert!(!records.is_empty(), "parser produced no records");

    for rec in &records {
        let pt = RecordPlaintext {
            schema_version: stored::RECORD_SCHEMA_VERSION,
            uuid: uuid::Uuid::new_v4().to_string(),
            title: rec.title.clone(),
            notes: rec.notes.clone(),
            url: rec.url.clone(),
            tags: rec.tags.clone(),
            favorite: rec.favorite,
            archived: rec.archived,
            created_at: rec.created_at.unwrap_or(0),
            updated_at: rec.updated_at.unwrap_or(0),
            record_type: rec.record_type,
            login: build_import_login(rec),
            uris: rec.uris.clone(),
            secure_note: rec.secure_note.clone(),
            card: rec.card.clone(),
            identity: rec.identity.clone(),
            ssh_key: rec.ssh_key.clone(),
            wifi: rec.wifi.clone(),
            database: rec.database.clone(),
            api_credential: rec.api_credential.clone(),
            environment: rec.environment.clone(),
            passkey: rec.passkey.clone(),
            custom_fields: rec.custom_fields.clone(),
            security_questions: rec.security_questions.clone(),
            password_history: rec.password_history.clone(),
            linked_records: rec.linked_records.clone(),
            folder_uuid: None,
            attachments: Vec::new(),
            trashed_at: None,
        };
        validate_record_payload(&pt).unwrap_or_else(|e| {
            panic!(
                "record {:?} ({:?}) failed validation: {e}",
                pt.title, pt.record_type
            )
        });
    }
}

#[test]
fn test_build_import_login_populates_from_top_level_fields() {
    use crate::vault::importers::ImportedRecord;

    // Simulates what every parser produces: top-level username/password,
    // login field left as None via ..Default::default().
    let rec = ImportedRecord {
        title: "Example".into(),
        username: "user".into(),
        password: "pass".into(),
        totp_secret: Some("JBSWY3DPEHPK3PXP".into()),
        record_type: stored::RecordType::Login,
        uris: vec![stored::RecordUri {
            uri: "https://example.com".into(),
            match_mode: stored::UriMatchMode::Domain,
            pattern: String::new(),
        }],
        ..Default::default()
    };
    assert!(rec.login.is_none(), "parser should leave login as None");

    let login = build_import_login(&rec).expect("Login type must produce LoginData");
    assert_eq!(login.username, "user");
    assert_eq!(login.password, "pass");
    assert_eq!(login.totp.as_deref(), Some("JBSWY3DPEHPK3PXP"));
    assert_eq!(login.uris.len(), 1);

    // Non-login types must not get a login payload.
    let note = ImportedRecord {
        record_type: stored::RecordType::SecureNote,
        ..Default::default()
    };
    assert!(build_import_login(&note).is_none());
}

#[test]
fn test_date_helpers_anchor_and_month_end() {
    assert_eq!(days_from_civil(1970, 1, 1), 0);
    assert_eq!(civil_from_days(0), (1970, 1, 1));
    assert_eq!(
        civil_from_days(days_from_civil(2031, 12, 31)),
        (2031, 12, 31)
    );

    assert_eq!(parse_iso_date("2030-01-14"), Some((2030, 1, 14)));
    assert_eq!(parse_iso_date("2030-01"), None);
    assert_eq!(parse_iso_date("2030-13-01"), None);
    assert_eq!(parse_iso_date("not-a-date"), None);
    assert_eq!(parse_iso_date(""), None);

    // An 02/2028 card is valid through the 29th (leap February), and a
    // December card through the 31st — the reminder counts whole months.
    assert_eq!(expiry_month_end_days(2028, 2), days_from_civil(2028, 2, 29));
    assert_eq!(
        expiry_month_end_days(2027, 12),
        days_from_civil(2027, 12, 31)
    );
    assert_eq!(iso_date(2030, 1, 4), "2030-01-04");
}

fn mk_record(uuid: &str, title: &str, updated_at: i64) -> RecordPlaintext {
    RecordPlaintext {
        schema_version: stored::RECORD_SCHEMA_VERSION,
        uuid: uuid.to_string(),
        title: title.to_string(),
        notes: None,
        url: None,
        tags: Vec::new(),
        favorite: false,
        archived: false,
        created_at: 100,
        updated_at,
        record_type: stored::RecordType::Login,
        login: None,
        uris: Vec::new(),
        secure_note: None,
        card: None,
        identity: None,
        ssh_key: None,
        wifi: None,
        database: None,
        api_credential: None,
        environment: None,
        passkey: None,
        custom_fields: Vec::new(),
        security_questions: Vec::new(),
        password_history: Vec::new(),
        linked_records: Vec::new(),
        folder_uuid: None,
        attachments: Vec::new(),
        trashed_at: None,
    }
}

fn mk_login(username: &str, password: &str) -> stored::LoginData {
    stored::LoginData {
        username: username.to_string(),
        password: password.to_string(),
        totp: None,
        uris: Vec::new(),
        second_password: None,
        password_changed_at: None,
    }
}

#[test]
fn test_merge_plaintext_newer_wins_but_empty_never_erases() {
    let mut existing = mk_record("uuid-existing", "Old title", 200);
    existing.notes = Some("keep me".to_string());
    existing.tags = vec!["keep".to_string()];
    existing.login = Some(mk_login("alice", "old-pass"));

    let mut incoming = mk_record("uuid-incoming", "New title", 300);
    incoming.notes = None; // absent in the export
    incoming.tags = vec!["add".to_string()];
    incoming.login = Some(mk_login("alice", "new-pass"));

    let merged = merge_plaintext(&existing, &incoming).expect("merge");
    assert_eq!(merged.title, "New title", "newer title wins");
    assert_eq!(
        merged.notes.as_deref(),
        Some("keep me"),
        "an absent field must not blank a populated one"
    );
    assert_eq!(
        merged.login.as_ref().map(|l| l.password.clone()).as_deref(),
        Some("new-pass"),
        "newer password wins"
    );
    assert!(merged.tags.contains(&"keep".to_string()));
    assert!(merged.tags.contains(&"add".to_string()), "tags union");
    assert_eq!(merged.uuid, "uuid-existing", "uuid is pinned to the target");
    assert_eq!(merged.created_at, 100, "created_at is pinned to the target");
    assert_eq!(merged.updated_at, 300, "updated_at moves to the newest");
}

#[test]
fn test_merge_plaintext_older_wins_when_incoming_is_stale() {
    let mut existing = mk_record("uuid-existing", "Existing", 500);
    existing.folder_uuid = Some("folder-b".to_string());
    existing.archived = true;
    existing.trashed_at = Some(700);

    let mut incoming = mk_record("uuid-incoming", "Incoming", 100);
    incoming.favorite = true;
    incoming.archived = false;
    incoming.created_at = 1;

    let merged = merge_plaintext(&existing, &incoming).expect("merge");
    assert_eq!(merged.title, "Existing", "stale export cannot rename");
    assert_eq!(merged.folder_uuid.as_deref(), Some("folder-b"));
    assert_eq!(merged.created_at, 100, "created_at is pinned to the target");
    assert_eq!(merged.updated_at, 500, "a stale import cannot lower it");
    assert!(merged.archived, "merging must not un-shelve a record");
    assert!(merged.favorite, "favourites union, never drop");
    assert_eq!(merged.trashed_at, Some(700), "trash state is pinned");
    assert_eq!(merged.record_type, stored::RecordType::Login);
}

#[test]
fn test_import_dedupe_key_is_normalized_and_type_scoped() {
    let login = import_dedupe_key(
        stored::RecordType::Login,
        "  GitHub ",
        " Alice ",
        Some("https://github.com/"),
    );
    let same = import_dedupe_key(
        stored::RecordType::Login,
        "github",
        "alice",
        Some("HTTPS://GitHub.com"),
    );
    assert_eq!(
        login, same,
        "case, padding and trailing slash are irrelevant"
    );

    let card = import_dedupe_key(stored::RecordType::Card, "GitHub", "Alice", None);
    assert_ne!(login, card, "a Card must never match a Login");

    let other_user = import_dedupe_key(
        stored::RecordType::Login,
        "GitHub",
        "bob",
        Some("https://github.com/"),
    );
    assert_ne!(
        login, other_user,
        "a different username is a different record"
    );
}

#[test]
fn test_canonical_username_falls_back_to_identity_and_card() {
    assert_eq!(
        canonical_username(" alice ", Some(&stored::IdentityData::default()), None),
        "alice",
        "the login username wins when present"
    );

    let mut id = stored::IdentityData::default();
    id.email = "alice@example.com".to_string();
    id.full_name = "Alice Example".to_string();
    assert_eq!(canonical_username("", Some(&id), None), "alice@example.com");

    let mut id2 = stored::IdentityData::default();
    id2.full_name = "Alice Example".to_string();
    assert_eq!(canonical_username("", Some(&id2), None), "Alice Example");

    let mut card = stored::CardData::default();
    card.cardholder_name = "Alice Example".to_string();
    assert_eq!(canonical_username("", None, Some(&card)), "Alice Example");

    assert_eq!(canonical_username("", None, None), "");
}
