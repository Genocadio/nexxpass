# NexxPass — Feature Status

> Last updated: October 4, 2026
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

### Vault Organization & System Metadata
- **Encrypted attachments** — files up to 10 MiB (bridge-enforced limit; the
  UI takes photos, `.key` recovery keys and PDFs) ride beside the record in
  their own padded AEAD envelope in the v2 `attachments` table. File name, MIME
  type and bytes are all encrypted; images preview inline, other types export
  through Android Downloads (`MediaStore` on API 29+). Listed on the record
  detail screen, removable with confirmation
- **Hierarchical folders** — nestable (Work/AWS, Personal/Finance), with a
  vault-wide folder tree, rename/delete, and a folder picker in the editor.
  Deleting a folder re-parents its subfolders and records to the parent instead
  of losing them; moving a folder into its own subtree is rejected
  (`FolderCycleError`). Home-screen folder chips scope the list (All → Up →
  current + subfolders + New)
- **Trash / soft delete** — deleting a record sets `trashed_at` inside its
  encrypted payload rather than removing rows. 30-day retention: *Recently
  Deleted* lists entries with "Deleted N days ago", supports Restore and Delete
  forever, and expired items are purged best-effort on unlock. Trashed records
  are excluded from the record list, autofill matching, password health and
  expiry reminders
- **Expiry reminders** — cards, passports and driver's licences whose expiry
  (passport/licence full date, card month-end) falls within 30 days raise a
  home-screen banner and feed `expiringRecords(30)`
- **Manifest coverage** — folders and per-record attachments are hashed in the
  v2 manifest, so a deleted or substituted blob row fails unlock exactly like a
  tampered record (`MissingRecord` / `CiphertextHashMismatch` /
  `UnexpectedRecord`)
- **Identity missing fields** — date of birth, gender/pronouns, passport
  (issuing country/authority, issue/expiry dates), driver's licence (issuing
  state/province, issue/expiry dates), tax ID (National Insurance / NIE / CPF /
  VAT), emergency contact (name, relationship, phone)
- **Card missing fields** — PIN / ATM code (separate from CVV), valid-from
  (issue) month/year, card type (physical / virtual / single-use), and a linked
  billing address (point at an identity record or enter explicit address
  fields)
- **No format migration** — the new record fields are optional and
  `#[serde(default)]`; folders/attachments are additive v2 tables
  (`vault-format.md` §9). Vaults still on the v1 format report a clear "unlock
  once to upgrade" error until migrated

### Authenticator (2FA)
- **RFC 6238 TOTP engine (Rust)** — HMAC-SHA1/256/512 (`hmac`/`sha1`/`sha2`),
  RFC 4648 base32 decode, and `otpauth://totp/...` parsing (label issuer and
  account, period, digits, algorithm all round-trip). Verified against the
  RFC 4226 Appendix D, RFC 6238 Appendix B and RFC 4648 §10 known-answer
  vectors; parse/validation errors never echo the input (it may be the key)
- **Bridge API** — `parseTotpSetup` (edit-form validation, errors ride inside
  the struct so no new error variants were needed) and `generateTotp`
  (code + seconds remaining). Both are pure and work while the vault is
  locked
- **Live code + countdown** — `TotpCodeView` renders `123 456` with a
  progress bar and `Ns` remaining. The bridge is hit once per step (on mount
  and at rollover); the countdown ticks off the wall clock in Dart. Tap to
  copy through the auto-clearing clipboard
- **Field-level 2FA on logins** — the record editor's optional
  "Authenticator (2FA)" section validates through the same Rust parser and
  previews the live code with its time count before saving; paste an
  `otpauth://` link or a bare base32 key
- **Standalone Authenticator records** — new `RecordType::Authenticator`
  (title + key only), its own segment in the editor, a distinct list icon and
  an "Issuer (account)" subtitle projected from the `otpauth://` label.
  Excluded from **every** autofill form kind (it would otherwise fall into
  the login bucket) and `fill_record_password` now rejects non-login records,
  matching the card/identity guards
- **QR code scanning** — the 2FA field's scan button opens a full-screen
  camera scanner (`mobile_scanner`, QR-only decode, torch toggle, reticle)
  whose result fills the field exactly like a paste, so validation and the
  live preview are unchanged. `CAMERA` permission is declared with
  `required="false"` (a camera-less device still runs and can paste), and
  permission/unsupported errors explain themselves with the paste fallback.
  The scanner sits behind the swappable `QrScanner` service so widget tests
  never touch a camera
- **Scan-first 2FA add & optional title** — selecting *Authenticator* for a
  new record opens the scanner on its own (the first time only, so switching
  kinds back and forth cannot re-fire it); backing out leaves the manual form
  as the fallback (paste the link or type the base32 key). A successful scan
  captures everything the code carries (the whole `otpauth://` URI round-trips,
  so issuer, period, digits and algorithm are preserved) and derives the title
  from the issuer/account when the user has not named the entry. The title is
  **optional** for an authenticator: left blank, it is filled from the key at
  save time and falls back to `Authenticator` for a bare base32 key
- **Link 2FA to an existing entry** — both directions: a login's detail
  screen offers "Add 2FA" (opens the editor focused on the 2FA field via
  `?focus=totp`), and the authenticator editor's "Link to an existing entry"
  picker attaches a new key to a chosen login instead of creating a
  standalone record — only `totpSecret` is written, title/password/URIs stay
  untouched, replacing an existing key asks first, and unlinking restores
  the standalone form
- **2FA visibility** — `RecordListItem` carries a `has_totp` projection flag
  (Rust-side, boolean only — no secret material), the Logins filter includes
  standalone authenticators alongside linked logins (2FA and logins are
  listed together now — there is no separate 2FA filter any more), and every
  code-carrying row wears a **clock-ring copy button**: a self-animating
  ring that depletes with the current TOTP step, never the code itself.
  Tapping it fetches the record's key, generates the live code, copies it
  through the auto-clearing clipboard, morphs the clock into a checkmark and
  confirms with a snackbar
- **No format migration** — reuses the reserved `totp_secret` field; purely
  additive (`docs/vault-format.md` §8.5 note)

### Security (Tasks 1–3)
- **Auto-lock** — locks only on background (immediately at *Immediately*,
  after N seconds otherwise) or after N seconds **without interaction** in
  the foreground; opening or returning always grants a fresh full window,
  an expiry while a pointer is held re-arms instead of locking, and the
  background window is a timer that survives process suspension (a wall-clock
  check on resume covers the race where the resumed lifecycle event runs
  first). *Never* disables it entirely; the observer also clears the
  clipboard and resets the type filter on lock
- **Resilient startup** — `main()` renders a frame immediately and runs the
  settings + Rust-bridge initialization behind a bounded-timeout gate
  (`NexxPassBootstrap`); a slow or wedged init shows a spinner and then a
  *Try again* action instead of a blank screen that needs a force kill
- **Biometric unlock resilience** — the unlock screen only raises the prompt
  once the activity is stably resumed (never mid-transition when returning
  from the phone lock screen), refuses to raise a second prompt while one is
  in flight, and caps a single attempt at 60 s so a wedged prompt falls back
  to the master-password form instead of spinning forever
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
- **Best-match-first ranking** — Rust scores every candidate (exact host 100 →
  host family 85 → registrable domain 75 → title 60/40 → notes 20, plus
  package/label/note scores for native apps) and returns them best-first; the
  service caps a response at 8 datasets. Public-suffix + ccTLD aware, so
  `foo.github.io` and `bar.github.io`, or `brand.co.uk` and `brand.de`, never
  borrow each other's credentials- **App vs. web identity (Bitwarden-style)** — a request with a web domain
  matches by **domain alone**: the package that delivered the page (browser,
  WebView host, in-app tab) is dropped on the fill side *and* never stamped
  onto captures, so a credential saved through Chrome still fills in Firefox
  or any app later. A request with no domain (native app) matches by
  **package only** (`Captured from <package>` notes). A browser package is
  never identity. Enforced in both `AutofillMatchTarget` (Kotlin) and
  `fill_records_for_domain` (Rust, which ignores `package` whenever a domain
  is queried) — verified on device: `domain=github.com` offered only the
  GitHub record, never app credentials
- **Form-scoped field selection** — `LoginFormParser.selectForm()` groups fields
  by their password-field parent, prefers the focused form, inherits the web
  domain per field, and marks sibling forms' fields ignored (`setIgnoredIds`)
  so no dataset can reach a second form
- **Always-on "Search NexxPass" row** — every response carries a final dataset
  whose presentation is "Search NexxPass" / "Find a saved login"; it holds only
  placeholders plus an authentication IntentSender, so nothing is decrypted until
  the user picks a record in `AutofillSearchActivity`. Present when records
  matched, when the match list was capped, and when nothing matched.
  Verified in **both** states on the emulator: match case (dropdown shows the
  credential + search rows) and no-match case (web, chip → search activity →
  pick → fill)
- **"Generate password" row (no-match only)** — when a password form has no
  saved match (signup / change-password shape), the response also carries a
  dataset that fills a fresh 20-char password from the Rust generator
  (bridge method `generatePassword`, `SecureRandom` fallback if the bridge is
  slow). It provides only the password value, so the framework shows it when
  the password field is the fill target — verified on device: tapped
  "Generate password" in Chrome → 20-char password filled, username untouched
- **Autosave (framework SaveInfo)** — driven end-to-end on the emulator:
  submit a login in Chrome → system "Save password to NexxPass" dialog →
  `onSaveRequest` → bridge writes the record (web capture: url only, no
  package note) → the saved credential is offered on the next fill of that
  domain. Conflict path (Update / Save as new / Discard) and locked-queue
  drain remain unit-test-only
- **Real credential filling** — the Dart isolate owning the Rust bridge (main
  engine's `main()`, or the service-spawned `autofillMain` background engine) is
  queried over `com.nexxserve.nexxpass/autofill`; the service builds one
  `Dataset` per matching record (username + password values, masked presentation)
  and renders the credential + search rows as keyboard inline-suggestion chips
- **Locked-vault gating** — when the vault is locked (or the bridge is
  unreachable) the service returns an "Unlock NexxPass and fill" authentication
  response with no credentials
- **App-styled autofill prompts** — every dialog the autofill flow can raise
  (master-password unlock for fills and for saves of new or existing entries,
  save-conflict Update/Save-as-new/Discard, locked-search notice) is themed
  with `Theme.NexxPass.AutofillDialog` (DayNight + indigo accent), replacing
  the legacy black-and-white framework dialog that used to appear because the
  autofill activities run under `Theme.Translucent`; the password field is an
  AppCompat `EditText` created in the dialog's themed context. Biometric stays
  the system `BiometricPrompt` (with "Use Master Password" fallback), matching
  the main app's unlock treatment
- **In-app toggle** — Autofill Settings toggle persists `fill_enabled` natively;
  the service refuses suggestions when off
- **Suggestion style** — Autofill → Settings has a Keyboard / Below field
  switcher that persists `inline_suggestions` natively; with the dropdown-only
  style the service attaches no `InlinePresentation`, so datasets appear only
  in the list under the form field (and the inline "Unlock NexxPass" chip is
  withheld too). Default: keyboard toolbar where the IME supports it
- **SaveRequest handling** — captured logins are stored in the vault; a capture
  that matches an existing record (same username, same site) is never written
  silently — the bridge answers `needsConfirmation` and the user chooses
  **Update / Save as new / Discard** first (`SaveConfirmActivity` over the
  calling app at capture time, in-app dialog when drained later)
- **Rust API** — `fill_records_for_domain`, `fill_record_password` implemented
  and tested (passwords fetched per-record, zeroed after use)

### Navigation & UI
- **GoRouter** — onboarding → create vault → unlock → vault home → record
  detail/edit; the guard redirect answers **synchronously** from a provider
  seeded once at bootstrap (it used to await a disk probe on every navigation)
- **Riverpod** — feature-scoped providers, no god-provider
- **Material 3** — clean password-manager theme (indigo seed)
- **Responsive** — works on phone and tablet layouts
- **Main screen (modernised)** — no AppBar: just the search pill up top, so
  the list gets the full height
- **Floating action dock** — a wide, bottom-anchored bar (nearly full width,
  capped on tablets, no separator) made of three separate floating pieces:
  the round shield on the left, a Logins / Cards / Identities filter pill
  centred (all glyphs the same 22px), and the round add button on the right.
  **Tap the shield** for a themed popup (Settings, Lock vault) anchored on
  the shield itself, opening *above* the button rather than above the dock —
  a custom card in the app's own surface/elevation styling, not the stock
  Material menu, so the shield's own icon never looks buried or foreign;
  **hold it** to detach the centre — only the filter pill slides away, while
  the shield and add keep floating in place (hold again to bring it back).
  **The add button opens its own themed popup of record kinds** (Login, Card,
  Identity, Authenticator) and routes to `/vault/new?type=…`, so the editor
  opens already shaped for that kind instead of one generic form. Identity is
  listed but still opens the login form — its dedicated field set is pending,
  and the editor's kind switcher stays available to change your mind. Filters are single-select (tap the active one
  to clear; no 2FA tab — codes live on their rows now), the Logins filter
  includes 2FA entries (a standalone authenticator is still something you sign
  in to), filters combine AND-style with search, say "No results found." when a
  filter empties the list, and reset on lock. Failed list loads say so with
  a pull-to-retry snackbar instead of failing silently
- **Search** — the query matches title, username, card brand, site (URL),
  notes and tags; notes/tags ride the list projection, so a search never
  needs a second per-row read, and the type filter is ANDed on top
- **Favicon disk cache** — icons are downloaded once, in the background and
  silently (single-flight, ≤4 concurrent, no snackbar), into
  `<support>/favicons/<fnv1a(domain)>.png` and served from disk afterwards —
  no refresh needed for an icon to appear. Failures keep the monogram
  without retrying until the next list load; honour the Website icons
  toggle (no download at all when off); domain-hashed file names so the
  cache never spells out which sites the vault holds

---

## ⚠️ Partially Working

These features have code in place but need further integration or testing.

### Android Autofill Service
- **What works (verified on the `NexxPassTest` emulator, API 37):**
  - Cold start: a fill request with the app not running starts the process,
    spawns the background engine, registers the bridge (**~1.3 s**) and answers
    with the unlock row — no more "bridge not ready" stalls (warm queries are
    3–20 ms, cold 100–300 ms)
  - Locked → "Unlock NexxPass" authentication row (dropdown + inline chip),
    accepted by the framework
  - Unlocked → tapping the credential chip fills **both** fields with the right
    record: `logintesta` gets `appuser-a` only, never `appuser-b` / `webuser`
  - "Search NexxPass" chip → `AutofillSearchActivity` (**343 ms** to first
    frame, all 4 logins listed) → pick a record → `EXTRA_AUTHENTICATION_RESULT`
    fills the form with the picked login (verified picking `saucedemo.com/webuser`
    into an app whose own record is `appuser-a`)
  - Auto-lock re-locks the vault between sessions and the service reports the
    locked state again on the next request
  - **No-match responses**: a web form with no saved login (Chrome on
    `the-internet.herokuapp.com`) returns `records=0` plus the "Search
    NexxPass" and "Generate password" rows; the search chip opens
    `AutofillSearchActivity` with the full vault, and tapping "Generate
    password" fills a fresh 20-char Rust-generated password
  - **Autosave**: submitting a login in Chrome raised the system "Save password
    to NexxPass" dialog; confirming wrote the record through the bridge, and
    the new credential was offered on the very next fill of that domain
  - **Chrome (149)**: after enabling *Autofill using another service* in
    Chrome's Autofill settings (one-time, restarts Chrome), fill requests
    arrive with `webDomain` — `github.com` matched exactly the GitHub record
    and nothing else
- **What's partial:**
  - Chrome's third-party opt-in had to be enabled **manually** on the emulator;
    the in-app onboarding card / health check from the review (P1-3 / P1-7)
    is still to be built
  - Save conflict flow (`SaveConfirmActivity` → Update / Save as new /
    Discard) and the locked-queue drain exercised by unit tests only, not yet
    driven end-to-end on the emulator
  - Not yet run against a physical device or Samsung Internet / Firefox
- **What's missing:** per-dataset authentication so passwords are only
  decrypted after an explicit user selection (the `FillResponse` API requires
  concrete values at response build time — each match's password is decrypted
  only when a response containing that match is built)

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
- Android AutofillService handles browsers through the framework: URL-domain
  matching in the bridge, compat packages (`maxLongVersionCode`) for
  Edge/Samsung/Opera/Brave/Firefox/Chrome url-bars, and a "Search NexxPass" row
  that always leads into the vault
- **Chrome 149 verified on the emulator**: the third-party opt-in
  (*Chrome → Settings → Passwords and Autofill → Autofill settings →
  Autofill using another service*, which restarts Chrome) was enabled by hand
  and fill / save were then driven end-to-end. **Still missing:** the in-app
  onboarding card that walks the user through that toggle and the Bitwarden-
  style health check (`AutofillSettingsScreen`, review P1-3 / P1-7)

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

### Rust (150 tests)
| Category | Tests | Status |
|---|---|---|
| Vault create/unlock + record CRUD | 7 | ✅ All pass |
| Tamper detection | 7 | ✅ All pass |
| Biometric unlock | 11 | ✅ All pass |
| Autofill matching & ranking (incl. favourite tie-break) | 44 | ✅ All pass |
| Password health (weak/reuse/2FA; no secret crosses the bridge) | 3 | ✅ All pass |
| Crypto known-answer (KAT) | 6 | ✅ All pass |
| Password generator | 20 | ✅ All pass |
| Format v2 (header/padding/envelope) | 7 | ✅ All pass |
| v1 → v2 migration | 6 | ✅ All pass |
| Authenticator TOTP (RFC 4226/6238/4648 vectors) | 21 | ✅ All pass |
| Organization (folders, attachments, trash, expiry) | 12 | ✅ All pass |
| Importers (1PUX, Bitwarden JSON, universal CSV, 1Password JSON) | 4 | ✅ All pass |
| Core version | 2 | ✅ All pass |

### Flutter (154 tests)
| Category | Tests | Status |
|---|---|---|
| UI, vault flow, clipboard, settings persistence | 18 | ✅ All pass |
| Vault favicon / record list widgets | 13 | ✅ All pass |
| Autofill save (capture, update, new, discard) | 6 | ✅ All pass |
| Autofill identity save | 14 | ✅ All pass |
| Autofill generate-password bridge | 4 | ✅ All pass |
| Biometric unlock (enroll, invalidation, settings) | 5 | ✅ All pass |
| Autofill settings screen (incl. suggestion style) | 5 | ✅ All pass |
| Autofill conflict dialog | 3 | ✅ All pass |
| Autofill card conflict | 2 | ✅ All pass |
| Record editor (card form) | 6 | ✅ All pass |
| Record editor (authenticator + QR/link flow) | 16 | ✅ All pass |
| Record editor (identity fields survive an edit) | 4 | ✅ All pass |
| Record editor (URI rows stay in sync when one is deleted) | 1 | ✅ All pass |
| Record detail (authenticator code tile + Add 2FA) | 7 | ✅ All pass |
| Authenticator code widget (countdown/rollover/copy) | 8 | ✅ All pass |
| Floating dock: filters, shield/add popups, hold-to-hide, header | 12 | ✅ All pass |
| List clock-ring copy button (code never rendered, tap copies) | 2 | ✅ All pass |
| Auto-lock lifecycle (open/interact/mid-touch/background/suspend/autofill retry) | 7 | ✅ All pass |
| Password generator screen (copy + failure path) | 2 | ✅ All pass |
| Record list search (site/notes/tags + AND filter) | 2 | ✅ All pass |
| Favorites (starred-first ordering, star tag not searchable, star toggle) | 6 | ✅ All pass |
| Password health screen (weak/reuse/2FA + empty states) | 4 | ✅ All pass |
| Settings import (dialog + pasted-text apply) | 4 | ✅ All pass |
| Vault organization (folder chips, expiry banner, trash) | 3 | ✅ All pass |

### Android unit tests (70 tests)
| Category | Tests | Status |
|---|---|---|
| Login form parsing (form scoping, focus, web domain, fallbacks) | 24 | ✅ All pass |
| Autofill field classification | 23 | ✅ All pass |
| Autofill launch guard (token issue/consume) | 8 | ✅ All pass |
| Autofill save plan | 6 | ✅ All pass |
| Autofill match target (app vs. browser package) | 5 | ✅ All pass |
| Autofill skip list (device-credential screens) | 4 | ✅ All pass |

Run: `cd android && ./gradlew :app:testDebugUnitTest`

### Integration (3 tests, on-device)
| Category | Tests | Status |
|---|---|---|
| On-device UI flow: onboarding → create vault → vault home (real Rust KDF) | 1 | ✅ Pass |
| Rust bridge end-to-end round-trip + branding | 1 | ✅ Pass |
| Autofill seed: creates the vault and seeds 4 logins for manual fill testing | 1 | ✅ Pass |

Run on a connected device/emulator:

```bash
flutter test integration_test -d <device-id> --no-uninstall
```

> ⚠️ The integration-test build swaps the app's Dart entrypoints: the installed
> APK cannot resolve `autofillMain`, so the autofill background engine never
> registers its bridge and every fill request answers "locked". Always
> re-install the normal build before exercising autofill after running these
> tests:
> ```bash
> flutter build apk --debug && adb install -r build/app/outputs/flutter-apk/app-debug.apk
> ```

---

## 📋 Verification Commands

```bash
# Flutter
flutter analyze          # 0 issues
flutter test             # 154 pass
flutter build apk --debug
flutter build apk --release

# Android unit tests
cd android && ./gradlew :app:testDebugUnitTest   # 70 pass

# Rust
cd rust && cargo fmt --check
cd rust && cargo clippy --all-targets --all-features -- -D warnings  # clean
cd rust && cargo test    # 150 pass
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
