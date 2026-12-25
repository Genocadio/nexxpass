//! 1Password categories that become notes, logins and credential records.

use super::super::*;
use super::Item;

pub(super) fn secure_note(item: Item<'_>, out: &mut Vec<ImportedRecord>) {
    let Item {
        title,
        notes,
        fields,
        consumed,
        security_questions,
        ..
    } = item;
    let body = notes.clone().unwrap_or_default();
    out.push(ImportedRecord {
        title,
        notes: notes.clone(),
        record_type: RecordType::SecureNote,
        secure_note: Some(SecureNoteData {
            body,
            format: SecureNoteFormat::PlainText,
        }),
        custom_fields: fields_to_custom_fields(fields.iter().copied(), &consumed, "1password"),
        security_questions,
        ..Default::default()
    });
}

pub(super) fn api_credential(item: Item<'_>, out: &mut Vec<ImportedRecord>) {
    let Item {
        category,
        title,
        notes,
        fields,
        consumed,
        security_questions,
        ..
    } = item;
    const API_FIELDS: &[&str] = &[
        "authtype",
        "type",
        "baseurl",
        "base_url",
        "url",
        "header",
        "headername",
        "header_name",
        "scheme",
        "keyname",
        "key_name",
        "name",
        "key",
        "keyvalue",
        "key_value",
        "username",
        "user",
        "password",
        "token",
        "apikey",
        "api_key",
        "clientid",
        "client_id",
        "clientsecret",
        "client_secret",
        "refreshtoken",
        "refresh_token",
        "scope",
        "scopes",
        "audience",
        "tokenurl",
        "token_url",
    ];
    let api = ApiCredentialData {
        auth_type: field_text(&fields, &["authtype", "type"])
            .unwrap_or_else(|| category.to_ascii_lowercase()),
        base_url: field_text(&fields, &["baseurl", "base_url", "url"]),
        header_name: field_text(&fields, &["header", "headername", "header_name"]),
        scheme: field_text(&fields, &["scheme"]),
        key_name: field_text(&fields, &["keyname", "key_name", "name"]),
        key_value: field_text(&fields, &["key", "keyvalue", "key_value"]),
        username: field_text(&fields, &["username", "user"]),
        password: field_text(&fields, &["password"]),
        token: field_text(&fields, &["token", "apikey", "api_key"]),
        client_id: field_text(&fields, &["clientid", "client_id"]),
        client_secret: field_text(&fields, &["clientsecret", "client_secret"]),
        refresh_token: field_text(&fields, &["refreshtoken", "refresh_token"]),
        scopes: field_text(&fields, &["scope", "scopes"])
            .map(|v| v.split(',').map(|s| s.trim().to_string()).collect())
            .unwrap_or_default(),
        audience: field_text(&fields, &["audience"]),
        token_url: field_text(&fields, &["tokenurl", "token_url"]),
        expires_at: None,
    };
    let mut all: Vec<&str> = API_FIELDS.to_vec();
    all.extend_from_slice(&consumed);
    out.push(ImportedRecord {
        title,
        notes,
        record_type: RecordType::ApiCredential,
        api_credential: Some(api),
        custom_fields: fields_to_custom_fields(fields.iter().copied(), &all, "1password"),
        security_questions,
        ..Default::default()
    });
}

pub(super) fn ssh_key(item: Item<'_>, out: &mut Vec<ImportedRecord>) {
    let Item {
        title,
        notes,
        fields,
        consumed,
        security_questions,
        ..
    } = item;
    const SSH_FIELDS: &[&str] = &[
        "privatekey",
        "publickey",
        "fingerprint",
        "keytype",
        "type",
        "comment",
        "username",
        "passphrase",
        "password",
    ];
    let private_key = field_text(&fields, &["privatekey"])
        .or_else(|| notes.clone())
        .unwrap_or_default();
    let mut all: Vec<&str> = SSH_FIELDS.to_vec();
    all.extend_from_slice(&consumed);
    out.push(ImportedRecord {
        title,
        notes,
        record_type: RecordType::SshKey,
        ssh_key: Some(SshKeyData {
            private_key,
            public_key: field_text(&fields, &["publickey"]),
            fingerprint: field_text(&fields, &["fingerprint"]),
            key_type: field_text(&fields, &["keytype", "type"]),
            comment: field_text(&fields, &["comment", "username"]),
            passphrase: field_text(&fields, &["passphrase", "password"]),
        }),
        custom_fields: fields_to_custom_fields(fields.iter().copied(), &all, "1password"),
        security_questions,
        ..Default::default()
    });
}

pub(super) fn database(item: Item<'_>, out: &mut Vec<ImportedRecord>) {
    let Item {
        title,
        notes,
        fields,
        consumed,
        security_questions,
        ..
    } = item;
    const DB_FIELDS: &[&str] = &[
        "engine",
        "type",
        "database_type",
        "host",
        "server",
        "port",
        "database",
        "dbname",
        "database_name",
        "username",
        "user",
        "password",
        "socket",
        "socket_path",
        "ssl",
        "sslmode",
        "ssl_mode",
        "connectionstring",
        "connection_string",
        "connection",
    ];
    let database = DatabaseData {
        engine: field_text(&fields, &["engine", "type", "database_type"])
            .unwrap_or_else(|| "unknown".to_string()),
        host: field_text(&fields, &["host", "server"]),
        port: field_text(&fields, &["port"]).and_then(|v| v.parse().ok()),
        database: field_text(&fields, &["database", "dbname", "database_name"]),
        username: field_text(&fields, &["username", "user"]),
        password: field_text(&fields, &["password"]),
        socket_path: field_text(&fields, &["socket", "socket_path"]),
        ssl_mode: field_text(&fields, &["ssl", "sslmode", "ssl_mode"]),
        connection_string: field_text(
            &fields,
            &["connectionstring", "connection_string", "connection"],
        ),
        options: Vec::new(),
    };
    let mut all: Vec<&str> = DB_FIELDS.to_vec();
    all.extend_from_slice(&consumed);
    out.push(ImportedRecord {
        title,
        notes,
        record_type: RecordType::Database,
        database: Some(database),
        custom_fields: fields_to_custom_fields(fields.iter().copied(), &all, "1password"),
        security_questions,
        ..Default::default()
    });
}

pub(super) fn wifi(item: Item<'_>, out: &mut Vec<ImportedRecord>) {
    let Item {
        title,
        notes,
        fields,
        consumed,
        security_questions,
        ..
    } = item;
    const WIFI_FIELDS: &[&str] = &[
        "ssid",
        "network",
        "network_name",
        "security",
        "encryption",
        "type",
        "password",
        "passphrase",
        "key",
        "eap",
        "eap_method",
        "phase2",
        "phase2_method",
        "identity",
        "username",
        "anonymous_identity",
        "hidden",
    ];
    let wifi = WifiData {
        ssid: field_text(&fields, &["ssid", "network", "network_name"])
            .unwrap_or_else(|| title.clone()),
        security: field_text(&fields, &["security", "encryption", "type"])
            .unwrap_or_else(|| "unknown".to_string()),
        password: field_text(&fields, &["password", "passphrase", "key"]),
        hidden: false,
        eap_method: field_text(&fields, &["eap", "eap_method"]),
        phase2_method: field_text(&fields, &["phase2", "phase2_method"]),
        identity: field_text(&fields, &["identity", "username"]),
        anonymous_identity: field_text(&fields, &["anonymous_identity"]),
        ca_certificate_attachment_uuid: None,
        client_certificate_attachment_uuid: None,
        private_key_attachment_uuid: None,
    };
    let mut all: Vec<&str> = WIFI_FIELDS.to_vec();
    all.extend_from_slice(&consumed);
    out.push(ImportedRecord {
        title,
        notes,
        record_type: RecordType::Wifi,
        wifi: Some(wifi),
        custom_fields: fields_to_custom_fields(fields.iter().copied(), &all, "1password"),
        security_questions,
        ..Default::default()
    });
}

pub(super) fn login(item: Item<'_>, out: &mut Vec<ImportedRecord>) {
    let Item {
        title,
        notes,
        uris,
        fields,
        consumed,
        security_questions,
        password_history,
        ..
    } = item;
    // One pass over the whole field pool: `loginFields` (1PUX),
    // `details.fields` (legacy interchange) and any section field
    // all carry the same `designation` / `id` markers.
    let mut username = String::new();
    let mut password = String::new();
    let mut totp_secret = None;

    for f in &fields {
        let designation = f
            .field
            .get("designation")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_ascii_lowercase();
        let Some(val) = f.value().0 else { continue };
        match designation.as_str() {
            "username" if username.is_empty() => username = val,
            "password" if password.is_empty() => password = val,
            "totp" | "otp" | "one-time password" if totp_secret.is_none() => {
                totp_secret = Some(val)
            }
            _ => {
                if f.matches(&["username"]) && username.is_empty() {
                    username = val;
                } else if f.matches(&["password"]) && password.is_empty() {
                    password = val;
                } else if f.is_totp() && totp_secret.is_none() {
                    totp_secret = Some(val);
                }
            }
        }
    }

    let primary_url = uris.first().map(|u| u.uri.clone());
    let mut all: Vec<&str> = vec!["username", "password", "totp", "otp"];
    all.extend_from_slice(&consumed);

    out.push(ImportedRecord {
        title,
        username,
        password,
        url: primary_url,
        notes,
        totp_secret,
        tags: Vec::new(),
        record_type: RecordType::Login,
        card: None,
        identity: None,
        uris,
        custom_fields: fields_to_custom_fields(fields.iter().copied(), &all, "1password"),
        security_questions,
        password_history: password_history.clone(),
        ..Default::default()
    });
}

// Unreachable today — the category is normalised to one of the
// arms above — but a new mapping must never fall through to an
// empty record and lose the item's fields.
pub(super) fn unhandled(item: Item<'_>, out: &mut Vec<ImportedRecord>) {
    let Item {
        title,
        notes,
        fields,
        consumed,
        security_questions,
        category,
        ..
    } = item;
    let other = category;
    debug_eprintln!("[1pux] unhandled category {other:?}, filing as a secure note");
    let body = notes.clone().unwrap_or_default();
    out.push(ImportedRecord {
        title,
        notes: notes.clone(),
        record_type: RecordType::SecureNote,
        secure_note: Some(SecureNoteData {
            body,
            format: SecureNoteFormat::PlainText,
        }),
        custom_fields: fields_to_custom_fields(fields.iter().copied(), &consumed, "1password"),
        security_questions,
        ..Default::default()
    });
}
