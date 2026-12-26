//! Import duplicate keys and field merging.

use super::convert::primary_uri;
use super::records::record_type_name;
use crate::errors::NexxError;
use crate::vault::importers::ImportedRecord;
use crate::vault::records as stored;
use crate::vault::records::RecordPlaintext;

/// Normalise a URL down to the part that makes two links "the same": lowercase,
/// trailing slashes stripped. Scheme differences (`https` vs `http`) are kept —
/// a different scheme is still a different site in practice.
fn normalize_url(raw: Option<&str>) -> String {
    let mut u = raw.unwrap_or_default().trim().to_lowercase();
    while u.len() > "https:".len() && u.ends_with('/') {
        u.pop();
    }
    u
}

/// The username a record is filed under: its login username, or the identity /
/// cardholder it belongs to. Used so a Card never misses its own twin.
pub(crate) fn canonical_username(
    username: &str,
    identity: Option<&stored::IdentityData>,
    card: Option<&stored::CardData>,
) -> String {
    if !username.trim().is_empty() {
        return username.trim().to_string();
    }
    if let Some(i) = identity {
        if !i.email.trim().is_empty() {
            return i.email.trim().to_string();
        }
        if !i.full_name.trim().is_empty() {
            return i.full_name.trim().to_string();
        }
    }
    if let Some(c) = card {
        if !c.cardholder_name.trim().is_empty() {
            return c.cardholder_name.trim().to_string();
        }
    }
    String::new()
}

pub(crate) fn record_url(pt: &RecordPlaintext) -> Option<String> {
    pt.url
        .clone()
        .filter(|u| !u.trim().is_empty())
        .or_else(|| pt.login.as_ref().and_then(|l| primary_uri(&l.uris)))
        .or_else(|| primary_uri(&pt.uris))
}

pub(crate) fn display_username(pt: &RecordPlaintext) -> String {
    let login_user = pt
        .login
        .as_ref()
        .map(|l| l.username.as_str())
        .unwrap_or_default();
    canonical_username(login_user, pt.identity.as_ref(), pt.card.as_ref())
}

/// Identity used to decide whether an incoming record already exists:
/// record type + title + username + url, all normalised. The type is part of
/// the key so a Card never matches a Login that happens to share a title.
pub(crate) fn import_dedupe_key(
    record_type: stored::RecordType,
    title: &str,
    username: &str,
    url: Option<&str>,
) -> String {
    format!(
        "{}|{}|{}|{}",
        record_type_name(record_type),
        title.trim().to_lowercase(),
        username.trim().to_lowercase(),
        normalize_url(url),
    )
}

pub(crate) fn incoming_username(rec: &ImportedRecord) -> String {
    let login_user = rec
        .login
        .as_ref()
        .map(|l| l.username.as_str())
        .unwrap_or(rec.username.as_str());
    canonical_username(login_user, rec.identity.as_ref(), rec.card.as_ref())
}

pub(crate) fn incoming_url(rec: &ImportedRecord) -> Option<String> {
    rec.url
        .clone()
        .filter(|u| !u.trim().is_empty())
        .or_else(|| primary_uri(&rec.uris))
}

pub(crate) fn incoming_key(rec: &ImportedRecord) -> String {
    import_dedupe_key(
        rec.record_type,
        &rec.title,
        &incoming_username(rec),
        incoming_url(rec).as_deref(),
    )
}

pub(crate) fn existing_key(pt: &RecordPlaintext) -> String {
    import_dedupe_key(
        pt.record_type,
        &pt.title,
        &display_username(pt),
        record_url(pt).as_deref(),
    )
}

/// Looser identity for the first fallback pass of duplicate detection: the
/// same record type + title + username whatever the URL says. An export often
/// carries a different spelling of the same account's site (SSO host vs
/// apex, rpId vs full URL) — keying on it exactly would import a second copy
/// beside the record it matches.
pub(crate) fn title_user_key(
    record_type: stored::RecordType,
    title: &str,
    username: &str,
) -> String {
    format!(
        "{}|{}|{}",
        record_type_name(record_type),
        title.trim().to_lowercase(),
        username.trim().to_lowercase(),
    )
}

/// Looser identity the other way round: the same record type + username +
/// URL whatever the title says, so a renamed title still finds its twin.
/// Refuses to produce a key unless both halves are present — an empty
/// username would match every record on the site.
pub(crate) fn user_url_key(
    record_type: stored::RecordType,
    username: &str,
    url: Option<&str>,
) -> Option<String> {
    let username = username.trim().to_lowercase();
    let url = normalize_url(url);
    if username.is_empty() || url.is_empty() {
        return None;
    }
    Some(format!(
        "{}|{}|{}",
        record_type_name(record_type),
        username,
        url,
    ))
}

/// `true` when the newer side of a merge has nothing to say about this field,
/// so the older side's populated value survives. This is what stops an import
/// line missing `notes` from blanking the notes you already typed.
fn json_is_empty(v: &serde_json::Value) -> bool {
    match v {
        serde_json::Value::Null => true,
        serde_json::Value::Bool(b) => !b,
        serde_json::Value::Number(n) => n.as_f64().map(|f| f == 0.0).unwrap_or(false),
        serde_json::Value::String(s) => s.trim().is_empty(),
        serde_json::Value::Array(a) => a.is_empty(),
        serde_json::Value::Object(o) => o.is_empty(),
    }
}

/// Concatenate two JSON lists without repeating entries. `uris` compare on the
/// `uri` property (each entry carries a `type`/`match` too), everything else
/// compares whole values (that's the `tags` case).
fn union_json_lists(
    newer: &[serde_json::Value],
    older: &[serde_json::Value],
    key: &str,
) -> serde_json::Value {
    let mut out: Vec<serde_json::Value> = newer.to_vec();
    for ov in older {
        let dup = out.iter().any(|x| {
            if key == "uris" {
                x.get("uri") == ov.get("uri")
            } else {
                x == ov
            }
        });
        if !dup {
            out.push(ov.clone());
        }
    }
    serde_json::Value::Array(out)
}

/// Recursive field-by-field merge: `newer` wins, unless it is empty.
fn merge_fields(
    newer: &serde_json::Value,
    older: &serde_json::Value,
    key: &str,
) -> serde_json::Value {
    match (newer, older) {
        (serde_json::Value::Object(n), serde_json::Value::Object(o)) => {
            let mut out = serde_json::Map::new();
            for (k, ov) in o {
                out.insert(k.clone(), ov.clone());
            }
            for (k, nv) in n {
                let ov = o.get(k).cloned().unwrap_or(serde_json::Value::Null);
                out.insert(k.clone(), merge_fields(nv, &ov, k));
            }
            serde_json::Value::Object(out)
        }
        (serde_json::Value::Array(n), serde_json::Value::Array(o))
            if key == "uris" || key == "tags" =>
        {
            union_json_lists(n, o, key)
        }
        (n, o) => {
            if json_is_empty(n) {
                o.clone()
            } else {
                n.clone()
            }
        }
    }
}

/// Fold an incoming record into an existing one.
///
/// Newest `updated_at` decides, **field by field**: each field takes the newer
/// side's value, except where that value is empty — an absent note never erases
/// a written one. Identity and curation are pinned afterwards so a merge can
/// never move, re-identify or un-shelve a record.
pub(crate) fn merge_plaintext(
    existing: &RecordPlaintext,
    incoming: &RecordPlaintext,
) -> Result<RecordPlaintext, NexxError> {
    let incoming_newer = incoming.updated_at > existing.updated_at;
    let e_val = serde_json::to_value(existing)
        .map_err(|e| NexxError::StorageError(format!("merge (existing): {e}")))?;
    let i_val = serde_json::to_value(incoming)
        .map_err(|e| NexxError::StorageError(format!("merge (incoming): {e}")))?;
    let (newer, older) = if incoming_newer {
        (&i_val, &e_val)
    } else {
        (&e_val, &i_val)
    };
    let merged = merge_fields(newer, older, "");

    let mut out: RecordPlaintext = serde_json::from_value(merged)
        .map_err(|e| NexxError::StorageError(format!("merge (decode): {e}")))?;

    out.schema_version = stored::RECORD_SCHEMA_VERSION;
    out.uuid = existing.uuid.clone();
    out.record_type = existing.record_type;
    out.created_at = existing.created_at;
    out.updated_at = existing.updated_at.max(incoming.updated_at);
    out.folder_uuid = existing.folder_uuid.clone();
    out.trashed_at = existing.trashed_at;
    out.attachments = existing.attachments.clone();
    out.favorite = existing.favorite || incoming.favorite;
    out.archived = existing.archived;
    Ok(out)
}
