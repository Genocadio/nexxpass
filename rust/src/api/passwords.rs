//! Password generation and password health.

use std::collections::HashMap;

use super::internal::{load_all_decrypted, StoredRecord};
use super::record_cache::warm_session_caches;
use super::types::{PassphraseGeneratorOptions, PasswordGeneratorOptions, PasswordStrengthReport};
use crate::database::{self};
use crate::errors::NexxError;
use crate::generator::{self, PasswordOptions as GenOpts};
use crate::vault::header::VaultHeader;
use crate::vault::records as stored;
use crate::vault::state::{self};

/// Generate a random password.
pub fn generate_password(opts: PasswordGeneratorOptions) -> Result<String, NexxError> {
    let gen_opts = GenOpts {
        length: opts.length.clamp(8, 128) as usize,
        use_uppercase: opts.use_uppercase,
        use_lowercase: opts.use_lowercase,
        use_digits: opts.use_digits,
        use_symbols: opts.use_symbols,
        exclude_ambiguous: opts.exclude_ambiguous,
    };
    let result = generator::generate_password(&gen_opts)?;
    Ok(result.as_str().to_string())
}

/// Generate a passphrase from the vendored EFF Large wordlist.
///
/// Each word is an independent uniform draw from 7,776 words, so the phrase
/// carries `word_count × log₂(7776)` ≈ `word_count × 12.93` bits of entropy.
/// Use [`passphrase_entropy_bits`] to display an honest strength figure.
pub fn generate_passphrase(opts: PassphraseGeneratorOptions) -> Result<String, NexxError> {
    let gen_opts = generator::PassphraseOptions {
        word_count: opts.word_count.max(0) as usize,
        separator: opts.separator,
        include_number: opts.include_number,
        capitalize: opts.capitalize,
    };
    let result = generator::generate_passphrase(&gen_opts)?;
    Ok(result.as_str().to_string())
}

/// Entropy, in bits, of a passphrase with the given shape.
///
/// Kept separate from [`estimate_strength`]: the character-class model used
/// there assumes an attacker brute-forces every character position, which
/// overstates a passphrase. Word-draw entropy is the correct figure here.
pub fn passphrase_entropy_bits(word_count: i32, include_number: bool) -> f64 {
    generator::passphrase_entropy_bits(word_count.max(0) as usize, include_number)
}

/// Estimate password strength. Advisory only.
pub fn estimate_strength(password: String) -> Result<PasswordStrengthReport, NexxError> {
    let report = generator::estimate_strength(&password);
    Ok(PasswordStrengthReport {
        score: report.score as i32,
        crack_time_display: report.crack_time_display,
        feedback: report.feedback,
    })
}

/// One entry in the health report: enough for the screen to identify and open
/// it, plus the verdict. **Never carries the password** — nothing that could
/// leak a secret crosses this boundary, only what the screen displays.
#[derive(Debug, Clone, PartialEq)]
pub struct PasswordHealthItem {
    pub uuid: String,
    pub title: String,
    pub username: String,
    /// Core strength score: 0 = guessable in seconds … 4 = very strong.
    pub score: i32,
    /// How long a brute-force attacker would need, in the generator's words.
    pub crack_time: String,
    pub has_two_factor: bool,
}

/// Entries that all share one password (two or more), biggest group first.
#[derive(Debug, Clone, PartialEq)]
pub struct PasswordReuseGroup {
    pub items: Vec<PasswordHealthItem>,
}

/// Aggregated report behind the password-analytics screen.
#[derive(Debug, Clone, PartialEq)]
pub struct PasswordHealth {
    /// Login records with a non-empty password — the denominator for the
    /// strength and reuse figures.
    pub total: i32,
    /// Login records with no password at all (nothing to audit).
    pub empty: i32,
    /// Strength histogram, index 0..=4: `score_counts[0]` is the weakest.
    pub score_counts: Vec<i32>,
    /// Score 0..=1 — guessable in practice, weakest first.
    pub weak: Vec<PasswordHealthItem>,
    /// Passwords reused by two or more entries, largest group first.
    pub reused: Vec<PasswordReuseGroup>,
    /// How many entries the [Self::reused] groups cover.
    pub reused_count: i32,
    /// Login records with no authenticator key.
    pub no_two_factor: i32,
}

/// Audit every login's password without ever returning one.
///
/// Requires an unlocked session. Strength comes from the same generator the
/// create-vault screen uses, so "weak" here means exactly what the meter
/// there means. Reuse is detected by hashing each password first: the hash
/// never leaves this function, and the plaintext is dropped as soon as the
/// groups are built.
pub fn password_health() -> Result<PasswordHealth, NexxError> {
    state::with_session(|session| {
        if let Ok(guard) = session.health_cache.lock() {
            if let Some(cached) = &*guard {
                return Ok(cached.clone());
            }
        }

        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
        warm_session_caches(session, &stored);

        if let Ok(guard) = session.health_cache.lock() {
            if let Some(cached) = &*guard {
                return Ok(cached.clone());
            }
        }

        Ok(compute_password_health(&stored))
    })
}

pub(crate) fn compute_password_health(stored: &[StoredRecord]) -> PasswordHealth {
    let mut total = 0i32;
    let mut empty = 0i32;
    let mut no_two_factor = 0i32;
    let mut score_counts = vec![0i32; 5];
    let mut items: Vec<PasswordHealthItem> = Vec::new();
    let mut by_password: HashMap<[u8; 32], Vec<usize>> = HashMap::new();

    for s in stored {
        if s.plaintext.trashed_at.is_some() {
            continue;
        }
        let pt = &s.plaintext;
        if pt.record_type != stored::RecordType::Login {
            continue;
        }
        let Some(login) = pt.login.as_ref() else {
            continue;
        };
        let has_two_factor = login.totp.as_deref().is_some_and(|k| !k.is_empty());
        if !has_two_factor {
            no_two_factor += 1;
        }
        if login.password.is_empty() {
            empty += 1;
            continue;
        }
        total += 1;
        let report = generator::estimate_strength(&login.password);
        let score = i32::from(report.score.min(4));
        score_counts[score as usize] += 1;
        let key = *blake3::hash(login.password.as_bytes()).as_bytes();
        items.push(PasswordHealthItem {
            uuid: pt.uuid.clone(),
            title: pt.title.clone(),
            username: login.username.clone(),
            score,
            crack_time: report.crack_time_display,
            has_two_factor,
        });
        by_password.entry(key).or_default().push(items.len() - 1);
    }

    let mut weak: Vec<PasswordHealthItem> =
        items.iter().filter(|i| i.score <= 1).cloned().collect();
    weak.sort_by(|a, b| a.score.cmp(&b.score).then_with(|| a.title.cmp(&b.title)));

    let mut reused: Vec<PasswordReuseGroup> = by_password
        .values()
        .filter(|idxs| idxs.len() > 1)
        .map(|idxs| PasswordReuseGroup {
            items: idxs.iter().map(|&i| items[i].clone()).collect(),
        })
        .collect();
    reused.sort_by(|a, b| {
        b.items
            .len()
            .cmp(&a.items.len())
            .then_with(|| a.items[0].title.cmp(&b.items[0].title))
    });
    let reused_count = reused.iter().map(|g| g.items.len() as i32).sum();

    PasswordHealth {
        total,
        empty,
        score_counts,
        weak,
        reused,
        reused_count,
        no_two_factor,
    }
}
