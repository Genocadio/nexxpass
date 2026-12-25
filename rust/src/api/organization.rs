//! Organization helpers: expiry reminders, folders, attachments, dates.

use super::internal::{header_is_v2, load_all_decrypted, now_unix, update_manifest_v2_after_write};
use super::record_cache::warm_session_caches;
use super::sync_merge::capture_sync_base;
use super::types::ExpiringItem;
use crate::database::{self};
use crate::errors::NexxError;
use crate::vault::blobs::{self};
use crate::vault::header::VaultHeader;
use crate::vault::manifest::{ManifestBlobEntry, ManifestEntryV2};
use crate::vault::records as stored;
use crate::vault::records::{encrypt_record_v2, RecordPlaintext};
use crate::vault::state::{self};

/// Cards, passports and licences expiring within `days_ahead` days (expired
/// ones included, with a negative `days_left`). Sorted soonest-first.
///
/// Dates live inside encrypted payloads, so this only works with an unlocked
/// vault — and it never returns anything but identification and a date.
pub fn expiring_records(days_ahead: i32) -> Result<Vec<ExpiringItem>, NexxError> {
    let window = days_ahead.clamp(0, 3650) as i64;
    state::with_session(|session| {
        let candidates = {
            let cached = session
                .expiry_cache
                .lock()
                .ok()
                .and_then(|guard| guard.clone());
            match cached {
                Some(items) => items,
                None => {
                    let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
                    let header_bytes = database::load_header(&conn)?;
                    let header = VaultHeader::from_bytes(&header_bytes)?;
                    let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
                    warm_session_caches(session, &stored);
                    session
                        .expiry_cache
                        .lock()
                        .ok()
                        .and_then(|guard| guard.clone())
                        .unwrap_or_default()
                }
            }
        };

        let mut items: Vec<ExpiringItem> = candidates
            .into_iter()
            .map(|c| {
                let days_left = days_until(c.target_day);
                ExpiringItem {
                    uuid: c.uuid,
                    title: c.title,
                    kind: c.kind,
                    field: c.field,
                    expires_on: c.expires_on,
                    days_left,
                }
            })
            .filter(|i| i.days_left <= window)
            .collect();
        items.sort_by_key(|i| i.days_left);
        Ok(items)
    })
}

/// Trash retention: a trashed record is purged after 30 days.
pub const TRASH_RETENTION_SECONDS: i64 = 30 * 24 * 60 * 60;

/// Require the v2 on-disk format for folders/attachments/trash. A v1 vault is
/// upgraded on unlock by the Flutter layer, so this only fires when migration
/// was deferred or failed.
pub(crate) fn require_v2(header: &VaultHeader) -> Result<(), NexxError> {
    if header_is_v2(header) {
        Ok(())
    } else {
        Err(NexxError::StorageError(
            "This vault uses the v1 format; unlock once to upgrade it.".into(),
        ))
    }
}

/// Decrypt every folder envelope, returning `(fid, plaintext)` pairs.
pub(crate) fn load_folders_decrypted(
    conn: &rusqlite::Connection,
    header_bytes: &[u8],
    dek: &[u8; 32],
) -> Result<Vec<(i64, stored::FolderPlaintext)>, NexxError> {
    let rows = database::load_all_folders(conn)?;
    let mut out = Vec::with_capacity(rows.len());
    for row in &rows {
        let folder = blobs::decrypt_folder(dek, header_bytes, row.fid as u64, &row.envelope)?;
        out.push((row.fid, folder));
    }
    Ok(out)
}

/// Manifest blob entries for a set of attachment ids, reading each row to
/// hash its envelope. Missing rows are an integrity failure, not a silent
/// omission — that is what makes a deleted attachment detectable.
pub(crate) fn attachment_manifest_entries(
    conn: &rusqlite::Connection,
    refs: &[stored::AttachmentRef],
) -> Result<Vec<ManifestBlobEntry>, NexxError> {
    let mut out = Vec::with_capacity(refs.len());
    for r in refs {
        let envelope =
            database::load_attachment(conn, r.aid as i64)?.ok_or(NexxError::AttachmentNotFound)?;
        out.push(ManifestBlobEntry {
            id: r.aid,
            envelope_hash: blake3::hash(&envelope).to_hex().to_string(),
        });
    }
    Ok(out)
}

/// Re-encrypt a record's payload under its existing `rid`, then replace its
/// manifest entry (including the attachment refs that entry must vouch for).
///
/// Used by every mutation that keeps the row id stable: edits, trash/restore,
/// attachment add/remove, and folder reassignment.
pub(crate) fn rewrite_record_v2(
    conn: &rusqlite::Connection,
    dek: &[u8; 32],
    header_bytes: &[u8],
    rid: i64,
    pt: &RecordPlaintext,
) -> Result<(), NexxError> {
    // A local edit of a synced record: remember what it looked like when it
    // was last synced, so a later pull can merge field by field against it.
    capture_sync_base(conn, dek, header_bytes, rid, &pt.uuid);
    rewrite_record_v2_synced(conn, dek, header_bytes, rid, pt)
}

/// `rewrite_record_v2` for writes that come from sync itself (pull imports,
/// merges, attachment bookkeeping). These are not local edits, so they never
/// capture a merge base.
pub(crate) fn rewrite_record_v2_synced(
    conn: &rusqlite::Connection,
    dek: &[u8; 32],
    header_bytes: &[u8],
    rid: i64,
    pt: &RecordPlaintext,
) -> Result<(), NexxError> {
    let envelope = encrypt_record_v2(dek, header_bytes, rid as u64, pt)?;
    database::update_envelope(conn, rid, &envelope)?;
    let hash = blake3::hash(&envelope).to_hex().to_string();
    let attachments = attachment_manifest_entries(conn, &pt.attachments)?;
    update_manifest_v2_after_write(conn, dek, header_bytes, |manifest| {
        manifest.entries.retain(|e| e.rid != rid as u64);
        manifest.entries.push(ManifestEntryV2 {
            rid: rid as u64,
            envelope_hash: hash.clone(),
            attachments,
        });
    })
}

/// Sanitise a user-supplied file name: base name only, length-capped, and
/// never empty.
pub(crate) fn sanitize_filename(raw: &str) -> String {
    let base = raw
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or("file")
        .trim()
        .trim_start_matches('.');
    let name: String = base.chars().filter(|c| !c.is_control()).take(200).collect();
    if name.is_empty() {
        "attachment".to_string()
    } else {
        name
    }
}

/// Days since 1970-01-01 for a proleptic Gregorian date (Howard Hinnant's
/// `days_from_civil`). Valid for any date this app can store.
pub(crate) fn days_from_civil(y: i64, m: u32, d: u32) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400; // [0, 399]
    let mp = ((m + 9) % 12) as i64; // Mar=0 .. Feb=11
    let doy = (153 * mp + 2) / 5 + d as i64 - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146097 + doe - 719468
}

/// Inverse of [`days_from_civil`].
pub(crate) fn civil_from_days(z: i64) -> (i64, u32, u32) {
    let z = z + 719468;
    let era = if z >= 0 { z } else { z - 146096 } / 146097;
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let m = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    (if m <= 2 { y + 1 } else { y }, m, d)
}

/// Parse a strict ISO-8601 `YYYY-MM-DD` date (no time component).
pub(crate) fn parse_iso_date(raw: &str) -> Option<(i64, u32, u32)> {
    let s = raw.trim();
    let mut parts = s.split('-');
    let y: i64 = parts.next()?.parse().ok()?;
    let m: u32 = parts.next()?.parse().ok()?;
    let d: u32 = parts.next()?.parse().ok()?;
    if parts.next().is_some() || !(1..=12).contains(&m) || !(1..=31).contains(&d) {
        return None;
    }
    Some((y, m, d))
}

/// Format a civil date as `YYYY-MM-DD`.
pub(crate) fn iso_date(y: i64, m: u32, d: u32) -> String {
    format!("{:04}-{:02}-{:02}", y, m, d)
}

/// Last day of an expiry month, as a day number since the epoch.
/// February is treated as 29 days: a card expiring "02/28" is valid through
/// the end of the month.
pub(crate) fn expiry_month_end_days(year: i64, month: u32) -> i64 {
    let (ny, nm) = if month >= 12 {
        (year + 1, 1)
    } else {
        (year, month + 1)
    };
    days_from_civil(ny, nm, 1) - 1
}

/// Days from today until a date, negative once it has passed.
fn days_until(days: i64) -> i64 {
    days - now_unix().div_euclid(86_400)
}

/// The expiry candidates a record carries, independent of the current time.
pub(crate) fn record_expiry_candidates(pt: &RecordPlaintext) -> Vec<state::ExpiryCandidate> {
    let mut out = Vec::new();
    if let Some(card) = pt.card.as_ref() {
        if let (Some(m), Some(y)) = (card.exp_month, card.exp_year) {
            if (1..=12).contains(&m) && (1970..=9999).contains(&y) {
                let days = expiry_month_end_days(y as i64, m);
                let (dy, dm, dd) = civil_from_days(days);
                out.push(state::ExpiryCandidate {
                    uuid: pt.uuid.clone(),
                    title: pt.title.clone(),
                    kind: "card".into(),
                    field: "expiry".into(),
                    expires_on: iso_date(dy, dm, dd),
                    target_day: days,
                });
            }
        }
    }
    if let Some(id) = pt.identity.as_ref() {
        if let Some((y, m, d)) = parse_iso_date(&id.passport_expiry_date) {
            let days = days_from_civil(y, m, d);
            out.push(state::ExpiryCandidate {
                uuid: pt.uuid.clone(),
                title: pt.title.clone(),
                kind: "passport".into(),
                field: "expiry".into(),
                expires_on: iso_date(y, m, d),
                target_day: days,
            });
        }
        if let Some((y, m, d)) = parse_iso_date(&id.license_expiry_date) {
            let days = days_from_civil(y, m, d);
            out.push(state::ExpiryCandidate {
                uuid: pt.uuid.clone(),
                title: pt.title.clone(),
                kind: "license".into(),
                field: "expiry".into(),
                expires_on: iso_date(y, m, d),
                target_day: days,
            });
        }
    }
    out
}

/// Delete every attachment row a record owns. Used by permanent purge.
pub(crate) fn delete_record_attachments(
    conn: &rusqlite::Connection,
    pt: &RecordPlaintext,
) -> Result<(), NexxError> {
    for r in &pt.attachments {
        database::delete_attachment_row(conn, r.aid as i64)?;
    }
    Ok(())
}
