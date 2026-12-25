//! CXF export: building the document, items and credential scopes.

use super::*;

/// Serializes vault records into a CXF 1.0 document.
///
/// `records` should already exclude trash. Record types CXF cannot express
/// here (SSH keys, Wi-Fi, databases, API credentials) produce no item, so a
/// transfer never fails because of one.
pub fn build(records: &[RecordPlaintext], now: i64) -> Result<String, String> {
    let mut items = Vec::new();
    for pt in records {
        if pt.trashed_at.is_some() {
            continue;
        }
        match item_for_record(pt) {
            Some(item) => items.push(item),
            None => debug_eprintln!(
                "[export] cxf skips {:?} (type {:?})",
                pt.title,
                pt.record_type
            ),
        }
    }

    // Stable ids: §3.1 says identifiers SHOULD be the same across exports of
    // the same data, so item ids derive from the record uuid and the account
    // id from the exporter id alone.
    let account_id =
        b64u_encode(&blake3::hash(format!("cxf|{EXPORTER_RP_ID}").as_bytes()).as_bytes()[..16]);
    let doc = json!({
        "version": { "major": 1u64, "minor": 0u64 },
        "exporterRpId": EXPORTER_RP_ID,
        "exporterDisplayName": EXPORTER_DISPLAY_NAME,
        "timestamp": now.max(0),
        "accounts": [{
            "id": account_id,
            "username": "",
            "email": "",
            "collections": [],
            "items": items,
        }],
    });
    serde_json::to_string(&doc).map_err(|e| format!("CXF serialization error: {e}"))
}

pub(super) fn item_for_record(pt: &RecordPlaintext) -> Option<Json> {
    let mut creds: Vec<Json> = Vec::new();
    // §3.3.12: a passkey's CredentialScope does not apply, so items holding
    // nothing else carry no scope (the spec's own example does the same).
    let mut scope_applies = true;

    match pt.record_type {
        RecordType::Login | RecordType::Authenticator => {
            let login = pt.login.as_ref()?;
            let mut basic = Map::new();
            basic.insert("type".into(), json!("basic-auth"));
            put_field(&mut basic, "username", "string", &login.username);
            put_field(&mut basic, "password", "concealed-string", &login.password);
            if basic.len() > 1 {
                creds.push(Json::Object(basic));
            }
            if let Some(stored) = login.totp.as_deref() {
                if let Some(c) = totp_cred(stored, &login.username) {
                    creds.push(c);
                } else {
                    debug_eprintln!(
                        "[export] cxf drops unusable authenticator on {:?}",
                        pt.title
                    );
                }
            }
            if let Some(pk) = pt.passkey.as_ref() {
                if let Some(c) = passkey_cred(pk) {
                    creds.push(c);
                }
            }
        }
        RecordType::Passkey => {
            creds.push(passkey_cred(pt.passkey.as_ref()?)?);
            scope_applies = false;
        }
        RecordType::SecureNote => {
            let note = pt.secure_note.as_ref()?;
            creds.push(json!({
                "type": "note",
                "content": edit("string", &note.body),
            }));
        }
        RecordType::Card => {
            creds.push(card_cred(pt.card.as_ref()?)?);
        }
        RecordType::Identity => {
            let id = pt.identity.as_ref()?;
            creds.extend(identity_creds(id));
            if let Some(card) = pt.card.as_ref().and_then(card_cred) {
                creds.push(card);
            }
        }
        // SSH keys, Wi-Fi, databases and API credentials have no CXF
        // counterpart in this implementation; see the module docs.
        _ => return None,
    }

    // A record's own `notes` travel as a co-located note credential, which
    // `collect_item` folds back into `notes` on import. On a secure note
    // the body already uses that credential, so the auxiliary field goes.
    if matches!(pt.record_type, RecordType::SecureNote) {
        if pt.notes.as_deref().is_some_and(|n| !n.is_empty()) {
            debug_eprintln!(
                "[export] cxf drops auxiliary notes on secure note {:?}",
                pt.title
            );
        }
    } else if let Some(notes) = pt.notes.as_deref().filter(|n| !n.is_empty()) {
        creds.push(json!({ "type": "note", "content": edit("string", notes) }));
    }

    if creds.is_empty() {
        return None;
    }

    let mut item = Map::new();
    item.insert("id".into(), Json::String(record_item_id(pt)));
    item.insert("creationAt".into(), json!(pt.created_at.max(0)));
    item.insert("modifiedAt".into(), json!(pt.updated_at.max(0)));
    item.insert("title".into(), Json::String(pt.title.clone()));
    if scope_applies {
        if let Some(scope) = scope_for(pt) {
            item.insert("scope".into(), scope);
        }
    }
    item.insert("credentials".into(), Json::Array(creds));
    if !pt.tags.is_empty() {
        item.insert("tags".into(), json!(pt.tags));
    }
    if pt.favorite {
        item.insert("favorite".into(), Json::Bool(true));
    }
    Some(Json::Object(item))
}

pub(super) fn record_item_id(pt: &RecordPlaintext) -> String {
    match uuid::Uuid::parse_str(&pt.uuid) {
        Ok(u) => b64u_encode(u.as_bytes()),
        Err(_) => b64u_encode(&blake3::hash(pt.uuid.as_bytes()).as_bytes()[..16]),
    }
}

/// The item's `scope`: every website and Android app association the record
/// carries, de-duplicated, `None` when there are none (the member is
/// optional) and regex-scoped entries skipped — a pattern is not a URI.
pub(super) fn scope_for(pt: &RecordPlaintext) -> Option<Json> {
    let legacy = pt
        .url
        .as_deref()
        .filter(|u| !u.is_empty())
        .map(|u| RecordUri {
            uri: u.to_string(),
            match_mode: UriMatchMode::Domain,
            pattern: String::new(),
        });
    let mut urls: Vec<String> = Vec::new();
    let mut apps: Vec<String> = Vec::new();
    {
        // Scoped so the closure's borrows end before `urls`/`apps` are read.
        let mut take = |u: &RecordUri| {
            if u.match_mode == UriMatchMode::Regex {
                return;
            }
            if let Some(bundle) = u.uri.strip_prefix("androidapp://") {
                if !bundle.is_empty() && !apps.iter().any(|a| a == bundle) {
                    apps.push(bundle.to_string());
                }
            } else if !u.uri.is_empty() && !urls.contains(&u.uri) {
                urls.push(u.uri.clone());
            }
        };
        if let Some(u) = legacy.as_ref() {
            take(u);
        }
        if let Some(login) = pt.login.as_ref() {
            for u in &login.uris {
                take(u);
            }
        }
        for u in &pt.uris {
            take(u);
        }
    }
    if urls.is_empty() && apps.is_empty() {
        return None;
    }
    Some(json!({
        "urls": urls,
        "androidApps": apps.iter().map(|b| json!({ "bundleId": b })).collect::<Vec<_>>(),
    }))
}

pub(super) fn edit(field_type: &str, value: &str) -> Json {
    json!({ "fieldType": field_type, "value": value })
}

pub(super) fn edit_opt(field_type: &str, value: &str) -> Option<Json> {
    if value.is_empty() {
        None
    } else {
        Some(edit(field_type, value))
    }
}

pub(super) fn put_field(m: &mut Map<String, Json>, key: &str, field_type: &str, value: &str) {
    if let Some(f) = edit_opt(field_type, value) {
        m.insert(key.to_string(), f);
    }
}

pub(super) fn join_nonempty(parts: &[&str], sep: &str) -> String {
    parts
        .iter()
        .filter(|p| !p.trim().is_empty())
        .cloned()
        .collect::<Vec<_>>()
        .join(sep)
}

/// RFC 4648 §6, uppercase, unpadded — what `parse_stored` and every
/// authenticator accept.
pub(super) fn base32_encode(bytes: &[u8]) -> String {
    const ALPHABET: &[u8; 32] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
    let mut out = String::with_capacity(bytes.len().div_ceil(5) * 8);
    let mut bits: u32 = 0;
    let mut nbits: u32 = 0;
    for &b in bytes {
        bits = (bits << 8) | u32::from(b);
        nbits += 8;
        while nbits >= 5 {
            nbits -= 5;
            out.push(ALPHABET[((bits >> nbits) & 0x1f) as usize] as char);
        }
    }
    if nbits > 0 {
        out.push(ALPHABET[((bits << (5 - nbits)) & 0x1f) as usize] as char);
    }
    out
}
