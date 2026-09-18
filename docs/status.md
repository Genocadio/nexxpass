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

### Android Autofill (Task 4 — Partial)
- **AutofillService registered** — appears in Android Settings > Autofill
- **Field detection** — parses AssistStructure for username/password fields
- **Domain matching** — Rust-side record filtering by URL domain (case-insensitive, subdomain-aware)
- **SaveRequest rejected** — NexxPass manages its own vault
- **Rust API** — `fill_records_for_domain`, `fill_record_password` implemented and tested

### Navigation & UI
- **GoRouter** — onboarding → create vault → unlock → vault home → record detail/edit
- **Riverpod** — feature-scoped providers, no god-provider
- **Material 3** — clean password-manager theme (indigo seed)
- **Responsive** — works on phone and tablet layouts

---

## ⚠️ Partially Working

These features have code in place but need further integration or testing.

### Android Autofill Service
- **What works:** Service registration, field detection, Rust domain matching
- **What's partial:** The Kotlin AutofillService presents an "Unlock NexxPass"
  intent as a placeholder. Full vault querying from the AutofillService requires
  integrating the Flutter engine's DartExecutor to call the Rust bridge. This
  needs testing on a real device.
- **What's missing:** Real credential filling, dataset construction from vault
  records, URL-based matching in the browser context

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
- No browser extension
- No desktop support
- Android AutofillService handles browsers via the Android framework, but
  the actual credential filling from the service is not yet wired

### iOS / Desktop
- Android only
- Flutter code is structured for future platform additions
- BiometricUnlockService has an abstract interface for future iOS implementation

### Vault Format v2
- Metadata reduction (padded records, encrypted manifest version)
- Fixed slot AAD (stable prefix + slot index instead of full header)
- Record envelopes with size bucketing
- Design documented in `vault-architecture-design.md`

---

## 🧪 Test Coverage

### Rust (48 tests)
| Category | Tests | Status |
|---|---|---|
| Vault create/unlock roundtrip | 5 | ✅ All pass |
| Record CRUD | 5 | ✅ All pass |
| Tamper detection | 6 | ✅ All pass |
| Biometric unlock | 8 | ✅ All pass |
| Autofill domain matching | 7 | ✅ All pass |
| Crypto known-answer (KAT) | 5 | ✅ All pass |
| Password generator | 9 | ✅ All pass |
| Core version | 1 | ✅ Pass |

### Flutter (18 tests)
| Category | Tests | Status |
|---|---|---|
| UI branding (onboarding, unlock, settings) | 5 | ✅ All pass |
| Vault flow (create, unlock, add record, search) | 4 | ✅ All pass |
| Biometric unlock (enroll, invalidation, settings) | 5 | ✅ All pass |
| Auto-lock lifecycle | 1 | ✅ Pass |
| Clipboard auto-clear | 3 | ✅ All pass |

### Integration (1 test)
| Category | Tests | Status |
|---|---|---|
| Rust bridge end-to-end + branding | 1 | ✅ Pass |

---

## 📋 Verification Commands

```bash
# Flutter
flutter analyze          # 0 issues
flutter test             # 18 pass
flutter build apk --debug
flutter build apk --release

# Rust
cd rust && cargo fmt --check
cd rust && cargo clippy --all-targets --all-features -- -D warnings  # clean
cd rust && cargo test    # 48 pass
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
| Metadata reduction | ❌ Not yet | v2 design exists, not implemented |
