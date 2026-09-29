//! Password generator (AGENTS2 §11).
//!
//! Uses OsRng and rejection sampling for unbiased output.
//! Guarantees at least one character from each enabled class.

use std::sync::OnceLock;

use rand::rngs::OsRng;
use rand::Rng;
use zeroize::Zeroizing;

use crate::errors::NexxError;

const UPPERCASE: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZ";
const LOWERCASE: &[u8] = b"abcdefghijklmnopqrstuvwxyz";
const DIGITS: &[u8] = b"0123456789";
const SYMBOLS: &[u8] = b"!@#$%^&*()-_=+[]{}|;:,.<>?";
// Ambiguous characters to optionally exclude: 0 O 1 l I |
const AMBIGUOUS: &[u8] = b"0O1lI|";

/// Options for the password generator.
#[derive(Debug, Clone)]
pub struct PasswordOptions {
    pub length: usize,
    pub use_uppercase: bool,
    pub use_lowercase: bool,
    pub use_digits: bool,
    pub use_symbols: bool,
    pub exclude_ambiguous: bool,
}

impl Default for PasswordOptions {
    fn default() -> Self {
        PasswordOptions {
            length: 20,
            use_uppercase: true,
            use_lowercase: true,
            use_digits: true,
            use_symbols: true,
            exclude_ambiguous: false,
        }
    }
}

/// Strength report for a password. Advisory only — never gate security on it.
#[derive(Debug, Clone)]
pub struct StrengthReport {
    /// 0 = very weak, 4 = very strong. Advisory scale only.
    pub score: u8,
    /// Human-readable crack time approximation.
    pub crack_time_display: String,
    /// Optional feedback string.
    pub feedback: Option<String>,
}

/// Generate a random password according to the given options.
///
/// Uses rejection sampling (uniform over the character set) for unbiased output.
/// Guarantees at least one character from each enabled class, then shuffles.
pub fn generate_password(opts: &PasswordOptions) -> Result<Zeroizing<String>, NexxError> {
    let length = opts.length.clamp(8, 128);

    let mut charset: Vec<u8> = Vec::new();
    let mut required: Vec<Vec<u8>> = Vec::new();

    fn filter_ambiguous(chars: &[u8], exclude: bool) -> Vec<u8> {
        if exclude {
            chars
                .iter()
                .filter(|c| !AMBIGUOUS.contains(c))
                .copied()
                .collect()
        } else {
            chars.to_vec()
        }
    }

    if opts.use_uppercase {
        let cls = filter_ambiguous(UPPERCASE, opts.exclude_ambiguous);
        if cls.is_empty() {
            return Err(NexxError::CryptoError(
                "Uppercase charset empty after ambiguous filter".into(),
            ));
        }
        charset.extend_from_slice(&cls);
        required.push(cls);
    }
    if opts.use_lowercase {
        let cls = filter_ambiguous(LOWERCASE, opts.exclude_ambiguous);
        if cls.is_empty() {
            return Err(NexxError::CryptoError(
                "Lowercase charset empty after ambiguous filter".into(),
            ));
        }
        charset.extend_from_slice(&cls);
        required.push(cls);
    }
    if opts.use_digits {
        let cls = filter_ambiguous(DIGITS, opts.exclude_ambiguous);
        if cls.is_empty() {
            return Err(NexxError::CryptoError(
                "Digit charset empty after ambiguous filter".into(),
            ));
        }
        charset.extend_from_slice(&cls);
        required.push(cls);
    }
    if opts.use_symbols {
        let cls = filter_ambiguous(SYMBOLS, opts.exclude_ambiguous);
        if cls.is_empty() {
            return Err(NexxError::CryptoError(
                "Symbol charset empty after ambiguous filter".into(),
            ));
        }
        charset.extend_from_slice(&cls);
        required.push(cls);
    }

    if charset.is_empty() {
        return Err(NexxError::CryptoError(
            "No character classes enabled".into(),
        ));
    }
    if required.len() > length {
        return Err(NexxError::CryptoError(
            "Length too short to satisfy all character class requirements".into(),
        ));
    }

    let mut rng = OsRng;
    let mut password: Vec<u8> = Vec::with_capacity(length);

    // Guarantee one character from each enabled class.
    for cls in &required {
        password.push(uniform_choice(&mut rng, cls));
    }

    // Fill remaining positions from the full charset.
    while password.len() < length {
        password.push(uniform_choice(&mut rng, &charset));
    }

    // Fisher-Yates shuffle (do not overwrite fixed positions — shuffle instead).
    for i in (1..password.len()).rev() {
        let j = rng.gen_range(0..=i);
        password.swap(i, j);
    }

    let s = String::from_utf8(password)
        .map_err(|_| NexxError::CryptoError("Password UTF-8 conversion failed".into()))?;
    Ok(Zeroizing::new(s))
}

// ── Passphrase generation (EFF Large wordlist) ────────────────────────────────

/// The EFF Large wordlist, vendored verbatim (see `rust/assets/README.md`).
///
/// It is committed rather than pulled from a crate so that the exact bytes the
/// entropy estimate depends on are under version control and reviewable. The
/// list is © Electronic Frontier Foundation, licensed CC BY 3.0 US.
const EFF_LARGE_WORDLIST: &str = include_str!("../../assets/eff_large_wordlist.txt");

/// Number of entries the EFF Large wordlist must contain.
///
/// Per-word entropy is `log₂(7776)`, so a truncated or substituted asset would
/// silently weaken every generated passphrase. The count is therefore checked
/// before any word is drawn, and a mismatch is a hard error.
pub const EFF_LARGE_WORD_COUNT: usize = 7776;

/// Fewest words `generate_passphrase` will emit. Shorter requests are clamped
/// up — below this the result is too weak to be worth generating.
pub const MIN_PASSPHRASE_WORDS: usize = 4;

/// Most words `generate_passphrase` will emit, bounding the output length.
pub const MAX_PASSPHRASE_WORDS: usize = 24;

/// Options for the EFF Large wordlist passphrase generator.
///
/// Entropy is `word_count × log₂(7776)` ≈ `word_count × 12.93` bits, plus
/// ~13.3 bits when `include_number` is set. `separator` and `capitalize` affect
/// readability only — they neither add nor remove entropy.
///
/// The default separator is a **space**, not a hyphen: the EFF list itself
/// contains hyphenated words ("drop-down", "yo-yo"), so joining with "-" would
/// make the phrase impossible to split back into its original words. Any
/// separator that cannot occur inside a word (space, `.`, `|`, …) is safe.
#[derive(Debug, Clone)]
pub struct PassphraseOptions {
    pub word_count: usize,
    pub separator: String,
    pub include_number: bool,
    pub capitalize: bool,
}

impl Default for PassphraseOptions {
    fn default() -> Self {
        PassphraseOptions {
            word_count: 6,
            separator: " ".to_string(),
            include_number: false,
            capitalize: false,
        }
    }
}

/// The parsed EFF Large wordlist, or an error if the vendored asset is not
/// exactly [`EFF_LARGE_WORD_COUNT`] entries.
///
/// Parsed once and cached; the file format is `<dice digits>\t<word>` per line.
pub fn eff_wordlist() -> Result<&'static [String], NexxError> {
    static WORDS: OnceLock<Vec<String>> = OnceLock::new();
    let words = WORDS.get_or_init(|| {
        EFF_LARGE_WORDLIST
            .lines()
            .filter_map(|line| {
                line.split_once('\t')
                    .map(|(_, word)| word.trim().to_string())
            })
            .filter(|word| !word.is_empty())
            .collect()
    });
    if words.len() != EFF_LARGE_WORD_COUNT {
        return Err(NexxError::CryptoError(format!(
            "EFF Large wordlist integrity check failed: expected {} words, found {}",
            EFF_LARGE_WORD_COUNT,
            words.len()
        )));
    }
    Ok(words)
}

/// Entropy, in bits, contributed by an EFF Large wordlist passphrase.
///
/// This is the honest figure for the chosen parameters — do not compare it to
/// the character-class estimate used for generated passwords, which assumes an
/// attacker must brute-force every position rather than guess whole words.
pub fn passphrase_entropy_bits(word_count: usize, include_number: bool) -> f64 {
    let per_word = (EFF_LARGE_WORD_COUNT as f64).log2();
    let mut bits = word_count as f64 * per_word;
    if include_number {
        bits += 10_000f64.log2();
    }
    bits
}

/// Generate a passphrase by drawing uniformly from the EFF Large wordlist.
///
/// Each word is an independent uniform draw, so the phrase carries
/// `word_count × log₂(7776)` bits regardless of separator or capitalisation.
/// Words are never deduplicated: repeats are allowed, exactly as with dice.
pub fn generate_passphrase(opts: &PassphraseOptions) -> Result<Zeroizing<String>, NexxError> {
    let words = eff_wordlist()?;
    let count = opts
        .word_count
        .clamp(MIN_PASSPHRASE_WORDS, MAX_PASSPHRASE_WORDS);

    let mut rng = OsRng;
    let mut chosen: Vec<String> = Vec::with_capacity(count);
    for _ in 0..count {
        // `Uniform` (behind `gen_range`) rejects out-of-range draws internally,
        // so this is unbiased — the same guarantee the shuffle below relies on.
        let word = &words[rng.gen_range(0..words.len())];
        chosen.push(if opts.capitalize {
            capitalize_word(word)
        } else {
            word.clone()
        });
    }

    if opts.include_number {
        // Uniform 0–9999, zero-padded so the width never leaks the value.
        let suffix: u16 = rng.gen_range(0..10_000);
        if let Some(last) = chosen.last_mut() {
            last.push_str(&format!("{suffix:04}"));
        }
    }

    Ok(Zeroizing::new(chosen.join(&opts.separator)))
}

/// Upper-case the first character of `word`, leaving the rest untouched.
fn capitalize_word(word: &str) -> String {
    let mut chars = word.chars();
    match chars.next() {
        Some(first) => first.to_uppercase().collect::<String>() + chars.as_str(),
        None => String::new(),
    }
}

/// Draw a uniform random element from `charset` using rejection sampling.
/// This avoids modulo bias.
fn uniform_choice(rng: &mut OsRng, charset: &[u8]) -> u8 {
    let n = charset.len();
    // Find the largest multiple of n that fits in u8 range.
    let limit = (256 / n) * n;
    loop {
        let byte = rng.gen::<u8>() as usize;
        if byte < limit {
            return charset[byte % n];
        }
    }
}

/// Estimate password strength using a simple entropy model.
///
/// This is advisory only — never gate security decisions on this score.
/// A proper zxcvbn integration can replace this without API changes.
pub fn estimate_strength(password: &str) -> StrengthReport {
    let charset_size = charset_size_estimate(password);
    let entropy = if charset_size > 0 && !password.is_empty() {
        (password.len() as f64) * (charset_size as f64).log2()
    } else {
        0.0
    };

    let (score, crack_time_display, feedback) = if entropy < 30.0 {
        (
            0,
            "less than 1 second".to_string(),
            Some("Too short or too simple.".to_string()),
        )
    } else if entropy < 50.0 {
        (
            1,
            "a few seconds to minutes".to_string(),
            Some("Consider a longer password.".to_string()),
        )
    } else if entropy < 65.0 {
        (2, "hours to days".to_string(), None)
    } else if entropy < 80.0 {
        (3, "months to years".to_string(), None)
    } else {
        (4, "centuries or more".to_string(), None)
    };

    StrengthReport {
        score,
        crack_time_display,
        feedback,
    }
}

fn charset_size_estimate(password: &str) -> usize {
    let mut has_lower = false;
    let mut has_upper = false;
    let mut has_digit = false;
    let mut has_symbol = false;
    for c in password.chars() {
        if c.is_ascii_lowercase() {
            has_lower = true;
        }
        if c.is_ascii_uppercase() {
            has_upper = true;
        }
        if c.is_ascii_digit() {
            has_digit = true;
        }
        if c.is_ascii_punctuation() {
            has_symbol = true;
        }
    }
    let mut size = 0;
    if has_lower {
        size += 26;
    }
    if has_upper {
        size += 26;
    }
    if has_digit {
        size += 10;
    }
    if has_symbol {
        size += 32;
    }
    size
}
