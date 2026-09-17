NexxPass — Agent Next Tasks (Task 3: Biometric Unlock via Android Keystore)

Project Context

NexxPass is a cross-platform password manager.

Current development target:

Android first

Flutter/Dart frontend

Rust security/core layer

Package/organization: com.nexxserve

Application name: NexxPass

Task 1 (architecture) is COMPLETE.
Task 2 (vault format + cryptographic core) is COMPLETE.

The following already exist and must NOT be recreated or redesigned:

Envelope key hierarchy: master password → Argon2id → KEK → wraps DEK

Vault header format version 1, with key slots (slot type 2 RESERVED for this task)

XChaCha20-Poly1305 record encryption, header bound as AAD

SQLite storage with an authenticated manifest

Record CRUD, password generator, auto-lock, clipboard clearing

Do NOT bump the vault format version in this task.

Do NOT re-derive, rotate, or regenerate the DEK.

Do NOT touch the record encryption path.

Current Goal

Let a user unlock an existing vault with a biometric (fingerprint or face)
instead of typing the master password, without weakening the security of the
master password path.

After this task, NexxPass must be able to:

Enroll biometric unlock (requires the master password to enroll)

Unlock the vault with a biometric

Fall back to the master password at any time

Disable biometric unlock and destroy the associated key material

Detect when biometric enrollment on the device has changed, and refuse

Scope Decisions (LOCKED for this task)

Biometric unlock is a CONVENIENCE, not a second factor.

It does not make the vault more secure. It makes it less annoying. The
design must not create a weaker path into the vault than the master
password already provides.

BIOMETRIC_STRONG only (Class 3). Do not accept Class 2 / weak biometrics.

Device credential (PIN / pattern / password) fallback: OFF by default.

Offer it as an explicit opt-in setting. A 4-digit device PIN is a much
weaker gate than a master password, and the user must choose it knowingly.

Autofill service: still DEFERRED to Task 4.

iOS / desktop: still OUT OF SCOPE. Structure the Dart layer so a future
platform implementation can slot in behind the same interface, but do not
write iOS code.

Sync: still OUT OF SCOPE.

Recovery: still NOT IMPLEMENTED. Biometric unlock is NOT recovery. If the
user forgets the master password, the vault is still permanently lost, even
if biometrics currently work.

1. Architecture — How the Biometric Path Works

The problem: Android Keystore keys are non-exportable. Raw key bytes can never
leave the Keystore. All Keystore crypto must run through a Cipher object on the
Android (Kotlin) side.

The naive approach — have Kotlin unwrap the DEK directly — puts the DEK in JVM
memory, where it cannot be reliably zeroized. Do NOT do that.

Required design — a biometric secret in between:

  Biometric prompt
        │
        ▼
  Keystore AES-256-GCM key (non-exportable, auth-required)
        │
        ▼  unwraps
  Biometric Secret S (32 bytes, random, generated at enrollment)
        │
        ▼  crosses into Rust
  Rust uses S as a KEK
        │
        ▼  XChaCha20-Poly1305 unwrap of key slot 2
  DEK
        │
        ▼
  Vault unlocks exactly as it does on the master password path

What this buys:

The DEK never enters JVM memory.

Key slot 2 uses the exact format already reserved in Task 2 — 24-byte
XChaCha nonce, 48-byte wrapped DEK. No format change.

The unwrap of the DEK still happens in Rust, so all the existing zeroize
and AAD guarantees apply unchanged.

S is sensitive and does briefly exist in JVM memory. That is a real but much
smaller exposure than the DEK, and it is recoverable — S can be rotated
without re-encrypting anything. Document it as a known limitation.

2. Keystore Key Configuration

Create one Keystore key at enrollment.

Alias:

com.nexxserve.nexxpass.biometric_v1

Required KeyGenParameterSpec configuration:

purposes:                      ENCRYPT | DECRYPT
block modes:                   GCM
encryption paddings:           NONE
key size:                      256
setUserAuthenticationRequired: true
setInvalidatedByBiometricEnrollment: true

Authentication validity:

Use per-use authentication, bound to a CryptoObject.

On API 30+: setUserAuthenticationParameters(0, AUTH_BIOMETRIC_STRONG)

Do NOT use setUserAuthenticationValidityDuration with a time window. A
time window means the key is usable without a prompt for that duration,
including by anything else running in the process.

StrongBox:

Call setIsStrongBoxBacked(true) if the device reports
FEATURE_STRONGBOX_KEYSTORE.

Catch StrongBoxUnavailableException and retry without it. Do not fail
enrollment because StrongBox is missing.

Record which backing was used and surface it in Settings → About
("Hardware-backed: StrongBox / TEE / Software"). Do not claim hardware
backing that is not there.

Refuse to enroll at all if:

BiometricManager.canAuthenticate(BIOMETRIC_STRONG) != BIOMETRIC_SUCCESS

The device has no secure lock screen

3. Enrollment Flow

Enrollment requires the vault to be unlocked by master password. Never enroll
from an already-biometric-unlocked session.

Steps:

1. User toggles "Unlock with biometrics" in Settings.
2. Prompt for the master password again, even if the vault is unlocked.
   Verify it via Rust.
3. Rust generates S: 32 random bytes from OsRng.
4. Rust wraps the DEK with S using XChaCha20-Poly1305, with the vault header
   as AAD, exactly as the master password slot does. Writes it into key
   slot 2 of the header (slot_type = 2).
5. Rust returns S to Kotlin, once.
6. Kotlin generates the Keystore key, shows a BiometricPrompt bound to an
   encrypt-mode CryptoObject, and on success encrypts S.
7. Kotlin persists the 12-byte GCM IV and the wrapped S.
8. Both sides zeroize their copy of S.

If any step after 3 fails, roll back: remove key slot 2, delete the Keystore
key, delete the stored blob. Do not leave a half-enrolled state.

Storage for the Keystore blob:

Add a table to the existing database. Do NOT put it in the vault header,
because the header is bound as AAD and must not change shape.

CREATE TABLE biometric_meta (
    id             INTEGER PRIMARY KEY CHECK (id = 1),
    key_alias      TEXT NOT NULL,
    gcm_iv         BLOB NOT NULL,
    wrapped_secret BLOB NOT NULL,
    enrolled_at    INTEGER NOT NULL,
    backing        TEXT NOT NULL
);

This blob is not secret on its own — it is useless without the Keystore key,
which cannot be extracted. Storing it beside the vault is fine.

4. Unlock Flow

1. UnlockScreen detects that biometric unlock is enrolled.
2. Show the biometric prompt automatically on screen entry, plus a visible
   "Use master password instead" affordance.
3. Kotlin loads the IV and wrapped S, builds a decrypt-mode Cipher, shows
   BiometricPrompt with the CryptoObject.
4. On success, Kotlin decrypts S and passes it to Rust as a Uint8List.
5. Rust unwraps the DEK from key slot 2 using S, with the header as AAD.
6. Rust zeroizes S. Kotlin overwrites its byte array.
7. Vault is unlocked. The session is identical to a master password session.

The prompt must not be able to strand the user — cancelling returns to master
password entry, never to a dead screen.

5. Invalidation Handling

This is the part that is usually done badly. Handle all of it.

KeyPermanentlyInvalidatedException on decrypt means the device's biometric
enrollment changed — a new fingerprint was added, or all were removed. Because
setInvalidatedByBiometricEnrollment(true) is set, the Keystore key is dead.

On this exception:

Delete the Keystore key.

Delete the biometric_meta row.

Remove key slot 2 from the vault header via Rust.

Tell the user plainly: biometric unlock was disabled because the device's
biometrics changed, and they need to unlock with the master password and
re-enroll if they want it back.

Do NOT silently re-enroll. Do NOT retry. Do NOT leave slot 2 populated.

Also handle:

User removes the device lock screen entirely → same teardown.

UnrecoverableKeyException / KeyStoreException on load → same teardown.

BIOMETRIC_ERROR_LOCKOUT → too many failed attempts, temporary. Show the
master password path. Do not tear down.

BIOMETRIC_ERROR_LOCKOUT_PERMANENT → require master password for this
session. Do not tear down; Android clears this after a device unlock.

BIOMETRIC_ERROR_NO_BIOMETRICS after enrollment → teardown.

App reinstall or data clear → the Keystore key may survive while the blob does
not. Treat a missing blob with a present key as inconsistent, and tear down.

6. Master Password Re-verification

Biometric unlock must not let a user go indefinitely without their master
password — they will forget it, and there is no recovery.

Require the master password, not a biometric, when:

The vault has never been unlocked on this install

The device has rebooted since the last master password unlock

It has been more than 14 days since the last master password unlock
(configurable 7 / 14 / 30 days, no "never" option)

The user is enrolling or disabling biometrics

The user is changing the master password

The user is viewing or exporting anything in bulk, if such a feature exists

Store only the timestamp of the last master password unlock. Never store the
password, a hash of it, or anything derived from it, for this purpose.

7. Disabling Biometric Unlock

From Settings, a "Disable biometric unlock" action must:

Delete the Keystore key by alias

Delete the biometric_meta row

Zero and remove key slot 2 from the header via Rust

Confirm to the user that it is off

Do not require the master password to disable. Turning a convenience off should
never be gated; only turning it on is.

Also destroy all of the above when the vault itself is deleted.

8. Rust API Additions

Add only these. The boundary stays small.

biometric_slot_exists() -> bool
enroll_biometric_slot(master_password: Vec<u8>) -> Result<Vec<u8>>
    // verifies master password, generates S, writes slot 2, returns S once
unlock_with_biometric_secret(secret: Vec<u8>) -> Result<()>
remove_biometric_slot() -> Result<()>
last_master_unlock_timestamp() -> Result<i64>
requires_master_password() -> Result<bool>

NEVER expose:

The DEK, in any form, on any path

Key slot contents

The vault header

A function that returns S more than once

A function that writes slot 2 without verifying the master password

enroll_biometric_slot is the only function in the entire codebase that returns
key-adjacent material across the bridge. Comment it as such, loudly.

9. Platform Channel

Implement the Keystore work in Kotlin, reached over a dedicated MethodChannel.

Channel: com.nexxserve.nexxpass/biometric

Methods:

isAvailable()             -> { available: bool, reason: String, backing: String }
enroll(secret: ByteArray) -> { iv: ByteArray, wrapped: ByteArray, backing: String }
unlock(iv, wrapped)       -> ByteArray   (S)
destroy()                 -> void

Rules:

Pass secrets as ByteArray / Uint8List. Never as String. JVM and Dart strings
are immutable and cannot be wiped.

Overwrite every ByteArray holding S with zeros in a finally block.

Never log a channel argument. Do not add a generic "log all channel calls"
debug helper.

Use androidx.biometric:biometric — do not hand-roll FingerprintManager.

The BiometricPrompt must run on the main activity. Handle the case where the
activity is backgrounded mid-prompt.

10. Flutter Layer

Define an abstract interface so a future iOS implementation can slot in:

abstract class BiometricUnlockService {
  Future<BiometricAvailability> checkAvailability();
  Future<void> enroll(Uint8List secret);
  Future<Uint8List> unlock();
  Future<void> destroy();
}

Implement AndroidBiometricUnlockService against the channel. Do not write an
iOS implementation.

UI changes:

UnlockScreen
    → biometric prompt on entry when enrolled
    → "Use master password instead" always visible
    → clear, specific message when biometrics were invalidated
    → clear message when the master password is required by the interval rule

SettingsScreen
    → "Unlock with biometrics" toggle
    → shows availability reason when unavailable (no hardware, none
      enrolled, no secure lock screen)
    → "Require master password every: 7 / 14 / 30 days"
    → "Allow device PIN as fallback" (default OFF, with a warning)
    → About section shows hardware backing

Keep this in a feature folder with its own Riverpod providers. Do not add
biometric state to the vault provider.

11. Interaction With Auto-Lock

Auto-lock behaviour from Task 2 is unchanged. Biometric unlock changes only how
the user gets back in.

Verify:

Auto-lock still zeroizes the DEK. Biometric enrollment must not keep a copy
of the DEK alive anywhere.

Backgrounding during a biometric prompt does not leave the vault unlocked.

The unlock path after auto-lock is identical to the cold-start path.

FLAG_SECURE still applies while the prompt is showing.

12. Tests

Rust (unit, no device needed):

enroll_biometric_slot with the wrong master password fails and writes
nothing.

Slot 2 round-trip: enroll, then unwrap the DEK with S, and confirm it is the
same DEK the master password path produces.

Unlock with a wrong S fails with an authentication error, not a panic.

Slot 2 is bound to the header as AAD: flip a header byte, unwrap fails.

remove_biometric_slot leaves slot 1 working and the records decryptable.

Enrolling twice replaces slot 2 rather than appending a third slot.

Records still decrypt identically after enroll and after remove.

S is zeroized after enrollment returns (test via a wrapper type, not by
reading freed memory).

Instrumented / on-device (emulator with a fingerprint enrolled via
`adb -e emu finger touch 1`):

Enroll, lock, unlock with biometric, read a record.

Cancel the prompt, fall back to master password, unlock.

Fail the biometric several times, hit lockout, fall back cleanly.

Enroll a new fingerprint on the device, then attempt unlock. Assert the
teardown path runs and the user is told why.

Disable biometrics, then assert the Keystore alias is gone and slot 2 is
gone.

Reboot simulation: assert the master password is required.

Flutter widget tests with a fake service:

UnlockScreen shows the biometric affordance only when enrolled.

The invalidation message renders correctly.

The Settings toggle reflects each availability state.

13. Documentation Updates

Update the existing docs. Do not create new parallel ones.

security.md

Document the biometric key hierarchy diagram from section 1.

State plainly: biometric unlock is convenience, not a second factor. It
does not increase the strength of the vault.

Document that S transits JVM memory and cannot be reliably zeroized there,
and that this is why S and not the DEK takes that path.

Document the 14-day master password re-verification and why it exists.

Document StrongBox vs TEE vs software backing, and that backing varies by
device.

Keep the existing "not audited" statement.

vault-format.md

Document key slot type 2 as now in use, its wrapping scheme, and its AAD.

Note that the format version stays at 1 because slot 2 was already reserved.

Document the biometric_meta table.

threat-model.md

Add or update these entries specifically:

Coerced unlock — a biometric can be applied to a sleeping, unconscious,
or unwilling person's device. A master password cannot. Note that the
user can disable biometrics if this is in their threat model.

Legal compulsion — jurisdictions treat biometrics and passwords
differently. State this neutrally as a factual consideration; do not give
legal advice.

Biometric false accept — Class 3 has a defined FAR. Cite the Android
Class 3 requirement rather than inventing a number.

Device PIN fallback weakens the gate substantially if enabled.

Keystore compromise on a rooted or exploited device.

Invalidation-on-enrollment as the mitigation for someone adding their own
fingerprint to a borrowed device.

architecture.md

Add the Kotlin platform channel to the layer diagram.

14. Security Rules (still binding, unchanged)

NEVER:

Log master passwords
Log vault contents
Log encryption keys
Log decrypted records
Store passwords in SharedPreferences
Store passwords in plaintext files
Send passwords to analytics
Send passwords to crash reporting
Hard-code encryption keys
Invent cryptographic algorithms
Commit secrets to Git

Additional for this task:

NEVER store the master password in the Keystore. The Keystore protects S.
It does not protect a stored password, because there is no stored password.

NEVER use a time-windowed Keystore auth validity.

NEVER accept Class 2 / weak biometrics.

NEVER pass S or the DEK as a String on any boundary.

NEVER log a MethodChannel argument or result.

NEVER auto-re-enroll after invalidation.

15. Git Hygiene

Confirm .gitignore still covers everything from Tasks 1 and 2, plus:

*.db
*.sqlite
*.sqlite3
nexxpass_vault*
test_vaults/

Run git status before finishing. No keystores, no test vaults, no secrets.

16. Final Verification Commands

Flutter:

flutter clean
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
flutter build apk --release

Rust:

cargo fmt --check
cargo check
cargo test
cargo clippy --all-targets --all-features -- -D warnings
cargo audit

On device / emulator with a fingerprint enrolled:

flutter run
flutter test integration_test

Verify manually, with logcat open the whole time:

Enroll requires the master password even when already unlocked

Biometric unlock works and opens a fully functional vault

Cancel falls back cleanly

Adding a fingerprint on the device disables biometric unlock with a clear
explanation

Disabling removes the Keystore key and slot 2

Records are unaffected throughout

No secret, no key, no record content, and no channel payload appears in
logcat at any point

17. Completion Criteria

Complete only when:

A user can enroll biometric unlock, with the master password required

Biometric unlock opens the vault, with the DEK unwrapped in Rust

The DEK never enters JVM or Dart memory

Key slot 2 is used exactly as reserved, with no format version bump

The Keystore key is Class 3, per-use auth, invalidated on enrollment change

StrongBox is used when available and falls back gracefully

Every invalidation and error path is handled and explained to the user

Master password re-verification fires on reboot and on the configured interval

Disabling destroys the Keystore key, the blob, and slot 2

Master password unlock still works identically at every point

All Rust tests pass, including the AAD and wrong-secret tests

Instrumented tests pass on a device or emulator

Clippy passes with -D warnings

Release APK builds

Documentation is updated to match the implementation

Nothing secret reaches logcat

18. Agent Final Report

## Completed

- Keystore key configuration (and backing observed on test device):
- Biometric secret design:
- Key slot 2 integration:
- Enrollment flow:
- Unlock flow:
- Invalidation handling:
- Master password re-verification:
- Disable / teardown:

## Platform Channel

- Methods implemented:
- How secrets are zeroized on the Kotlin side:

## Files Added / Modified

[list]

## Tests

Rust:
[result]

Instrumented (device/emulator, with which API level and which biometric):
[result]

Flutter widget:
[result]

Manual logcat audit:
[result]

## Known Limitations

[list — must include the S-in-JVM-memory exposure, device variation in
Keystore backing, and anything found during implementation]

## Security Review Needed

[list anything a reviewer should look at closely before Task 4]

## Next Recommended Task

Task 4: Android Autofill Service — filling credentials into other apps and
browsers, which is the largest remaining attack surface and needs its own
threat modelling before implementation.

Do not claim NexxPass is secure, audited, or production-ready at this stage.
Biometric unlock is a convenience feature and does not change that.
