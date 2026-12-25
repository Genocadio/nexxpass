//! Session caches: list items, autofill projections and passkey lookups kept warm while unlocked.

use super::convert::primary_uri;
use super::internal::{load_all_decrypted, StoredRecord};
use super::organization::record_expiry_candidates;
use super::passwords::compute_password_health;
use super::records::{authenticator_subtitle, record_type_name};
use super::types::RecordListItem;
use crate::database::{self};
use crate::vault::header::VaultHeader;
use crate::vault::records as stored;
use crate::vault::records::RecordPlaintext;
use crate::vault::state::{self};

/// The decrypted list of every record, for a view that does not need secrets.
///
/// Two record types project a different value into `RecordListItem::username`
/// so the list never renders a blank subtitle, because this is a view model:
/// the stored record is untouched, and a caller that wants the real field
/// reads [`get_record`].
///
///  - **Identity** keeps its email in `identity.email` rather than in
///    `username` (see [`crate::vault::records::IdentityData`]); the email —
///    or the name, when there is no email — stands in here.
///  - **Authenticator** has no username at all; its `otpauth://` label
///    ("Issuer (account)") is projected instead.
pub(crate) fn project_record_list_item(pt: &stored::RecordPlaintext) -> RecordListItem {
    let is_identity = pt.record_type == stored::RecordType::Identity;
    let is_authenticator = pt.record_type == stored::RecordType::Authenticator;
    let is_passkey = pt.record_type == stored::RecordType::Passkey;
    let subtitle = if is_identity {
        pt.identity
            .as_ref()
            .map(|i| {
                if i.email.is_empty() {
                    i.full_name.clone()
                } else {
                    i.email.clone()
                }
            })
            .unwrap_or_default()
    } else if is_authenticator {
        authenticator_subtitle(pt.login.as_ref().and_then(|l| l.totp.as_deref()))
    } else if let Some(env) = pt.environment.as_ref() {
        // Names and counts only: a list row never shows a value.
        // The default title is already "project · stage": don't say it twice.
        let n = env.entries.iter().filter(|e| !e.disabled).count();
        let count = format!("{n} variable{}", if n == 1 { "" } else { "s" });
        let place = format!("{} · {}", env.project, env.stage);
        if pt.title.trim() == place {
            count
        } else {
            format!("{place} · {count}")
        }
    } else if is_passkey {
        pt.passkey
            .as_ref()
            .map(|p| {
                p.user_name
                    .clone()
                    .filter(|n| !n.is_empty())
                    .unwrap_or_else(|| p.rp_id.clone())
            })
            .unwrap_or_default()
    } else {
        pt.login
            .as_ref()
            .map(|l| l.username.clone())
            .unwrap_or_default()
    };
    RecordListItem {
        uuid: pt.uuid.clone(),
        title: pt.title.clone(),
        username: subtitle,
        updated_at: pt.updated_at,
        record_type: record_type_name(pt.record_type).to_string(),
        card_brand: pt.card.as_ref().and_then(|c| c.brand.clone()),
        has_totp: pt
            .login
            .as_ref()
            .and_then(|l| l.totp.as_deref())
            .is_some_and(|k| !k.is_empty()),
        favorite: pt.favorite,
        archived: pt.archived,
        primary_uri: pt.login.as_ref().and_then(|l| primary_uri(&l.uris)),
        tags: {
            let mut tags = pt.tags.clone();
            if pt.passkey.is_some() && !tags.iter().any(|t| t == "passkey") {
                tags.push("passkey".to_string());
            }
            tags
        },
        notes: pt.notes.clone(),
        folder_uuid: pt.folder_uuid.clone(),
        attachment_count: pt.attachments.len() as i32,
        trashed_at: pt.trashed_at,
    }
}

fn project_autofill_item(pt: &stored::RecordPlaintext) -> state::AutofillProjection {
    state::AutofillProjection {
        uuid: pt.uuid.clone(),
        title: pt.title.clone(),
        record_type: pt.record_type,
        uris: pt.uris.clone(),
        url: pt.url.clone(),
        notes: pt.notes.clone(),
        username: pt
            .login
            .as_ref()
            .map(|l| l.username.clone())
            .unwrap_or_default(),
        card_brand: pt.card.as_ref().and_then(|c| c.brand.clone()),
        favorite: pt.favorite,
    }
}

pub(crate) fn warm_session_caches(session: &state::VaultSession, stored: &[StoredRecord]) {
    if let Ok(mut index) = session.record_index.lock() {
        index.clear();
        for item in stored {
            if let Some(rid) = item.rid {
                index.insert(item.plaintext.uuid.clone(), rid);
            }
        }
    }

    let active_records: Vec<&StoredRecord> = stored
        .iter()
        .filter(|s| s.plaintext.trashed_at.is_none())
        .collect();

    let items: Vec<RecordListItem> = active_records
        .iter()
        .map(|s| project_record_list_item(&s.plaintext))
        .collect();

    let mut trash_items: Vec<RecordListItem> = stored
        .iter()
        .filter(|s| s.plaintext.trashed_at.is_some())
        .map(|s| project_record_list_item(&s.plaintext))
        .collect();
    trash_items.sort_by_key(|a| std::cmp::Reverse(a.trashed_at));

    // Environment records are for the `nxp` CLI only: never offered to a
    // form, a browser or the system credential picker.
    let autofill_proj: Vec<state::AutofillProjection> = active_records
        .iter()
        .filter(|s| s.plaintext.record_type != stored::RecordType::Environment)
        .map(|s| project_autofill_item(&s.plaintext))
        .collect();

    let expiry_proj: Vec<state::ExpiryCandidate> = active_records
        .iter()
        .flat_map(|s| record_expiry_candidates(&s.plaintext))
        .collect();

    let health = compute_password_health(stored);
    let passkeys = stored
        .iter()
        .filter_map(|record| {
            record
                .plaintext
                .passkey
                .as_ref()
                .map(|passkey| state::PasskeyProjection {
                    record_uuid: record.plaintext.uuid.clone(),
                    credential_id: crate::vault::importers::normalize_b64_to_b64u(
                        &passkey.credential_id,
                    ),
                    rp_id: passkey.rp_id.clone(),
                    rp_name: passkey.rp_name.clone(),
                    user_name: passkey.user_name.clone(),
                    user_display_name: passkey.user_display_name.clone(),
                    title: record.plaintext.title.clone(),
                    is_trashed: record.plaintext.trashed_at.is_some(),
                })
        })
        .collect();

    if let Ok(mut guard) = session.list_cache.lock() {
        *guard = Some(items);
    }
    if let Ok(mut guard) = session.trash_cache.lock() {
        *guard = Some(trash_items);
    }
    if let Ok(mut guard) = session.autofill_cache.lock() {
        *guard = Some(autofill_proj);
    }
    if let Ok(mut guard) = session.expiry_cache.lock() {
        *guard = Some(expiry_proj);
    }
    if let Ok(mut guard) = session.health_cache.lock() {
        *guard = Some(health);
    }
    if let Ok(mut guard) = session.passkey_cache.lock() {
        *guard = Some(passkeys);
    }
}

/// Keep the session's projections current after one record changed, instead
/// of dropping them all: a cold cache makes the next list, trash count or
/// autofill query decrypt the whole vault, which is what made the Recently
/// Deleted card and screen lag behind a delete. `record` is the record as now
/// stored, or `None` when it is gone. If any projection is cold they are all
/// dropped (the next read warms them together); the health audit, which
/// compares records with each other, is recomputed on its next read.
pub(crate) fn apply_record_change(
    session: &state::VaultSession,
    uuid: &str,
    record: Option<&RecordPlaintext>,
) {
    let warm = session
        .list_cache
        .lock()
        .map(|g| g.is_some())
        .unwrap_or(false)
        && session
            .trash_cache
            .lock()
            .map(|g| g.is_some())
            .unwrap_or(false)
        && session
            .autofill_cache
            .lock()
            .map(|g| g.is_some())
            .unwrap_or(false)
        && session
            .expiry_cache
            .lock()
            .map(|g| g.is_some())
            .unwrap_or(false);
    if !warm {
        session.invalidate_projection_cache();
        return;
    }
    let live = record.filter(|pt| pt.trashed_at.is_none());
    let trashed = record.filter(|pt| pt.trashed_at.is_some());

    fn upsert<T>(items: &mut Vec<T>, same: impl Fn(&T) -> bool, next: Option<T>) {
        match (items.iter().position(same), next) {
            (Some(i), Some(item)) => items[i] = item,
            (Some(i), None) => {
                items.remove(i);
            }
            (None, Some(item)) => items.push(item),
            (None, None) => {}
        }
    }

    if let Ok(mut guard) = session.list_cache.lock() {
        if let Some(items) = guard.as_mut() {
            upsert(
                items,
                |i| i.uuid == uuid,
                live.map(project_record_list_item),
            );
        }
    }
    if let Ok(mut guard) = session.trash_cache.lock() {
        if let Some(items) = guard.as_mut() {
            // A record trashed just now goes first: `trashed_at` has whole
            // seconds, and the stable sort keeps it ahead of anything
            // trashed in the same second.
            match (items.iter().position(|i| i.uuid == uuid), trashed) {
                (Some(i), Some(pt)) => items[i] = project_record_list_item(pt),
                (Some(i), None) => {
                    items.remove(i);
                }
                (None, Some(pt)) => items.insert(0, project_record_list_item(pt)),
                (None, None) => {}
            }
            items.sort_by_key(|a| std::cmp::Reverse(a.trashed_at));
        }
    }
    if let Ok(mut guard) = session.autofill_cache.lock() {
        if let Some(items) = guard.as_mut() {
            upsert(items, |i| i.uuid == uuid, live.map(project_autofill_item));
        }
    }
    if let Ok(mut guard) = session.expiry_cache.lock() {
        if let Some(items) = guard.as_mut() {
            items.retain(|c| c.uuid != uuid);
            if let Some(pt) = live {
                items.extend(record_expiry_candidates(pt));
            }
        }
    }
    if let Ok(mut guard) = session.health_cache.lock() {
        *guard = None;
    }
}

pub(crate) fn update_passkey_cache_for_record(
    session: &state::VaultSession,
    record_uuid: &str,
    record: Option<&RecordPlaintext>,
) {
    let Ok(mut cache) = session.passkey_cache.lock() else {
        return;
    };
    let Some(passkeys) = cache.as_mut() else {
        return;
    };
    passkeys.retain(|passkey| passkey.record_uuid != record_uuid);
    if let Some((record, passkey)) =
        record.and_then(|record| record.passkey.as_ref().map(|passkey| (record, passkey)))
    {
        passkeys.push(state::PasskeyProjection {
            record_uuid: record.uuid.clone(),
            credential_id: crate::vault::importers::normalize_b64_to_b64u(&passkey.credential_id),
            rp_id: passkey.rp_id.clone(),
            rp_name: passkey.rp_name.clone(),
            user_name: passkey.user_name.clone(),
            user_display_name: passkey.user_display_name.clone(),
            title: record.title.clone(),
            is_trashed: record.trashed_at.is_some(),
        });
    }
}

/// Build the session caches now, if unlock's housekeeping left them cold.
///
/// Unlock ends with `purge_expired_trash()`, which warms the caches only when
/// there was nothing to purge — when it did purge, it invalidates them
/// instead.  Leaving them cold makes the *first* autofill query decrypt every
/// record in the vault, and on a large vault that lands inside the autofill
/// framework's fill budget: the suggestions arrive late or not at all, and the
/// user has to refocus the field (or focus another one and come back) before
/// anything shows.  Warming here moves that cost to the unlock screen, where
/// the user is already waiting.
pub(crate) fn warm_caches_after_unlock() {
    let _ = state::with_session(|session| {
        let cold = session
            .autofill_cache
            .lock()
            .map(|guard| guard.is_none())
            .unwrap_or(true);
        if !cold {
            return Ok(());
        }
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
        warm_session_caches(session, &stored);
        Ok(())
    });
}
