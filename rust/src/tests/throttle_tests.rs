//! Unlock-attempt throttling tests.
//!
//! Split in two halves. The first exercises the policy math directly — no vault,
//! no database, no KDF. The second drives the real API surface, because the
//! threat this feature addresses is behavioural: *which* code paths actually
//! refuse a guess, and whether a failure is counted where it cannot be rolled
//! back.
//!
//! Every end-to-end attempt pays a real Argon2id derivation (64 MiB, t=3), so
//! those tests configure the tightest policy that still exercises the behaviour
//! (usually one failure = one lockout) and keep their attempt counts small.
//!
//! The locked-state API reads the global DB path registered via `set_db_path`,
//! so every test here takes the shared serialization lock.

#[cfg(test)]
mod tests {
    use crate::api::{biometric::*, export::*, vault::*};
    use crate::database;
    use crate::errors::NexxError;
    use crate::vault::throttle::{self, UnlockPolicy};
    use tempfile::NamedTempFile;

    const GOOD: &[u8] = b"correct horse battery staple";
    const BAD: &[u8] = b"definitely the wrong password";

    fn lock_and_set_path(path: &str) -> std::sync::MutexGuard<'static, ()> {
        let guard = crate::api::internal::TEST_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        set_db_path(path.to_string());
        guard
    }

    fn temp_db_path() -> (NamedTempFile, String) {
        let f = NamedTempFile::new().expect("tmp file");
        let path = f.path().to_str().unwrap().to_string();
        std::fs::remove_file(&path).ok();
        (f, path)
    }

    /// A vault whose policy makes `free` failures enough to start throttling.
    fn tight_vault(free: i32) -> (NamedTempFile, String, std::sync::MutexGuard<'static, ()>) {
        let (tmp, path) = temp_db_path();
        let guard = lock_and_set_path(&path);
        create_vault(path.clone(), GOOD.to_vec()).expect("create");
        unlock_vault(path.clone(), GOOD.to_vec()).expect("unlock");
        set_unlock_policy(UnlockPolicyConfig {
            free_attempts: free,
            base_delay_secs: 60,
            max_delay_secs: 3600,
        })
        .expect("set policy");
        lock_vault().expect("lock");
        (tmp, path, guard)
    }

    /// Pretend the backoff window elapsed, without sleeping. This is the only
    /// honest way to test the "wait and retry" leg: a real wait is minutes.
    fn expire_backoff(path: &str) {
        let conn = database::open_db(path).expect("open");
        let mut meta = database::load_app_meta(&conn).expect("meta");
        meta.unlock_locked_until = 0;
        database::save_app_meta(&conn, &meta).expect("save");
    }

    // ── Policy math ──────────────────────────────────────────────────────────

    #[test]
    fn test_default_policy_matches_the_documented_shape() {
        let policy = UnlockPolicy::default();
        assert_eq!(policy.free_attempts, 3);
        assert_eq!(policy.base_delay_secs, 1);
        assert_eq!(policy.max_delay_secs, 300);

        // Free window: no delay at all.
        for failures in 0..=3 {
            assert_eq!(policy.delay_secs(failures), 0, "failures={failures}");
        }
        // Then the delay doubles from the base.
        assert_eq!(policy.delay_secs(4), 1);
        assert_eq!(policy.delay_secs(5), 2);
        assert_eq!(policy.delay_secs(6), 4);
        assert_eq!(policy.delay_secs(7), 8);
    }

    #[test]
    fn test_delay_doubles_then_caps_at_max() {
        let policy = UnlockPolicy {
            free_attempts: 0,
            base_delay_secs: 2,
            max_delay_secs: 32,
        };
        let expected = [(1, 2), (2, 4), (3, 8), (4, 16), (5, 32), (6, 32), (40, 32)];
        for (failures, want) in expected {
            assert_eq!(policy.delay_secs(failures), want, "failures={failures}");
        }
    }

    #[test]
    fn test_delay_saturates_instead_of_overflowing() {
        // A script that has been guessing for weeks produces an enormous failure
        // count. The shift and multiply must saturate, never panic in debug.
        let policy = UnlockPolicy {
            free_attempts: 0,
            base_delay_secs: u64::MAX,
            max_delay_secs: u64::MAX,
        };
        assert_eq!(policy.delay_secs(u32::MAX), u64::MAX);
        assert_eq!(policy.delay_secs(u32::MAX - 1), u64::MAX);
    }

    #[test]
    fn test_normalized_clamps_degenerate_settings() {
        // A zero delay must not survive: it would silently disable throttling.
        let policy = UnlockPolicy {
            free_attempts: 0,
            base_delay_secs: 0,
            max_delay_secs: 0,
        }
        .normalized();
        assert_eq!(policy.base_delay_secs, throttle::MIN_DELAY_SECS);
        assert_eq!(policy.max_delay_secs, throttle::MIN_DELAY_SECS);
        assert!(policy.delay_secs(1) >= throttle::MIN_DELAY_SECS);

        // A base above the cap would make the cap unreachable.
        let policy = UnlockPolicy {
            free_attempts: u32::MAX,
            base_delay_secs: 100_000,
            max_delay_secs: 10,
        }
        .normalized();
        assert_eq!(policy.free_attempts, throttle::MAX_FREE_ATTEMPTS);
        assert!(policy.base_delay_secs <= policy.max_delay_secs);

        // An unbounded cap is clamped to the hard ceiling.
        let policy = UnlockPolicy {
            free_attempts: 5,
            base_delay_secs: 1,
            max_delay_secs: u64::MAX,
        }
        .normalized();
        assert_eq!(policy.max_delay_secs, throttle::MAX_MAX_DELAY_SECS);
    }

    #[test]
    fn test_locked_until_and_retry_after() {
        let policy = UnlockPolicy {
            free_attempts: 0,
            base_delay_secs: 10,
            max_delay_secs: 300,
        };
        let now = 1_000_000;

        // Inside the grace window there is nothing to wait for.
        assert_eq!(policy.locked_until(now, 0), now);
        assert_eq!(policy.retry_after_secs(now, now), 0);

        let until = policy.locked_until(now, 1);
        assert_eq!(until, now + 10);
        assert_eq!(policy.retry_after_secs(now, until), 10);
        assert_eq!(policy.retry_after_secs(now + 4, until), 6);
        // Elapsed windows report zero, never a negative wait.
        assert_eq!(policy.retry_after_secs(now + 10, until), 0);
        assert_eq!(policy.retry_after_secs(now + 99, until), 0);
    }

    #[test]
    fn test_free_attempts_remaining_never_underflows() {
        let policy = UnlockPolicy::default(); // free = 3
        assert_eq!(policy.free_attempts_remaining(0), 3);
        assert_eq!(policy.free_attempts_remaining(2), 1);
        assert_eq!(policy.free_attempts_remaining(3), 0);
        assert_eq!(policy.free_attempts_remaining(9), 0);
    }

    // ── Date migration ───────────────────────────────────────────────────────

    #[test]
    fn test_legacy_app_meta_gains_throttle_columns() {
        let (_tmp, path) = temp_db_path();

        // A vault written by a build from before the throttle columns existed:
        // `app_meta` has only the original four columns.
        {
            let conn = rusqlite::Connection::open(&path).expect("open");
            conn.execute_batch(
                "CREATE TABLE app_meta (
                    id                      INTEGER PRIMARY KEY CHECK (id = 1),
                    last_master_unlock_at   INTEGER NOT NULL DEFAULT 0,
                    reverify_interval_days  INTEGER NOT NULL DEFAULT 14,
                    pin_fallback_enabled    INTEGER NOT NULL DEFAULT 0
                 );
                 INSERT INTO app_meta
                    (id, last_master_unlock_at, reverify_interval_days, pin_fallback_enabled)
                 VALUES (1, 1234, 30, 1);",
            )
            .expect("legacy schema");
        }

        // Opening through the normal path adds the columns...
        let conn = database::open_db(&path).expect("open");
        let meta = database::load_app_meta(&conn).expect("meta");
        assert_eq!(
            meta.last_master_unlock_at, 1234,
            "existing settings must survive the migration"
        );
        assert_eq!(meta.reverify_interval_days, 30);
        assert_eq!(meta.pin_fallback_enabled, 1);
        // ...back-filling the throttle defaults onto the row already present.
        assert_eq!(meta.unlock_fail_count, 0);
        assert_eq!(meta.unlock_locked_until, 0);
        assert_eq!(meta.throttle_free_attempts, 3);
        assert_eq!(meta.throttle_base_delay_secs, 1);
        assert_eq!(meta.throttle_max_delay_secs, 300);
        assert_eq!(meta.unlock_policy(), UnlockPolicy::default());

        // ...and running again is a no-op.
        let conn = database::open_db(&path).expect("reopen");
        assert_eq!(
            database::load_app_meta(&conn)
                .expect("meta")
                .reverify_interval_days,
            30
        );
    }

    // ── Enforced behaviour ───────────────────────────────────────────────────

    #[test]
    fn test_fresh_vault_reports_the_default_policy() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), GOOD.to_vec()).expect("create");

        let state = unlock_throttle_state().expect("state");
        assert_eq!(state.failed_attempts, 0);
        assert_eq!(state.locked_until, 0);
        assert_eq!(state.retry_after_secs, 0);
        assert_eq!(state.free_attempts_remaining, 3);
        assert_eq!(state.policy.free_attempts, 3);
        assert_eq!(state.policy.base_delay_secs, 1);
        assert_eq!(state.policy.max_delay_secs, 300);
    }

    #[test]
    fn test_failure_throttles_and_blocks_even_the_correct_password() {
        let (_tmp, path, _guard) = tight_vault(0);

        // First failure is a plain wrong-password error...
        let err = unlock_vault(path.clone(), BAD.to_vec()).unwrap_err();
        assert!(
            matches!(err, NexxError::InvalidMasterPassword),
            "unexpected error: {err:?}"
        );

        // ...and it immediately opens a backoff window.
        let state = unlock_throttle_state().expect("state");
        assert_eq!(state.failed_attempts, 1);
        assert_eq!(state.free_attempts_remaining, 0);
        assert!(
            state.retry_after_secs > 0,
            "expected a positive backoff, got {state:?}"
        );
        assert!(state.locked_until > 0);

        // The gate sits *before* verification: even the correct password is
        // refused. That refusal is what proves no KDF ran — had the password
        // been checked first, this call would have succeeded.
        let err = unlock_vault(path.clone(), GOOD.to_vec()).unwrap_err();
        assert!(
            matches!(err, NexxError::UnlockThrottled { retry_after_secs } if retry_after_secs > 0),
            "unexpected error: {err:?}"
        );
        assert!(
            !is_unlocked(),
            "a throttled attempt must not open a session"
        );

        // A refused attempt is not a guess, so the counter stands still.
        assert_eq!(unlock_throttle_state().expect("state").failed_attempts, 1);
    }

    #[test]
    fn test_backoff_widens_with_each_additional_failure() {
        let (_tmp, path, _guard) = tight_vault(1); // one free attempt

        // Failure inside the grace window: counted, but no wait imposed.
        unlock_vault(path.clone(), BAD.to_vec()).unwrap_err();
        let after_first = unlock_throttle_state().expect("state");
        assert_eq!(after_first.failed_attempts, 1);
        assert_eq!(after_first.retry_after_secs, 0);

        // First failure past the window. The clock has one-second granularity,
        // so allow a second of slack across the read.
        unlock_vault(path.clone(), BAD.to_vec()).unwrap_err();
        let after_second = unlock_throttle_state().expect("state");
        assert_eq!(after_second.failed_attempts, 2);
        assert!(
            (59..=60).contains(&after_second.retry_after_secs),
            "expected ~60 s, got {}",
            after_second.retry_after_secs
        );

        // Clear the window without waiting, then fail again: the next window is
        // twice as long, because the counter — not just the timestamp — advanced.
        expire_backoff(&path);
        unlock_vault(path.clone(), BAD.to_vec()).unwrap_err();
        let after_third = unlock_throttle_state().expect("state");
        assert_eq!(after_third.failed_attempts, 3);
        assert!(
            (119..=120).contains(&after_third.retry_after_secs),
            "expected ~120 s, got {}",
            after_third.retry_after_secs
        );
        assert!(
            after_third.retry_after_secs > after_second.retry_after_secs,
            "the window must widen with each further failure"
        );
    }

    #[test]
    fn test_success_after_the_window_resets_the_counter() {
        let (_tmp, path, _guard) = tight_vault(0);

        unlock_vault(path.clone(), BAD.to_vec()).unwrap_err();
        assert!(unlock_throttle_state().expect("state").retry_after_secs > 0);

        expire_backoff(&path);
        unlock_vault(path.clone(), GOOD.to_vec()).expect("unlock after the window");
        assert!(is_unlocked());

        let state = unlock_throttle_state().expect("state");
        assert_eq!(state.failed_attempts, 0);
        assert_eq!(state.retry_after_secs, 0);
        assert_eq!(state.locked_until, 0);
        assert_eq!(
            state.free_attempts_remaining, 0,
            "policy still has no grace window"
        );
        lock_vault().expect("lock");
    }

    #[test]
    fn test_failure_count_survives_a_reopened_database() {
        let (_tmp, path, _guard) = tight_vault(0);
        unlock_vault(path.clone(), BAD.to_vec()).unwrap_err();

        // A separate connection stands in for an app restart: the throttle is
        // persisted, so killing the app does not hand the attacker a fresh
        // budget.
        let conn = database::open_db(&path).expect("open");
        let meta = database::load_app_meta(&conn).expect("meta");
        assert_eq!(meta.unlock_fail_count, 1);
        assert!(meta.unlock_locked_until > 0);
    }

    #[test]
    fn test_verify_master_password_shares_the_throttle() {
        let (_tmp, path, _guard) = tight_vault(0);
        unlock_vault(path.clone(), GOOD.to_vec()).expect("unlock");

        // A wrong re-verification is a guess and is counted...
        let err = verify_master_password(BAD.to_vec()).unwrap_err();
        assert!(
            matches!(err, NexxError::InvalidMasterPassword),
            "unexpected error: {err:?}"
        );
        // ...so the next check is refused before deriving anything. Without
        // this, the re-verification prompt would be an unlimited oracle.
        let err = verify_master_password(GOOD.to_vec()).unwrap_err();
        assert!(
            matches!(err, NexxError::UnlockThrottled { .. }),
            "unexpected error: {err:?}"
        );

        // The throttle gates verification, not the live session.
        assert!(
            is_unlocked(),
            "a throttled re-check must not lock the vault"
        );

        expire_backoff(&path);
        verify_master_password(GOOD.to_vec()).expect("correct re-verification");
        assert_eq!(unlock_throttle_state().expect("state").failed_attempts, 0);
        lock_vault().expect("lock");
    }

    #[test]
    fn test_enroll_biometric_slot_shares_the_throttle() {
        let (_tmp, _path, _guard) = tight_vault(0);

        // Enrolment verifies the master password, so leaving it unthrottled
        // would have been the way around the whole mechanism.
        let err = enroll_biometric_slot(BAD.to_vec()).unwrap_err();
        assert!(
            matches!(err, NexxError::InvalidMasterPassword),
            "unexpected error: {err:?}"
        );
        assert_eq!(unlock_throttle_state().expect("state").failed_attempts, 1);

        let err = enroll_biometric_slot(GOOD.to_vec()).unwrap_err();
        assert!(
            matches!(err, NexxError::UnlockThrottled { .. }),
            "unexpected error: {err:?}"
        );
        assert!(
            !biometric_slot_exists().expect("slot check"),
            "a refused enrolment must not create slot 2"
        );
    }

    #[test]
    fn test_change_master_password_failure_survives_the_rollback() {
        let (_tmp, path, _guard) = tight_vault(0);

        let err = change_master_password(path.clone(), BAD.to_vec(), b"a new password".to_vec())
            .unwrap_err();
        assert!(
            matches!(err, NexxError::InvalidMasterPassword),
            "unexpected error: {err:?}"
        );

        // The rotation transaction unwound, but the failure accounting was
        // written outside it — otherwise this path would be a guessing oracle
        // that erases its own evidence on every wrong guess.
        let state = unlock_throttle_state().expect("state");
        assert_eq!(
            state.failed_attempts, 1,
            "a rolled-back rotation must not erase the failure count"
        );
        assert!(state.retry_after_secs > 0);

        let err = change_master_password(path.clone(), GOOD.to_vec(), b"a new password".to_vec())
            .unwrap_err();
        assert!(
            matches!(err, NexxError::UnlockThrottled { .. }),
            "unexpected error: {err:?}"
        );

        // Once the window clears, rotation works and the new password opens the
        // vault — the throttle did not leave the vault stranded.
        expire_backoff(&path);
        change_master_password(path.clone(), GOOD.to_vec(), b"a new password".to_vec())
            .expect("rotate");
        unlock_vault(path.clone(), b"a new password".to_vec()).expect("unlock with new password");
        lock_vault().expect("lock");
    }

    #[test]
    fn test_biometric_unlock_is_independent_of_the_master_throttle() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);

        create_vault(path.clone(), GOOD.to_vec()).expect("create");
        unlock_vault(path.clone(), GOOD.to_vec()).expect("unlock");
        let secret = enroll_biometric_slot(GOOD.to_vec()).expect("enroll");
        set_unlock_policy(UnlockPolicyConfig {
            free_attempts: 0,
            base_delay_secs: 600,
            max_delay_secs: 600,
        })
        .expect("policy");
        lock_vault().expect("lock");

        // Lock the master-password path out entirely.
        unlock_vault(path.clone(), BAD.to_vec()).unwrap_err();
        assert!(matches!(
            unlock_vault(path.clone(), GOOD.to_vec()),
            Err(NexxError::UnlockThrottled { .. })
        ));

        // Biometrics are a different factor with a different counter, so the
        // vault is not locked out of its own convenience path.
        unlock_with_biometric_secret(secret).expect("biometric unlock");
        assert!(is_unlocked());
        lock_vault().expect("lock");

        // Conversely, a wrong S does not consume master-password attempts.
        let before = unlock_throttle_state().expect("state").failed_attempts;
        assert!(unlock_with_biometric_secret(vec![0u8; 32]).is_err());
        assert_eq!(
            unlock_throttle_state().expect("state").failed_attempts,
            before,
            "a wrong biometric secret must not advance the master-password counter"
        );
    }

    // ── Policy settings ──────────────────────────────────────────────────────

    #[test]
    fn test_policy_change_requires_an_unlocked_session() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), GOOD.to_vec()).expect("create");

        // Locked: the throttle cannot be weakened. Otherwise anyone able to
        // drive the UI at a locked vault could simply switch it off.
        let err = set_unlock_policy(UnlockPolicyConfig {
            free_attempts: 64,
            base_delay_secs: 1,
            max_delay_secs: 1,
        })
        .unwrap_err();
        assert!(
            matches!(err, NexxError::VaultLocked),
            "unexpected error: {err:?}"
        );
        assert_eq!(unlock_policy().expect("policy").free_attempts, 3);

        // Unlocked: the settings screen can tune it.
        unlock_vault(path.clone(), GOOD.to_vec()).expect("unlock");
        set_unlock_policy(UnlockPolicyConfig {
            free_attempts: 8,
            base_delay_secs: 2,
            max_delay_secs: 600,
        })
        .expect("set policy");
        lock_vault().expect("lock");

        // And it is persisted, readable while locked.
        let policy = unlock_policy().expect("policy");
        assert_eq!(policy.free_attempts, 8);
        assert_eq!(policy.base_delay_secs, 2);
        assert_eq!(policy.max_delay_secs, 600);
    }

    #[test]
    fn test_out_of_range_policy_is_clamped_not_trusted() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), GOOD.to_vec()).expect("create");
        unlock_vault(path.clone(), GOOD.to_vec()).expect("unlock");

        // Negative counts and zero delays must not be able to disable throttling.
        set_unlock_policy(UnlockPolicyConfig {
            free_attempts: -5,
            base_delay_secs: 0,
            max_delay_secs: 0,
        })
        .expect("set policy");
        let policy = unlock_policy().expect("policy");
        assert_eq!(policy.free_attempts, 0);
        assert!(policy.base_delay_secs >= throttle::MIN_DELAY_SECS as i64);
        assert!(policy.max_delay_secs >= throttle::MIN_DELAY_SECS as i64);

        // An unbounded cap is clamped to the hard ceiling.
        set_unlock_policy(UnlockPolicyConfig {
            free_attempts: 3,
            base_delay_secs: 5,
            max_delay_secs: i64::MAX,
        })
        .expect("set policy");
        let policy = unlock_policy().expect("policy");
        assert_eq!(policy.max_delay_secs, throttle::MAX_MAX_DELAY_SECS as i64);
        assert!(policy.base_delay_secs <= policy.max_delay_secs);
        lock_vault().expect("lock");
    }
}
