//! Online unlock-attempt throttling (rate limiting + exponential backoff).
//!
//! ## What this defends, and what it does not
//!
//! NexxPass is local-only: the vault is a SQLite file whose key slots are
//! protected by Argon2id. An attacker who *copies that file* guesses offline at
//! whatever rate their hardware allows. No counter the app keeps can change
//! that, and this module does not pretend otherwise — the barrier against
//! offline guessing is the KDF cost (64 MiB, t=3) plus master-password entropy.
//!
//! What this module defends is the *online* path: guesses submitted through the
//! app's own verification API while the vault is locked. That is the realistic
//! attack when someone has brief physical access to the device, or when another
//! process can drive the UI. It is also the case where an unlimited retry loop
//! turns a hopeless brute force into a plausible one.
//!
//! Every consecutive failure past a small grace window imposes an exponentially
//! growing wait, capped so the UI can always show a finite countdown.
//!
//! The gate is applied *before* the Argon2id derivation (see
//! `enforce_unlock_throttle` in `api::core`), so a throttled caller cannot make
//! the app spend 64 MiB and a full KDF round per request.
//!
//! ## Reset-ability (documented limitation)
//!
//! The counter cannot live inside the encrypted manifest: reading the manifest
//! requires the DEK, which is exactly what an unlock attempt is trying to
//! obtain. It therefore lives in the plaintext `app_meta` row, outside the
//! manifest's tamper detection. An attacker who can *write* the vault file can
//! zero the counter — but such an attacker can equally copy the file and guess
//! offline, where this module is irrelevant by construction. The counter is
//! meaningful against the attacker who can *use the app* but cannot rewrite
//! app-private storage, which is the threat it is designed for. See
//! `docs/threat-model.md`.
//!
//! ## Policy vs. cryptography
//!
//! Everything in this module is policy, not cryptography. The values are stored
//! per-vault in `app_meta` and are tunable at runtime through
//! [`crate::api::vault::set_unlock_policy`], which requires an unlocked session.
//! [`UnlockPolicy::normalized`] is the single place a policy becomes valid, so
//! neither a UI-supplied value nor a hand-edited DB row can disable the
//! throttle by introducing a zero delay.

/// Default number of consecutive failures allowed with no delay at all.
pub const DEFAULT_FREE_ATTEMPTS: u32 = 3;
/// Default delay after the first failure past the grace window, in seconds.
pub const DEFAULT_BASE_DELAY_SECS: u64 = 1;
/// Default ceiling for the backoff delay, in seconds (5 minutes).
pub const DEFAULT_MAX_DELAY_SECS: u64 = 300;
/// Hard ceiling for `free_attempts` accepted from settings.
pub const MAX_FREE_ATTEMPTS: u32 = 64;
/// Shortest delay settings may configure; a zero would disable the throttle.
pub const MIN_DELAY_SECS: u64 = 1;
/// Hard ceiling for `max_delay_secs` accepted from settings (24 hours).
pub const MAX_MAX_DELAY_SECS: u64 = 86_400;

/// A tunable unlock-attempt throttling policy.
///
/// Always consume through [`UnlockPolicy::normalized`]; the raw fields are
/// unvalidated input from either the UI or the `app_meta` row.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct UnlockPolicy {
    /// Consecutive failures permitted before any delay is imposed.
    pub free_attempts: u32,
    /// Delay after the first failure past the grace window, in seconds.
    pub base_delay_secs: u64,
    /// Ceiling for the backoff delay, in seconds.
    pub max_delay_secs: u64,
}

impl Default for UnlockPolicy {
    fn default() -> Self {
        Self {
            free_attempts: DEFAULT_FREE_ATTEMPTS,
            base_delay_secs: DEFAULT_BASE_DELAY_SECS,
            max_delay_secs: DEFAULT_MAX_DELAY_SECS,
        }
    }
}

impl UnlockPolicy {
    /// Clamp every field into an operational range.
    ///
    /// A zero delay is never allowed — it would silently switch throttling off
    /// — and `base` can never exceed `max`, which would make the ceiling
    /// unreachable and the countdown meaningless.
    pub fn normalized(self) -> Self {
        let max_delay_secs = self
            .max_delay_secs
            .clamp(MIN_DELAY_SECS, MAX_MAX_DELAY_SECS);
        let base_delay_secs = self.base_delay_secs.clamp(MIN_DELAY_SECS, max_delay_secs);
        Self {
            free_attempts: self.free_attempts.min(MAX_FREE_ATTEMPTS),
            base_delay_secs,
            max_delay_secs,
        }
    }

    /// Seconds the next attempt must wait after `consecutive_failures`
    /// consecutive failures. `0` means "not throttled".
    ///
    /// The delay is `base * 2^(failures - free_attempts - 1)`, saturating at
    /// `max_delay_secs`. The shift is clamped so a very large failure count
    /// (a script that has been guessing for a month) cannot overflow.
    pub fn delay_secs(&self, consecutive_failures: u32) -> u64 {
        if consecutive_failures <= self.free_attempts {
            return 0;
        }
        let step = (consecutive_failures - self.free_attempts - 1).min(63);
        self.base_delay_secs
            .saturating_mul(1u64 << step)
            .min(self.max_delay_secs)
    }

    /// Unix timestamp at which the next attempt becomes allowed.
    ///
    /// With no delay this is `now`, which is exactly what an unthrottled state
    /// is persisted as.
    pub fn locked_until(&self, now: i64, consecutive_failures: u32) -> i64 {
        now.saturating_add(self.delay_secs(consecutive_failures) as i64)
    }

    /// Seconds remaining before `locked_until`, or 0 once it has elapsed.
    pub fn retry_after_secs(&self, now: i64, locked_until: i64) -> u64 {
        locked_until.saturating_sub(now).max(0) as u64
    }

    /// Attempts remaining before a delay begins, for display in the UI.
    pub fn free_attempts_remaining(&self, consecutive_failures: u32) -> u32 {
        self.free_attempts.saturating_sub(consecutive_failures)
    }
}
