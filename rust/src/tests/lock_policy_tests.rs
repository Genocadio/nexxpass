//! Tests for Phase 3 single lock-state owner in Rust (`vault/lock_policy.rs`
//! and `vault/state.rs`).

use std::path::PathBuf;
use std::sync::{Arc, Barrier};
use std::thread;
use std::time::{Duration, Instant};

use tempfile::TempDir;
use zeroize::Zeroizing;

use crate::api::export::verify_master_password;
use crate::api::internal::TEST_LOCK;
use crate::api::vault::{
    create_vault, is_unlocked, lock_vault, unlock_vault, vault_extend_grace, vault_lock_epoch,
    vault_note_activity, vault_note_background, vault_note_foreground, vault_on_device_locked,
    vault_set_lock_policy,
};
use crate::errors::NexxError;
use crate::vault::lock_policy::{
    advance_test_clock, set_test_clock, DEFAULT_TIMEOUT_SECS, MAX_GRACE_MS,
};
use crate::vault::state::{self, SessionOrigin, VaultSession};

struct ClockGuard;

impl ClockGuard {
    fn start_at(ms: u64) -> Self {
        set_test_clock(Some(ms));
        Self
    }
}

impl Drop for ClockGuard {
    fn drop(&mut self) {
        set_test_clock(None);
        state::clear_session();
        state::set_lock_policy(DEFAULT_TIMEOUT_SECS as i64, true);
    }
}

fn install_dummy_session() {
    state::set_session(VaultSession::new(
        Zeroizing::new([0x42u8; 32]),
        PathBuf::from("/tmp/nexxpass-lock-policy-test.db"),
        SessionOrigin::MasterPassword,
    ));
}

#[test]
fn timeout_mode_lazy_expiry_on_is_unlocked_and_with_session_bumps_epoch() {
    let _lock = TEST_LOCK.lock().unwrap_or_else(|p| p.into_inner());
    let _clock = ClockGuard::start_at(10_000);

    vault_set_lock_policy(60, true);
    install_dummy_session();
    let epoch_before = vault_lock_epoch();
    assert!(is_unlocked());

    // 59.999 s later: still unlocked.
    advance_test_clock(59_999);
    assert!(is_unlocked());
    assert_eq!(vault_lock_epoch(), epoch_before);

    // 1 ms later: lazily expired inside `is_unlocked()`, session zeroized, epoch bumped.
    advance_test_clock(1);
    assert!(!is_unlocked());
    assert_eq!(vault_lock_epoch(), epoch_before + 1);

    // Re-unlock and verify lazy expiry inside `with_session()` directly.
    install_dummy_session();
    let epoch_second = vault_lock_epoch();
    advance_test_clock(120_000);
    let res = state::with_session(|_| Ok(7));
    assert!(matches!(res, Err(NexxError::VaultLocked)));
    assert_eq!(vault_lock_epoch(), epoch_second + 1);
}

#[test]
fn activity_restarts_foreground_window_and_cannot_resurrect_expired_session() {
    let _lock = TEST_LOCK.lock().unwrap_or_else(|p| p.into_inner());
    let _clock = ClockGuard::start_at(50_000);

    vault_set_lock_policy(30, true);
    install_dummy_session();

    advance_test_clock(20_000);
    vault_note_activity();
    // 25s after activity (45s total) -> still unlocked because window restarted.
    advance_test_clock(25_000);
    assert!(is_unlocked());

    // 10s more -> expired (35s since last activity).
    advance_test_clock(10_000);
    vault_note_activity(); // must NOT resurrect expired session
    assert!(!is_unlocked());
}

#[test]
fn immediate_on_background_mode_locks_immediately_and_survives_foreground_idle() {
    let _lock = TEST_LOCK.lock().unwrap_or_else(|p| p.into_inner());
    let _clock = ClockGuard::start_at(100_000);

    vault_set_lock_policy(0, true);
    install_dummy_session();
    let epoch0 = vault_lock_epoch();

    // No foreground countdown in ImmediateOnBackground mode.
    advance_test_clock(3_600_000);
    assert!(is_unlocked());

    // Entering background locks immediately and bumps epoch.
    assert!(!vault_note_background());
    assert!(!is_unlocked());
    assert_eq!(vault_lock_epoch(), epoch0 + 1);
}

#[test]
fn background_sleep_expiry_caught_by_note_foreground() {
    let _lock = TEST_LOCK.lock().unwrap_or_else(|p| p.into_inner());
    let _clock = ClockGuard::start_at(200_000);

    vault_set_lock_policy(120, true);
    install_dummy_session();
    let epoch0 = vault_lock_epoch();

    assert!(vault_note_background());
    // Simulate 10 minutes of deep sleep (CLOCK_BOOTTIME / CLOCK_MONOTONIC_RAW advances).
    advance_test_clock(600_000);
    assert!(!vault_note_foreground());
    assert!(!is_unlocked());
    assert_eq!(vault_lock_epoch(), epoch0 + 1);

    // Returning *before* timeout grants a fresh full foreground window.
    install_dummy_session();
    assert!(vault_note_background());
    advance_test_clock(60_000);
    assert!(vault_note_foreground());
    // 100s after resume (160s since background) -> still unlocked because resume refreshed window.
    advance_test_clock(100_000);
    assert!(is_unlocked());
}

#[test]
fn device_lock_and_never_modes_behave_accurately() {
    let _lock = TEST_LOCK.lock().unwrap_or_else(|p| p.into_inner());
    let _clock = ClockGuard::start_at(300_000);

    // OnDeviceLock (-2): ignores background/idle, locks on device lock regardless of lock_on_screen_lock flag.
    vault_set_lock_policy(-2, false);
    install_dummy_session();
    assert!(vault_note_background());
    advance_test_clock(86_400_000);
    assert!(vault_note_foreground());
    assert!(is_unlocked());
    let epoch0 = vault_lock_epoch();
    assert!(vault_on_device_locked());
    assert!(!is_unlocked());
    assert_eq!(vault_lock_epoch(), epoch0 + 1);

    // Never (-1): ignores idle, background, AND device lock.
    vault_set_lock_policy(-1, true);
    install_dummy_session();
    assert!(vault_note_background());
    advance_test_clock(86_400_000);
    assert!(!vault_on_device_locked());
    assert!(vault_note_foreground());
    assert!(is_unlocked());

    // TimeoutSeconds with lock_on_screen_lock = false stays open on device lock.
    vault_set_lock_policy(300, false);
    assert!(!vault_on_device_locked());
    assert!(is_unlocked());

    // TimeoutSeconds with lock_on_screen_lock = true locks on device lock.
    vault_set_lock_policy(300, true);
    assert!(vault_on_device_locked());
    assert!(!is_unlocked());
}

#[test]
fn grace_window_defers_lock_until_grace_expires_and_clamps_to_max() {
    let _lock = TEST_LOCK.lock().unwrap_or_else(|p| p.into_inner());
    let _clock = ClockGuard::start_at(400_000);

    // ImmediateOnBackground (0) + active grace window protects an in-flight autofill/passkey flow.
    vault_set_lock_policy(0, true);
    install_dummy_session();
    // Ask for 10 minutes — must clamp to MAX_GRACE_MS (30s).
    vault_extend_grace(600_000);
    assert!(vault_note_background());
    assert!(is_unlocked());

    // Still inside 30s grace window.
    advance_test_clock(MAX_GRACE_MS - 1);
    assert!(is_unlocked());

    // The millisecond grace expires, fail-closed lock lands immediately.
    advance_test_clock(1);
    assert!(!is_unlocked());
}

#[test]
fn argon2id_verify_and_unlock_do_not_block_is_unlocked_on_other_threads() {
    let _lock = TEST_LOCK.lock().unwrap_or_else(|p| p.into_inner());
    let _clock = ClockGuard::start_at(500_000);
    vault_set_lock_policy(-1, false);

    let dir = TempDir::new().unwrap();
    let db_path = dir.path().join("concurrent.db");
    let db_str = db_path.to_str().unwrap().to_string();
    let password = b"ConcurrentTestPassword123!".to_vec();

    create_vault(db_str.clone(), password.clone()).unwrap();
    unlock_vault(db_str.clone(), password.clone()).unwrap();
    assert!(is_unlocked());

    // Run `verify_master_password` (which performs a full Argon2id KDF) on a
    // worker thread while the main thread repeatedly probes `is_unlocked()`.
    // If Argon2id held `VAULT_STATE`, probes would stall for the full KDF time.
    let barrier = Arc::new(Barrier::new(2));
    let worker_barrier = Arc::clone(&barrier);
    let pw_clone = password.clone();
    let handle = thread::spawn(move || {
        worker_barrier.wait();
        verify_master_password(pw_clone)
    });

    barrier.wait();
    let mut max_probe = Duration::ZERO;
    for _ in 0..20 {
        let start = Instant::now();
        assert!(is_unlocked());
        let elapsed = start.elapsed();
        if elapsed > max_probe {
            max_probe = elapsed;
        }
        thread::sleep(Duration::from_millis(2));
    }
    handle.join().unwrap().unwrap();
    assert!(
        max_probe < Duration::from_millis(100),
        "is_unlocked() stalled for {max_probe:?} while verify_master_password ran Argon2id"
    );

    lock_vault().unwrap();
    assert!(!is_unlocked());
}
