//! Conversion between bridge records and stored plaintext, plus storage helpers.

use super::match_ranks::parse_app_uri;
use super::types::{
    ApiCredentialData, AttachmentInfo, CardData, CustomField, DatabaseData, EnvVar,
    EnvironmentData, Folder, IdentityData, LinkedRecordRef, LoginData, PasskeyData,
    PasswordHistoryEntry, Record, RecordType, RecordUri, SecureNoteData, SecurityQuestion,
    SshKeyData, WifiData,
};
use crate::errors::NexxError;
use crate::vault::records as stored;
use crate::vault::records::RecordPlaintext;

fn parse_uri_match_mode(raw: &str) -> stored::UriMatchMode {
    use stored::UriMatchMode;
    match raw.trim().to_ascii_lowercase().as_str() {
        "host" => UriMatchMode::Host,
        "exact" => UriMatchMode::Exact,
        "startswith" => UriMatchMode::StartsWith,
        "never" => UriMatchMode::Never,
        "regex" => UriMatchMode::Regex,
        _ => UriMatchMode::Domain,
    }
}

fn uri_match_mode_name(m: stored::UriMatchMode) -> &'static str {
    use stored::UriMatchMode;
    match m {
        UriMatchMode::Domain => "domain",
        UriMatchMode::Host => "host",
        UriMatchMode::Exact => "exact",
        UriMatchMode::StartsWith => "startsWith",
        UriMatchMode::Never => "never",
        UriMatchMode::Regex => "regex",
    }
}

pub(crate) fn to_stored_uris(uris: &[RecordUri]) -> Vec<stored::RecordUri> {
    uris.iter()
        // A `regex` entry carries its pattern instead of a URI, so an entry
        // with an empty `uri` is still meaningful when it has a pattern.
        .filter(|u| !u.uri.trim().is_empty() || !u.pattern.trim().is_empty())
        .map(|u| stored::RecordUri {
            uri: u.uri.trim().to_string(),
            match_mode: parse_uri_match_mode(&u.match_mode),
            pattern: u.pattern.clone(),
        })
        .collect()
}

fn from_stored_uris(uris: &[stored::RecordUri]) -> Vec<RecordUri> {
    uris.iter()
        .map(|u| RecordUri {
            uri: u.uri.clone(),
            match_mode: uri_match_mode_name(u.match_mode).to_string(),
            pattern: u.pattern.clone(),
        })
        .collect()
}

pub(crate) fn to_stored_login(login: &Option<LoginData>) -> Option<stored::LoginData> {
    login.as_ref().map(|l| stored::LoginData {
        username: l.username.clone(),
        password: l.password.clone(),
        totp: l.totp.clone().filter(|t| !t.trim().is_empty()),
        uris: to_stored_uris(&l.uris),
        second_password: l.second_password.clone().filter(|p| !p.is_empty()),
        password_changed_at: l.password_changed_at,
    })
}

fn from_stored_login(login: &Option<stored::LoginData>) -> Option<LoginData> {
    login.as_ref().map(|l| LoginData {
        username: l.username.clone(),
        password: l.password.clone(),
        totp: l.totp.clone(),
        uris: from_stored_uris(&l.uris),
        second_password: l.second_password.clone(),
        password_changed_at: l.password_changed_at,
    })
}

pub(crate) fn to_stored_custom_fields(fields: &[CustomField]) -> Vec<stored::CustomField> {
    fields
        .iter()
        .filter(|f| !f.name.trim().is_empty() || !f.value.trim().is_empty())
        .map(|f| stored::CustomField {
            name: f.name.clone(),
            value: match f.field_type.trim().to_ascii_lowercase().as_str() {
                "secret" | "hidden" => stored::CustomFieldValue::Secret(f.value.clone()),
                "boolean" => {
                    stored::CustomFieldValue::Boolean(f.value.trim().eq_ignore_ascii_case("true"))
                }
                "url" => stored::CustomFieldValue::Url(f.value.clone()),
                "email" => stored::CustomFieldValue::Email(f.value.clone()),
                "date" => stored::CustomFieldValue::Date(f.value.clone()),
                "phone" => stored::CustomFieldValue::Phone(f.value.clone()),
                "number" => stored::CustomFieldValue::Number(f.value.clone()),
                _ => stored::CustomFieldValue::Text(f.value.clone()),
            },
            section: f.section.clone(),
            sort_order: f.sort_order.max(0) as u32,
            source_type: f.source_type.clone(),
            raw_value_json: f.raw_value_json.clone(),
        })
        .collect()
}

fn from_stored_custom_fields(fields: &[stored::CustomField]) -> Vec<CustomField> {
    fields
        .iter()
        .map(|f| {
            let (value, field_type) = match &f.value {
                stored::CustomFieldValue::Text(v) => (v.clone(), "text"),
                stored::CustomFieldValue::Secret(v) => (v.clone(), "secret"),
                stored::CustomFieldValue::Boolean(v) => (v.to_string(), "boolean"),
                stored::CustomFieldValue::Url(v) => (v.clone(), "url"),
                stored::CustomFieldValue::Email(v) => (v.clone(), "email"),
                stored::CustomFieldValue::Date(v) => (v.clone(), "date"),
                stored::CustomFieldValue::Phone(v) => (v.clone(), "phone"),
                stored::CustomFieldValue::Number(v) => (v.clone(), "number"),
            };
            CustomField {
                name: f.name.clone(),
                value,
                field_type: field_type.to_string(),
                section: f.section.clone(),
                sort_order: f.sort_order as i64,
                source_type: f.source_type.clone(),
                raw_value_json: f.raw_value_json.clone(),
            }
        })
        .collect()
}

pub(crate) fn to_stored_secure_note(
    data: &Option<SecureNoteData>,
) -> Option<stored::SecureNoteData> {
    data.as_ref().map(|d| stored::SecureNoteData {
        body: d.body.clone(),
        format: if d.format.eq_ignore_ascii_case("markdown") {
            stored::SecureNoteFormat::Markdown
        } else {
            stored::SecureNoteFormat::PlainText
        },
    })
}

fn from_stored_secure_note(data: &Option<stored::SecureNoteData>) -> Option<SecureNoteData> {
    data.as_ref().map(|d| SecureNoteData {
        body: d.body.clone(),
        format: match d.format {
            stored::SecureNoteFormat::PlainText => "plaintext",
            stored::SecureNoteFormat::Markdown => "markdown",
        }
        .to_string(),
    })
}

pub(crate) fn to_stored_ssh_key(data: &Option<SshKeyData>) -> Option<stored::SshKeyData> {
    data.as_ref().map(|d| stored::SshKeyData {
        private_key: d.private_key.clone(),
        public_key: d.public_key.clone(),
        fingerprint: d.fingerprint.clone(),
        key_type: d.key_type.clone(),
        comment: d.comment.clone(),
        passphrase: d.passphrase.clone(),
    })
}

fn from_stored_ssh_key(data: &Option<stored::SshKeyData>) -> Option<SshKeyData> {
    data.as_ref().map(|d| SshKeyData {
        private_key: d.private_key.clone(),
        public_key: d.public_key.clone(),
        fingerprint: d.fingerprint.clone(),
        key_type: d.key_type.clone(),
        comment: d.comment.clone(),
        passphrase: d.passphrase.clone(),
    })
}

pub(crate) fn to_stored_wifi(data: &Option<WifiData>) -> Option<stored::WifiData> {
    data.as_ref().map(|d| stored::WifiData {
        ssid: d.ssid.clone(),
        security: d.security.clone(),
        password: d.password.clone(),
        hidden: d.hidden,
        eap_method: d.eap_method.clone(),
        phase2_method: d.phase2_method.clone(),
        identity: d.identity.clone(),
        anonymous_identity: d.anonymous_identity.clone(),
        ca_certificate_attachment_uuid: d.ca_certificate_attachment_uuid.clone(),
        client_certificate_attachment_uuid: d.client_certificate_attachment_uuid.clone(),
        private_key_attachment_uuid: d.private_key_attachment_uuid.clone(),
    })
}

fn from_stored_wifi(data: &Option<stored::WifiData>) -> Option<WifiData> {
    data.as_ref().map(|d| WifiData {
        ssid: d.ssid.clone(),
        security: d.security.clone(),
        password: d.password.clone(),
        hidden: d.hidden,
        eap_method: d.eap_method.clone(),
        phase2_method: d.phase2_method.clone(),
        identity: d.identity.clone(),
        anonymous_identity: d.anonymous_identity.clone(),
        ca_certificate_attachment_uuid: d.ca_certificate_attachment_uuid.clone(),
        client_certificate_attachment_uuid: d.client_certificate_attachment_uuid.clone(),
        private_key_attachment_uuid: d.private_key_attachment_uuid.clone(),
    })
}

pub(crate) fn to_stored_database(data: &Option<DatabaseData>) -> Option<stored::DatabaseData> {
    data.as_ref().map(|d| stored::DatabaseData {
        engine: d.engine.clone(),
        host: d.host.clone(),
        port: d.port.and_then(|v| u16::try_from(v).ok()),
        database: d.database.clone(),
        username: d.username.clone(),
        password: d.password.clone(),
        socket_path: d.socket_path.clone(),
        ssl_mode: d.ssl_mode.clone(),
        connection_string: d.connection_string.clone(),
        options: to_stored_custom_fields(&d.options),
    })
}

fn from_stored_database(data: &Option<stored::DatabaseData>) -> Option<DatabaseData> {
    data.as_ref().map(|d| DatabaseData {
        engine: d.engine.clone(),
        host: d.host.clone(),
        port: d.port.map(i64::from),
        database: d.database.clone(),
        username: d.username.clone(),
        password: d.password.clone(),
        socket_path: d.socket_path.clone(),
        ssl_mode: d.ssl_mode.clone(),
        connection_string: d.connection_string.clone(),
        options: from_stored_custom_fields(&d.options),
    })
}

pub(crate) fn to_stored_api_credential(
    data: &Option<ApiCredentialData>,
) -> Option<stored::ApiCredentialData> {
    data.as_ref().map(|d| stored::ApiCredentialData {
        auth_type: d.auth_type.clone(),
        base_url: d.base_url.clone(),
        header_name: d.header_name.clone(),
        scheme: d.scheme.clone(),
        key_name: d.key_name.clone(),
        key_value: d.key_value.clone(),
        username: d.username.clone(),
        password: d.password.clone(),
        token: d.token.clone(),
        client_id: d.client_id.clone(),
        client_secret: d.client_secret.clone(),
        refresh_token: d.refresh_token.clone(),
        scopes: d.scopes.clone(),
        audience: d.audience.clone(),
        token_url: d.token_url.clone(),
        expires_at: d.expires_at,
    })
}

pub(crate) fn to_stored_environment(
    data: &Option<EnvironmentData>,
) -> Option<stored::EnvironmentData> {
    data.as_ref().map(|d| stored::EnvironmentData {
        project: d.project.trim().to_string(),
        stage: d.stage.trim().to_string(),
        protected: d.protected,
        entries: d
            .entries
            .iter()
            .map(|e| stored::EnvVar {
                key: e.key.trim().to_string(),
                value: e.value.clone(),
                secret: e.secret,
                note: e.note.clone(),
                disabled: e.disabled,
            })
            .collect(),
    })
}

fn from_stored_environment(data: &Option<stored::EnvironmentData>) -> Option<EnvironmentData> {
    data.as_ref().map(|d| EnvironmentData {
        project: d.project.clone(),
        stage: d.stage.clone(),
        protected: d.protected,
        entries: d
            .entries
            .iter()
            .map(|e| EnvVar {
                key: e.key.clone(),
                value: e.value.clone(),
                secret: e.secret,
                note: e.note.clone(),
                disabled: e.disabled,
            })
            .collect(),
    })
}

fn from_stored_api_credential(
    data: &Option<stored::ApiCredentialData>,
) -> Option<ApiCredentialData> {
    data.as_ref().map(|d| ApiCredentialData {
        auth_type: d.auth_type.clone(),
        base_url: d.base_url.clone(),
        header_name: d.header_name.clone(),
        scheme: d.scheme.clone(),
        key_name: d.key_name.clone(),
        key_value: d.key_value.clone(),
        username: d.username.clone(),
        password: d.password.clone(),
        token: d.token.clone(),
        client_id: d.client_id.clone(),
        client_secret: d.client_secret.clone(),
        refresh_token: d.refresh_token.clone(),
        scopes: d.scopes.clone(),
        audience: d.audience.clone(),
        token_url: d.token_url.clone(),
        expires_at: d.expires_at,
    })
}

pub(crate) fn to_stored_passkey(data: &Option<PasskeyData>) -> Option<stored::PasskeyData> {
    data.as_ref().map(|d| stored::PasskeyData {
        credential_id: d.credential_id.clone(),
        rp_id: d.rp_id.clone(),
        rp_name: d.rp_name.clone(),
        user_id: d.user_id.clone(),
        user_name: d.user_name.clone(),
        user_display_name: d.user_display_name.clone(),
        private_key: d.private_key.clone(),
        public_key_cose: d.public_key_cose.clone(),
        sign_count: d.sign_count,
        discoverable: d.discoverable,
        transports: if d.transports.is_empty() {
            vec!["internal".to_string()]
        } else {
            d.transports.clone()
        },
        // Not in the app-facing projection; update_record carries the
        // stored ones over (PasskeyData::keep_prf_secrets_from).
        prf_cred_with_uv: None,
        prf_cred_without_uv: None,
    })
}

fn from_stored_passkey(data: &Option<stored::PasskeyData>) -> Option<PasskeyData> {
    data.as_ref().map(|d| PasskeyData {
        credential_id: d.credential_id.clone(),
        rp_id: d.rp_id.clone(),
        rp_name: d.rp_name.clone(),
        user_id: d.user_id.clone(),
        user_name: d.user_name.clone(),
        user_display_name: d.user_display_name.clone(),
        private_key: d.private_key.clone(),
        public_key_cose: d.public_key_cose.clone(),
        sign_count: d.sign_count,
        discoverable: d.discoverable,
        transports: d.transports.clone(),
    })
}

pub(crate) fn to_stored_linked_records(items: &[LinkedRecordRef]) -> Vec<stored::LinkedRecordRef> {
    items
        .iter()
        .map(|i| stored::LinkedRecordRef {
            record_uuid: i.record_uuid.clone(),
            relation: i.relation.clone(),
            external_ref: i.external_ref.clone(),
        })
        .collect()
}

fn from_stored_linked_records(items: &[stored::LinkedRecordRef]) -> Vec<LinkedRecordRef> {
    items
        .iter()
        .map(|i| LinkedRecordRef {
            record_uuid: i.record_uuid.clone(),
            relation: i.relation.clone(),
            external_ref: i.external_ref.clone(),
        })
        .collect()
}

pub(crate) fn stored_record_type(record_type: RecordType) -> stored::RecordType {
    match record_type {
        RecordType::Login => stored::RecordType::Login,
        RecordType::Card => stored::RecordType::Card,
        RecordType::Identity => stored::RecordType::Identity,
        RecordType::Authenticator => stored::RecordType::Authenticator,
        RecordType::SecureNote => stored::RecordType::SecureNote,
        RecordType::SshKey => stored::RecordType::SshKey,
        RecordType::Wifi => stored::RecordType::Wifi,
        RecordType::Database => stored::RecordType::Database,
        RecordType::ApiCredential => stored::RecordType::ApiCredential,
        RecordType::Passkey => stored::RecordType::Passkey,
        RecordType::Environment => stored::RecordType::Environment,
    }
}

pub(crate) fn validate_record_payload(record: &RecordPlaintext) -> Result<(), NexxError> {
    if record.schema_version != stored::RECORD_SCHEMA_VERSION {
        let msg = format!(
            "Unsupported record schema version {} (supported: {})",
            record.schema_version,
            stored::RECORD_SCHEMA_VERSION
        );
        debug_eprintln!("[import] schema mismatch: {msg} title={:?}", record.title);
        return Err(NexxError::InvalidRecord(msg));
    }
    let present = {
        let mut v = Vec::new();
        if record.login.is_some() {
            v.push("login");
        }
        if record.secure_note.is_some() {
            v.push("secure_note");
        }
        if record.card.is_some() {
            v.push("card");
        }
        if record.identity.is_some() {
            v.push("identity");
        }
        if record.ssh_key.is_some() {
            v.push("ssh_key");
        }
        if record.wifi.is_some() {
            v.push("wifi");
        }
        if record.database.is_some() {
            v.push("database");
        }
        if record.api_credential.is_some() {
            v.push("api_credential");
        }
        if record.environment.is_some() {
            v.push("environment");
        }
        v
    };
    let payload_count = present.len();

    // A passkey is special: it may ride alongside a `login` payload (a login
    // that also holds a passkey) or stand alone on a `Passkey`-type record.
    // It is not one of the mutually-exclusive typed payloads above.
    let has_passkey = record.passkey.is_some();
    if has_passkey
        && !matches!(
            record.record_type,
            stored::RecordType::Login | stored::RecordType::Passkey
        )
    {
        return Err(NexxError::InvalidRecord(
            "passkey payload is only allowed on login or passkey records".into(),
        ));
    }

    let expected = match record.record_type {
        stored::RecordType::Login | stored::RecordType::Authenticator => {
            record.login.is_some() && payload_count == 1
        }
        stored::RecordType::Passkey => {
            // A standalone passkey record has no login payload — just the
            // passkey credential itself.
            record.passkey.is_some() && payload_count == 0
        }
        stored::RecordType::SecureNote => record.secure_note.is_some() && payload_count == 1,
        stored::RecordType::Card => record.card.is_some() && payload_count == 1,
        stored::RecordType::Identity => {
            // An identity may carry the payment card the editor lets you fill
            // in beside it — "Add new card" on the identity screen writes the
            // card onto the identity record rather than creating a second one.
            // Nothing else may join it.
            record.identity.is_some()
                && (payload_count == 1 || (record.card.is_some() && payload_count == 2))
        }
        stored::RecordType::SshKey => record.ssh_key.is_some() && payload_count == 1,
        stored::RecordType::Wifi => record.wifi.is_some() && payload_count == 1,
        stored::RecordType::Database => record.database.is_some() && payload_count == 1,
        stored::RecordType::ApiCredential => record.api_credential.is_some() && payload_count == 1,
        stored::RecordType::Environment => {
            record.environment.is_some() && payload_count == 1 && {
                crate::vault::env::validate(record.environment.as_ref())?;
                true
            }
        }
    };
    if expected {
        Ok(())
    } else {
        let msg = format!(
            "record type must have exactly its matching typed payload \
             (type={:?}, payload_count={}, present=[{}], title={:?})",
            record.record_type,
            payload_count,
            present.join(","),
            record.title,
        );
        debug_eprintln!("[import] validation failed: {msg}");
        Err(NexxError::InvalidRecord(msg))
    }
}

pub(crate) fn to_stored_security_questions(
    qs: &[SecurityQuestion],
) -> Vec<stored::SecurityQuestion> {
    qs.iter()
        .filter(|q| !q.question.trim().is_empty() || !q.answer.trim().is_empty())
        .map(|q| stored::SecurityQuestion {
            question: q.question.clone(),
            answer: q.answer.clone(),
        })
        .collect()
}

fn from_stored_security_questions(qs: &[stored::SecurityQuestion]) -> Vec<SecurityQuestion> {
    qs.iter()
        .map(|q| SecurityQuestion {
            question: q.question.clone(),
            answer: q.answer.clone(),
        })
        .collect()
}

pub(crate) fn to_stored_password_history(
    entries: &[PasswordHistoryEntry],
) -> Vec<stored::PasswordHistoryEntry> {
    entries
        .iter()
        .filter(|e| !e.password.is_empty())
        .map(|e| stored::PasswordHistoryEntry {
            password: e.password.clone(),
            changed_at: e.changed_at,
        })
        .collect()
}

fn from_stored_password_history(
    entries: &[stored::PasswordHistoryEntry],
) -> Vec<PasswordHistoryEntry> {
    entries
        .iter()
        .map(|e| PasswordHistoryEntry {
            password: e.password.clone(),
            changed_at: e.changed_at,
        })
        .collect()
}

/// The record's primary display URI: the first URI that is not an
/// `androidapp://` package handler (those are never useful as a favicon or
/// display URL).
pub(crate) fn primary_uri(uris: &[stored::RecordUri]) -> Option<String> {
    uris.iter()
        .map(|u| u.uri.as_str())
        .find(|u| !u.is_empty() && parse_app_uri(u).is_none())
        .map(str::to_string)
}

pub(crate) fn to_stored_card(card: &Option<CardData>) -> Option<stored::CardData> {
    card.as_ref().map(|c| stored::CardData {
        cardholder_name: c.cardholder_name.clone(),
        number: c.number.clone(),
        exp_month: c.exp_month.map(|m| m as u32),
        exp_year: c.exp_year.map(|y| y as u32),
        code: c.code.clone(),
        brand: c.brand.clone(),
        pin: c.pin.clone().unwrap_or_default(),
        valid_from_month: c.valid_from_month.map(|m| m as u32),
        valid_from_year: c.valid_from_year.map(|y| y as u32),
        card_type: c.card_type.clone().unwrap_or_default(),
        billing_identity_uuid: c.billing_identity_uuid.clone(),
        billing_address_line1: c.billing_address_line1.clone().unwrap_or_default(),
        billing_address_line2: c.billing_address_line2.clone().unwrap_or_default(),
        billing_city: c.billing_city.clone().unwrap_or_default(),
        billing_region: c.billing_region.clone().unwrap_or_default(),
        billing_postal_code: c.billing_postal_code.clone().unwrap_or_default(),
        billing_country: c.billing_country.clone().unwrap_or_default(),
    })
}

fn from_stored_card(card: &Option<stored::CardData>) -> Option<CardData> {
    card.as_ref().map(|c| CardData {
        cardholder_name: c.cardholder_name.clone(),
        number: c.number.clone(),
        exp_month: c.exp_month.map(|m| m as i64),
        exp_year: c.exp_year.map(|y| y as i64),
        code: c.code.clone(),
        brand: c.brand.clone(),
        pin: non_empty(&c.pin),
        valid_from_month: c.valid_from_month.map(|m| m as i64),
        valid_from_year: c.valid_from_year.map(|y| y as i64),
        card_type: non_empty(&c.card_type),
        billing_identity_uuid: c.billing_identity_uuid.clone(),
        billing_address_line1: non_empty(&c.billing_address_line1),
        billing_address_line2: non_empty(&c.billing_address_line2),
        billing_city: non_empty(&c.billing_city),
        billing_region: non_empty(&c.billing_region),
        billing_postal_code: non_empty(&c.billing_postal_code),
        billing_country: non_empty(&c.billing_country),
    })
}

/// Dart attachment metadata -> stored refs (inside the record envelope).
#[allow(dead_code)]
fn to_stored_attachments(list: &[AttachmentInfo]) -> Vec<stored::AttachmentRef> {
    list.iter()
        .filter(|a| a.aid > 0)
        .map(|a| stored::AttachmentRef {
            aid: a.aid as u64,
            sync_id: String::new(),
            filename: a.filename.clone(),
            mime: a.mime.clone(),
            size: a.size.max(0) as u64,
            created_at: a.created_at,
        })
        .collect()
}

fn from_stored_attachments(list: &[stored::AttachmentRef]) -> Vec<AttachmentInfo> {
    list.iter()
        .map(|a| AttachmentInfo {
            aid: a.aid as i64,
            filename: a.filename.clone(),
            mime: a.mime.clone(),
            size: a.size as i64,
            created_at: a.created_at,
        })
        .collect()
}

pub(crate) fn folder_from_plaintext(f: &stored::FolderPlaintext) -> Folder {
    Folder {
        uuid: f.uuid.clone(),
        name: f.name.clone(),
        favorite: f.favorite,
        parent_uuid: f.parent_uuid.clone(),
        created_at: f.created_at,
        updated_at: f.updated_at,
    }
}

pub(crate) fn to_stored_identity(id: &Option<IdentityData>) -> Option<stored::IdentityData> {
    id.as_ref().map(|i| stored::IdentityData {
        email: i.email.clone(),
        emails: i.emails.clone(),
        prefix: i.prefix.clone(),
        full_name: i.full_name.clone(),
        given_name: i.given_name.clone(),
        middle_name: i.middle_name.clone(),
        family_name: i.family_name.clone(),
        street_address: i.street_address.clone(),
        extended_address: i.extended_address.clone(),
        address_line3: i.address_line3.clone(),
        full_address: i.full_address.clone(),
        locality: i.locality.clone(),
        region: i.region.clone(),
        country: i.country.clone(),
        postal_code: i.postal_code.clone(),
        phone: i.phone.clone(),
        phones: i.phones.clone(),
        company: i.company.clone(),
        ssn: i.ssn.clone(),
        passport_number: i.passport_number.clone(),
        license_number: i.license_number.clone(),
        linked_card_uuid: i.linked_card_uuid.clone(),
        date_of_birth: i.date_of_birth.clone().unwrap_or_default(),
        gender: i.gender.clone().unwrap_or_default(),
        pronouns: i.pronouns.clone().unwrap_or_default(),
        passport_issuing_country: i.passport_issuing_country.clone().unwrap_or_default(),
        passport_issuing_authority: i.passport_issuing_authority.clone().unwrap_or_default(),
        passport_issue_date: i.passport_issue_date.clone().unwrap_or_default(),
        passport_expiry_date: i.passport_expiry_date.clone().unwrap_or_default(),
        license_issuing_region: i.license_issuing_region.clone().unwrap_or_default(),
        license_issue_date: i.license_issue_date.clone().unwrap_or_default(),
        license_expiry_date: i.license_expiry_date.clone().unwrap_or_default(),
        tax_id: i.tax_id.clone().unwrap_or_default(),
        emergency_contact_name: i.emergency_contact_name.clone().unwrap_or_default(),
        emergency_contact_relationship: i
            .emergency_contact_relationship
            .clone()
            .unwrap_or_default(),
        emergency_contact_phone: i.emergency_contact_phone.clone().unwrap_or_default(),
    })
}

fn from_stored_identity(id: &Option<stored::IdentityData>) -> Option<IdentityData> {
    id.as_ref().map(|i| IdentityData {
        email: i.email.clone(),
        emails: i.emails.clone(),
        prefix: i.prefix.clone(),
        full_name: i.full_name.clone(),
        given_name: i.given_name.clone(),
        middle_name: i.middle_name.clone(),
        family_name: i.family_name.clone(),
        street_address: i.street_address.clone(),
        extended_address: i.extended_address.clone(),
        address_line3: i.address_line3.clone(),
        full_address: i.full_address.clone(),
        locality: i.locality.clone(),
        region: i.region.clone(),
        country: i.country.clone(),
        postal_code: i.postal_code.clone(),
        phone: i.phone.clone(),
        phones: i.phones.clone(),
        company: i.company.clone(),
        ssn: i.ssn.clone(),
        passport_number: i.passport_number.clone(),
        license_number: i.license_number.clone(),
        linked_card_uuid: i.linked_card_uuid.clone(),
        date_of_birth: non_empty(&i.date_of_birth),
        gender: non_empty(&i.gender),
        pronouns: non_empty(&i.pronouns),
        passport_issuing_country: non_empty(&i.passport_issuing_country),
        passport_issuing_authority: non_empty(&i.passport_issuing_authority),
        passport_issue_date: non_empty(&i.passport_issue_date),
        passport_expiry_date: non_empty(&i.passport_expiry_date),
        license_issuing_region: non_empty(&i.license_issuing_region),
        license_issue_date: non_empty(&i.license_issue_date),
        license_expiry_date: non_empty(&i.license_expiry_date),
        tax_id: non_empty(&i.tax_id),
        emergency_contact_name: non_empty(&i.emergency_contact_name),
        emergency_contact_relationship: non_empty(&i.emergency_contact_relationship),
        emergency_contact_phone: non_empty(&i.emergency_contact_phone),
    })
}

/// `Some` only when the stored value is non-empty — the bridge's "unset".
fn non_empty(value: &str) -> Option<String> {
    if value.is_empty() {
        None
    } else {
        Some(value.to_string())
    }
}

/// Build the public `Record` view of a stored record.
pub(crate) fn record_from_plaintext(pt: &RecordPlaintext) -> Record {
    Record {
        uuid: pt.uuid.clone(),
        title: pt.title.clone(),
        username: pt
            .login
            .as_ref()
            .map(|l| l.username.clone())
            .unwrap_or_default(),
        password: pt
            .login
            .as_ref()
            .map(|l| l.password.clone())
            .unwrap_or_default(),
        url: pt.url.clone(),
        totp_secret: pt.login.as_ref().and_then(|l| l.totp.clone()),
        // Legacy "Captured from …" notes derive an androidapp:// URI into
        // `login.uris` only; surface those when the shared list is empty so
        // the editor and list views can still show them.
        uris: if pt.uris.is_empty() {
            pt.login
                .as_ref()
                .map(|l| from_stored_uris(&l.uris))
                .unwrap_or_default()
        } else {
            from_stored_uris(&pt.uris)
        },
        notes: pt.notes.clone(),
        tags: pt.tags.clone(),
        favorite: pt.favorite,
        archived: pt.archived,
        created_at: pt.created_at,
        updated_at: pt.updated_at,
        record_type: match pt.record_type {
            stored::RecordType::Card => RecordType::Card,
            stored::RecordType::Identity => RecordType::Identity,
            stored::RecordType::Login => RecordType::Login,
            stored::RecordType::Authenticator => RecordType::Authenticator,
            stored::RecordType::SecureNote => RecordType::SecureNote,
            stored::RecordType::SshKey => RecordType::SshKey,
            stored::RecordType::Wifi => RecordType::Wifi,
            stored::RecordType::Database => RecordType::Database,
            stored::RecordType::ApiCredential => RecordType::ApiCredential,
            stored::RecordType::Passkey => RecordType::Passkey,
            stored::RecordType::Environment => RecordType::Environment,
        },
        login: from_stored_login(&pt.login),
        secure_note: from_stored_secure_note(&pt.secure_note),
        card: from_stored_card(&pt.card),
        identity: from_stored_identity(&pt.identity),
        ssh_key: from_stored_ssh_key(&pt.ssh_key),
        wifi: from_stored_wifi(&pt.wifi),
        database: from_stored_database(&pt.database),
        api_credential: from_stored_api_credential(&pt.api_credential),
        environment: from_stored_environment(&pt.environment),
        passkey: from_stored_passkey(&pt.passkey),
        custom_fields: from_stored_custom_fields(&pt.custom_fields),
        security_questions: from_stored_security_questions(&pt.security_questions),
        password_history: from_stored_password_history(&pt.password_history),
        linked_records: from_stored_linked_records(&pt.linked_records),
        folder_uuid: pt.folder_uuid.clone(),
        attachments: from_stored_attachments(&pt.attachments),
        trashed_at: pt.trashed_at,
    }
}
