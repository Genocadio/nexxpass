//! Three-way, field-level merge of a record's concurrent edits.
//!
//! When a pull brings a remote version of a record that also has an unsynced
//! local edit, the two are merged against their common ancestor (`base`, the
//! last version this device synced) part by part instead of one side
//! replacing the other:
//!
//! * A part changed on one side only takes that side's value.
//! * A part changed on both sides to the same value takes it.
//! * A part changed on both sides to different values is a **conflict**: the
//!   local value is kept (the user just typed it) and the caller preserves the
//!   remote version as a conflict copy, so nothing is lost.
//!
//! Parts are the record's top-level fields, except that `login` is split so
//! the credential (username, password, TOTP, second password) moves as one
//! part and every other login field is its own. `tags` merge as a set and
//! `password_history` as a union, so neither ever conflicts.
//!
//! Without a base (an edit made before this device kept one), no part can be
//! attributed to a side: every differing part is a conflict, which keeps the
//! local record and copies the remote one, the same as the push-conflict path.
//!
//! The merge is a pure function of its inputs.

use serde_json::{Map, Value};

use crate::errors::NexxError;
use crate::vault::records::RecordPlaintext;

/// Credential fields of `login` that only make sense together.
const CREDENTIAL_FIELDS: [&str; 4] = ["username", "password", "totp", "second_password"];

/// Fields that are metadata rather than user data; resolved without conflicts.
const METADATA_FIELDS: [&str; 4] = ["uuid", "created_at", "updated_at", "schema_version"];

/// Result of a three-way merge.
#[derive(Debug)]
pub struct MergeOutcome {
    pub merged: RecordPlaintext,
    /// At least one part was changed differently on both sides; the remote
    /// version must be preserved separately.
    pub conflicted: bool,
    /// `merged.attachments` is the remote list (only the remote side changed
    /// it). Its `aid`s are not local row ids: the caller must store the local
    /// list and let the attachment pull adopt the remote one.
    pub attachments_from_remote: bool,
}

/// Merge `local` and `remote` against their common ancestor `base`.
pub fn three_way_merge(
    base: Option<&RecordPlaintext>,
    local: &RecordPlaintext,
    remote: &RecordPlaintext,
) -> Result<MergeOutcome, NexxError> {
    let l = to_object(local)?;
    let r = to_object(remote)?;
    let b = base.map(to_object).transpose()?;
    let mut conflicted = false;
    let mut attachments_from_remote = false;
    let mut out = Map::new();

    for key in union_keys(&[Some(&l), Some(&r), b.as_ref()]) {
        let lv = l.get(&key).cloned().unwrap_or(Value::Null);
        let rv = r.get(&key).cloned().unwrap_or(Value::Null);
        let bv = b
            .as_ref()
            .map(|b| b.get(&key).cloned().unwrap_or(Value::Null));
        let merged = match key.as_str() {
            k if METADATA_FIELDS.contains(&k) => merge_metadata(k, lv, rv),
            "attachments" => {
                // Attachment refs carry a device-local row id (`aid`); only
                // the synced identity matters when comparing.
                let (sl, sr) = (strip_aid(&lv), strip_aid(&rv));
                if sl == sr {
                    lv
                } else {
                    match bv.as_ref().map(strip_aid) {
                        Some(sb) if sb == sl => {
                            // Only the remote side changed them. The caller
                            // fetches the blobs through the normal pull path.
                            attachments_from_remote = true;
                            rv
                        }
                        Some(sb) if sb == sr => lv,
                        _ => {
                            conflicted = true;
                            lv
                        }
                    }
                }
            }
            "tags" => merge_string_set(bv.as_ref(), &lv, &rv),
            "password_history" => merge_history(&lv, &rv),
            "login" => merge_login(bv.as_ref(), lv, rv, &mut conflicted),
            "environment" => merge_environment(bv.as_ref(), lv, rv, &mut conflicted),
            _ => resolve(bv.as_ref(), lv, rv, &mut conflicted),
        };
        out.insert(key, merged);
    }

    let mut merged: RecordPlaintext = serde_json::from_value(Value::Object(out))?;
    if conflicted {
        keep_superseded_password(&mut merged, remote);
    }
    Ok(MergeOutcome {
        merged,
        conflicted,
        attachments_from_remote,
    })
}

/// Whether `merged` holds nothing `remote` lacks, apart from when things
/// happened: `updated_at`, `login.password_changed_at` and the times in
/// `password_history`. Two devices that save the same password a second apart
/// stamp different times; that alone is no reason to push the record again.
pub fn adds_nothing_to(
    merged: &RecordPlaintext,
    remote: &RecordPlaintext,
) -> Result<bool, NexxError> {
    Ok(without_times(merged)? == without_times(remote)?)
}

fn without_times(pt: &RecordPlaintext) -> Result<Map<String, Value>, NexxError> {
    let mut obj = to_object(pt)?;
    obj.remove("updated_at");
    if let Some(Value::Object(login)) = obj.get_mut("login") {
        login.remove("password_changed_at");
    }
    if let Some(Value::Array(history)) = obj.get_mut("password_history") {
        let mut passwords: Vec<Value> = history
            .iter()
            .filter_map(|e| e.get("password").cloned())
            .collect();
        passwords.sort_by(|a, b| a.as_str().cmp(&b.as_str()));
        passwords.dedup();
        *history = passwords;
    }
    Ok(obj)
}

fn to_object(pt: &RecordPlaintext) -> Result<Map<String, Value>, NexxError> {
    match serde_json::to_value(pt)? {
        Value::Object(map) => Ok(map),
        _ => Err(NexxError::CryptoError("Record is not an object".into())),
    }
}

fn union_keys(maps: &[Option<&Map<String, Value>>]) -> Vec<String> {
    let mut keys: Vec<String> = Vec::new();
    for map in maps.iter().flatten() {
        for key in map.keys() {
            if !keys.contains(key) {
                keys.push(key.clone());
            }
        }
    }
    keys
}

/// The core rule for one part.
fn resolve(base: Option<&Value>, local: Value, remote: Value, conflicted: &mut bool) -> Value {
    if local == remote {
        return local;
    }
    match base {
        Some(b) if *b == local => remote,
        Some(b) if *b == remote => local,
        _ => {
            *conflicted = true;
            local
        }
    }
}

fn merge_metadata(key: &str, local: Value, remote: Value) -> Value {
    match key {
        "created_at" => min_int(local, remote),
        "updated_at" | "schema_version" => max_int(local, remote),
        _ => local, // uuid: identical by construction
    }
}

fn min_int(a: Value, b: Value) -> Value {
    match (a.as_i64(), b.as_i64()) {
        (Some(x), Some(y)) => Value::from(x.min(y)),
        (Some(_), None) => a,
        _ => b,
    }
}

fn max_int(a: Value, b: Value) -> Value {
    match (a.as_i64(), b.as_i64()) {
        (Some(x), Some(y)) => Value::from(x.max(y)),
        (Some(_), None) => a,
        _ => b,
    }
}

fn strip_aid(value: &Value) -> Value {
    match value {
        Value::Array(items) => Value::Array(
            items
                .iter()
                .map(|item| match item {
                    Value::Object(map) => {
                        let mut map = map.clone();
                        map.remove("aid");
                        Value::Object(map)
                    }
                    other => other.clone(),
                })
                .collect(),
        ),
        other => other.clone(),
    }
}

fn strings(value: &Value) -> Vec<String> {
    value
        .as_array()
        .map(|items| {
            items
                .iter()
                .filter_map(|v| v.as_str().map(str::to_string))
                .collect()
        })
        .unwrap_or_default()
}

/// Set merge: an element added on either side is kept, one removed on either
/// side (relative to base) is dropped. Order follows local, then remote.
fn merge_string_set(base: Option<&Value>, local: &Value, remote: &Value) -> Value {
    let l = strings(local);
    let r = strings(remote);
    let b = base.map(strings);
    let mut out: Vec<String> = Vec::new();
    for item in l.iter().chain(r.iter()) {
        if out.contains(item) {
            continue;
        }
        let in_l = l.contains(item);
        let in_r = r.contains(item);
        let keep = match &b {
            Some(b) if b.contains(item) => in_l && in_r,
            _ => true,
        };
        if keep {
            out.push(item.clone());
        }
    }
    Value::Array(out.into_iter().map(Value::String).collect())
}

/// Union of both histories, de-duplicated, newest first by `changed_at`.
fn merge_history(local: &Value, remote: &Value) -> Value {
    let mut out: Vec<Value> = Vec::new();
    for entry in local
        .as_array()
        .into_iter()
        .flatten()
        .chain(remote.as_array().into_iter().flatten())
    {
        if !out.contains(entry) {
            out.push(entry.clone());
        }
    }
    out.sort_by_key(|e| std::cmp::Reverse(e.get("changed_at").and_then(Value::as_i64)));
    Value::Array(out)
}

/// Environment records merge per variable: one device adding `STRIPE_KEY`
/// while another edits `REDIS_URL` keeps both; a variable deleted on one side
/// and untouched on the other is removed; two different edits to the same
/// variable keep the local one and mark the record conflicted. Order follows
/// the local side, with variables new on the remote side appended.
fn merge_environment(
    base: Option<&Value>,
    local: Value,
    remote: Value,
    conflicted: &mut bool,
) -> Value {
    let (Value::Object(l), Value::Object(r)) = (&local, &remote) else {
        return resolve(base, local, remote, conflicted);
    };
    let b = match base {
        Some(Value::Object(b)) => Some(b),
        _ => None,
    };
    let mut out = Map::new();
    for key in union_keys(&[Some(l), Some(r), b]) {
        let lv = l.get(&key).cloned().unwrap_or(Value::Null);
        let rv = r.get(&key).cloned().unwrap_or(Value::Null);
        let bv = b.map(|b| b.get(&key).cloned().unwrap_or(Value::Null));
        let merged = if key == "entries" {
            merge_env_entries(bv.as_ref(), &lv, &rv, conflicted)
        } else {
            resolve(bv.as_ref(), lv, rv, conflicted)
        };
        out.insert(key, merged);
    }
    Value::Object(out)
}

fn merge_env_entries(
    base: Option<&Value>,
    local: &Value,
    remote: &Value,
    conflicted: &mut bool,
) -> Value {
    fn by_key(v: Option<&Value>) -> Vec<(String, Value)> {
        v.and_then(Value::as_array)
            .map(|list| {
                list.iter()
                    .filter_map(|e| {
                        let k = e.get("key")?.as_str()?.to_string();
                        Some((k, e.clone()))
                    })
                    .collect()
            })
            .unwrap_or_default()
    }
    let (l, r) = (by_key(Some(local)), by_key(Some(remote)));
    // With no common ancestor every difference is a conflict, as elsewhere.
    let b = base.map(|b| by_key(Some(b)));
    let find = |list: &[(String, Value)], k: &str| {
        list.iter()
            .find(|(key, _)| key == k)
            .map(|(_, v)| v.clone())
            .unwrap_or(Value::Null)
    };
    let mut order: Vec<String> = l.iter().map(|(k, _)| k.clone()).collect();
    for (k, _) in &r {
        if !order.contains(k) {
            order.push(k.clone());
        }
    }
    let mut out = Vec::new();
    for k in order {
        let bv = b.as_ref().map(|b| find(b, &k));
        let merged = resolve(bv.as_ref(), find(&l, &k), find(&r, &k), conflicted);
        if !merged.is_null() {
            out.push(merged);
        }
    }
    Value::Array(out)
}

fn merge_login(base: Option<&Value>, local: Value, remote: Value, conflicted: &mut bool) -> Value {
    let (Value::Object(l), Value::Object(r)) = (&local, &remote) else {
        return resolve(base, local, remote, conflicted);
    };
    // A base without a login object cannot attribute login sub-fields.
    let b = match base {
        Some(Value::Object(b)) => Some(b),
        Some(_) => None,
        None => None,
    };
    let pick = |map: &Map<String, Value>| -> Value {
        let mut cred = Map::new();
        for f in CREDENTIAL_FIELDS {
            cred.insert(f.to_string(), map.get(f).cloned().unwrap_or(Value::Null));
        }
        Value::Object(cred)
    };
    let mut out = Map::new();
    let cred = resolve(b.map(pick).as_ref(), pick(l), pick(r), conflicted);
    if let Value::Object(cred) = cred {
        out.extend(cred);
    }
    let base_obj = b.cloned();
    for key in union_keys(&[Some(l), Some(r), base_obj.as_ref()]) {
        if CREDENTIAL_FIELDS.contains(&key.as_str()) {
            continue;
        }
        let lv = l.get(&key).cloned().unwrap_or(Value::Null);
        let rv = r.get(&key).cloned().unwrap_or(Value::Null);
        let bv = b.map(|b| b.get(&key).cloned().unwrap_or(Value::Null));
        let merged = if key == "password_changed_at" {
            // Travels with whichever password won.
            if out.get("password") == l.get("password") {
                lv
            } else {
                rv
            }
        } else {
            resolve(bv.as_ref(), lv, rv, conflicted)
        };
        out.insert(key, merged);
    }
    // Drop keys that were absent on both sides (null placeholders).
    out.retain(|k, v| !(v.is_null() && !l.contains_key(k) && !r.contains_key(k)));
    Value::Object(out)
}

/// On a conflict the local password wins; keep the remote one in history so
/// it is never lost.
fn keep_superseded_password(merged: &mut RecordPlaintext, remote: &RecordPlaintext) {
    let (Some(remote_login), Some(merged_login)) = (&remote.login, &merged.login) else {
        return;
    };
    let lost = remote_login.password.clone();
    if lost.is_empty() || lost == merged_login.password {
        return;
    }
    if merged.password_history.iter().any(|h| h.password == lost) {
        return;
    }
    merged.password_history.insert(
        0,
        crate::vault::records::PasswordHistoryEntry {
            password: lost,
            changed_at: remote.updated_at,
        },
    );
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::vault::records::{LoginData, PasswordHistoryEntry, RecordPlaintext};

    fn rec(title: &str, user: &str, pass: &str) -> RecordPlaintext {
        let mut login = LoginData::default();
        login.username = user.into();
        login.password = pass.into();
        let mut r = RecordPlaintext::default();
        r.uuid = "00000000-0000-4000-8000-000000000001".into();
        r.title = title.into();
        r.created_at = 100;
        r.updated_at = 100;
        r.login = Some(login);
        r
    }

    #[test]
    fn a_merge_differing_only_in_times_adds_nothing() {
        let mut remote = rec("Mail", "me", "same");
        remote.updated_at = 1_000;
        remote.login.as_mut().unwrap().password_changed_at = Some(1_000);
        remote.password_history = vec![PasswordHistoryEntry {
            password: "old".into(),
            changed_at: 1_000,
        }];
        let mut merged = remote.clone();
        merged.updated_at = 1_001;
        merged.login.as_mut().unwrap().password_changed_at = Some(1_001);
        merged.password_history.insert(
            0,
            PasswordHistoryEntry {
                password: "old".into(),
                changed_at: 1_001,
            },
        );
        assert!(adds_nothing_to(&merged, &remote).unwrap());

        merged.password_history.push(PasswordHistoryEntry {
            password: "older".into(),
            changed_at: 900,
        });
        assert!(
            !adds_nothing_to(&merged, &remote).unwrap(),
            "a password only this device knew"
        );
        merged.password_history.pop();
        merged.notes = Some("local note".into());
        assert!(!adds_nothing_to(&merged, &remote).unwrap());
    }

    #[test]
    fn disjoint_edits_combine_without_conflict() {
        let base = rec("Mail", "me", "old");
        let mut local = base.clone();
        local.login.as_mut().unwrap().password = "new-local".into();
        local.updated_at = 200;
        let mut remote = base.clone();
        remote.notes = Some("remote note".into());
        remote.updated_at = 300;

        let out = three_way_merge(Some(&base), &local, &remote).unwrap();
        assert!(!out.conflicted);
        assert_eq!(out.merged.login.as_ref().unwrap().password, "new-local");
        assert_eq!(out.merged.notes.as_deref(), Some("remote note"));
        assert_eq!(out.merged.updated_at, 300);
        assert_eq!(out.merged.created_at, 100);
    }

    #[test]
    fn same_part_edits_conflict_keep_local_and_preserve_remote_password() {
        let base = rec("Mail", "me", "old");
        let mut local = base.clone();
        local.login.as_mut().unwrap().password = "local-pw".into();
        let mut remote = base.clone();
        remote.login.as_mut().unwrap().password = "remote-pw".into();
        remote.updated_at = 500;

        let out = three_way_merge(Some(&base), &local, &remote).unwrap();
        assert!(out.conflicted);
        assert_eq!(out.merged.login.as_ref().unwrap().password, "local-pw");
        assert!(out
            .merged
            .password_history
            .iter()
            .any(|h| h.password == "remote-pw"));
    }

    #[test]
    fn identical_edits_on_both_sides_do_not_conflict() {
        let base = rec("Mail", "me", "old");
        let mut local = base.clone();
        local.title = "Same".into();
        let mut remote = base.clone();
        remote.title = "Same".into();
        let out = three_way_merge(Some(&base), &local, &remote).unwrap();
        assert!(!out.conflicted);
        assert_eq!(out.merged.title, "Same");
    }

    #[test]
    fn tags_merge_as_a_set() {
        let mut base = rec("t", "u", "p");
        base.tags = vec!["a".into(), "b".into()];
        let mut local = base.clone();
        local.tags = vec!["a".into(), "c".into()]; // removed b, added c
        let mut remote = base.clone();
        remote.tags = vec!["a".into(), "b".into(), "d".into()]; // added d
        let out = three_way_merge(Some(&base), &local, &remote).unwrap();
        assert!(!out.conflicted);
        assert_eq!(out.merged.tags, vec!["a", "c", "d"]);
    }

    #[test]
    fn without_base_any_difference_is_a_conflict_and_local_wins() {
        let local = rec("Local", "me", "p");
        let remote = rec("Remote", "me", "p");
        let out = three_way_merge(None, &local, &remote).unwrap();
        assert!(out.conflicted);
        assert_eq!(out.merged.title, "Local");
    }

    #[test]
    fn without_base_identical_records_do_not_conflict() {
        let local = rec("Same", "me", "p");
        let mut remote = local.clone();
        remote.updated_at = 999;
        let out = three_way_merge(None, &local, &remote).unwrap();
        assert!(!out.conflicted);
        assert_eq!(out.merged.updated_at, 999);
    }

    #[test]
    fn remote_only_change_is_taken_wholesale() {
        let base = rec("Mail", "me", "old");
        let local = base.clone();
        let mut remote = base.clone();
        remote.login.as_mut().unwrap().username = "you".into();
        remote.login.as_mut().unwrap().password = "rotated".into();
        let out = three_way_merge(Some(&base), &local, &remote).unwrap();
        assert!(!out.conflicted);
        let login = out.merged.login.as_ref().unwrap();
        assert_eq!(login.username, "you");
        assert_eq!(login.password, "rotated");
    }

    /// Small deterministic generator, so the property test needs no new crate.
    struct Lcg(u64);
    impl Lcg {
        fn next(&mut self) -> u64 {
            self.0 = self
                .0
                .wrapping_mul(6364136223846793005)
                .wrapping_add(1442695040888963407);
            self.0 >> 33
        }
        fn pick<'a>(&mut self, xs: &'a [&'a str]) -> &'a str {
            xs[(self.next() as usize) % xs.len()]
        }
    }

    /// Properties checked over many random edit pairs:
    /// 1. Merging is symmetric in which parts change (no edit is lost unless
    ///    it conflicts, and a conflict is always reported).
    /// 2. A side that made no change never overrides the other.
    /// 3. merge(base, x, x) == x with no conflict.
    #[test]
    fn property_no_silent_loss() {
        let titles = ["A", "B", "C"];
        let users = ["u1", "u2"];
        let pws = ["p1", "p2", "p3"];
        let notes = ["", "n1", "n2"];
        let mut rng = Lcg(0x5eed);
        for _ in 0..2000 {
            let mut base = rec(rng.pick(&titles), rng.pick(&users), rng.pick(&pws));
            base.notes = Some(rng.pick(&notes).into());
            let mutate = |rng: &mut Lcg, r: &RecordPlaintext| {
                let mut x = r.clone();
                if rng.next().is_multiple_of(2) {
                    x.title = rng.pick(&titles).into();
                }
                if rng.next().is_multiple_of(2) {
                    x.login.as_mut().unwrap().password = rng.pick(&pws).into();
                }
                if rng.next().is_multiple_of(2) {
                    x.notes = Some(rng.pick(&notes).into());
                }
                x
            };
            let local = mutate(&mut rng, &base);
            let remote = mutate(&mut rng, &base);
            let out = three_way_merge(Some(&base), &local, &remote).unwrap();
            let m = &out.merged;

            // Every part that only one side changed shows that side's value.
            if local.title != base.title && remote.title == base.title {
                assert_eq!(m.title, local.title);
            }
            if remote.title != base.title && local.title == base.title {
                assert_eq!(m.title, remote.title);
            }
            if remote.notes != base.notes && local.notes == base.notes {
                assert_eq!(m.notes, remote.notes);
            }
            let lp = &local.login.as_ref().unwrap().password;
            let rp = &remote.login.as_ref().unwrap().password;
            let bp = &base.login.as_ref().unwrap().password;
            if rp != bp && lp == bp {
                assert_eq!(&m.login.as_ref().unwrap().password, rp);
            }
            // A both-sides change to different values is reported, and the
            // losing remote password is kept in history.
            if lp != bp && rp != bp && lp != rp {
                assert!(out.conflicted);
                assert!(m.password_history.iter().any(|h| &h.password == rp));
            }
            if !out.conflicted {
                // Without a conflict, merging is order-independent.
                let swapped = three_way_merge(Some(&base), &remote, &local).unwrap();
                assert!(!swapped.conflicted);
                assert_eq!(
                    serde_json::to_value(&swapped.merged).unwrap(),
                    serde_json::to_value(m).unwrap()
                );
            }
            let same = three_way_merge(Some(&base), &local, &local).unwrap();
            assert!(!same.conflicted);
            assert_eq!(same.merged.title, local.title);
        }
    }
}
