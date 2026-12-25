use super::*;

mod bitwarden;
mod onepassword;

#[test]
fn test_parse_nexxpass_json_preserves_uuid() {
    let nexx_json = r#"{
        "format": "nexxpass",
        "version": 1,
        "records": [
            {
                "schema_version": 2,
                "uuid": "test-uuid-12345",
                "title": "Sync Test",
                "notes": null,
                "url": "https://example.com",
                "tags": [],
                "favorite": false,
                "archived": false,
                "created_at": 1000,
                "updated_at": 2000,
                "record_type": "login",
                "login": {
                    "username": "user",
                    "password": "pass",
                    "totp": null,
                    "uris": []
                },
                "uris": [],
                "custom_fields": [],
                "security_questions": [],
                "password_history": [],
                "linked_records": [],
                "attachments": []
            }
        ]
    }"#;
    let records = parse_nexxpass_json(nexx_json.as_bytes()).expect("parse nexxpass");
    assert_eq!(records.len(), 1);
    assert_eq!(records[0].uuid.as_deref(), Some("test-uuid-12345"));
    assert_eq!(records[0].title, "Sync Test");
}

#[test]
fn test_parse_universal_csv() {
    let csv_data = "\
name,url,username,password,note,totp
Google Account,https://accounts.google.com,user@gmail.com,secret123,\"Personal Google account\",JBSWY3DPEHPK3PXP
Netflix,https://netflix.com,netflix_fan,stream99,,
";
    let records = parse_universal_csv(csv_data.as_bytes()).expect("CSV parse failed");
    assert_eq!(records.len(), 2);

    assert_eq!(records[0].title, "Google Account");
    assert_eq!(
        records[0].url.as_deref(),
        Some("https://accounts.google.com")
    );
    assert_eq!(records[0].username, "user@gmail.com");
    assert_eq!(records[0].password, "secret123");
    assert_eq!(records[0].notes.as_deref(), Some("Personal Google account"));
    assert_eq!(records[0].totp_secret.as_deref(), Some("JBSWY3DPEHPK3PXP"));

    assert_eq!(records[1].title, "Netflix");
    assert_eq!(records[1].url.as_deref(), Some("https://netflix.com"));
    assert_eq!(records[1].username, "netflix_fan");
    assert_eq!(records[1].password, "stream99");
}

#[test]
fn test_rejects_unrelated_csv() {
    let result = parse_universal_csv(b"first,last,department\nAda,Lovelace,Engineering\n");
    assert!(result
        .expect_err("unrelated CSV must be rejected")
        .contains("Unsupported CSV format"));
}

#[test]
fn test_rejects_empty_supported_csv() {
    let result = parse_universal_csv(b"name,url,username,password\n");
    assert!(result
        .expect_err("empty password CSV must be rejected")
        .contains("no importable"));
}

#[test]
fn test_detect_format_tells_cxf_from_1password_json() {
    // Both documents carry a top-level `accounts` array; only CXF has
    // the exporter header, and the CXF probe must run first.
    let cxf = br#"{
        "version": { "major": 1, "minor": 0 },
        "exporterRpId": "source.example.com",
        "exporterDisplayName": "Source Manager",
        "timestamp": 1705228800,
        "accounts": [{ "id": "abc", "username": "", "email": "", "items": [] }]
    }"#;
    assert_eq!(detect_format(cxf), Ok(ImportFormat::Cxf));

    let one_password = br#"{
        "accounts": [{ "vaults": [] }],
        "encrypted": false
    }"#;
    assert_eq!(
        detect_format(one_password),
        Ok(ImportFormat::OnePasswordJson)
    );

    // And the dispatch runs the CXF parser, not the 1Password one.
    let (records, detected) =
        parse_import_payload(cxf, ImportFormat::AutoDetect).expect("cxf parse");
    assert_eq!(detected, ImportFormat::Cxf);
    assert!(records.is_empty());
}

// ── CSV fidelity ────────────────────────────────────────────────────────

#[test]
fn test_csv_imports_bitwarden_columns() {
    // Bitwarden's own CSV export: `login_totp` (not `totp`), a folder
    // column, tags and a favourite flag — all three used to be dropped.
    let csv = "folder,favorite,type,name,notes,login_uri,login_username,login_password,login_totp,tags\r\n\
               Work,1,1,GitHub,work account,https://github.com,ada@example.com,hunter2,JBSWY3DPEHPK3PXP,\"work;dev\"\r\n";

    let records = parse_universal_csv(csv.as_bytes()).expect("bitwarden csv parse failed");
    assert_eq!(records.len(), 1);
    let rec = &records[0];
    assert_eq!(rec.title, "GitHub");
    assert_eq!(rec.totp_secret.as_deref(), Some("JBSWY3DPEHPK3PXP"));
    assert_eq!(rec.folder_name.as_deref(), Some("Work"));
    assert!(rec.favorite);
    assert_eq!(rec.tags, vec!["work", "dev"]);
}

#[test]
fn test_csv_imports_1password_columns() {
    // 1Password's CSV export: `OTPAuth` for 2FA, plus folder/tags.
    let csv = "Title,Url,Username,Password,OTPAuth,Notes,Folder,Tags,Favorite\n\
               Bank,https://bank.example,ada,secret,otpauth://totp/Bank:ada?secret=JBSWY3DPEHPK3PXP,n,Finance,finance,true\n";

    let records = parse_universal_csv(csv.as_bytes()).expect("1password csv parse failed");
    let rec = &records[0];
    assert!(rec.totp_secret.is_some(), "OTPAuth column dropped");
    assert_eq!(rec.folder_name.as_deref(), Some("Finance"));
    assert!(rec.favorite);
    assert_eq!(rec.tags, vec!["finance"]);
}

// ── Low-level import helpers ────────────────────────────────────────────

#[test]
fn test_parse_expiry_accepts_every_shape_exports_use() {
    assert_eq!(parse_expiry("202812"), (Some(12), Some(2028)));
    assert_eq!(parse_expiry("12/28"), (Some(12), Some(2028)));
    assert_eq!(parse_expiry("12/2028"), (Some(12), Some(2028)));
    assert_eq!(parse_expiry("2028-12"), (Some(12), Some(2028)));
    assert_eq!(parse_expiry(" 12 / 2028 "), (Some(12), Some(2028)));
    // Nonsense must not become a plausible-but-wrong date.
    assert_eq!(parse_expiry("13/2028"), (None, None));
    assert_eq!(parse_expiry("soon"), (None, None));
    assert_eq!(parse_expiry(""), (None, None));
}

#[test]
fn test_parse_rfc3339_unix_shapes() {
    // 2024-03-01T00:00:00Z is 1709251200.
    assert_eq!(
        parse_rfc3339_unix("2024-03-01T00:00:00Z"),
        Some(1_709_251_200)
    );
    assert_eq!(
        parse_rfc3339_unix("2024-03-01T00:00:00.000Z"),
        Some(1_709_251_200)
    );
    assert_eq!(
        parse_rfc3339_unix("2024-03-01T02:00:00+02:00"),
        Some(1_709_251_200)
    );
    assert_eq!(
        parse_rfc3339_unix("2024-02-29T23:00:00-01:00"),
        Some(1_709_251_200)
    );
    assert_eq!(parse_rfc3339_unix("not-a-date"), None);
    assert_eq!(parse_rfc3339_unix("2024-13-01T00:00:00Z"), None);
    assert_eq!(parse_rfc3339_unix("2024-03-01"), None);
    // Must never panic on short or multi-byte input.
    assert_eq!(parse_rfc3339_unix("2024-03-01T00:00:00"), None);
    assert_eq!(
        parse_rfc3339_unix("日本日本日本日本日本日本日本日本日本日本"),
        None
    );
}

/// Every custom-field value imported, for checks that no raw JSON leaked in.
pub(super) fn custom_field_values(records: &[ImportedRecord]) -> Vec<String> {
    records
        .iter()
        .flat_map(|r| r.custom_fields.iter())
        .map(|f| match &f.value {
            CustomFieldValue::Text(v)
            | CustomFieldValue::Secret(v)
            | CustomFieldValue::Url(v)
            | CustomFieldValue::Email(v)
            | CustomFieldValue::Date(v)
            | CustomFieldValue::Phone(v)
            | CustomFieldValue::Number(v) => v.clone(),
            CustomFieldValue::Boolean(v) => v.to_string(),
        })
        .collect()
}
