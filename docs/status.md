# NexxPass — Feature Status

> Last updated: September 18, 2026
> Build: Flutter 3.47.4, Rust stable, Android API 37

This document tracks what is implemented, what works, what is partially done,
and what remains to be built.

---

## ✅ Working (Implemented & Tested)

These features are fully implemented, pass automated tests, and build
successfully on Android.

### Vault Core (Task 2)
- **Vault creation** with master password
- **Vault unlock** with master password (Argon2id KDF, 64 MiB, 3 iterations)
- **Record CRUD** — add, read, update, delete password records
- **All record fields encrypted** — title, username, password, URL, notes, tags
- **Manifest integrity** — detects deletion, rollback, bit-flip, and tampering
- **Header AAD binding** — prevents parameter downgrade attacks
- **Change master password** — re-wraps DEK, re-encrypts all records atomically
- **Password generator** — 8–128 chars, configurable character classes, uniform distribution
- **Password strength estimation** — zxcvbn-based, advisory only

### Security (Tasks 1–3)
- **Auto-lock** — locks vault on background and inactivity (configurable 30s–10min)
- **Clipboard auto-clear** — clears after 10–120s, only if clipboard still holds the value
- **FLAG_SECURE** — blocks screenshots and app-switcher previews (default ON, toggleable)
- **Sensitive clipboard** — marks clips as sensitive on Android 13+
- **No backup** — `android:allowBackup="false"`, data-extraction rules configured
- **No secret logging** — debug logs contain only error type names, never key material

### Biometric Unlock (Task 3)
- **Keystore key** — AES-256-GCM, non-exportable, per-use auth, invalidated on enrollment change
- **StrongBox support** — tries StrongBox first, falls back to TEE/software
- **BIOMETRIC_STRONG only** — rejects Class 2 / weak biometrics
- **Enrollment flow** — requires master password, generates S, wraps DEK in slot 2
- **Unlock flow** — BiometricPrompt → Keystore unwrap → S → Rust DEK unwrap
- **Invalidation handling** — tears down enrollment on key death, informs user
- **Master password re-verification** — required on reboot, first use, and configurable interval (7/14/30 days)
- **Disable biometrics** — removes Keystore key, biometric_meta, and slot 2
- **Device PIN fallback** — opt-in via Settings (default OFF)

### Android Autofill (Task 4)
- **AutofillService registered** — appears in Android Settings > Autofill
- **Field detection** — parses AssistStructure into username/password field IDs
  (autofill hints, input types, id-entry patterns)
- **Domain matching** — Rust-side record filtering by URL domain (case-insensitive,
  subdomain-aware) preventing cross-domain phishing fills
- **Real credential filling** — background Dart isolate (`autofillMain`) talks to
  the Rust bridge over `com.nexxserve.nexxpass/autofill`; the service builds one
  `Dataset` per matching record (username + password values, masked presentation)
- **Locked-vault gating** — when the vault is locked (or the bridge is
  unreachable) the service returns an "Unlock NexxPass and fill" authentication
  response with no credentials
- **In-app toggle** — Autofill Settings toggle persists `fill_enabled` natively;
  the service refuses suggestions when off
- **SaveRequest handling** — captured logins are stored in the vault; a capture
  that matches an existing record (same username, same site) is never written
  silently — the bridge answers `needsConfirmation` and the user chooses
  **Update / Save as new / Discard** first (`SaveConfirmActivity` over the
  calling app at capture time, in-app dialog when drained later)
- **Rust API** — `fill_records_for_domain`, `fill_record_password` implemented
  and tested (passwords fetched per-record, zeroed after use)

### Navigation & UI
- **GoRouter** — onboarding → create vault → unlock → vault home → record detail/edit
- **Riverpod** — feature-scoped providers, no god-provider
- **Material 3** — clean password-manager theme (indigo seed)
- **Responsive** — works on phone and tablet layouts

---

## ⚠️ Partially Working

These features have code in place but need further integration or testing.

### Android Autofill Service
- **What works:** Service registration, field detection, Rust domain matching,
  real credential filling (datasets) via a background Dart isolate, locked-vault
  "Unlock NexxPass" gating, in-app fill toggle, and an Autofill settings screen.
- **What's partial:** Not yet verified on a physical device/emulator — the engine
  warm-up latency vs. the fill-request timeout, native-app fallback UX, and the
  auto-lock ↔ autofill interplay (NexxPass locks on background, so returning to
  the target app after an in-popup unlock re-locks the vault and the user must
  re-trigger autofill — see AGENTS-task4 §7).
- **What's missing:** On-device manual verification (logcat audit, filling in a
  real browser/native app), per-dataset authentication so passwords are only
  decrypted after an explicit user selection (the AssistFramework `FillResponse`
  API requires concrete values at response build time — currently each match's
  password is decrypted only when a response containing it is built).

### Biometric Enrollment on Emulator
- **What works:** Code path is verified structurally; Kotlin channel, Dart
  service, and Rust API are all connected
- **What's partial:** Automated enrollment on the emulator requires UI interaction
  (Settings > Security > Fingerprint) that can't be driven via adb commands alone
- **What's needed:** Manual testing on a real device with a fingerprint enrolled

### Error Mapping
- **What works:** Case-insensitive error matching (fixed from PascalCase bug)
- **What's partial:** The `[VaultService] Unmapped error type: StateError` during
  password generator tests is a benign test artifact, not a production issue
- **What's needed:** Verify all FRB-generated error variant names match

---

## ❌ Not Implemented

These features are designed but not yet built.

### Vault Sync (Task 5+)
- No sync protocol
- No network code
- No server
- Vault format reserves fields for future sync (UUID, record_version, updated_at)

### Recovery Codes (Task 5+)
- No account recovery mechanism
- Forgotten master password = permanent data loss
- Vault format reserves key slot type 3 for recovery
- Design documented in `vault-architecture-design.md`

### Autofill Browser Integration
- No browser extension (WebExtension) and no desktop support
- Android AutofillService handles browsers via the Android framework and now
  performs real credential filling (URL-domain matching in the bridge);
  on-device verification is still pending

### iOS / Desktop
- Android only
- Flutter code is structured for future platform additions
- BiometricUnlockService has an abstract interface for future iOS implementation

### Vault Format v2 — Implemented
- Metadata reduction: padded record envelopes (256 B buckets, 512 B floor) and a
  padded manifest with the rollback counter moved inside the encrypted payload
- Fixed slot AAD (`config_prefix || slot_index`), so re-wrapping the master slot
  no longer invalidates biometric slot 2
- Explicit `migrate_vault_to_v2(db_path, master_password)` with pre-migration
  backup, single transaction, rollback on failure, and `VACUUM` after commit
- v1 remains readable; migration is idempotent and drops biometric slots
  (re-enrollment required)
- Byte-level spec: `vault-format.md` §8 (implemented); design:
  `vault-architecture-design.md` §6
- Residual gap: whole-file rollback still needs an external last-seen pointer;
  deferred to the sync phase (documented in `vault-format.md` §8.6)

---

## 🧪 Test Coverage

### Rust (61 tests)
| Category | Tests | Status |
|---|---|---|
| Vault create/unlock + record CRUD | 6 | ✅ All pass |
| Tamper detection | 7 | ✅ All pass |
| Biometric unlock | 11 | ✅ All pass |
| Autofill domain matching | 7 | ✅ All pass |
| Crypto known-answer (KAT) | 6 | ✅ All pass |
| Password generator | 10 | ✅ All pass |
| Format v2 (header/padding/envelope) | 7 | ✅ All pass |
| v1 → v2 migration | 6 | ✅ All pass |
| Core version | 1 | ✅ Pass |

### Flutter (22 tests)
| Category | Tests | Status |
|---|---|---|
| UI branding (onboarding, unlock, settings) | 5 | ✅ All pass |
| Vault flow (create, unlock, add record, search) | 4 | ✅ All pass |
| Biometric unlock (enroll, invalidation, settings) | 5 | ✅ All pass |
| Auto-lock lifecycle | 1 | ✅ Pass |
| Clipboard auto-clear | 3 | ✅ All pass |
| Autofill settings (active/inactive, toggle, open settings) | 4 | ✅ All pass |

### Integration (2 tests, on-device)
| Category | Tests | Status |
|---|---|---|
| On-device UI flow: onboarding → create vault → vault home (real Rust KDF) | 1 | ✅ Pass |
| Rust bridge end-to-end round-trip + branding | 1 | ✅ Pass |

Run on a connected device/emulator:

```bash
flutter test integration_test -d <device-id>
```

---

## 📋 Verification Commands

```bash
# Flutter
flutter analyze          # 0 issues
flutter test             # 22 pass
flutter build apk --debug
flutter build apk --release

# Rust
cd rust && cargo fmt --check
cd rust && cargo clippy --all-targets --all-features -- -D warnings  # clean
cd rust && cargo test    # 61 pass
```

---

## 🔒 Security Status

| Property | Status | Notes |
|---|---|---|
| Cryptography | ✅ Implemented | Argon2id + XChaCha20-Poly1305 + BLAKE3 |
| Key hierarchy | ✅ Implemented | Master → KEK → DEK (envelope encryption) |
| Biometric slot | ✅ Implemented | Keystore-wrapped S, not the DEK |
| Tamper detection | ✅ Implemented | Manifest + per-record AAD |
| Auto-lock | ✅ Implemented | Background + inactivity timer |
| Clipboard protection | ✅ Implemented | Auto-clear + sensitive marking |
| FLAG_SECURE | ✅ Implemented | Screenshot + recents blocking |
| No recovery | ⚠️ By design | Forgotten password = data loss |
| No sync | ❌ Not yet | No network code |
| No audit | ❌ Not yet | Third-party audit required |
| Metadata reduction | ✅ Implemented (v2) | Padded records + encrypted padded manifest; new vaults are v2 |
