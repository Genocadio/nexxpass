//! 1Password JSON and `.1pux` import tests.

use super::*;
use std::io::Write;

#[test]
fn test_parse_1password_json() {
    let op_json = r#"{
        "accounts": [
            {
                "vaults": [
                    {
                        "items": [
                            {
                                "category": "LOGIN",
                                "overview": {
                                    "title": "Stripe Dashboard",
                                    "url": "https://dashboard.stripe.com/login",
                                    "notes": "Stripe production"
                                },
                                "details": {
                                    "fields": [
                                        { "designation": "username", "value": "admin@stripe.com" },
                                        { "designation": "password", "value": "p@ssword123!" },
                                        { "id": "totp", "value": "otpauth://totp/Stripe:admin@stripe.com?secret=HXDMVJECJJWSRB3HWIZR4IFUGFTMXBOZ" }
                                    ]
                                }
                            },
                            {
                                "category": "CREDIT_CARD",
                                "overview": { "title": "Corporate Amex" },
                                "details": {
                                    "fields": [
                                        { "id": "cardholder", "value": "Jane Developer" },
                                        { "id": "ccnum", "value": "378282246310005" },
                                        { "id": "expiry", "value": "202711" },
                                        { "id": "cvv", "value": "1234" },
                                        { "id": "type", "value": "Amex" }
                                    ]
                                }
                            }
                        ]
                    }
                ]
            }
        ]
    }"#;

    let records = parse_1password_json(op_json.as_bytes()).expect("1Password JSON parse failed");
    assert_eq!(records.len(), 2);

    assert_eq!(records[0].title, "Stripe Dashboard");
    assert_eq!(records[0].username, "admin@stripe.com");
    assert_eq!(records[0].password, "p@ssword123!");
    assert_eq!(
        records[0].url.as_deref(),
        Some("https://dashboard.stripe.com/login")
    );
    assert_eq!(
        records[0].totp_secret.as_deref(),
        Some("otpauth://totp/Stripe:admin@stripe.com?secret=HXDMVJECJJWSRB3HWIZR4IFUGFTMXBOZ")
    );

    assert_eq!(records[1].title, "Corporate Amex");
    assert_eq!(records[1].record_type, RecordType::Card);
    let card = records[1].card.as_ref().unwrap();
    assert_eq!(card.cardholder_name, "Jane Developer");
    assert_eq!(card.number, "378282246310005");
    assert_eq!(card.exp_year, Some(2027));
    assert_eq!(card.exp_month, Some(11));
    assert_eq!(card.code, "1234");
    assert_eq!(card.brand.as_deref(), Some("Amex"));
}

#[test]
fn test_parse_1password_typed_credentials() {
    let json = br#"{
        "items": [
            {
                "category": "SECURE_NOTE",
                "overview": {"title": "Recovery codes"},
                "details": {"notesPlain": "one\ntwo"}
            },
            {
                "category": "API_KEY",
                "overview": {"title": "Deploy API"},
                "details": {"fields": [
                    {"id": "base_url", "value": "https://api.example.test"},
                    {"id": "key", "value": "secret-key", "type": "concealed"}
                ]}
            },
            {
                "category": "SSH_KEY",
                "overview": {"title": "Production SSH"},
                "details": {"fields": [
                    {"id": "private_key", "value": "PRIVATE KEY"},
                    {"id": "passphrase", "value": "pass"}
                ]}
            },
            {
                "category": "DATABASE",
                "overview": {"title": "Production DB"},
                "details": {"fields": [
                    {"id": "engine", "value": "postgresql"},
                    {"id": "host", "value": "db.example.test"},
                    {"id": "port", "value": "5432"},
                    {"id": "username", "value": "app"}
                ]}
            },
            {
                "category": "WIFI",
                "overview": {"title": "Office Wi-Fi"},
                "details": {"fields": [
                    {"id": "ssid", "value": "Office"},
                    {"id": "password", "value": "wifi-pass"},
                    {"id": "security", "value": "WPA2"}
                ]}
            }
        ]
    }"#;

    let records = parse_1password_json(json).expect("typed 1Password JSON parse failed");
    assert_eq!(records.len(), 5);
    assert_eq!(records[0].record_type, RecordType::SecureNote);
    assert_eq!(
        records[0]
            .secure_note
            .as_ref()
            .map(|note| note.body.as_str()),
        Some("one\ntwo")
    );
    assert_eq!(records[1].record_type, RecordType::ApiCredential);
    assert_eq!(
        records[1]
            .api_credential
            .as_ref()
            .and_then(|api| api.base_url.as_deref()),
        Some("https://api.example.test")
    );
    assert_eq!(records[2].record_type, RecordType::SshKey);
    assert_eq!(records[3].record_type, RecordType::Database);
    assert_eq!(records[4].record_type, RecordType::Wifi);
    assert_eq!(
        records[4].wifi.as_ref().map(|wifi| wifi.ssid.as_str()),
        Some("Office")
    );
}

#[test]
fn test_parse_1password_1pux_zip() {
    let op_json = r#"{
        "accounts": [{
            "vaults": [{
                "items": [{
                    "category": "LOGIN",
                    "overview": { "title": "Amazon", "url": "https://amazon.com" },
                    "details": {
                        "loginFields": [
                            { "designation": "username", "value": "buyer@amazon.com" },
                            { "designation": "password", "value": "prime123" }
                        ]
                    }
                }]
            }]
        }]
    }"#;

    // Create a structurally accurate minimal 1PUX archive.
    let mut zip_buf = Vec::new();
    {
        let mut zip = zip::ZipWriter::new(std::io::Cursor::new(&mut zip_buf));
        let options = zip::write::SimpleFileOptions::default()
            .compression_method(zip::CompressionMethod::Deflated);
        zip.start_file("export.data", options).unwrap();
        zip.write_all(op_json.as_bytes()).unwrap();
        zip.finish().unwrap();
    }

    // Auto-detect format
    let detected = detect_format(&zip_buf);
    assert_eq!(detected, Ok(ImportFormat::OnePassword1Pux));

    let records = parse_1password_1pux(&zip_buf).expect("1PUX zip parse failed");
    assert_eq!(records.len(), 1);
    assert_eq!(records[0].title, "Amazon");
    assert_eq!(records[0].username, "buyer@amazon.com");
    assert_eq!(records[0].password, "prime123");
    assert_eq!(records[0].url.as_deref(), Some("https://amazon.com"));
}

#[test]
fn test_parse_realistic_1password_category_and_typed_fields() {
    let json = br#"{
        "accounts": [{
            "vaults": [{
                "items": [{
                    "categoryUuid": "002",
                    "favIndex": 1,
                    "overview": {
                        "title": "Corporate Visa",
                        "urls": [{"url": "https://payments.example.test", "label": "Portal"}],
                        "tags": ["work", "finance"]
                    },
                    "details": {
                        "sections": [{
                            "fields": [
                                {"id": "cardholder", "value": {"string": "Ada Lovelace"}},
                                {"id": "ccnum", "value": {"creditCardNumber": "4111111111111111"}},
                                {"id": "cvv", "value": {"concealed": "123"}},
                                {"id": "expiry", "value": {"monthYear": 202812}}
                            ]
                        }]
                    }
                }]
            }]
        }]
    }"#;

    let records = parse_1password_json(json).expect("realistic 1Password parse failed");
    assert_eq!(records.len(), 1);
    assert_eq!(records[0].record_type, RecordType::Card);
    assert!(records[0].favorite);
    assert_eq!(records[0].tags, vec!["work", "finance"]);
    assert_eq!(records[0].uris[0].uri, "https://payments.example.test");
    let card = records[0].card.as_ref().unwrap();
    assert_eq!(card.cardholder_name, "Ada Lovelace");
    assert_eq!(card.number, "4111111111111111");
    assert_eq!(card.code, "123");
    assert_eq!(card.exp_month, Some(12));
    assert_eq!(card.exp_year, Some(2028));
}

// ── Import fidelity: typed payloads must not leak back as raw JSON ──────

/// Collects every custom-field value as text, so a test can assert none
/// of them is a stringified JSON object.
#[test]
fn test_1pux_card_does_not_duplicate_itself_as_raw_json() {
    // The exact shape a real 1PUX export writes: typed value objects,
    // field ids that are not human names, and titled sections.
    let json = br#"{
        "accounts": [{
            "vaults": [{
                "name": "Private",
                "items": [{
                    "categoryUuid": "002",
                    "overview": {"title": "Corporate Visa"},
                    "details": {
                        "notesPlain": "shared team card",
                        "sections": [
                            {
                                "id": "1",
                                "title": "card details",
                                "fields": [
                                    {"id": "cardholder", "t": "cardholder", "v": {"string": "Ada Lovelace"}, "k": "string"},
                                    {"id": "ccnum", "t": "number", "v": {"creditCardNumber": "4111111111111111"}, "k": "creditCardNumber"},
                                    {"id": "exp", "t": "expiry", "v": {"monthYear": 202812}, "k": "monthYear"},
                                    {"id": "cvv", "t": "CVV", "v": {"concealed": "123"}, "k": "concealed"},
                                    {"id": "type", "t": "type", "v": {"creditCardType": "visa"}, "k": "creditCardType"}
                                ]
                            },
                            {
                                "id": "2",
                                "title": "billing",
                                "fields": [
                                    {"id": "address", "t": "billing address", "v": {"string": "1 Infinite Loop"}, "k": "string"},
                                    {"id": "weird", "t": "weird", "v": {"blob": {"a": 1}}, "k": "string"}
                                ]
                            }
                        ]
                    }
                }]
            }]
        }]
    }"#;

    let records = parse_1password_json(json).expect("1PUX card parse failed");
    assert_eq!(records.len(), 1);
    let card = records[0].card.as_ref().expect("card payload");
    assert_eq!(card.cardholder_name, "Ada Lovelace");
    assert_eq!(card.number, "4111111111111111");
    assert_eq!(card.exp_month, Some(12));
    assert_eq!(card.exp_year, Some(2028));
    assert_eq!(card.code, "123");
    assert_eq!(card.brand.as_deref(), Some("visa"));
    assert_eq!(records[0].notes.as_deref(), Some("shared team card"));
    assert_eq!(records[0].folder_name.as_deref(), Some("Private"));

    // The card's own fields must not reappear as custom fields…
    let names: Vec<String> = records[0]
        .custom_fields
        .iter()
        .map(|f| norm(&f.name))
        .collect();
    for consumed in ["cardholder", "number", "cvv", "expiry", "type"] {
        assert!(
            !names.contains(&norm(consumed)),
            "card field {consumed:?} leaked into custom fields: {names:?}"
        );
    }

    // …and the one field that is *not* card data survives, named by its
    // human title and filed under its section.
    assert_eq!(records[0].custom_fields.len(), 2);
    let address = records[0]
        .custom_fields
        .iter()
        .find(|f| f.name == "billing address")
        .expect("billing address custom field");
    assert_eq!(address.section.as_deref(), Some("billing"));
    assert!(matches!(address.value, CustomFieldValue::Text(ref v) if v == "1 Infinite Loop"));

    // An object the importer cannot read is kept as raw JSON metadata —
    // never stringified into the field a user would read or copy.
    let weird = records[0]
        .custom_fields
        .iter()
        .find(|f| f.name == "weird")
        .expect("unrecognised object field");
    assert!(weird
        .raw_value_json
        .as_deref()
        .is_some_and(|r| r.contains("blob")));

    // Nothing anywhere in this record may read as a JSON blob.
    for value in custom_field_values(&records) {
        assert!(
            !value.trim_start().starts_with('{') && !value.trim_start().starts_with('['),
            "custom field value is raw JSON: {value:?}"
        );
    }
}

#[test]
fn test_1pux_login_keeps_totp_history_and_section_fields() {
    let json = br#"{
        "items": [{
            "category": "LOGIN",
            "overview": {"title": "GitHub", "url": "https://github.com"},
            "details": {
                "loginFields": [
                    {"id": "username", "designation": "username", "type": "T", "value": {"string": "ada@example.com"}},
                    {"id": "password", "designation": "password", "type": "P", "value": {"concealed": "hunter2"}},
                    {"id": "totp", "designation": "otp", "type": "concealed", "value": {"totp": "JBSWY3DPEHPK3PXP"}}
                ],
                "sections": [{
                    "id": "s1",
                    "title": "work details",
                    "fields": [{"id": "team", "t": "team", "v": {"string": "platform"}, "k": "string"}]
                }],
                "passwordHistory": [
                    {"time": "2024-03-01T12:30:00Z", "password": "old-pw"},
                    {"time": "not-a-date", "password": "older-pw"}
                ]
            }
        }]
    }"#;

    let records = parse_1password_json(json).expect("1PUX login parse failed");
    let login = &records[0];
    assert_eq!(login.username, "ada@example.com");
    assert_eq!(login.password, "hunter2");
    assert_eq!(login.totp_secret.as_deref(), Some("JBSWY3DPEHPK3PXP"));

    // Previous passwords are imported, and an unparseable timestamp
    // becomes 0 rather than a wrong-but-plausible date.
    assert_eq!(login.password_history.len(), 2);
    assert_eq!(login.password_history[0].password, "old-pw");
    assert!(login.password_history[0].changed_at > 1_700_000_000);
    assert_eq!(login.password_history[1].password, "older-pw");
    assert_eq!(login.password_history[1].changed_at, 0);

    // Credentials are consumed; the section field survives with its title
    // and its section name.
    let field = login
        .custom_fields
        .iter()
        .find(|f| f.name == "team")
        .expect("team custom field");
    assert_eq!(field.section.as_deref(), Some("work details"));
    assert!(matches!(field.value, CustomFieldValue::Text(ref v) if v == "platform"));
    let names: Vec<String> = login.custom_fields.iter().map(|f| norm(&f.name)).collect();
    for consumed in ["username", "password", "totp"] {
        assert!(
            !names.contains(&norm(consumed)),
            "{consumed} leaked: {names:?}"
        );
    }
}

#[test]
fn test_1pux_unknown_category_keeps_its_fields() {
    let json = br#"{
        "items": [{
            "categoryUuid": "199",
            "overview": {"title": "Loyalty card"},
            "details": {
                "notesPlain": "points balance 1200",
                "sections": [{
                    "id": "1",
                    "title": "reward",
                    "fields": [{"id": "member", "t": "member number", "v": {"string": "NL-42"}, "k": "string"}]
                }]
            }
        }]
    }"#;

    let records = parse_1password_json(json).expect("unknown category parse failed");
    assert_eq!(records[0].record_type, RecordType::SecureNote);
    assert_eq!(records[0].notes.as_deref(), Some("points balance 1200"));
    assert_eq!(
        records[0].secure_note.as_ref().map(|n| n.body.as_str()),
        Some("points balance 1200")
    );
    assert!(
        records[0]
            .custom_fields
            .iter()
            .any(|f| f.name == "member number"
                && matches!(f.value, CustomFieldValue::Text(ref v) if v == "NL-42")),
        "unknown-category item lost its fields: {:?}",
        records[0].custom_fields
    );
}

#[test]
fn test_1pux_security_questions_are_paired_not_dumped() {
    let json = br#"{
        "items": [{
            "category": "LOGIN",
            "overview": {"title": "Bank"},
            "details": {
                "loginFields": [
                    {"id": "username", "designation": "username", "value": {"string": "ada"}},
                    {"id": "password", "designation": "password", "value": {"concealed": "pw"}}
                ],
                "sections": [{
                    "id": "1",
                    "title": "security",
                    "fields": [
                        {"id": "sec1", "t": "Question 1", "v": {"string": "First school?"}, "k": "string"},
                        {"id": "sec2", "t": "Answer 1", "v": {"concealed": "St Marys"}, "k": "concealed"}
                    ]
                }]
            }
        }]
    }"#;

    let records = parse_1password_json(json).expect("security question parse failed");
    assert_eq!(records[0].security_questions.len(), 1);
    assert_eq!(records[0].security_questions[0].question, "First school?");
    assert_eq!(records[0].security_questions[0].answer, "St Marys");
    let names: Vec<String> = records[0]
        .custom_fields
        .iter()
        .map(|f| norm(&f.name))
        .collect();
    assert!(!names.contains(&"question1".to_string()), "{names:?}");
    assert!(!names.contains(&"answer1".to_string()), "{names:?}");
}

#[test]
fn test_1pux_created_and_updated_timestamps_are_imported() {
    let json = br#"{
        "items": [{
            "category": "SECURE_NOTE",
            "createdAt": "2023-05-04T10:20:30Z",
            "updatedAt": "2024-06-05T11:22:33Z",
            "overview": {"title": "Note"},
            "details": {"notesPlain": "body"}
        }]
    }"#;

    let records = parse_1password_json(json).expect("timestamp parse failed");
    let created = records[0].created_at.expect("created_at");
    let updated = records[0].updated_at.expect("updated_at");
    assert!(
        created > 1_680_000_000 && created < 1_700_000_000,
        "{created}"
    );
    assert!(
        updated > 1_717_000_000 && updated < 1_720_000_000,
        "{updated}"
    );
}
