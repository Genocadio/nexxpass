NexxPass — Agent Next Tasks (Task 4: Android Autofill Service)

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
Task 3 (biometric unlock via Android Keystore) is COMPLETE.

The following already exist and must NOT be recreated or redesigned:

Envelope key hierarchy: master password → Argon2id → KEK → wraps DEK
Vault header format version 1, with key slots (slot type 2 for biometric)
XChaCha20-Poly1305 record encryption, header bound as AAD
SQLite storage with an authenticated manifest
Record CRUD, password generator, auto-lock, clipboard clearing
Biometric unlock via Android Keystore (slot type 2)

Do NOT bump the vault format version in this task.
Do NOT modify the vault header format.
Do NOT modify the record encryption path.
Do NOT modify the biometric unlock path.

Current Goal

Implement an Android Autofill Service that allows NexxPass to fill saved
credentials into other apps and browsers, without weakening the security
of the vault.

After this task, NexxPass must be able to:

Detect autofill requests from other apps and browsers
Present matching credentials from the vault
Fill selected credentials into the target fields
Handle authentication before filling (vault must be unlocked or unlockable)
Refuse to fill into untrusted or phishing contexts
Work correctly with the existing vault, biometric, and auto-lock systems

Scope Decisions (LOCKED for this task)

The autofill service is a READ-ONLY view of the vault for filling purposes.
It does NOT write credentials to the vault.

Filling is gated on an unlocked vault session. If the vault is locked, the
user must unlock first (via master password or biometric).

The autofill service runs in the same process as the main app. It has
access to the same Rust bridge and vault state.

Browser extension / desktop: OUT OF SCOPE.
Sync: still OUT OF SCOPE.
Recovery: still NOT IMPLEMENTED.

1. Architecture — How the Autofill Service Works

Android's Autofill Framework (API 26+) lets a system-registered service
fill credentials into other apps. The flow:

  Target app (browser, login form)
        │
        ▼
  Android Framework
        │  (requests autofill data)
        ▼
  NexxPass AutofillService (same process as main app)
        │  (queries vault for matching records)
        ▼
  Presents datasets (username + password) in the autofill popup
        │
        ▼
  User selects a dataset
        │
        ▼
  Android Framework fills the selected values into the target fields

Key security properties:

The vault is queried only when the user explicitly triggers autofill.
Filling requires an unlocked vault session.
No credentials are sent to third-party services.
The autofill service does not persist any vault data.

2. Android AutofillService Implementation

Create a new Kotlin class extending AutofillService:

package com.nexxserve.nexxpass.autofill

class NexxPassAutofillService : AutofillService() {
    override fun onFillRequest(
        request: FillRequest,
        cancellationSignal: CancellationSignal,
        callback: FillCallback
    ) { ... }

    override fun onSaveRequest(
        request: SaveRequest,
        callback: SaveCallback
    ) { ... }
}

Register in AndroidManifest.xml:

<service
    android:name=".autofill.NexxPassAutofillService"
    android:label="NexxPass"
    android:permission="android.permission.BIND_AUTOFILL_SERVICE"
    android:exported="true">
    <intent-filter>
        <action android:name="android.service.autofill.AutofillService" />
    </intent-filter>
</service>

3. Fill Request Flow

onFillRequest receives an AssistStructure parsed from the target app.

Steps:

1. Parse the AssistStructure to extract:
   - The calling package name
   - The web domain (if filling in a browser)
   - All fillable field nodes (username, password, email, etc.)

2. Check vault state:
   - If the vault is not unlocked, return a dataset with only a
     "Unlock NexxPass" action (no credentials).
   - If the vault is unlocked, query for matching records.

3. Match records to the request:
   - Match by URL/domain (for browsers)
   - Match by package name (for native apps)
   - If no match, return empty (no autofill suggestions).

4. Build FillResponse with:
   - One Dataset per matching record (username + password)
   - A header icon (NexxPass shield)
   - An intent to open NexxPass if the user wants more options

5. Return the FillResponse via the callback.

4. Field Detection

Parse AssistStructure to identify fillable fields:

Username fields:
  - hint = ViewNode.AUTOFILL_HINT_USERNAME
  - hint = ViewNode.AUTOFILL_HINT_EMAIL_ADDRESS
  - inputType contains TYPE_TEXT_VARIATION_EMAIL_ADDRESS
  - inputType contains TYPE_TEXT_VARIATION_PERSON_NAME
  - idEntry matches common patterns (username, email, login)

Password fields:
  - hint = ViewNode.AUTOFILL_HINT_PASSWORD
  - inputType contains TYPE_TEXT_VARIATION_PASSWORD
  - inputType contains TYPE_TEXT_VARIATION_WEB_PASSWORD
  - inputType contains TYPE_TEXT_VARIATION_VISIBLE_PASSWORD
  - idEntry matches common patterns (password, passwd, pass)

For each fillable field, create a FillResponse.Dataset with:

  RemoteViews usernameView  = ("Username", record.username)
  RemoteViews passwordView  = ("Password", "••••••••")

When the user taps a dataset, the framework calls:

  dataset.value.getValueAt(0) // username
  dataset.value.getValueAt(1) // password

5. Matching Strategy

The matching logic determines which vault records are relevant to a
given autofill request.

For browser-based filling:
  - Extract the web domain from AssistStructure.getWindowNodeAt(i)
    .getRootViewNode() traversal.
  - Match against record.url using domain-level matching:
    - "github.com" matches "https://github.com/login"
    - "mail.google.com" matches "https://mail.google.com"
  - Do NOT match across unrelated domains.

For native app filling:
  - Use AssistStructure.getActivityComponent().packageName.
  - Match against a per-record "package" field (future), or fall back
    to showing all records when no URL-based match is available.

Security rules:
  - Never fill into a package that is not the calling package.
  - Never fill if the AssistStructure cannot be parsed.
  - Log the package name and domain for debugging, but NEVER log
    the credential values.

6. Save Request Handling

onSaveRequest is called when the user saves new credentials in the
target app. For this task:

  - Return SaveInfo.REJECT_REQUEST. NexxPass manages its own vault
    and does not accept externally-proposed credentials via autofill.
  - In a future task, a "Save to NexxPass" flow could be implemented,
    but it is OUT OF SCOPE for this task.

7. Authentication Before Filling

The autofill service runs in the same process as the main app and
shares the same Rust vault session.

Rules:
  - If the vault session is unlocked (is_unlocked() == true), the
    autofill service can query records directly.
  - If the vault is locked, the autofill service returns a single
    dataset with an Intent to open NexxPass and unlock. No
    credentials are exposed.
  - Auto-lock still works: if the vault locks while the autofill
    popup is showing, the next fill attempt requires re-unlock.
  - Biometric unlock from the autofill context: if the user taps
    "Unlock NexxPass" in the autofill popup, the Intent opens
    NexxPass, the user authenticates, and returns to the target app.
    The autofill popup may have dismissed by then.

8. Flutter Integration

Add a new feature folder:

lib/
└── features/
    └── autofill/
        ├── providers/
        │   └── autofill_provider.dart
        └── screens/
            └── autofill_settings_screen.dart

The autofill provider:
  - Exposes whether the autofill service is enabled on the device.
  - Provides a method to open the Android autofill settings so the
    user can enable/disable NexxPass as the system autofill provider.

The autofill settings screen:
  - Shows whether NexxPass is the active autofill provider.
  - Provides a button to open Android Settings > Autofill if not active.
  - Shows how many records have URLs (and are thus fillable).
  - Provides a toggle to enable/disable autofill filling.

Add to SettingsScreen:
  - "Autofill" section with a link to the autofill settings screen.

9. Rust API Additions

Add one new API function:

fill_records_for_domain(domain: String) -> Result<Vec<RecordSummary>>

This function:
  - Requires an unlocked session.
  - Filters records whose URL domain matches the given domain.
  - Returns only non-sensitive summary fields (uuid, title, username, url).
  - Does NOT return passwords across the bridge. The Kotlin autofill
    service fetches passwords via a separate, session-gated call.

fill_record_password(uuid: String) -> Result<Vec<u8>>

This function:
  - Requires an unlocked session.
  - Returns the decrypted password as a byte array.
  - The caller MUST zero the returned bytes after use.
  - Is only called from the Kotlin autofill service after the user
    explicitly selects a dataset.

NEVER expose:
  - All passwords at once
  - The DEK
  - The vault header
  - Any key material

10. Security Rules (still binding, unchanged)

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
NEVER fill credentials into a package that did not request them.
NEVER log the AssistStructure contents (it may contain field values).
NEVER return passwords in the autofill FillResponse metadata.
NEVER fill into an untrusted context (unknown package, no domain).
NEVER bypass the vault-unlock requirement for filling.
NEVER store autofill request data persistently.

11. Threat Model Updates

Browser / Autofill Threats (from threat-model.md):
  - Phishing: NexxPass matches records by domain. A phishing site
    with a different domain will NOT receive matching credentials.
    Document this limitation: domain matching is as strong as the
    user's URL entry in the vault.
  - Malicious app spoofing: The Android framework sends the calling
    package name. NexxPass trusts this signal. A malicious app could
    theoretically request autofill for a different domain, but the
    Android framework prevents this for well-formed AssistStructures.
  - IME / Accessibility: These can read fields after filling. This
    is a platform-level limitation documented in threat-model.md.
  - Overlay attacks: FLAG_SECURE and the Android sandbox mitigate
    overlays. The autofill popup itself is a system UI, not drawn
    by the target app.

12. Tests

Rust (unit, no device needed):
  - fill_records_for_domain: match by exact domain, subdomain, no match.
  - fill_record_password: returns password for unlocked session, fails
    for locked session.
  - fill_records_for_domain: fails with VaultLocked when session is not
    active.

Flutter widget tests with a fake service:
  - AutofillSettingsScreen shows "NexxPass is the active provider" when
    enabled.
  - AutofillSettingsScreen shows "Enable in Android Settings" when
    disabled.
  - Settings screen includes the Autofill section link.

Instrumented / on-device:
  - Install NexxPass, enable as autofill provider.
  - Open a browser, navigate to a login page with a saved credential.
  - Verify the autofill popup shows matching records.
  - Tap a record, verify the fields are filled.
  - Lock the vault, verify the autofill popup shows "Unlock NexxPass"
    instead of credentials.
  - Try filling into a different app with no matching URL — verify
    empty autofill (no suggestions).

13. Documentation Updates

Update the existing docs. Do not create new parallel ones.

security.md
  - Document the autofill service as a vault reader.
  - Document that filling requires an unlocked vault session.
  - Document domain-matching as the anti-phishing mechanism.
  - Keep the existing "not audited" statement.

threat-model.md
  - Update the "Browser / Autofill Threats" row with implemented
    mitigations.
  - Document the phishing mitigation (domain matching).
  - Document the IME / Accessibility limitation (still open).
  - Document the overlay mitigation (FLAG_SECURE + system autofill UI).

architecture.md
  - Add the AutofillService to the Kotlin layer in the diagram.
  - Document the data flow: target app → Android framework →
    AutofillService → Rust bridge → vault → fill response.

vault-format.md
  - No changes needed (autofill reads existing records, no format change).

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
NEVER fill credentials into a package that did not request them.
NEVER log the AssistStructure contents (it may contain field values).
NEVER return passwords in the autofill FillResponse metadata.
NEVER fill into an untrusted context (unknown package, no domain).
NEVER bypass the vault-unlock requirement for filling.
NEVER store autofill request data persistently.

15. Git Hygiene

Confirm .gitignore still covers everything from Tasks 1–3.
No new sensitive files should be generated.
Run git status before finishing.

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

On device / emulator:
  flutter run
  flutter test integration_test

Verify manually, with logcat open the whole time:
  NexxPass appears in Android Settings > Autofill
  Enabling it as the autofill provider works
  Filling into a browser with a saved credential works
  Filling into a native app with a saved credential works
  Locked vault shows "Unlock NexxPass" in autofill popup
  Unlocking from the autofill popup works (returns to target app)
  No credential values appear in logcat at any point
  Domain matching prevents filling into phishing sites

17. Completion Criteria

Complete only when:
  NexxPass appears as an Android Autofill Service option
  Enabling it in Settings works
  Filling into browsers works (URL-based matching)
  Filling into native apps works (package-based, with fallback)
  Locked vault prevents credential exposure in autofill
  Unlocking from the autofill context works
  Domain matching prevents cross-domain filling
  SaveRequest is rejected (NexxPass manages its own vault)
  All Rust tests pass
  All Flutter tests pass
  Clippy passes with -D warnings
  Release APK builds
  Documentation is updated to match the implementation
  No credential values appear in logcat

18. Agent Final Report

## Completed

- AutofillService registration:
- Field detection logic:
- Record matching (domain + package):
- Fill response construction:
- Authentication gating:
- Save request handling:
- Flutter settings integration:
- Rust API additions:

## Files Added / Modified

[list]

## Tests

Rust:
[result]

Flutter widget:
[result]

Instrumented (device/emulator):
[result]

Manual logcat audit:
[result]

## Known Limitations

[list — must include domain-matching limitations, IME/Accessibility
threats, and anything found during implementation]

## Security Review Needed

[list anything a reviewer should look at closely]

## Next Recommended Task

Task 5: Sync protocol design — end-to-end encrypted vault synchronization
across devices, which requires its own threat modelling, key exchange
protocol, and conflict resolution strategy before implementation.

Do not claim NexxPass is secure, audited, or production-ready at this stage.
Autofill is a convenience feature and does not change that.
