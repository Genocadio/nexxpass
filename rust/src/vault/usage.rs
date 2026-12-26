//! Which records the person actually uses, kept on this device only.
//!
//! Suggestions (browser extension, quick access, search) are ordered by use:
//! the login used last on a site first, then the ones used often and lately.
//! The vault's records are never touched to note a use, so a fill does not
//! change a record's edit time, re-encrypt it, or create a sync change.
//!
//! One small book per vault, sealed under the vault DEK in its own table
//! (`usage_stats`) and never synced or exported. Per record it keeps only:
//!  * when it was last used, and on which site,
//!  * how many times (capped),
//!  * a score that fades with time: every use adds 1, and the total halves
//!    every [`HALF_LIFE_SECS`]. It is "often and lately" in one number with
//!    no history to keep, updated in constant time.
//!
//! What counts as a use is decided by the callers: filling from the
//! extension, copying a secret, opening the site, signing in with a passkey.

use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashSet};

/// The score halves every 30 days.
pub const HALF_LIFE_SECS: f64 = 30.0 * 24.0 * 3600.0;
/// Uses of the same record this close together count once (a fill followed
/// by a copy, a page that asks twice).
pub const SAME_USE_WINDOW_SECS: i64 = 60;
/// Most records kept; the least used are dropped beyond it.
pub const MAX_ENTRIES: usize = 20_000;
/// Longest site name kept (DNS limit).
pub const MAX_HOST_LEN: usize = 253;
/// Longest record id accepted.
pub const MAX_ID_LEN: usize = 64;
const MAX_COUNT: u32 = 1_000_000;
const BOOK_VERSION: u8 = 1;

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct UsageEntry {
    /// Unix seconds of the last use.
    pub last_used_at: i64,
    /// Site of the last use (lowercase host), empty when not from a site.
    #[serde(default)]
    pub last_host: String,
    /// Uses counted (one per [`SAME_USE_WINDOW_SECS`]), capped.
    pub use_count: u32,
    /// The fading score as of `score_at`.
    pub score: f64,
    pub score_at: i64,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct UsageBook {
    #[serde(default)]
    pub version: u8,
    #[serde(default)]
    pub entries: BTreeMap<String, UsageEntry>,
}

/// `score` measured at `from`, faded to `to`. Time going backwards (a clock
/// set back) never raises it.
pub fn decay(score: f64, from: i64, to: i64) -> f64 {
    if to <= from || score <= 0.0 {
        return score.max(0.0);
    }
    score * 0.5f64.powf((to - from) as f64 / HALF_LIFE_SECS)
}

/// A record id as the vault makes them (UUIDs): anything else is refused so
/// the book can't be filled with junk.
pub fn valid_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= MAX_ID_LEN
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

/// Lowercase host, without a port or trailing dot; empty if it isn't one.
pub fn clean_host(host: &str) -> String {
    let h = host.trim().trim_end_matches('.').to_ascii_lowercase();
    let h = h.split(':').next().unwrap_or("").to_string();
    if h.is_empty()
        || h.len() > MAX_HOST_LEN
        || !h
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'.')
    {
        return String::new();
    }
    h
}

impl UsageBook {
    pub fn new() -> Self {
        Self {
            version: BOOK_VERSION,
            entries: BTreeMap::new(),
        }
    }

    /// Notes one use of `id` at `now` (from `host`, if any). Returns false
    /// for an id the vault could not have made.
    pub fn record(&mut self, id: &str, host: Option<&str>, now: i64) -> bool {
        if !valid_id(id) {
            return false;
        }
        let host = host.map(clean_host).unwrap_or_default();
        let entry = self.entries.entry(id.to_string()).or_default();
        // Measured from the last use that counted (`score_at`): at most one
        // count a minute, however the uses are spread inside it.
        let repeat = entry.use_count > 0
            && now >= entry.score_at
            && now - entry.score_at < SAME_USE_WINDOW_SECS;
        if !repeat {
            let base = decay(entry.score, entry.score_at, now);
            entry.score = base + 1.0;
            entry.score_at = now.max(entry.score_at);
            entry.use_count = entry.use_count.saturating_add(1).min(MAX_COUNT);
        }
        entry.last_used_at = entry.last_used_at.max(now);
        if !host.is_empty() {
            entry.last_host = host;
        }
        self.trim(now);
        true
    }

    /// The score of `id` as of `now` (0 if never used).
    pub fn score_at(&self, id: &str, now: i64) -> f64 {
        self.entries
            .get(id)
            .map(|e| decay(e.score, e.score_at, now))
            .unwrap_or(0.0)
    }

    /// Keeps only records that still exist.
    pub fn retain_ids(&mut self, live: &HashSet<String>) -> usize {
        let before = self.entries.len();
        self.entries.retain(|id, _| live.contains(id));
        before - self.entries.len()
    }

    pub fn forget(&mut self, id: &str) -> bool {
        self.entries.remove(id).is_some()
    }

    /// Over [`MAX_ENTRIES`]: drop the lowest scores.
    fn trim(&mut self, now: i64) {
        if self.entries.len() <= MAX_ENTRIES {
            return;
        }
        let mut ranked: Vec<(String, f64)> = self
            .entries
            .iter()
            .map(|(id, e)| (id.clone(), decay(e.score, e.score_at, now)))
            .collect();
        ranked.sort_by(|a, b| a.1.partial_cmp(&b.1).unwrap_or(std::cmp::Ordering::Equal));
        let excess = self.entries.len() - MAX_ENTRIES;
        for (id, _) in ranked.into_iter().take(excess) {
            self.entries.remove(&id);
        }
    }

    pub fn to_bytes(&self) -> Result<Vec<u8>, serde_json::Error> {
        let mut book = self.clone();
        book.version = BOOK_VERSION;
        serde_json::to_vec(&book)
    }

    /// Reads a stored book. A damaged or unknown one starts empty rather than
    /// failing: usage only orders suggestions, it must never block the vault.
    pub fn from_bytes(bytes: &[u8]) -> Self {
        match serde_json::from_slice::<UsageBook>(bytes) {
            Ok(mut book) if book.version <= BOOK_VERSION => {
                book.entries.retain(|id, e| {
                    valid_id(id) && e.score.is_finite() && e.score >= 0.0 && e.use_count > 0
                });
                book.version = BOOK_VERSION;
                book
            }
            _ => Self::new(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const DAY: i64 = 24 * 3600;

    #[test]
    fn a_use_adds_one_and_fades_by_half_each_month() {
        let mut book = UsageBook::new();
        assert!(book.record("a", Some("Example.COM:443"), 1_000));
        assert_eq!(book.score_at("a", 1_000), 1.0);
        let month = HALF_LIFE_SECS as i64;
        assert!((book.score_at("a", 1_000 + month) - 0.5).abs() < 1e-9);
        assert!((book.score_at("a", 1_000 + 2 * month) - 0.25).abs() < 1e-9);
        let e = &book.entries["a"];
        assert_eq!(e.last_host, "example.com");
        assert_eq!(e.use_count, 1);
    }

    #[test]
    fn often_and_lately_beats_once_long_ago_and_often_long_ago() {
        let mut book = UsageBook::new();
        let now = 400 * DAY;
        // Used 20 times a year ago.
        for i in 0..20 {
            book.record("old-favourite", None, 30 * DAY + i * DAY);
        }
        // Used 3 times this week.
        for i in 0..3 {
            book.record("current", None, now - i * DAY);
        }
        book.record("once", None, now - 200 * DAY);
        assert!(book.score_at("current", now) > book.score_at("old-favourite", now));
        assert!(book.score_at("old-favourite", now) > 0.0);
        assert!(book.score_at("current", now) > book.score_at("once", now));
    }

    #[test]
    fn uses_within_a_minute_count_once() {
        let mut book = UsageBook::new();
        book.record("a", Some("x.com"), 100);
        book.record("a", Some("y.com"), 130);
        let e = &book.entries["a"];
        assert_eq!(e.use_count, 1);
        assert_eq!(e.score, 1.0);
        assert_eq!(e.last_used_at, 130, "the time still moves on");
        assert_eq!(e.last_host, "y.com");
        book.record("a", None, 100 + SAME_USE_WINDOW_SECS);
        assert_eq!(book.entries["a"].use_count, 2);
        assert_eq!(
            book.entries["a"].last_host, "y.com",
            "a use without a site keeps the last site"
        );
    }

    #[test]
    fn a_clock_set_back_never_inflates_or_rewinds() {
        let mut book = UsageBook::new();
        book.record("a", None, 10_000);
        book.record("a", None, 5_000);
        let e = &book.entries["a"];
        assert_eq!(e.last_used_at, 10_000);
        assert_eq!(e.use_count, 2);
        assert!((e.score - 2.0).abs() < 1e-9);
        assert_eq!(decay(3.0, 100, 50), 3.0);
    }

    #[test]
    fn junk_ids_and_hosts_are_refused() {
        let mut book = UsageBook::new();
        assert!(!book.record("", None, 1));
        assert!(!book.record("../../etc", None, 1));
        assert!(!book.record(&"x".repeat(MAX_ID_LEN + 1), None, 1));
        assert!(book.entries.is_empty());
        assert_eq!(clean_host("bad host"), "");
        assert_eq!(clean_host("Sub.Example.com."), "sub.example.com");
        assert_eq!(clean_host(&"a".repeat(300)), "");
    }

    #[test]
    fn retains_only_live_records_and_forgets() {
        let mut book = UsageBook::new();
        for id in ["a", "b", "c"] {
            book.record(id, None, 1);
        }
        let live: HashSet<String> = ["a", "c"].iter().map(|s| s.to_string()).collect();
        assert_eq!(book.retain_ids(&live), 1);
        assert!(book.forget("a"));
        assert!(!book.forget("a"));
        assert_eq!(book.entries.keys().collect::<Vec<_>>(), vec!["c"]);
    }

    #[test]
    fn the_least_used_are_dropped_past_the_cap() {
        let mut book = UsageBook::new();
        for i in 0..MAX_ENTRIES {
            book.entries.insert(
                format!("r{i}"),
                UsageEntry {
                    last_used_at: 1,
                    use_count: 1,
                    score: 1.0,
                    score_at: 1,
                    last_host: String::new(),
                },
            );
        }
        book.record("r0", None, 1_000); // a second use: now the highest score
        book.record("new", None, 1_000);
        assert_eq!(book.entries.len(), MAX_ENTRIES);
        assert!(book.entries.contains_key("new"));
        assert!(book.entries.contains_key("r0"));
    }

    #[test]
    fn round_trips_and_a_damaged_book_starts_empty() {
        let mut book = UsageBook::new();
        book.record("a", Some("x.com"), 42);
        let back = UsageBook::from_bytes(&book.to_bytes().unwrap());
        assert_eq!(back, book);
        assert_eq!(UsageBook::from_bytes(b"not json"), UsageBook::new());
        assert_eq!(
            UsageBook::from_bytes(br#"{"version":99,"entries":{}}"#),
            UsageBook::new()
        );
        let bad = br#"{"version":1,"entries":{"a":{"last_used_at":1,"use_count":1,"score":-5,"score_at":1},
            "../x":{"last_used_at":1,"use_count":1,"score":1,"score_at":1}}}"#;
        assert!(UsageBook::from_bytes(bad).entries.is_empty());
    }
}
