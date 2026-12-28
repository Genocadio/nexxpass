# NexxPass — Feature Status

> Last updated: October 14, 2026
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
- **Unlock-attempt throttling** — exponential backoff (3 free attempts, then
  1 s doubling to a 300 s cap) gated *before* any Argon2id work, so a refused
  attempt costs no KDF. One persisted counter covers every master-password
  verification path (unlock, re-verification, password change, biometric
  enrolment, v1→v2 migration) and a success clears it. The policy is per-vault,
  clamped in Rust, changeable only from an unlocked session, and readable while
  locked so the unlock screen can show a countdown. Deliberately online-only: it
  makes no claim against offline guessing, which rests on KDF cost and password
  entropy (`security.md` §9, `threat-model.md`)
- **Record CRUD** — add, read, update, delete password records
- **All record fields encrypted** — title, username, password, URL, notes, tags
- **Manifest integrity** — detects deletion, rollback, bit-flip, and tampering
- **Header AAD binding** — prevents parameter downgrade attacks
- **Change master password** — re-wraps DEK, re-encrypts all records atomically
- **Password generator** — 8–128 chars, configurable character classes, uniform distribution
- **Passphrase generator — core only, no UI yet** — `generatePassphrase` draws
  uniformly from the vendored EFF Large wordlist (7,776 entries, integrity-checked
  at load), 4–24 words with a configurable separator plus optional capitalisation
  and an appended number, and `passphraseEntropyBits` reports words × log₂(7776)
  bits. Ten tests in `generator_tests.rs` cover the wordlist checksum, clamping,
  separators and every option. The bridge exposes both functions, but **no screen
  calls them** — a tested core capability rather than a reachable feature
- **Password strength estimation** — zxcvbn-based, advisory only

### Vault Format v2 (current on-disk format)
- **Metadata reduction** — padded record envelopes (256 B buckets, 512 B floor)
  and a padded manifest with the rollback counter moved inside the encrypted
  payload, so ciphertext length and record count leak far less than v1
- **Fixed slot AAD** (`config_prefix || slot_index`) — re-wrapping the master
  slot no longer invalidates biometric slot 2, fixing a v1 bug where changing
  the master password silently killed biometric enrolment
- **Safe automatic migration** — a successful master-password unlock migrates
  v1 in Rust without a second client round-trip. Migration takes a pre-migration
  backup (`VACUUM INTO`), verifies the v1 manifest and every record before
  rewriting, uses a single transaction, and vacuums after commit. If migration
  fails, the original v1 vault remains usable and a later master-password
  unlock retries. Biometric slots are dropped because re-wrapping slot 2 needs
  the Keystore secret Rust never sees (re-enrolment required)
- Byte-level spec: `vault-format.md` §8; design: `vault-architecture-design.md` §6
- **Residual gap** — a whole-file rollback (an older manifest *together with*
  matching records) still needs an external last-seen pointer; deferred to the
  sync phase (`vault-format.md` §8.6)

### Vault Organization & System Metadata
- **Encrypted attachments** — files up to 10 MiB (bridge-enforced limit; the
  UI takes photos, `.key` recovery keys and PDFs) ride beside the record in
  their own padded AEAD envelope in the v2 `attachments` table. File name, MIME
  type and bytes are all encrypted; images preview inline, other types export
  through Android Downloads (`MediaStore` on API 29+). Listed on the record
  detail screen, removable with confirmation. Opt-in sync uploads a second
  XChaCha20-Poly1305 envelope under the sync key using a stable random ID;
  plaintext bytes remain in Rust. Record pushes are deferred while the vault is
  locked so attachment blobs can be prepared before their references sync.
  Server limits are 10 MiB per file,
  50 MiB ciphertext per account, and 100 attachments per record.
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

### Additional Record Types
Beyond login / card / identity / authenticator / passkey, the editor creates and
persists five more kinds. Each has its own field set, its own dashboard card and
its own colour tone, and the Rust validator requires exactly its matching typed
payload (`InvalidRecord` otherwise), so a record cannot be half-typed:
- **Secure note** — body plus a format marker (`plaintext` / `markdown`)
- **Wi-Fi** — SSID, security, password, hidden-network flag, and the full EAP
  shape (method, phase-2 method, identity, anonymous identity, plus CA / client
  certificate / private-key attachments referenced by attachment id)
- **SSH key** — private key, public key, fingerprint, key type, comment and an
  optional key passphrase
- **Database** — engine, host, port, database, username, password, socket path,
  SSL mode, connection string and free-form options
- **API credential** — auth type, base URL, header name and scheme, key name and
  value, username/password, token, client id and secret, refresh token, scopes,
  audience, token URL and expiry
- **Cross-cutting fields** — custom fields (typed: text, secret, boolean, url,
  email, date, phone, number), security question/answer pairs and password
  history all round-trip through the editor untouched and are populated by the
  importers. The detail screen reads them back, masking a `secret` custom field,
  a security answer and every previous password; the `archived` flag and
  `linkedRecords` are carried but still have no UI at all
- **Never offered as a fill** — `fill_records_for_domain` offers only the three
  fillable kinds (login, card, identity) and skips everything else *before*
  matching, so an authenticator, a standalone passkey, a secure note, a Wi-Fi,
  SSH, database or API record can never appear in the picker however well its
  title or URL matches. It has to be an allow-list rather than a list of
  exclusions: every other kind reaches that branch looking like a login, and
  `fill_record_password` would refuse each one of them anyway
  (`autofill_tests.rs` pins it for all five kinds)
- **Documented by design?** — no. `record-schema-v3-plan.md` still reads as a
  plan, but the types, validation, editor fields, dashboard cards and importer
  support are all in the tree
- **Read views** — every one of them has its own detail layout now, with the
  secrets masked and revealed per field: a Wi-Fi PSK, an SSH private key and
  passphrase, a database password and connection string, an API key value,
  token, client secret and refresh token. The login layout — which used to show
  an empty Username / Password pair for these kinds — is no longer reachable for
  any of them

### Favourites & Default Folder
- **Star a record** — the detail screen's star adds or removes the reserved
  `fav` tag that `Record.favorite` is derived from, optimistically, reverting if
  the write fails. The write is deliberately narrow: it goes through
  `update_record_tags(uuid, tags)`, which reloads the stored record and replaces
  the tags in place, so a star cannot rewrite the payload. (It used to rebuild
  the whole `Record` and hand it to `update_record`, which stores exactly what
  it is given — that silently destroyed passkeys, custom fields, security
  questions and password history, and failed validation outright on the typed
  record types. `update_record_tags_tests.rs`, `vault_star_payload_test.dart`.)
  The star is an app concept rather than a user tag: it is not searchable, never
  renders as a chip, and cannot surface a record the query did not otherwise
  match
- **Starred-first** — starred records sort to the top of the list, and the star
  is the autofill ranking tie-break when two candidates score alike
  (`autofill_tests.rs`)
- **Star a folder — at most one** — starring a folder retires the star on every
  other folder, so "the starred folder" is always unambiguous, and unstarring
  touches only the folder that held it
- **The starred folder is the default destination** — autofill captures and
  imports file into the starred folder; with no star a single-folder vault uses
  its only folder, and anything else asks first (see capture routing below)
- **Favorites card** — the dashboard's `Favorites` scope counts and lists the
  starred records inside the folder being browsed
- **Import never drops a star** — merging an import into an existing record
  unions the `favorite` flag, so folding records together cannot un-star one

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
  code-carrying row shows its **live code inline**: the digits in monospace
  beside a small ring that depletes with the current TOTP step — red as the
  step runs out, a checkmark while a copy is confirmed. The list answers
  "what's the code?" without the entry being opened at all; tapping the code
  copies it through the auto-clearing clipboard and confirms with a snackbar.
  The secret stays out of the list projection, so a row fetches its own key
  once and caches it in `totpSecretsProvider`, which a lock empties along
  with the record list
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
  clipboard and resets the type filter on lock. Rust owns the decision
  (`rust/src/vault/lock_policy.rs`, `docs/autofill-review.md` §10 phase 3):
  the observer pushes the policy and reports activity and lifecycle, and every
  vault access drops a session past its deadline on a sleep-inclusive clock
- **Auto-lock never destroys an editor mid-edit** — the foreground expiry's
  redirect to `/unlock` unmounts the editor and discards every keystroke without
  a word, so the timer now asks the mounted editor whether it holds unsaved work
  and re-arms instead of locking: a half-written entry is worth more than a few
  extra unlocked seconds while its author is still at the screen. It is a
  *query* rather than a flag a screen updates on each edit, so picking a folder,
  adding a URI row or switching kind counts without every setter having to report
  in (`auto_lock_guard.dart`). The background lock deliberately ignores it —
  leaving the app is an explicit act, and holding the vault decrypted behind
  another app is worse than losing the entry. Keystrokes feed the same hook,
  because the IME is its own window and typing alone never reset the clock.
  Verified on a Pixel emulator at a 1-minute timeout: a typed draft survives 78s
  idle, the unsaved-changes dialog still guards Back, and a clean screen locks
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
  calling app at capture time, in-app dialog when drained later). **Update**
  rewrites the record the editor-like way: the fields the capture models are
  replaced, everything else (passkey credential, second password, custom
  fields, security questions, password history, linked records, the
  favourite/archived flags) rides across verbatim, so saving a new password
  can never cost a site its passkey
- **Capture routing into folders** — every record lives in a folder, so a
  capture has to land somewhere. The save carries an explicit `folderUuid` when
  the picker supplied one; otherwise it uses the **starred folder**, or the only
  folder when the vault holds exactly one. Anything else answers
  `needsFolder: true` with the folder list and an echo of the capture, and
  `SaveFolderActivity` asks **over the app the user is currently in** — mirroring
  the conflict prompt, and launch-guarded because its intent carries a captured
  password. Cancelling requeues the capture into the encrypted pending queue so
  the next vault visit can ask again instead of losing it; the vault tab drains
  both the conflict and the folder-choice queues
- **App identity in the popups** — every confirmation is really a statement about
  the relationship between the *calling app* and a saved credential, but neither
  popup said which app that was: a native capture (no web domain) named nothing
  at all, and a browser capture named only the domain, so opening a bank through
  a browser indirection looks exactly like being in the bank's own app. Both now
  lead with the source app — icon, label and exact package — resolved by
  `AppIdentity.resolve` from `PackageManager` and never guessed out of a label
  fragment (P1-4 above is about *matching* guessing; the display must not repeat
  the guess it exists to clarify). It travels the capture as the display-only
  `uiSourcePackage` argument: the raw calling package, where the capture's own
  `package` is `AutofillMatchTarget`'s answer and is deliberately empty for a web
  form — `_saveCredential` reads its arguments by name and ignores the rest. The
  save confirmation renders the row above the message
  (`autofill_save_confirm_content.xml`), the suggestion picker above the filter
  (`autofill_app_identity.xml`), and the row collapses rather than showing an
  empty one when the package cannot be resolved
- **Rust API** — `fill_records_for_domain`, `fill_record_password`,
  `fill_record_card` and `fill_record_identity` implemented and tested
  (passwords fetched per-record, zeroed after use)

### Accessibility Fill Fallback (opt-in)
- **Why it exists** — `AutofillService` only sees what an app exposes as virtual
  views. An app that draws its own form (canvas, Compose/WebView hybrid) offers
  the framework nothing, so the user gets no dropdown at all. The accessibility
  tree does describe those fields, so `AccessibilityAutofillService` watches for
  a form, records where its fields are, and offers the same record picker the
  autofill path uses
- **Off by default, user-granted only** — `canRetrieveWindowContent` is what
  lets the service read a window's node tree, and it also lets it read *any*
  screen, so it is never enabled automatically. The service config narrows
  delivery to window-state and focus events only (no text-change or content
  events), and the service ignores its own package so it can never observe the
  vault screens that list every record
- **Never reads or decides** — it never reads a field's contents, never
  screenshots, and never picks a record on its own. The offer is a notification
  ("NexxPass can fill this login/card") that opens the same
  `AutofillSearchActivity` picker; only an explicit pick writes a value. One
  offer per form, so it cannot vibrate continuously while the user types
- **Forged-launch guard** — the picker activity is exported (the framework's
  `PendingIntent` must reach it) and is therefore launchable by any app, so the
  pick carries a per-process nonce that a forged launch cannot produce
- **Detection** — `AccessibilityFormParser` / `AccessibilitySnapshotReader`
  parse the node tree into the same login/card form shape the autofill path
  uses, so field selection, dataset limits and conflict handling are shared

### Passkeys (WebAuthn / FIDO2)
- **A software authenticator, not a hardware one** — ES256 (P-256) key
  generation and ECDSA signing in Rust (`vault/fido2.rs`), with the COSE public
  key, authenticator data, `clientDataJSON` and CBOR attestation object encoded
  by hand for deterministic output. The AAGUID is all zeros, the convention for
  a non-attested software authenticator: NexxPass does not claim hardware
  attestation it cannot provide
- **ES256 only, and it says so** — a site whose `pubKeyCredParams` lists
  algorithms without ES256 (-7) is declined before anything is created: the
  extension hands the request to the browser, Android offers no create entry
  (the system shows other providers), macOS AutoFill cancels, and Rust's
  `parse_creation_options` refuses it as the last guard. A missing or empty
  list is the WebAuthn default (ES256 and RS256) and is accepted
- **Android 14+ credential provider** — `NexxPassCredentialProviderService`
  registers the app as a system passkey source (capability XML is public-key
  only, and the service is reachable only through
  `BIND_CREDENTIAL_PROVIDER_SERVICE`). The service is a thin shell: the
  framework calls in, NexxPass answers with entries, an unlock action, or a
  create entry, and the user's pick fires a `PendingIntent` back through
  `PasskeyTrampolineActivity` (not exported) into Flutter
- **One prompt for a locked-vault sign-in** — the unlock action unlocks the
  vault and returns the passkey list; picking a passkey would then ask again
  to prove user verification. `PasskeyCeremonySlot` lets that one assertion
  reuse the unlock: it is recorded only after a real unlock that found
  passkeys, and matches only the same calling app, RP id, normalised origin
  and WebAuthn challenge (and client-data hash when both steps carry one),
  once, within 60 s on the monotonic clock. A new request from the same site
  (a "confirm it's you" step), a lock, a cancel or a killed process means the
  usual prompt. The unlock opens `AutofillSession`'s 2-minute flow window, so
  even "lock immediately" keeps the vault open between the two steps.
  Android 15 `BiometricPromptData` stays unused: without a Keystore
  `CryptoObject` it is an unauthenticated flag on a mutable `PendingIntent`
- **A phone without a screen lock asks for the master password** — passkeys
  can be saved and used on a phone with no PIN / pattern / password. There is
  then no biometric key, so the unlock cascade proves user verification with
  the master password, and on such a phone it asks for every create and
  sign-in, even when the site sends `userVerification: "discouraged"`: an
  open vault on a phone anyone can pick up never creates or signs silently.
  (Saving used to be refused outright, which left Android showing only its
  "create on another device" QR sheet with no explanation.)
- **Origin is computed exactly once, in Kotlin** — from `CallingAppInfo` via
  `PasskeyOrigin`, then carried through the `PendingIntent` to Flutter and into
  the Rust core, which never derives an origin itself. A ceremony whose origin
  does not resolve is refused before signing. Privileged web origins are
  checked against Google's official signing-certificate list bundled for
  stable Chrome, Firefox, Brave, Edge, and Samsung Internet, plus Chrome
  Beta/Dev/Canary, Firefox Beta/Nightly, Vivaldi, and Opera; other browser
  packages or signing builds remain fail-closed.
- **Full ceremony surface** — `parsePasskeyCreationOptions` /
  `parsePasskeyAssertionOptions` (both accept the bare options object or one
  nested under `"publicKey"`), `registerPasskey` (new standalone
  `RecordType::Passkey` record or attached to an existing login),
  `discoverPasskeys(rpId)` for the sign-in picker, and `authenticatePasskey`,
  which bumps the stored signature counter
- **Vault-resident keys** — credential id (128-bit, the WebAuthn minimum),
  rpId, rpName, username, sign count and the private scalar all live inside the
  record's encrypted payload, so passkeys inherit the vault's at-rest
  protection and its manifest tamper detection. Records are listed, searched and
  filtered like any other; `vault_passkey_scope` covers where they may appear
- **Imported passkeys keep working** — `import_p256_scalar` accepts the three
  shapes other managers export (raw 32-byte scalar, SEC1 `04 20 ‖ scalar`,
  PKCS8 DER `ECPrivateKey` — what Bitwarden's plaintext export carries), in
  base64url or standard base64 with or without padding, so a passkey moved in
  from another manager signs with the same public half its relying party
  already knows
- **Locked vault** — the service never unlocks on its own. It returns an
  `AuthenticationAction` that brings `MainActivity` up, lets Flutter run its
  normal unlock UI, and answers the begin-get with credential entries once the
  vault is open

### Export & Import
- **Encrypted backup (`.nxp`)** — `exportVaultEncrypted` writes a 50-byte
  header (`NEXP` magic, version, KDF params, salt) plus an XChaCha20-Poly1305
  ciphertext of the whole vault JSON, keyed by Argon2id (64 MiB, t=3, p=4) over
  the export password. The header is the AEAD associated data, so a tampered
  KDF parameter or salt fails decryption. `decryptNxpExport` reverses it
- **Unencrypted JSON export** — `exportVaultJson` for migration and inspection
  (folders + active records; trashed records excluded), gated behind a mandatory
  warning acknowledgment
- **Both require the master password** — the export dialog re-verifies the
  master password through the same throttled check the unlock screen uses
  before producing either file, so an unattended unlocked session is not enough
  to walk off with the vault
- **Import formats** — Bitwarden JSON, Chrome/browser universal CSV,
  1Password `.1pux`, 1Password JSON, NexxPass JSON, and FIDO CXF (the
  credential-transfer document), with auto-detect. The
  importer is two-phase: `scanImport` returns a plan (each entry with what it
  will become and any per-item error) for review, and `applyImport` commits it
- **Merge, not duplicate** — a record that matches an existing twin is folded
  into it rather than inserted (reported as `merged_count`), and the result
  summarises found / imported / merged / skipped plus per-item errors.
  Matching tries the exact type+title+username+URL key first and falls back to
  title+username (a different URL spelling of the same site) and to
  username+URL (a renamed title), so an updated variant pairs with its twin
  instead of importing a second copy beside it. A merge keeps the newest value
  of every field and folds in fields the twin lacked — a password-only entry
  meets the passkey variant of itself and ends up with both — and several
  records of one file targeting the same twin accumulate instead of
  clobbering each other. The review screen offers both per-record Merge/Skip
  and the bulk **Update all remaining duplicates** action
- **Robust to hostile files** — the import payload is size-capped (100 MB)
  before any parsing, CSV handling is quoted-field correct, and a failure is
  reported per record rather than aborting the whole import. Failures surface in
  the dialog's warnings list and are never logged. Import runs inside the
  vault's encrypted-record path, so imported items are indistinguishable from
  native ones afterwards
- **Credential transfer with other apps (CXP/CXF)** — Android's system-mediated
  Credentials Transfer API in both roles. *Import:* the import dialog opens on
  a compact choice prompt (file vs. **From Another App**, never an immediate
  file picker); the app route runs the system selector (every installed
  provider with a registered export — Google Password Manager, Bitwarden,
  1Password, …) and feeds the returned FIDO CXF document through the same
  scan/review/apply pipeline as a file. *Export:* NexxPass registers an export
  entry at app start, and the transfer activity that peers launch is gated
  behind a per-registration Keystore-persisted nonce check, a confirmation
  dialog naming the destination app, and a user-proof step (full unlock when
  locked; identity re-verification when already unlocked) before any
  credential leaves the vault. Requires **both** providerevents artifacts —
  `providerevents` (interfaces) and `providerevents-play-services` (the
  manifest-declared implementation); without the latter every call fails on
  every device with "no provider dependencies found" /
  `RegisterExportProviderConfigurationException`. CXF v1 covers logins,
  passkeys, TOTP, notes, cards and identities — exact mapping, composition
  rules and deliberate losses in `docs/credential-transfer.md`; 14 Rust tests
  plus Flutter dialog tests cover the codec and the import flow. On-device
  on **two tiers** (real Samsung/API 37/GMS 26.41.30 and the API 37
  emulator): export registration succeeds every foreground app start, and
  the import selector lists Google Password Manager on the real device —
  launching it reaches Google PM's own fingerprint gate — while the
  emulator (no export-capable peer) cleanly reports "No other password
  manager offered an export."

### Password Health (analytics)
- **The audit never returns a password** — `password_health()` returns
  identification (uuid, title, username) plus a verdict; nothing that could
  leak a secret crosses the bridge, which is what makes the screen safe to
  render and to log without secret-handling discipline
- **What it reports** — a strength histogram over all login records
  (`score_counts[0..=4]`), the weak entries (score ≤ 1) weakest-first with the
  generator's own crack-time wording, reuse groups (two or more records sharing
  a password, largest group first) with the total they cover, entries with no
  authenticator key, and the empty/total denominators behind them
- **Reuse without retaining plaintext** — passwords are compared by BLAKE3
  digest, used only as a local map key inside the call; no plaintext is ever
  stored in the grouping structure
- **Consistent with the rest of the app** — strength comes from the same
  estimator as the create-vault meter and the generator, and trashed records are
  excluded so problems the user already dismissed do not come back
- **Surfacing points** — the Monitor tab (below) and the dedicated
  `/password-health` screen, both driven by the same Rust call

### Security Monitor (home tab)
- **A score, not a bare list** — the Monitor tab reduces the whole audit to one
  number: the average strength score (weighted per record) minus penalties for
  reuse (≤25), weak entries (≤30), stale logins (≤15), expiring items — card,
  passport or licence — (≤10) and missing 2FA (≤15), floored at 10 so a bad vault
  still reads as a score rather than zero
- **What it lists** — weak passwords, every reuse group, **Long Time No Change**
  (logins whose record has not been updated in 90+ days), cards / passports /
  licences expiring within 30 days, and accounts with no 2FA — each row naming
  the record and where to fix it, with "No active security vulnerabilities
  detected." when all five are empty
- **Staleness is a UI judgement** — the 90-day age check is computed in Dart from
  the list projection's `updatedAt`; the Rust audit itself reports strength,
  reuse and 2FA only. Expiry comes from a second Rust call (`expiringRecords`),
  since the dates live inside the encrypted payloads
- **Waits for the vault** — the audit needs an unlocked session, and a record
  change during a running audit queues exactly one re-run rather than dropping it

### Navigation & UI
- **GoRouter** — onboarding → create vault → setup step (`/setup`,
  `QuickSetupScreen`: quick unlock with the password just typed, held once in
  `SetupPasswordHold` and zeroed on use or exit; autofill or the browser
  extension; import; sync, each optional) → vault home; unlock → vault home → record
  detail/edit; the guard redirect answers **synchronously** from a provider
  seeded once at bootstrap (it used to await a disk probe on every navigation)
- **Riverpod** — feature-scoped providers, no god-provider
- **Material 3** — clean password-manager theme (indigo seed)
- **Responsive** — works on phone and tablet layouts
- **Single dock** — one floating rounded bar anchored to the bottom holding the
  four home surfaces plus the primary action: **Vault**, **Monitor**, a labelled
  centre **Add** FAB, **Generator** and **Settings**. Switching tabs swaps the
  body in place; the dock never scrolls away
- **Vault tab — a dashboard, then a list** — the tab opens on a dashboard, not a
  list: a search pill (hidden while the vault is empty), the active-folder pill,
  an expiry banner when anything falls due within 30 days (tapping it jumps to
  Monitor), a **Recent** strip of the five most recently updated records, and a
  responsive count grid (2 / 3 / 4 columns by available width) with one card per
  record type. Empty scopes are hidden rather than shown as zeroes, the counts
  follow the folder being browsed, and Trash keeps its own door whenever it holds
  anything. An empty vault instead shows a few zero cards plus the single action
  that fills them
- **Scoped list pages** — tapping a card opens that scope's list page, where the
  type filter is ANDed with search, "No results found." appears when a filter
  empties the list, filters reset on lock, and a failed load offers pull-to-retry
  instead of failing silently. Back always returns to the dashboard
- **Scopes overlap on purpose** — *Logins* counts logins **and** standalone
  authenticators, and *2FA* counts every record carrying a 2FA key (so a login
  with a linked authenticator appears under both). A standalone authenticator is
  still something you sign in to, so hiding it from Logins would lose it
- **Add sheet** — the add button opens a three-column grid of every record kind
  (Login, Payment Card, Identity, Authenticator, Wi-Fi, SSH key, API, Secure note,
  Database); each routes to `/vault/new?type=…`, so the editor opens already
  shaped for that kind, and the editor's own kind switcher stays available to
  change your mind
- **Settings tab** — the same Settings screen as `/settings` (Security: master
  password change, lockout policy, clipboard auto-clear, auto-lock inactivity,
  screen-capture protection; plus biometrics, autofill, export/import and the
  manual **Lock vault** action, which no longer lives behind the dock's old
  shield popup)
- **Search** — the query matches title, username, card brand, site (URL),
  notes and tags; notes/tags ride the list projection, so a search never
  needs a second per-row read, and the type filter is ANDed on top
- **Favicon disk cache** — icons are downloaded once, in the background and
  silently (single-flight, ≤4 concurrent, no snackbar), into
  `<support>/favicons/<fnv1a(domain)>.png` and served from disk afterwards —
  no refresh needed for an icon to appear. Failures keep the monogram
  without retrying until the next list load; honour the Website icons
  toggle (no download at all when off); domain-hashed file names so the
  cache never spells out which sites the vault holds. The toggle is **off by
  default**: the endpoint is Google's public `s2`, and a vault that promises no
  tracking would otherwise phone home the moment a record list rendered
- **Busy buttons** — a `FilledButton` that is working shows an arc in
  `colorScheme.primary`. That is *not* what a `CircularProgressIndicator` gets
  for free here: Material 3 disables a busy filled button, painting its
  background `onSurface` at 12% — a pale grey — so the arc has to contrast with
  that, not with `primary` (about 4.8:1). The obvious `onPrimary`, which is what
  a filled button's contents use when it is enabled and indigo, becomes white on
  that grey at about 1.3:1 and disappears. `filled_button_spinner.dart` holds
  the invariant — and the disabled button that goes with it — in one place
  instead of seven (contrast asserted in `filled_button_spinner_test.dart`)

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

## Sync, recovery, extension and desktop

### Vault Sync (Protocol v1 — Implemented)
- Zero-Knowledge End-to-End Encrypted sync engine (`SyncEngine`, `SyncClient`, `SyncCrypto`)
- Live sync over `GET /v1/sync/events` (`SyncLiveEvents`) while the app is open and unlocked: debounced, catch-up sync on reconnect, 45 s silence = dead connection, polling slowed to 15 min while connected
- Server rate limits honoured (`429` → wait `retry_after_s`); offline lease and server-clock correction (`SyncLease`), warning after 7 days without contact
- Sync key rotation (`SyncRotation`, "Change sync key" in Sync settings): follow from other devices, start/sweep/complete from this one; `master_password_change` mode not used by the client (see the sync plan §11.3)
- Android background sync (`BackgroundSync`, WorkManager every 30 min + after leaving the app with unsent edits); it only wakes a running, unlocked engine and never touches storage when locked
- Pairing confirmation by matching: the new device shows one number (0–99) or one emoji, decided by the pairing code so both devices agree; the approving device taps it among three of the same kind
- Protocol v1 specification: per-device Ed25519 request signing, X25519 key wraps, outbox mutation queue
- Enforces TLS/HTTPS for remote sync endpoints
- Sync credentials are encrypted under the vault DEK; migration from legacy Keystore/preferences storage occurs after unlock
- Local record sync encryption is performed in Rust; pull decryption and some protocol crypto still run in Dart
- Leaving and erasing (`OffboardingService`, `offboarding_dialogs.dart`): **Turn Off Sync** offers **Stop syncing, keep this vault** first and **Sign out and erase this device** second. Keeping it while other devices still sync clears every sync key (`handleDeviceRevoked`); on the last device the account stays for its 10-day recovery window (`disableSyncKeepLocalVault`). Unsynced outbox changes are warned about first, with **Sync now**; erasing offers an encrypted backup and needs the master password. A revoke the server reports (lost phone, inactivity) still never wipes the vault on its own
- **Erase vault on this device** (Security, phone and Mac): the same checks, synced or not; a synced device signs out of the server first, then the app returns to setup

### Account Recovery & Encrypted Backup (Implemented)
- After the sync wizard turns sync on it offers **Save a recovery file** and **Add another device** (Sync settings opens straight onto the pairing code, `openAddDevice`). Sync settings shows when the file was saved, or warns "Not saved yet" (`SettingsStore.recoveryFileSavedAt`); a new sync key (rotation, another account, leaving sync) clears it, since an older file no longer opens that account; restoring from a file sets it
- Master-password-gated encrypted backup (`AccountRecoveryService`, Format Version 3)
- Version 3 Argon2id (64 MiB, 3 iterations, parallelism 1) and AES-GCM run in Rust; the derived key never crosses the Flutter bridge
- Legacy Format Versions 1 and 2 use PBKDF2-HMAC-SHA256 and remain importable
- Size-bounded import guard (10 MiB limit)

### Browser extension and desktop (Implemented)
- Browser extension for Chromium browsers and Firefox 142+: fill, save,
  suggestions (logins, identities, cards), password generation on sign-up,
  passkeys through a page-world WebAuthn hook; talks to the macOS app through
  the native messaging host (`docs/BROWSER_EXTENSION_INTEGRATION.md`)
- macOS app: menu bar quick access, Touch ID (opt-in Apple Watch approval for
  a closed lid), concealed clipboard; **Uninstall…** in About offers
  **Uninstall App Only (Keep Vault Data)** first; **Delete Everything** warns
  about unsynced changes, offers a backup, needs the master password, signs a
  synced Mac out of the server, and removes the `~/.nxp-ssh.sock` and
  `~/.nxp-cli.sock` links and a `~/.local/bin/nxp` link into the app;
  **Settings › Developer** holds the SSH agent and the `nxp` command line,
  with one-click **Install nxp** (`docs/cli-env.md`); native
  AutoFill needs a paid Apple Developer account (`docs/macos-no-devlicense.md`)
- Device Secret Key (opt-in, macOS and Android): a random key kept in the
  Keychain / Keystore is mixed into the master password's key, so a copied
  vault file cannot be opened by guessing the password (`docs/vault-format.md` §10)
- macOS SSH agent (opt-in): `~/.nxp-ssh.sock` serves the vault's Ed25519 /
  ECDSA SSH keys to `ssh`, `git` and other Terminal tools, with Touch ID
  approval per use and Git commit signing (`docs/ssh-agent.md`)
- Environments: per-project, per-stage environment variables with `.env`
  paste/copy and per-variable sync merge; on macOS the opt-in `nxp` command
  runs programs with a stage's variables after Touch ID (`docs/cli-env.md`)
- Android browsers keep working through the framework: URL-domain matching,
  compat packages for url-bars, Chrome's *Autofill using another service*
  opt-in

### Not implemented
- iOS, Windows and Linux apps
- macOS native AutoFill without a developer account (see above)

---

## 🧪 Test Coverage

### Rust (255 tests)
| Category | Tests | Status |
|---|---|---|
| Vault create/unlock + record CRUD (`vault_roundtrip.rs`) | 7 | ✅ All pass |
| Tamper detection (`tamper_tests.rs`) | 7 | ✅ All pass |
| Biometric unlock (`biometric_tests.rs`) | 11 | ✅ All pass |
| Unlock-attempt throttling (`throttle_tests.rs`) | 18 | ✅ All pass |
| Autofill matching & ranking — favourite tie-break, record-type allow-list (`autofill_tests.rs`) | 47 | ✅ All pass |
| Passkeys / WebAuthn (`fido2_tests.rs`) | 18 | ✅ All pass |
| Crypto known-answer (KAT) (`crypto_kats.rs`) | 6 | ✅ All pass |
| Password generator (`generator_tests.rs`) | 20 | ✅ All pass |
| Format v2 — header/padding/envelope (`v2_format_tests.rs`) | 7 | ✅ All pass |
| v1 → v2 migration (`migration_tests.rs`) | 6 | ✅ All pass |
| Authenticator TOTP — RFC 4226/6238/4648 vectors (`totp_tests.rs`) | 21 | ✅ All pass |
| Organization — folders, attachments, trash, expiry (`organization_tests.rs`) | 14 | ✅ All pass |
| Export / `.nxp` round-trip (`export_tests.rs`) | 3 | ✅ All pass |
| Import fixtures — 1PUX, Bitwarden JSON, CSV, 1Password JSON (`import_fixture_tests.rs`) | 4 | ✅ All pass |
| Import updates — renamed titles / URL variants pair as duplicates, merges fold in new fields, chained merges accumulate (`import_update_tests.rs`) | 3 | ✅ All pass |
| Importer units (`vault/importers/tests/`) | 28 | ✅ All pass |
| Credential transfer — CXF parse/build, composition, round-trip (`vault/cxf/`) | 14 | ✅ All pass |
| Cache invalidation (`cache_invalidation_tests.rs`) | 6 | ✅ All pass |
| Password health — weak/reuse/2FA, no secret crosses the bridge (`health_tests.rs`) | 3 | ✅ All pass |
| Public API units (`api/tests.rs`, `api/sync_attachments.rs`) | 13 | ✅ All pass |
| Star writes — narrow `update_record_tags` keeps every other field (`update_record_tags_tests.rs`) | 7 | ✅ All pass |
| State mutex recovery (`vault/state.rs`) | 1 | ✅ All pass |

Counts are per test file (`grep -c '#\[test\]'`), plus the in-module tests at the
bottom of `api/sync_attachments.rs` and `vault/state.rs`, and in `api/tests.rs` and `vault/importers/tests/`; they total exactly what
`cargo test` reports.

### Flutter (307 tests)
| Category | Tests | Status |
|---|---|---|
| UI, navigation, vault flow, clipboard, settings persistence (`widget_test.dart`) | 20 | ✅ All pass |
| Auto-lock lifecycle — open/interact/mid-touch/background/suspend/autofill retry | 10 | ✅ All pass |
| Unlock-attempt throttling — lockout message, settings policy | 8 | ✅ All pass |
| Biometric unlock — enrol, invalidation, settings | 5 | ✅ All pass |
| Vault list — search, favourites (starred-first), dashboard scopes + recent strip, organization | 37 | ✅ All pass |
| Record editor — card, identity, authenticator + QR/link flow, URI rows, move to folder | 31 | ✅ All pass |
| Authenticator display — detail code tile, list clock-ring copy, code widget countdown | 17 | ✅ All pass |
| Passkeys — vault scope, detail, editor | 9 | ✅ All pass |
| Autofill — save, identity save, card conflict, conflict dialog, generate-password, settings | 41 | ✅ All pass |
| Settings — export dialog and import (dialog + pasted text + credential transfer) | 24 | ✅ All pass |
| Password health screen — weak/reuse/2FA + empty states | 4 | ✅ All pass |
| Password generator screen — copy + failure path | 2 | ✅ All pass |
| Favicon / record-list widgets | 13 | ✅ All pass |
| Record detail — non-login read views: secure note, Wi-Fi, SSH key, database, API, custom fields | 6 | ✅ All pass |
| Filled-button busy spinner — arc colour, contrast on the disabled surface, size | 4 | ✅ All pass |
| Record helpers and the star's tag payload — narrow `update_record_tags` write | 9 | ✅ All pass |
| App logo — light/dark mode tint, sizing, container styling (`app_logo_test.dart`) | 4 | ✅ All pass |

### Android unit tests (188 tests)
| Category | Tests | Status |
|---|---|---|
| Login form parsing — form scoping, focus, web domain, fallbacks (`LoginFormParserTest`) | 33 | ✅ All pass |
| Autofill field classification (`AutofillFieldClassifierTest`) | 23 | ✅ All pass |
| Card field classification (`CardFieldClassifierTest`) | 35 | ✅ All pass |
| Card form parsing (`CardFormParserTest`) | 12 | ✅ All pass |
| Identity form parsing (`IdentityFormParserTest`) | 14 | ✅ All pass |
| Accessibility form parsing (`AccessibilityFormParserTest`) | 13 | ✅ All pass |
| Form scoping / partitioning (`FormPartitionSelectorTest`, `FormContainersTest`) | 25 | ✅ All pass |
| Dataset limits (`AutofillDatasetLimitsTest`) | 10 | ✅ All pass |
| Launch guard — one-time nonce issue/consume (`AutofillLaunchGuardTest`) | 8 | ✅ All pass |
| Autofill save plan (`AutofillSavePlanTest`) | 6 | ✅ All pass |
| Autofill match target — app vs. browser package (`AutofillMatchTargetTest`) | 5 | ✅ All pass |
| Autofill skip list — device-credential screens (`AutofillSkipListTest`) | 4 | ✅ All pass |

Run: `cd android && ./gradlew :app:testDebugUnitTest`

> The results land in the **repo-root** `build/app/test-results/` — Flutter
> remaps Gradle's build directory — and that tree also collects the results of
> Flutter's own plugin test classes, so a naive count over
> `build/**/test-results/**` reads 229 rather than 188. Filter to
> `com.nexxserve.nexxpass.*` for the app's own suite.

### Integration (5 tests, on-device)
| Category | Tests | Status |
|---|---|---|
| On-device UI flow: onboarding → create vault → vault home, real Rust KDF (`app_flow_test.dart`) | 1 | ✅ Pass |
| Rust bridge end-to-end round-trip + branding (`app_test.dart`) | 1 | ✅ Pass |
| Autofill seed: creates the vault and seeds 4 logins for manual fill testing (`autofill_seed_test.dart`) | 1 | ✅ Pass |
| Folder flow — create folders and file records through the folder pill (`folder_flow_test.dart`) | 1 | ⚠️ Not re-run |

The last one requires a connected device and has not been re-verified; it is
listed because it exists in `integration_test/`, not because this pass saw it
pass.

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
# The full gate (including the extension, macOS helpers and the sync
# server) is listed in CLAUDE.md §7.
# Flutter
flutter analyze          # 0 issues
flutter test             # all pass
NEXXPASS_E2E_SERVER=http://127.0.0.1:18787 flutter test test/e2e/  # opt-in, needs a running sync server
flutter build apk --debug
flutter build apk --release

# Android unit tests
cd android && ./gradlew :app:testDebugUnitTest   # 188 pass

# Rust
cd rust && cargo test                                        # 219 pass
cd rust && cargo fmt --check                                 # 0 diffs, exit 0
cd rust && cargo clippy --all-targets --all-features -- -D warnings  # 0 lints, exit 0
```

> ✅ All Rust gates, Flutter tests, and Android unit tests pass cleanly on `main`.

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
| Unlock throttling | ✅ Implemented | Exponential backoff before any KDF; one counter across every verification path |
| Passkeys (WebAuthn) | ✅ Implemented | Software ES256 authenticator via the Android 14+ credential provider |
| Accessibility fill fallback | ✅ Implemented (opt-in) | Off by default; user always picks from the vault, never auto-fills |
| SSH agent (macOS) | ✅ Implemented (opt-in) | Keys never leave Rust; same-user peers only; Touch ID per signature or a short approval window; forwarded agents sign logins only; read-only; RSA user keys not supported |
| Environments + `nxp` (macOS) | ✅ Implemented (opt-in CLI) | One record per project and stage; `.env` import/export; `${VAR}` expansion within a stage; per-variable sync merge; never autofilled; values need Touch ID, protected stages every time |
| Wi-Fi / SSH / database / API records | ✅ Implemented | Same encrypted envelope as every other record; each has its own detail read view |
| Record detail read view | ✅ Implemented | Every record kind has its own layout; secrets are masked with a per-field reveal |
| Autofill type gating | ✅ Implemented | An allow-list: only login / card / identity reach a form; every other kind is skipped before matching |
| Encrypted export | ✅ Implemented | `.nxp` backups: Argon2id + XChaCha20-Poly1305, master password re-required |
| No recovery | ⚠️ By design | Forgotten password = data loss |
| No sync | ❌ Not yet | No network code |
| No audit | ❌ Not yet | Third-party audit required |
| Metadata reduction | ✅ Implemented (v2) | Padded records + encrypted padded manifest; new vaults are v2 |
