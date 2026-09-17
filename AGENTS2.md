NexxPass — Agent Next Tasks (Task 2: Vault Format & Cryptographic Core)

Project Context

NexxPass is a cross-platform password manager.

Current development target:

Android first

Flutter/Dart frontend

Rust security/core layer

Package/organization: com.nexxserve

Application name: NexxPass

Task 1 (project architecture) is COMPLETE.

The following already exist and must NOT be recreated:

Flutter project with feature-oriented structure

Riverpod state management

GoRouter navigation

Rust core library

flutter_rust_bridge integration

docs/architecture.md, security.md, vault-format.md, threat-model.md

Placeholder screens: OnboardingScreen, UnlockScreen, VaultHomeScreen

Do NOT recreate the Flutter project.

Do NOT recreate the Rust workspace.

Do NOT rewrite the bridge configuration.

Current Goal

Implement a working, encrypted password vault.

After this task, NexxPass must be able to:

Create a vault with a master password

Unlock the vault with that master password

Add, read, edit, and delete password entries

Generate strong passwords

Copy a password to the clipboard with auto-clear

Lock the vault and wipe keys from memory

All cryptography and all key material stay in Rust.

Scope Decisions (LOCKED for this task)

These were open questions. They are now decided. Do not revisit them mid-task.

Sync: OUT OF SCOPE.

No sync code. No network code. No server.

BUT the vault format must reserve the fields sync will need.

Every record carries a UUID, a record_version counter, and an updated_at timestamp.

Account recovery: NOT IMPLEMENTED in v1.

A forgotten master password means permanent data loss.

The UI must state this explicitly during vault creation.

BUT the key-slot design must leave slots free so recovery can be added later
without a format migration.

Biometric unlock: DEFERRED to Task 3.

Do not integrate Android Keystore in this task.

BUT reserve key slot type 2 for it in the format.

Autofill service: DEFERRED to Task 4.

Browser extension / desktop: OUT OF SCOPE.

1. Cryptographic Primitives

Use established, audited Rust crates only.

Required:

argon2          — key derivation (Argon2id only)
chacha20poly1305 — XChaCha20-Poly1305 AEAD
rand            — CSPRNG via OsRng
zeroize         — memory wiping
secrecy         — secret wrapper types
uuid            — record identifiers
rusqlite        — storage

Do NOT:

Invent cryptographic algorithms

Implement AES, ChaCha, Argon2, or any primitive by hand

Use a general-purpose hash where a KDF is required

Use ECB mode for anything, ever

Use a non-AEAD cipher

Use rand::thread_rng for key material — use OsRng

Roll your own nonce counter

2. Key Hierarchy (Envelope Encryption)

Do NOT encrypt vault data directly with a password-derived key.

Required hierarchy:

Master Password
    │
    ▼  Argon2id (random salt, versioned parameters)
Key Encryption Key (KEK, 32 bytes)
    │
    ▼  XChaCha20-Poly1305 key wrap
Data Encryption Key (DEK, 32 bytes, random at vault creation)
    │
    ▼  XChaCha20-Poly1305
Record ciphertexts

Why this matters:

Changing the master password rewraps the DEK only. No re-encryption of records.

Raising Argon2id parameters rewraps the DEK only.

Biometric unlock (Task 3) becomes a second wrapping of the same DEK.

Recovery codes (future) become a third wrapping of the same DEK.

The DEK is generated once at vault creation and never changes.

The KEK is derived on every unlock and zeroized immediately after unwrapping the DEK.

3. Argon2id Parameters

Initial parameters:

algorithm:    Argon2id
memory:       65536 KiB (64 MiB)
iterations:   3
parallelism:  4
output:       32 bytes
salt:         16 bytes, random per vault, from OsRng

These parameters MUST be stored in the vault header, not hard-coded at the
unlock path. Unlock reads the parameters from the header.

Hard-coding parameters at unlock makes future parameter increases impossible.

Benchmark unlock on a mid-range Android device. Target 500ms–1s.

If 64 MiB causes OOM on low-end devices, document the finding and reduce
memory while raising iterations. Do not silently drop below 19 MiB.

4. Vault Header Format

Create the header as an explicit, versioned, byte-exact structure.

Layout:

Offset  Size  Field
------  ----  -----
0       8     magic = "NEXXVLT\0"
8       2     format_version (u16, LE) = 1
10      2     kdf_id (u16) = 1 (Argon2id)
12      4     kdf_memory_kib (u32)
16      4     kdf_iterations (u32)
20      4     kdf_parallelism (u32)
24      16    kdf_salt
40      2     aead_id (u16) = 1 (XChaCha20-Poly1305)
42      1     slot_count (u8)
43      ...   key slots

Key slot (73 bytes each):

Offset  Size  Field
------  ----  -----
0       1     slot_id (u8)
1       1     slot_type (u8)
2       24    nonce
26      48    wrapped_dek (32 bytes ciphertext + 16 byte tag)

Slot types:

1 = master password   (present in v1)
2 = android keystore  (RESERVED — Task 3)
3 = recovery code     (RESERVED — future)

In v1, exactly one slot exists, with slot_type = 1.

CRITICAL: The entire header, from offset 0 through the end of the last key
slot, MUST be passed as associated data (AAD) to every AEAD operation in the
vault — both the DEK unwrap and every record decryption.

Without this, an attacker with file access can downgrade kdf_memory_kib to 8
and brute-force the master password cheaply. The AAD binding makes any header
edit fail authentication.

5. Storage Layout

Use SQLite via rusqlite. Do not use a single monolithic encrypted blob file.

Reason: a blob file rewrites the entire vault on every keystroke-level change
and makes future sync deltas impossible.

Schema:

CREATE TABLE vault_meta (
    id          INTEGER PRIMARY KEY CHECK (id = 1),
    header      BLOB NOT NULL
);

CREATE TABLE records (
    uuid            TEXT PRIMARY KEY,
    nonce           BLOB NOT NULL,
    ciphertext      BLOB NOT NULL,
    record_version  INTEGER NOT NULL,
    updated_at      INTEGER NOT NULL
);

CREATE TABLE manifest (
    id                INTEGER PRIMARY KEY CHECK (id = 1),
    manifest_version  INTEGER NOT NULL,
    nonce             BLOB NOT NULL,
    ciphertext        BLOB NOT NULL
);

Do NOT use SQLCipher. Application-level record encryption is the design here;
adding SQLCipher on top would create two competing key management systems.

The SQLite file itself contains no plaintext secrets. Column names, row counts,
and timestamps are visible. Document this in vault-format.md.

6. The Manifest (Rollback & Deletion Protection)

Per-record AEAD authenticates record contents. It does NOT detect:

An attacker deleting a record row

An attacker restoring an old copy of a record row

An attacker copying a record row from an old backup

The manifest closes this gap.

Manifest plaintext (before encryption):

manifest_version: u64
entries: [ (uuid, record_version, blake3(ciphertext)) ]

The manifest is encrypted with the DEK, with the vault header as AAD.

manifest_version increments on every write to the vault.

On unlock, after decrypting the manifest:

Every uuid in the manifest MUST exist in records.

Every uuid in records MUST exist in the manifest.

Every record_version MUST match.

Every ciphertext hash MUST match.

On mismatch: refuse to unlock. Return a VaultIntegrityError naming the
failure class. Do not auto-repair. Do not silently drop records.

7. Record Format

Record plaintext is CBOR or JSON, serialized then encrypted.

Record fields:

uuid:        String (UUID v4)
title:       String
username:    String
password:    String
url:         Option<String>
notes:       Option<String>
totp_secret: Option<String>   (reserved, not used in v1 UI)
tags:        Vec<String>
created_at:  i64
updated_at:  i64

ALL fields are encrypted, including title and URL.

Titles and URLs leak what accounts a person holds. Encrypt them.

Consequence: search cannot run in SQL. Unlock decrypts all records into memory
and search runs over the in-memory set. For a few thousand entries this is fast
and leaks nothing. Document this tradeoff in vault-format.md.

Do NOT add a blind index or plaintext search column in this task.

Record AAD:

blake3(header) || uuid_bytes || record_version_le_bytes

This binds each ciphertext to its identity and version, so a record cannot be
moved to a different uuid or replayed at an older version.

8. Nonces

Use XChaCha20-Poly1305 with 24-byte nonces from OsRng.

Generate a fresh random nonce for every encryption operation.

With 24-byte random nonces, collision probability is negligible. Do NOT
implement a nonce counter.

Never reuse a nonce with the same key. On record update, generate a new nonce.

9. Memory Hygiene

All key material must be wrapped in secrecy::Secret or zeroize::Zeroizing.

Zeroize:

The KEK, immediately after unwrapping the DEK

The DEK, on lock

Decrypted record plaintexts, when dropped

Master password bytes, immediately after KDF

Any intermediate buffer holding plaintext

Implement Drop with zeroize for any struct holding secrets.

Known limitation to document in security.md: Dart strings are immutable and
garbage-collected and cannot be reliably zeroized. Therefore the master
password must be passed from Dart to Rust as a Uint8List, not a String, and
Dart must overwrite that list with zeros after the call returns.

This is imperfect. Document it as a known limitation rather than claiming
memory safety NexxPass does not have.

10. Rust API Boundary

Keep the exposed API small. Expose these and nothing more:

vault_exists() -> bool
create_vault(master_password: Vec<u8>) -> Result<()>
unlock_vault(master_password: Vec<u8>) -> Result<()>
lock_vault() -> Result<()>
is_unlocked() -> bool

list_records() -> Result<Vec<RecordSummary>>
get_record(uuid: String) -> Result<Record>
add_record(record: NewRecord) -> Result<String>
update_record(record: Record) -> Result<()>
delete_record(uuid: String) -> Result<()>

generate_password(opts: PasswordOptions) -> Result<String>
estimate_strength(password: String) -> Result<StrengthReport>

change_master_password(old: Vec<u8>, new: Vec<u8>) -> Result<()>

core_version() -> String

NEVER expose across the bridge:

The DEK or KEK, in any form

Argon2id output

The raw vault header

The SQLite connection

Any nonce

Any raw pointer

Any "debug" or "dump" function

The unlocked DEK lives in a Rust-side guarded global (Mutex or OnceLock) for
the duration of the unlocked session. Dart holds no key handle.

11. Password Generator

Implement in Rust. Use OsRng.

Options:

length:          usize (8–128, default 20)
use_uppercase:   bool
use_lowercase:   bool
use_digits:      bool
use_symbols:     bool
exclude_ambiguous: bool   (excludes 0O1lI|)

Requirements:

Use rejection sampling or a uniform range API. Do NOT use modulo reduction
over a byte — it biases the output distribution.

If a character class is enabled, guarantee at least one character from it,
then shuffle. Do not simply overwrite fixed positions.

Return the result as a zeroizable buffer.

Also implement a passphrase mode if a wordlist is available. If adding a
wordlist, use EFF Large (7776 words), verify the license, and commit the list
as a checked-in asset rather than fetching it at runtime.

12. Strength Estimation

Use the zxcvbn crate, or implement a clearly-labelled simple entropy estimate.

Do NOT present a naive "has a symbol, therefore strong" meter.

The estimate is advisory UI only. Never gate security decisions on it.

Do not block a user from saving a weak password. Warn, do not prevent.

13. Flutter Layer

Implement these screens, replacing the placeholders:

OnboardingScreen
    → explains NexxPass
    → leads to vault creation

CreateVaultScreen
    → master password + confirmation
    → strength meter
    → EXPLICIT warning: "If you forget this password, your data
      cannot be recovered. There is no reset."
    → requires the user to actively acknowledge that warning

UnlockScreen
    → master password entry
    → shows a loading state during Argon2id (it takes ~1s, this is expected)
    → generic failure message on wrong password

VaultHomeScreen
    → list of entries (title + username)
    → search field (filters the in-memory decrypted set)
    → add button
    → empty state

RecordDetailScreen
    → view fields
    → password hidden by default, tap to reveal
    → copy username / copy password
    → edit, delete (with confirmation)

RecordEditScreen
    → all editable fields
    → inline password generator

PasswordGeneratorScreen
    → options, regenerate, copy

SettingsScreen
    → change master password
    → clipboard clear timeout
    → auto-lock timeout
    → about / version (calls core_version())

Keep Riverpod providers per feature. No god-provider.

14. Locking Behaviour

Implement auto-lock. Lock the vault when:

The app goes to background (use AppLifecycleState)

An inactivity timer expires (default 2 minutes, configurable 30s–15min)

The user taps lock manually

On lock:

Call lock_vault() in Rust so the DEK is zeroized

Clear all decrypted records from Dart memory

Navigate to UnlockScreen

Clear the navigation stack so back cannot reach vault screens

Do NOT keep decrypted records in a Riverpod provider that survives lock.

15. Clipboard Handling

Copying a password must:

Write to the clipboard

Start a timer (default 30s, configurable, minimum 10s)

Clear the clipboard on expiry, but only if the clipboard still contains
the value NexxPass wrote

Show the user a countdown or at least a confirmation with the timeout

Document in threat-model.md that on Android, other applications with clipboard
access may read the clipboard during the window, and that Android 13+ shows a
clipboard preview which NexxPass should suppress by marking the clip sensitive
(ClipDescription.EXTRA_IS_SENSITIVE).

16. Android Hardening

Add to the Android layer:

FLAG_SECURE on the activity, to block screenshots and hide the app from the
recents thumbnail. Make it toggleable in settings, default ON.

android:allowBackup="false"

android:fullBackupContent and dataExtractionRules configured to exclude the
vault database

Verify the vault database lives in internal app storage, not external storage

Verify no cleartext network config is needed (there is no network in this task)

17. Error Handling

Define an explicit Rust error enum. Map it across the bridge.

Required variants:

VaultNotFound
VaultAlreadyExists
InvalidMasterPassword
VaultLocked
VaultIntegrityError { kind }
RecordNotFound
StorageError
CryptoError
UnsupportedFormatVersion { found, supported }

Rules:

InvalidMasterPassword and a failed AEAD tag check must be indistinguishable
to the caller and must take similar time. Do not leak which failed.

Never include key material, plaintext, or password bytes in an error message.

Never include an error message in a log that could contain record contents.

Handle every Result explicitly. No unwrap() in library code. Use expect()
only where a panic is genuinely correct and document why.

18. Tests — Rust

Required:

Known-answer tests for Argon2id against RFC 9106 / crate test vectors.
Do not write your own expected values by running your own code.

Known-answer tests for XChaCha20-Poly1305 against published vectors.

Vault create → unlock roundtrip.

Unlock with wrong password fails with InvalidMasterPassword.

Record add → get → update → delete roundtrip.

Tampered record ciphertext fails authentication.

Tampered header (flip one byte of kdf_memory_kib) fails to unlock.

Deleted record row is detected by manifest check.

Record rolled back to an older ciphertext is detected by manifest check.

Record ciphertext copied onto a different uuid fails to decrypt.

change_master_password: old password stops working, new one works, all
records still decrypt.

Generator produces requested length and honours every character class flag.

Generator output distribution is not obviously biased (chi-square over a
large sample, loose threshold).

Unsupported format_version is rejected rather than misparsed.

19. Tests — Flutter

Required:

App starts and shows NexxPass branding.

Create-vault flow reaches the vault home screen.

Unlock with wrong password shows an error and does not navigate.

Add a record, then see it in the list.

Search filters the list.

Auto-lock on backgrounding returns to UnlockScreen.

Clipboard timer clears the clipboard.

Use fakes for the Rust bridge in widget tests. Add at least one integration
test that exercises the real bridge end to end.

20. Documentation Updates

Update the existing docs. Do not create parallel new ones.

vault-format.md

Change status from "Design phase" to:

Status: Implemented
Format version: 1

Document the byte layout of the header and key slots exactly as built.

Document the record schema, the manifest, and the AAD construction.

Document what an attacker with the database file can see (row counts,
timestamps, approximate record sizes) and what they cannot.

Document the migration plan for format version 2.

security.md

Document the key hierarchy.

Document the Argon2id parameters and why they were chosen.

Document the Dart string zeroization limitation honestly.

Document that there is no recovery mechanism.

Keep the existing statement that NexxPass is not audited. Do not remove it.

threat-model.md

Update each threat with what is now mitigated, partially mitigated, or
still open. Be specific. "Offline password guessing: mitigated by Argon2id
at 64 MiB / 3 iterations, which raises per-guess cost to roughly Xms on
commodity GPU hardware" is useful. "Mitigated by encryption" is not.

architecture.md

Update the diagram to show the real module layout.

21. Security Rules (unchanged, still binding)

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

Do not add a "debug dump vault" feature, even behind a flag.

Do not add a crash reporter in this task.

Strip or guard any println!/debug! that could touch record data.

Verify release builds do not carry debug logging.

22. Git Hygiene

Confirm .gitignore still covers:

.dart_tool/
build/
.gradle/
*.apk
*.aab
target/
.env
*.keystore
*.jks

Add:

*.db
*.sqlite
*.sqlite3
nexxpass_vault*
test_vaults/

Never commit a test vault file containing a real password.

Run git status before finishing.

23. Final Verification Commands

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

On device:

flutter run

Verify manually:

Vault creation works and the no-recovery warning is shown

Unlock works, and takes a noticeable but tolerable moment

Wrong password fails cleanly

Records persist across full app restart

Killing and reopening the app requires unlock again

Auto-lock fires on backgrounding

Clipboard clears on schedule

Screenshots are blocked

No secret appears in logcat during any of the above

24. Completion Criteria

Complete only when:

A vault can be created, locked, and unlocked with a master password

Records can be added, viewed, edited, and deleted, and survive restart

All record fields are encrypted at rest, including titles and URLs

The header is bound as AAD to every AEAD operation

The manifest detects deletion and rollback

The DEK is zeroized on lock

Argon2id parameters are read from the header, not hard-coded at unlock

Password generation is unbiased and honours all options

Auto-lock and clipboard clearing work

No key material crosses the bridge

All Rust tests pass, including tamper and rollback tests

All Flutter tests pass

Clippy passes with -D warnings

Release APK builds

Documentation is updated to match the implementation

No logging path can reach a secret

25. Agent Final Report

## Completed

- Key hierarchy:
- Vault format (version, header layout):
- Storage layer:
- Manifest / integrity:
- Record CRUD:
- Password generator:
- Locking & clipboard:
- Android hardening:

## Cryptographic Choices

- KDF + parameters, and the reasoning:
- AEAD, and the reasoning:
- Crate versions used:

## Files Added / Modified

[list]

## Tests

Rust:
[result, including which tamper tests pass]

Flutter:
[result]

Manual on-device:
[result]

## Known Limitations

[list — include the Dart string zeroization issue and anything else found]

## Security Review Needed

[list anything a reviewer should look at closely before Task 3]

## Next Recommended Task

Task 3: Android Keystore-backed biometric unlock, wrapping a second copy of
the DEK in key slot 2.

Do not claim NexxPass is secure, audited, or production-ready at this stage.
An unaudited password manager is a prototype.
