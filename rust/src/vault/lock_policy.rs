//! Single-source-of-truth auto-lock policy, sleep-inclusive monotonic clock,
//! and monotonic lock epoch counter.
//!
//! All vault callers (Flutter UI, Android Autofill/Passkeys, macOS Menu Bar,
//! Browser Extension, SSH Agent, `nxp` CLI) read the session through
//! [`crate::vault::state`], which enforces these deadlines fail-closed on every
//! access.

use std::sync::atomic::{AtomicU64, Ordering};

/// Upper bound for a single grace extension (30 seconds).
///
/// Autofill/passkey ceremonies and dirty-editor guards refresh this briefly so
/// an active multi-step interaction is never killed mid-flight, while an
/// abandoned flow still locks promptly.
pub const MAX_GRACE_MS: u64 = 30_000;

/// Default auto-lock timeout (seconds) before Flutter pushes the user's saved
/// setting on startup. Matches `SettingsStore.autoLockTimeout` (2 minutes).
pub const DEFAULT_TIMEOUT_SECS: u64 = 120;

/// Monotonic counter incremented on **every** vault lock (explicit
/// `clear_session`, device lock, immediate background lock, or lazy expiry).
///
/// Starts at `1` so `0` can be used as a sentinel "uninitialized/invalid" epoch
/// by platform bridges (e.g. Android `PasskeyCeremonySlot`).
pub static LOCK_EPOCH: AtomicU64 = AtomicU64::new(1);

/// Returns the current monotonic lock epoch.
pub fn lock_epoch() -> u64 {
    LOCK_EPOCH.load(Ordering::Acquire)
}

/// Increments `LOCK_EPOCH` and returns the new value.
pub fn bump_lock_epoch() -> u64 {
    LOCK_EPOCH.fetch_add(1, Ordering::AcqRel) + 1
}

/// Configured auto-lock behaviour, mirroring `SettingsStore.autoLockTimeout`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LockMode {
    /// `0`: Lock immediately when backgrounded; no foreground inactivity timer.
    ImmediateOnBackground,
    /// `> 0`: Lock after `N` seconds of foreground inactivity or in background.
    TimeoutSeconds(u64),
    /// `-2`: Stay unlocked until the device/screen locks.
    OnDeviceLock,
    /// `-1` (or any other negative value): Never auto-lock automatically.
    Never,
}

impl LockMode {
    pub fn from_timeout_seconds(timeout_seconds: i64) -> Self {
        match timeout_seconds {
            0 => Self::ImmediateOnBackground,
            -2 => Self::OnDeviceLock,
            t if t < 0 => Self::Never,
            t => Self::TimeoutSeconds(t as u64),
        }
    }
}

/// Lock deadline and lifecycle state owned alongside `VaultSession` inside
/// `VAULT_STATE`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct LockState {
    pub mode: LockMode,
    pub lock_on_screen_lock: bool,
    pub in_background: bool,
    pub deadline_ms: Option<u64>,
    /// Active autofill/passkey or dirty-editor grace window.
    pub grace_until_ms: Option<u64>,
}

impl LockState {
    pub const fn new() -> Self {
        Self {
            mode: LockMode::TimeoutSeconds(DEFAULT_TIMEOUT_SECS),
            lock_on_screen_lock: true,
            in_background: false,
            deadline_ms: None,
            grace_until_ms: None,
        }
    }

    fn foreground_deadline(&self, now: u64) -> Option<u64> {
        match self.mode {
            LockMode::TimeoutSeconds(secs) => Some(now.saturating_add(secs.saturating_mul(1000))),
            LockMode::ImmediateOnBackground | LockMode::OnDeviceLock | LockMode::Never => None,
        }
    }

    fn background_deadline(&self, now: u64) -> Option<u64> {
        match self.mode {
            LockMode::ImmediateOnBackground => Some(now),
            LockMode::TimeoutSeconds(secs) => Some(now.saturating_add(secs.saturating_mul(1000))),
            LockMode::OnDeviceLock | LockMode::Never => None,
        }
    }

    /// True while a grace extension is still active.
    pub fn in_grace(&self, now: u64) -> bool {
        self.grace_until_ms.is_some_and(|until| now < until)
    }

    /// True when the active session has passed its lock deadline and is not
    /// protected by a live grace window.
    pub fn is_expired(&self, now: u64) -> bool {
        if self.in_grace(now) {
            return false;
        }
        self.deadline_ms.is_some_and(|deadline| now >= deadline)
    }

    /// Called when a fresh session is installed (interactive or external unlock).
    pub fn on_unlocked(&mut self, now: u64) {
        self.in_background = false;
        self.grace_until_ms = None;
        self.deadline_ms = self.foreground_deadline(now);
    }

    /// Called when the session is cleared (explicit lock or expiry).
    pub fn on_locked(&mut self) {
        self.deadline_ms = None;
        self.grace_until_ms = None;
    }

    /// Updates the policy and recalculates any active deadline.
    pub fn set_policy(
        &mut self,
        timeout_seconds: i64,
        lock_on_screen_lock: bool,
        is_unlocked: bool,
        now: u64,
    ) {
        self.mode = LockMode::from_timeout_seconds(timeout_seconds);
        self.lock_on_screen_lock = lock_on_screen_lock;
        if is_unlocked {
            self.deadline_ms = if self.in_background {
                self.background_deadline(now)
            } else {
                self.foreground_deadline(now)
            };
        } else {
            self.deadline_ms = None;
        }
    }

    /// Restarts the foreground inactivity deadline on user activity.
    pub fn note_activity(&mut self, is_unlocked: bool, now: u64) {
        if is_unlocked && !self.in_background {
            self.deadline_ms = self.foreground_deadline(now);
        }
    }

    /// Transitions to background. Returns `true` if the session must lock
    /// immediately (i.e. `ImmediateOnBackground` and not inside a grace window).
    pub fn note_background(&mut self, is_unlocked: bool, now: u64) -> bool {
        self.in_background = true;
        if !is_unlocked {
            self.on_locked();
            return false;
        }
        match self.mode {
            LockMode::ImmediateOnBackground => {
                if self.in_grace(now) {
                    // Defer until grace expires: the first check after grace ends
                    // sees `now >= deadline_ms` and locks immediately.
                    self.deadline_ms = Some(now);
                    false
                } else {
                    self.on_locked();
                    true
                }
            }
            LockMode::TimeoutSeconds(secs) => {
                self.deadline_ms = Some(now.saturating_add(secs.saturating_mul(1000)));
                false
            }
            LockMode::OnDeviceLock | LockMode::Never => {
                self.deadline_ms = None;
                false
            }
        }
    }

    /// Transitions to foreground after checking expiry. Returns `true` if the
    /// session remains unlocked (with a fresh foreground window), or `false` if
    /// it was locked or expired while suspended.
    pub fn note_foreground(&mut self, is_unlocked: bool, now: u64) -> bool {
        self.in_background = false;
        if !is_unlocked || self.is_expired(now) {
            self.on_locked();
            return false;
        }
        self.deadline_ms = self.foreground_deadline(now);
        true
    }

    /// True if a device/screen lock event should lock the vault under the
    /// active policy.
    pub fn should_lock_on_device_lock(&self) -> bool {
        match self.mode {
            LockMode::OnDeviceLock => true,
            LockMode::Never => false,
            LockMode::ImmediateOnBackground | LockMode::TimeoutSeconds(_) => {
                self.lock_on_screen_lock
            }
        }
    }

    /// Extends the grace window up to `MAX_GRACE_MS` from `now`. Never shortens
    /// an already-longer active grace window.
    pub fn extend_grace(&mut self, ms: u64, is_unlocked: bool, now: u64) {
        if !is_unlocked || ms == 0 {
            return;
        }
        let clamped = ms.min(MAX_GRACE_MS);
        let candidate = now.saturating_add(clamped);
        self.grace_until_ms = Some(
            self.grace_until_ms
                .map_or(candidate, |cur| cur.max(candidate)),
        );
    }
}

impl Default for LockState {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
static TEST_CLOCK_MS: AtomicU64 = AtomicU64::new(0);

/// Sets (or clears with `None`) the deterministic test clock override.
#[cfg(test)]
pub fn set_test_clock(ms: Option<u64>) {
    TEST_CLOCK_MS.store(ms.unwrap_or(0), Ordering::SeqCst);
}

/// Advances the deterministic test clock by `delta_ms`.
#[cfg(test)]
pub fn advance_test_clock(delta_ms: u64) -> u64 {
    TEST_CLOCK_MS.fetch_add(delta_ms, Ordering::SeqCst) + delta_ms
}

/// Sleep-inclusive monotonic clock in milliseconds, immune to NTP wall-clock
/// adjustments:
/// - Android / Linux: `CLOCK_BOOTTIME` (advances while suspended).
/// - macOS / iOS: `CLOCK_MONOTONIC_RAW` (Darwin continuous clock, advances
///   while sleeping and ignores NTP slewing).
/// - Fallback: `std::time::Instant` offset.
pub fn now_ms() -> u64 {
    #[cfg(test)]
    {
        let mocked = TEST_CLOCK_MS.load(Ordering::SeqCst);
        if mocked > 0 {
            return mocked;
        }
    }

    os_monotonic_sleep_inclusive_ms()
}

#[cfg(any(target_os = "android", target_os = "linux"))]
fn os_monotonic_sleep_inclusive_ms() -> u64 {
    let mut ts = libc::timespec {
        tv_sec: 0,
        tv_nsec: 0,
    };
    // SAFETY: `ts` is a valid aligned `timespec` out-pointer for `clock_gettime`.
    let rc = unsafe { libc::clock_gettime(libc::CLOCK_BOOTTIME, &mut ts) };
    if rc == 0 && ts.tv_sec >= 0 && ts.tv_nsec >= 0 {
        return (ts.tv_sec as u64)
            .saturating_mul(1000)
            .saturating_add((ts.tv_nsec as u64) / 1_000_000);
    }
    fallback_instant_ms()
}

#[cfg(any(target_os = "macos", target_os = "ios"))]
fn os_monotonic_sleep_inclusive_ms() -> u64 {
    let mut ts = libc::timespec {
        tv_sec: 0,
        tv_nsec: 0,
    };
    // SAFETY: `ts` is a valid aligned `timespec` out-pointer for `clock_gettime`.
    let rc = unsafe { libc::clock_gettime(libc::CLOCK_MONOTONIC_RAW, &mut ts) };
    if rc == 0 && ts.tv_sec >= 0 && ts.tv_nsec >= 0 {
        return (ts.tv_sec as u64)
            .saturating_mul(1000)
            .saturating_add((ts.tv_nsec as u64) / 1_000_000);
    }
    fallback_instant_ms()
}

#[cfg(not(any(
    target_os = "android",
    target_os = "linux",
    target_os = "macos",
    target_os = "ios"
)))]
fn os_monotonic_sleep_inclusive_ms() -> u64 {
    fallback_instant_ms()
}

fn fallback_instant_ms() -> u64 {
    use std::sync::OnceLock;
    use std::time::Instant;
    static START: OnceLock<Instant> = OnceLock::new();
    let start = START.get_or_init(Instant::now);
    1_000_000u64.saturating_add(start.elapsed().as_millis() as u64)
}
