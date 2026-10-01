//! TOTP (RFC 6238) authenticator support.
//!
//! A stored authenticator is either a bare RFC 4648 base32 key or a full
//! `otpauth://totp/...` URI (the "Key Uri Format"), so a setup that uses a
//! non-default period, digit count, or hash algorithm round-trips exactly as
//! the user pasted it. Everything here is pure computation over an already
//! decrypted secret: no vault access, no session, and no clock of its own —
//! the caller passes the timestamp.
//!
//! Known-answer tests against the RFC 4226 (HOTP) and RFC 6238 (TOTP) vectors
//! live in `crate::tests::totp_tests`.

use hmac::digest::crypto_common::KeyInit;
use hmac::{Hmac, Mac};
use sha1::Sha1;
use sha2::{Sha256, Sha512};
use zeroize::{Zeroize, ZeroizeOnDrop};

/// Default step size in seconds (RFC 6238 §4 default, and what nearly every
/// consumer service issues).
pub const DEFAULT_PERIOD: u32 = 30;
/// Default code length (RFC 4226 §5.2 requires 6..=8).
pub const DEFAULT_DIGITS: u8 = 6;
/// Shortest decoded key we accept. RFC 4226 §4 requires ≥ 128 bits and
/// recommends 160; anything shorter is a truncated paste, not a real key.
pub const MIN_SECRET_BYTES: usize = 10;
/// Upper bound on the step: a longer period is a typo, not a real setup.
pub const MAX_PERIOD: u32 = 86_400;

const OTPAUTH_SCHEME: &str = "otpauth://";

/// Hash algorithm behind the HMAC. RFC 6238 allows all three; SHA-1 is the
/// default everywhere in practice, the others appear in the wild.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TotpAlgorithm {
    Sha1,
    Sha256,
    Sha512,
}

impl TotpAlgorithm {
    /// The name an `otpauth://` query parameter uses, for display/export.
    pub fn as_str(&self) -> &'static str {
        match self {
            TotpAlgorithm::Sha1 => "SHA1",
            TotpAlgorithm::Sha256 => "SHA256",
            TotpAlgorithm::Sha512 => "SHA512",
        }
    }
}

impl Zeroize for TotpAlgorithm {
    fn zeroize(&mut self) {
        // Fieldless, so there is nothing secret to zeroise; this exists only
        // to satisfy the bound `TotpParams`' derive needs (see `RecordType`).
    }
}

/// What a stored authenticator decodes to.
///
/// `secret` is raw key bytes and is zeroised on drop like every other secret
/// the core holds; the remaining fields are not secret.
#[derive(Debug, Clone, Zeroize, ZeroizeOnDrop)]
pub struct TotpParams {
    pub secret: Vec<u8>,
    pub period: u32,
    pub digits: u8,
    pub algorithm: TotpAlgorithm,
}

/// A parsed setup: the parameters plus the (non-secret) label parts of the
/// `otpauth://` URI, which exist so a list view can show "Issuer (account)".
///
/// Deliberately *not* named `TotpSetup` — that name belongs to the bridge
/// type in `crate::api::totp`, and two different structs sharing one name
/// make the codegen's duplicate merge nondeterministic.
#[derive(Debug, Clone)]
pub struct ParsedTotp {
    pub params: TotpParams,
    pub issuer: String,
    pub account: String,
}

/// The current code for a step, plus the seconds left before it rolls over.
#[derive(Debug, Clone)]
pub struct Generated {
    pub code: String,
    /// `1..=period`; never 0, so a caller can treat "hits 0" as "refresh".
    pub remaining: u32,
}

/// Parse a stored authenticator — bare base32 or an `otpauth://` URI.
///
/// On success the returned setup is ready for [`generate`]. The error is a
/// short, user-safe reason: it never echoes the input, which may be the
/// secret itself (see the no-secrets-in-errors rule in `crate::errors`).
pub fn parse_stored(input: &str) -> Result<ParsedTotp, String> {
    let trimmed = input.trim();
    if trimmed.is_empty() {
        return Err("authenticator is empty".into());
    }

    let setup = if trimmed.len() >= OTPAUTH_SCHEME.len()
        && trimmed[..OTPAUTH_SCHEME.len()].eq_ignore_ascii_case(OTPAUTH_SCHEME)
    {
        parse_otpauth(&trimmed[OTPAUTH_SCHEME.len()..])?
    } else {
        ParsedTotp {
            params: TotpParams {
                secret: decode_base32(trimmed)?,
                period: DEFAULT_PERIOD,
                digits: DEFAULT_DIGITS,
                algorithm: TotpAlgorithm::Sha1,
            },
            issuer: String::new(),
            account: String::new(),
        }
    };

    if setup.params.secret.len() < MIN_SECRET_BYTES {
        return Err(format!(
            "secret is too short: {} bytes, need at least {}",
            setup.params.secret.len(),
            MIN_SECRET_BYTES
        ));
    }
    Ok(setup)
}

/// Generate the code for `timestamp` (unix seconds) under `params`.
///
/// `remaining` counts down to the next step boundary: at `t = 59` with the
/// default 30-second period it is `1`, at `t = 60` it is `30`.
pub fn generate(params: &TotpParams, timestamp: i64) -> Generated {
    let ts = timestamp.max(0) as u64;
    let period = u64::from(params.period.max(1));
    let counter = ts / period;
    let remaining = (period - (ts % period)) as u32;

    let digest = hmac_digest(params, counter);
    Generated {
        code: truncate(&digest, params.digits),
        remaining,
    }
}

/// RFC 4648 base32 decode: case-insensitive, padding optional, and
/// spaces / line breaks / `-` / `_` tolerated because pasted keys routinely
/// carry them.
///
/// Rejects anything outside the alphabet and encodings whose unpadded length
/// is impossible under RFC 4648 (`len % 8 ∈ {1, 3, 6}`). The leftover bits of
/// a truncated final group are ignored rather than required to be zero — real
/// generators disagree about them.
pub fn decode_base32(input: &str) -> Result<Vec<u8>, String> {
    let mut bits: u32 = 0;
    let mut bit_count: u32 = 0;
    let mut out = Vec::with_capacity(input.len() * 5 / 8 + 4);
    let mut padded = false;

    for ch in input.chars() {
        let value = match ch {
            'A'..='Z' => u32::from(ch as u8 - b'A'),
            'a'..='z' => u32::from(ch as u8 - b'a'),
            '2'..='7' => u32::from(ch as u8 - b'2') + 26,
            '=' => {
                padded = true;
                continue;
            }
            ' ' | '\n' | '\r' | '\t' | '-' | '_' => continue,
            _ => return Err("secret contains characters that are not base32".into()),
        };
        if padded {
            return Err("base32 padding appears before the end of the secret".into());
        }
        bits = (bits << 5) | value;
        bit_count += 5;
        if bit_count >= 8 {
            bit_count -= 8;
            out.push((bits >> bit_count) as u8);
            bits &= (1 << bit_count) - 1;
        }
    }

    // Of the eight possible counts of leftover bits (5·n mod 8), only
    // 0..=4 correspond to a length RFC 4648 §6 allows (n mod 8 ∈ {0,2,4,5,7});
    // 5, 6 and 7 mean a character was dropped from the tail.
    if matches!(bit_count, 5..=7) {
        return Err("secret has a truncated base32 length".into());
    }
    if out.is_empty() {
        return Err("secret is missing".into());
    }
    Ok(out)
}

// ── otpauth:// URI ───────────────────────────────────────────────────────────

/// Parse the part of an `otpauth://` URI after the scheme:
/// `totp/<percent-encoded label>?<parameters>`.
fn parse_otpauth(rest: &str) -> Result<ParsedTotp, String> {
    let (head, query) = match rest.split_once('?') {
        Some((head, query)) => (head, query),
        None => (rest, ""),
    };
    let (kind, label) = match head.split_once('/') {
        Some((kind, label)) => (kind, label),
        None => (head, ""),
    };
    if !kind.eq_ignore_ascii_case("totp") {
        return Err(if kind.eq_ignore_ascii_case("hotp") {
            "counter-based (HOTP) codes are not supported".into()
        } else {
            "not an otpauth://totp link".into()
        });
    }
    let label = percent_decode(label)?;

    let mut secret: Option<String> = None;
    let mut issuer_query: Option<String> = None;
    let mut period = DEFAULT_PERIOD;
    let mut digits = DEFAULT_DIGITS;
    let mut algorithm = TotpAlgorithm::Sha1;

    for pair in query.split('&') {
        if pair.is_empty() {
            continue;
        }
        let (key, value) = match pair.split_once('=') {
            Some((key, value)) => (key, value),
            None => (pair, ""),
        };
        let key = percent_decode(key)?.to_ascii_lowercase();
        let value = percent_decode(value)?;
        match key.as_str() {
            "secret" => secret = Some(value),
            "issuer" => issuer_query = Some(value),
            "period" => period = parse_period(&value)?,
            "digits" => digits = parse_digits(&value)?,
            "algorithm" => algorithm = parse_algorithm(&value)?,
            // Unknown parameters (`counter`, `image`, …) are ignored on
            // purpose: rejecting them would break URIs from generators that
            // add fields we do not use.
            _ => {}
        }
    }

    let secret = secret.ok_or_else(|| "the link has no secret parameter".to_string())?;
    let secret = decode_base32(&secret)?;

    // The label shape is `Issuer:account`, percent-encoded. A query
    // `issuer` wins when both are present, per the Key Uri Format.
    let (label_issuer, account) = match label.split_once(':') {
        Some((issuer, account)) => (issuer.trim().to_string(), account.trim().to_string()),
        None => (String::new(), label.trim().to_string()),
    };
    let issuer = issuer_query
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or(label_issuer);

    Ok(ParsedTotp {
        params: TotpParams {
            secret,
            period,
            digits,
            algorithm,
        },
        issuer,
        account,
    })
}

/// `%XX` decoding for labels and query values.
///
/// `+` is deliberately left literal: conforming generators percent-encode a
/// plus as `%2B`, and treating a bare one as a space would corrupt issuer
/// names from the generators that do not.
fn percent_decode(input: &str) -> Result<String, String> {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            if i + 2 >= bytes.len() {
                return Err("label has a truncated percent-escape".into());
            }
            let hex = std::str::from_utf8(&bytes[i + 1..i + 3])
                .map_err(|_| "label has a broken percent-escape".to_string())?;
            let value = u8::from_str_radix(hex, 16)
                .map_err(|_| "label has a broken percent-escape".to_string())?;
            out.push(value);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).map_err(|_| "label is not valid UTF-8".to_string())
}

fn parse_period(raw: &str) -> Result<u32, String> {
    let period: u32 = raw
        .trim()
        .parse()
        .map_err(|_| "period must be a whole number of seconds".to_string())?;
    if period == 0 || period > MAX_PERIOD {
        return Err(format!(
            "period must be between 1 and {} seconds",
            MAX_PERIOD
        ));
    }
    Ok(period)
}

fn parse_digits(raw: &str) -> Result<u8, String> {
    let digits: u8 = raw
        .trim()
        .parse()
        .map_err(|_| "digits must be 6, 7 or 8".to_string())?;
    if !(6..=8).contains(&digits) {
        return Err("digits must be 6, 7 or 8".into());
    }
    Ok(digits)
}

fn parse_algorithm(raw: &str) -> Result<TotpAlgorithm, String> {
    // `SHA-1`, `sha_1` and `SHA 1` all name the same algorithm; the Key Uri
    // Format specifies the unhyphenated uppercase spelling but generators are
    // not consistent about it.
    let name: String = raw
        .trim()
        .chars()
        .filter(|c| !matches!(c, '-' | '_' | ' '))
        .collect::<String>()
        .to_ascii_uppercase();
    match name.as_str() {
        "SHA1" => Ok(TotpAlgorithm::Sha1),
        "SHA256" => Ok(TotpAlgorithm::Sha256),
        "SHA512" => Ok(TotpAlgorithm::Sha512),
        other => Err(format!("unsupported algorithm \"{}\"", other)),
    }
}

// ── HOTP core (RFC 4226 §5) ──────────────────────────────────────────────────

fn hmac_digest(params: &TotpParams, counter: u64) -> Vec<u8> {
    match params.algorithm {
        TotpAlgorithm::Sha1 => finish::<Hmac<Sha1>>(&params.secret, counter),
        TotpAlgorithm::Sha256 => finish::<Hmac<Sha256>>(&params.secret, counter),
        TotpAlgorithm::Sha512 => finish::<Hmac<Sha512>>(&params.secret, counter),
    }
}

fn finish<M: Mac + KeyInit>(secret: &[u8], counter: u64) -> Vec<u8> {
    let mut mac = <M as KeyInit>::new_from_slice(secret).expect("HMAC accepts a key of any length");
    mac.update(&counter.to_be_bytes());
    mac.finalize().into_bytes().to_vec()
}

/// Dynamic truncation (RFC 4226 §5.3) to `digits` decimal digits.
fn truncate(digest: &[u8], digits: u8) -> String {
    let offset = usize::from(digest[digest.len() - 1] & 0x0f);
    let bin = (u32::from(digest[offset] & 0x7f) << 24)
        | (u32::from(digest[offset + 1]) << 16)
        | (u32::from(digest[offset + 2]) << 8)
        | u32::from(digest[offset + 3]);
    let modulo = 10u32.pow(u32::from(digits.min(10)));
    format!("{:0width$}", bin % modulo, width = usize::from(digits))
}
