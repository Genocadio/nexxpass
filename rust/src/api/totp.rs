//! Authenticator bridge surface: form validation and code generation.
//!
//! Both functions are pure — they take the (already decrypted) input string
//! and a timestamp, touch no vault state, and therefore also work while the
//! vault is locked. Validation errors are carried *inside* the returned
//! struct rather than as [`crate::errors::NexxError`] so the UI can show a
//! field-level message without mapping a new error variant.

use crate::vault::totp as engine;

/// The outcome of validating an authenticator setup the user typed or pasted.
#[derive(Debug, Clone, Default)]
pub struct TotpSetup {
    /// False when `error` explains why the input cannot be stored.
    pub valid: bool,
    /// Why `valid` is false; empty when valid. User-safe: never echoes input.
    pub error: String,
    /// What to persist — the input round-tripped (an `otpauth://` URI stays a
    /// URI, a bare base32 key stays a bare key).
    pub stored: String,
    pub period: u32,
    pub digits: u8,
    /// `SHA1`, `SHA256` or `SHA512`.
    pub algorithm: String,
    /// From the URI label / `issuer` parameter; empty for a bare key.
    pub issuer: String,
    pub account: String,
}

/// The current code for a stored authenticator.
#[derive(Debug, Clone, Default)]
pub struct TotpCode {
    pub valid: bool,
    /// Why `valid` is false (e.g. a stored secret that no longer parses).
    pub error: String,
    /// Zero-padded decimal code; empty when `valid` is false.
    pub code: String,
    pub period: u32,
    /// Seconds left in the current step: `1..=period`.
    pub remaining: u32,
    pub digits: u8,
}

/// Validate an authenticator setup for the edit form.
///
/// Empty input is valid and means "this record has no authenticator"; `stored`
/// is then empty so the caller persists nothing.
pub fn parse_totp_setup(input: String) -> TotpSetup {
    let trimmed = input.trim().to_string();
    if trimmed.is_empty() {
        return TotpSetup {
            valid: true,
            period: engine::DEFAULT_PERIOD,
            digits: engine::DEFAULT_DIGITS,
            algorithm: engine::TotpAlgorithm::Sha1.as_str().to_string(),
            ..Default::default()
        };
    }
    match engine::parse_stored(&trimmed) {
        Ok(setup) => TotpSetup {
            valid: true,
            stored: trimmed,
            period: setup.params.period,
            digits: setup.params.digits,
            algorithm: setup.params.algorithm.as_str().to_string(),
            issuer: setup.issuer,
            account: setup.account,
            error: String::new(),
        },
        Err(error) => TotpSetup {
            valid: false,
            error,
            stored: trimmed,
            ..Default::default()
        },
    }
}

/// The code for `stored` at `timestamp` (unix seconds), plus the seconds
/// left before it rolls over.
pub fn generate_totp(stored: String, timestamp: i64) -> TotpCode {
    match engine::parse_stored(&stored) {
        Ok(setup) => {
            let out = engine::generate(&setup.params, timestamp);
            TotpCode {
                valid: true,
                code: out.code,
                period: setup.params.period,
                remaining: out.remaining,
                digits: setup.params.digits,
                error: String::new(),
            }
        }
        Err(error) => TotpCode {
            valid: false,
            error,
            ..Default::default()
        },
    }
}
