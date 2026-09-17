NexxPass — Agent Next Tasks
Project Context

NexxPass is a cross-platform password manager.

Current development target:

Android first

Flutter/Dart frontend

Rust security/core layer

Package/organization: com.nexxserve

Application name: NexxPass

Flutter project has already been created.

The project was initialized with:

flutter create \
  --org com.nexxserve \
  --project-name nexxpass \
  --platforms android \
  nexxpass


Do NOT recreate the Flutter project.

Current Goal

Prepare the project for a production-quality Flutter + Rust architecture.

This task is ONLY about:

Project organization

Flutter architecture

Rust initialization

Flutter ↔ Rust integration

Basic automated tests

Documentation

Android build verification

Do NOT implement the password vault or cryptography yet.

1. Inspect the Existing Project

Before changing anything:

Inspect the existing Flutter project.

Verify the Flutter version.

Verify the Android package/application ID.

Verify the project builds.

Verify an Android device/emulator is available if possible.

Run:

flutter doctor
flutter pub get
flutter analyze
flutter test
flutter build apk --debug


If something is already broken, fix it before continuing.

Do not blindly overwrite existing configuration.

2. Establish Project Structure

Create this structure:

lib/
├── main.dart
│
├── app/
│   ├── app.dart
│   ├── router.dart
│   └── theme.dart
│
├── core/
│   ├── constants/
│   ├── errors/
│   ├── models/
│   └── rust/
│
├── features/
│   ├── onboarding/
│   ├── authentication/
│   ├── vault/
│   ├── password_generator/
│   └── settings/
│
├── services/
│   ├── biometric_service.dart
│   ├── clipboard_service.dart
│   └── vault_service.dart
│
└── widgets/


Do not create unnecessary files just to fill directories.

Only add files that are actually needed.

3. Flutter Architecture

Use a feature-oriented architecture.

The Flutter layer is responsible for:

UI

Navigation

User interaction

Presentation state

Platform UI

Calling Rust APIs

Displaying errors

The Flutter layer is NOT responsible for:

Cryptographic implementation

Key derivation implementation

Encryption implementation

Vault encryption

Password storage

Database security logic

Security-sensitive business logic belongs in Rust.

4. State Management

Use Riverpod.

Add the appropriate Riverpod dependencies.

Do not introduce multiple competing state-management systems.

Keep providers organized by feature.

Example:

features/
└── vault/
    ├── providers/
    ├── screens/
    └── widgets/


Do not create a global god-provider containing the entire application state.

5. Navigation

Use GoRouter.

Create:

lib/app/router.dart


Initial routes should conceptually be:

/
    ↓
/onboarding

/unlock

/vault


For now, the screens can be simple placeholders.

Do not implement authentication logic yet.

6. Theme

Create:

lib/app/theme.dart


Use Material 3.

The application name should be:

NexxPass


Create a clean password-manager-oriented visual foundation.

Keep the initial design simple.

Do not spend significant time on animations or visual polish during this task.

7. Rust Initialization

Create a Rust workspace/library for the NexxPass core.

Recommended location:

rust/
├── Cargo.toml
└── src/
    ├── lib.rs
    ├── crypto/
    ├── vault/
    ├── database/
    └── generator/


Create the directories, but do not implement cryptography yet.

The Rust library should compile independently.

Run:

cargo check
cargo test

8. Flutter ↔ Rust Integration

Use flutter_rust_bridge for the Flutter/Rust bridge.

Do not manually create large amounts of generated FFI code.

Use the current stable flutter_rust_bridge approach compatible with the project's Flutter/Dart/Rust versions.

The bridge should initially expose ONLY a harmless test API.

Example:

pub fn core_version() -> String {
    "NexxPass Rust Core 0.1.0".to_string()
}


Flutter should be able to call:

core_version()


and receive:

NexxPass Rust Core 0.1.0


This is only an integration test.

9. Rust API Boundary

Keep the Rust API intentionally small.

Do NOT expose:

Encryption keys

Internal cryptographic structures

Database connections

Internal vault objects

Raw pointers to security-sensitive state

Internal Rust implementation details

The long-term API should look conceptually like:

Flutter
   │
   ▼
Rust API
   │
   ├── Vault
   ├── Crypto
   ├── Generator
   ├── Database
   └── Sync


But only expose functionality when it is actually implemented.

10. IMPORTANT — No Cryptography Yet

Do NOT implement:

Argon2id

AES

XChaCha20-Poly1305

Encryption

Decryption

Master-password handling

Key management

Secure vault storage

Those will be implemented in a later task after the architecture and vault format have been reviewed.

Do NOT invent cryptographic algorithms.

Do NOT create placeholder cryptographic functions that look real.

If a future API needs to be demonstrated, use clearly named test/mock functions and make sure they cannot accidentally be used as real security functionality.

11. No Password Storage Yet

Do NOT create:

passwords.json
vault.json
database.sqlite


containing real or plaintext password data.

Do not store passwords in SharedPreferences.

Do not store passwords in ordinary Flutter preferences.

Do not add a password database yet.

12. Documentation

Create:

docs/
├── architecture.md
├── security.md
├── vault-format.md
└── threat-model.md

architecture.md

Document:

Flutter
   ↓
flutter_rust_bridge
   ↓
Rust Core
   ↓
Future encrypted vault/database


Explain which responsibilities belong to Flutter and which belong to Rust.

security.md

Document the intended security principles.

Include:

Master password will never be stored.

Secrets must not be logged.

Cryptographic operations belong in Rust.

Established cryptographic libraries must be used.

No custom cryptographic algorithms.

Local vault data must be encrypted.

Platform secure storage will be used where appropriate.

Android Keystore will be evaluated for device-protected key material.

Security-sensitive changes require tests.

Do not claim NexxPass is secure/audited yet.

vault-format.md

For now, document that the vault format is NOT finalized.

Create a section:

Status: Design phase
Version: Not yet finalized


Document requirements:

Versioned format

Migration support

Encrypted sensitive data

Authentication/integrity protection

Future compatibility

No plaintext secrets

Do not invent the final format during this task.

threat-model.md

Create an initial threat model covering:

Stolen device

Stolen vault/database

Offline password guessing

Malicious application

Compromised operating system

Clipboard exposure

Memory exposure

Logging

Backup exposure

Sync-server compromise

Browser/autofill threats

Clearly document that a fully compromised operating system cannot be completely protected against by an application.

13. Basic Flutter Screens

Create minimal screens:

OnboardingScreen
UnlockScreen
VaultHomeScreen


They should be functional navigation placeholders.

Example:

NexxPass
Your passwords, protected.

[ Get Started ]


Do not implement the actual vault.

14. Basic Rust Test

Create a Rust test for the initial API.

Example concept:

core_version()
    ↓
"NexxPass Rust Core 0.1.0"


Test that the function returns the expected version.

15. Basic Flutter Test

Create at least one Flutter test verifying that the application starts and the NexxPass branding is displayed.

Test navigation where practical.

16. Android Verification

After implementation, run:

flutter clean
flutter pub get
flutter analyze
flutter test
flutter build apk --debug


Also run on an Android emulator/device if available:

flutter run


Verify:

App launches.

NexxPass branding appears.

Navigation works.

No crashes occur.

Rust bridge initializes successfully.

Flutter can call core_version().

17. Dependency Rules

Before adding a dependency:

Verify it is actively maintained.

Verify compatibility with the current Flutter/Dart version.

Check licensing.

Avoid unnecessary dependencies.

Prefer established libraries.

Do not add a package simply because it is convenient.

18. Code Quality

Follow these rules:

Use null safety.

Use strong typing.

Keep functions small.

Avoid giant widgets.

Avoid global mutable state.

Use meaningful names.

Keep Rust modules separated by responsibility.

Handle errors explicitly.

Do not suppress compiler/analyzer warnings without justification.

Do not use dynamic unnecessarily.

19. Security Rules

These rules apply to every future NexxPass task.

NEVER:

Log master passwords
Log vault contents
Log encryption keys
Store passwords in SharedPreferences
Store passwords in plaintext files
Send passwords to analytics
Send passwords to crash reporting
Hard-code encryption keys
Invent cryptographic algorithms
Commit secrets to Git


If a debugging feature could expose secrets, do not implement it.

20. Git Hygiene

Make sure the repository ignores:

.dart_tool/
build/
.gradle/
*.apk
*.aab
target/
.env
*.keystore
*.jks


Do not commit:

API keys

Signing keys

Keystores

Passwords

Tokens

Developer credentials

Verify git status before finishing.

21. Completion Criteria

This task is complete only when:

Existing Flutter project still builds.

Android application ID is correct.

NexxPass branding is present.

Feature-oriented Flutter structure exists.

Riverpod is configured.

GoRouter is configured.

Rust project exists.

Rust compiles.

Rust tests pass.

flutter_rust_bridge is configured.

Flutter successfully calls a Rust function.

Flutter tests pass.

Android debug APK builds.

Documentation exists.

No real cryptographic implementation has been added.

No plaintext password storage has been added.

22. Final Verification Commands

Run all of these:

flutter doctor
flutter pub get
flutter analyze
flutter test
flutter build apk --debug


From the Rust directory:

cargo fmt --check
cargo check
cargo test


If clippy is available:

cargo clippy --all-targets --all-features -- -D warnings


Fix actual errors before reporting completion.

23. Agent Final Report

When finished, report:

## Completed

- Flutter architecture:
- Rust core:
- Flutter/Rust bridge:
- Navigation:
- State management:
- Android build:

## Files Added

[list files]

## Tests

Flutter:
[result]

Rust:
[result]

Android:
[result]

## Known Issues

[list]

## Next Recommended Task

Design and review the NexxPass vault/key architecture before implementing cryptography.


Do not claim the application is production-ready or secure at this stage.
