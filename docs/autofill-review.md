# NexxPass — Autofill & Autosave Review

> Reviewed: 2026-09-30. Scope: Android `AutofillService` path in
> `android/app/src/main/kotlin/.../autofill/`, the Dart bridge
> (`lib/features/autofill/autofill_bridge.dart`), and the Rust matcher
> (`rust/src/api/autofill.rs`, `fill_records_for_domain`).
>
> Compared against the current (Sept 2026) behaviour of 1Password and Bitwarden
> for Android. Sources listed in §7. This is an engineering review, not a
> security audit.
>
> **Status (2026-09-30, end of session):**
>
> | Finding | State |
> |---|---|
> | P0-1 registrable-domain / ccTLD matching | ✅ fixed — `psl`-backed `registrable_domain()`, no bare-label matching, 23 matcher tests |
> | P0-2 one password fills every field | ✅ fixed — form-scoped `selectForm()` + `setIgnoredIds`, 24 parser tests |
> | P0-3 `getWebScheme()` on API 26/27 | ✅ fixed — `findWebDomain` no longer reads `webScheme`/`text` |
> | P0-4 notes as identity | ✅ fixed — notes only score when the URL does not disagree |
> | P0-5 decrypting every match | ⚠️ partly — capped at 8 datasets; per-dataset auth is impossible with the `FillResponse` API |
> | P1-1 no fallback row | ✅ fixed — "Search NexxPass" row in every response → `AutofillSearchActivity`; **verified on device in both states** (match: dropdown shows credential + search; no-match web form: chip → search activity → pick → fill) |
> | P1-1b no-match extras | ✅ new — a no-match password form also gets a "Generate password" row (Rust generator via the `generatePassword` bridge); the framework shows it when the password field is the fill target; tap-to-fill verified on device |
> | P1-2 ordering | ✅ fixed — best-match-first ranking |
> | P1-3 Chrome/Brave onboarding | ⚠️ partly — Chrome 149 third-party opt-in (*Autofill using another service*) enabled **manually** on the emulator; fill (domain + match + no-match) and a new-login autosave then verified end-to-end. The in-app onboarding card / health check still not built |
> | P1-4 app identity guessed | ⚠️ partly — identity is now Bitwarden-style and enforced twice: with a domain the package is dropped on the fill side **and** never stamped onto captures, and Rust ignores `package` entirely for domain queries; without a domain the package is the only identity. The explicit `uris`/`packages` model (§4) is still not built |
> | P1-6 duplicate detection | ❌ open |
> | P1-7 health check | ❌ open |
> | §5 verification plan | ⚠️ partly — native-app fill, cold start, search row + pick-to-fill, no-match rows, generate-password fill, Chrome 149 fill (match + no-match) and a new-login autosave are verified on the `NexxPassTest` emulator; multi-form page, save conflict/username-less matrix, other browsers and API 26/27 pass still open |

> **2026-12-24 (origin trust, decrypt on pick, usage):**
>
> | Finding | State |
> |---|---|
> | P0-6 spoofed `webDomain` (new) | ✅ fixed — any app can set `webDomain` on its own views ("AutoSpill"), and it was trusted. `OriginTrust` now takes a domain only from a browser whose package **and** signing certificate are on `fido2_privileged_google.json` + `autofill_trusted_browsers.json`, or from an app the domain's Digital Asset Links file grants logins (`AssetLinks`: cached, never blocks a fill, HTTPS only, public DNS names and addresses only). Anyone else is matched by package; captures keep only a trusted domain. Unlisted browsers get the search row. Bramble's model; Bitwarden and Keyguard still trust the field. |
> | P0-5 decrypting every match | ✅ fixed — the earlier note that per-dataset auth "is impossible with the `FillResponse` API" was wrong: Bitwarden, Keyguard and Bramble all do it. Every record row is now an authentication dataset bound (by `AutofillPickGuard`) to its record; `AutofillPickActivity` decrypts that one record when it is picked and returns the dataset. Nothing is decrypted to build the list; the batch-decrypt bridge calls are gone. |
> | Usage on Android (new) | ✅ — the pick step is the one place the chosen record is known: it notes the use (`pickedRecord` → `UsageService`, this device only) and the per-domain recency, as a search pick now does too. |
> | 2FA copy (new) | ✅ — a picked login with a 2FA key has its code copied, marked sensitive and cleared after the clipboard timeout (setting *Copy 2FA code after autofill*, on by default). |
> | P0-3 follow-up: scheme | ✅ — `webScheme` is read again, on API 28+ only; an `https` login is never offered on the `http` page of its site. |
>
> | Request hardening (new) | ✅ — every fill and save is answered exactly once (`FillReply` / `SaveReply`: a second answer used to throw on the worker and kill the process); parsing left the main thread; workers have a 32 MB stack; the snapshot walk stops at 10,000 nodes or depth 200 and is read once per request; cancellation is checked between steps; each request logs one outcome code (`fill: offered kind=login nodes=… truncated=… ms=…`) and no values or domains. |
> | App identity (new) | ✅ — app logins can be pinned to the signing certificate with Google's facet form `android://<digest>@<package>`. The matcher gets the caller's certificates (rotation history included); a pinned login fills only an app signed that way, and a bare `androidapp://` entry stands aside once a pin exists. New native captures are pinned, older logins are pinned on their next pick, and a hand-picked search result can be tied to the app ("Use in … from now on", which can also add a second build such as an F-Droid one). |
> | Settings (new) | ✅ — *Offer to save* switch (no SaveInfo while off); browsers that still fill with their own autofill (Chrome, Brave, Vivaldi via their third-party-mode provider) are listed with a button to open them. |
>
> Not yet verified on a device: the pick step (including the vault locking under an open dropdown), WebView apps through Asset Links, and each browser's fingerprint on the allow-list.

> **2026-09-30, session 3 (cards, per-URI matching, accessibility fallback):**
>
> | Finding | State |
> |---|---|
> | P0-4 notes as identity | ✅ fixed — and the fix now distinguishes a *synthesised* identity from a *declared* one. A record's `url` is a statement about which **site** it is for, so on a website request a disagreeing url vetoes the title/notes fallback. It says nothing about which **app** may hold the credential, so on a package-only request only a declared `uris` entry or a legacy `Captured from <pkg>` note vetoes. Conflating the two either leaked a site-scoped record into an unrelated app, or broke every record whose website domain agreed with its app's label. |
> | P1-4 app identity guessed | ✅ fixed — the `uris` model in §4 is built. `RecordUri` carries `uri` + `matchMode` + `pattern`, with `domain` (registrable, `psl`-backed), `host`, `exact`, `startsWith`, `never` and `regex`. A native capture is stored as `androidapp://<package>` rather than a "Captured from …" note, and the note is still read on the way in so older vaults match unchanged. |
> | P1-6 duplicate detection | ✅ fixed for cards, ⚠️ for logins — a card has no username to match on, so the collision check compares the **number** (narrowing candidates by kind and title first, and only then decrypting). Logins still match on username + title, and a card capture can no longer be confused with a login because the check is kind-aware. |
> | Credit cards | ✅ new — `RecordType::Card` + `CardData`, a card-only search path, `CardFieldClassifier` / `CardFormParser` (payment-container grouping, so a checkout page's login half never offers cards), digit-filtered PAN/CVV fill, combined `MMYY`, month/year spinner fills by adapter index, and `SaveInfo.SAVE_DATA_TYPE_CREDIT_CARD` with the number as the only required field. Cards are fetched lazily through `fillCard`, only after a pick. |
> | Custom-view apps | ✅ new — `AccessibilityAutofillService` reads the node tree the autofill framework never receives, reuses the *same* two classifiers so the two paths cannot disagree about what a form is, and offers the record picker. Nothing is written until the user picks; the exported picker is gated on a per-process nonce. See §8 for the permission cost. |
>
> Still open: P0-5 (capped at 8 datasets), P1-3 in-app onboarding/health check,
> P1-5 (username-less and change-password autosave), P1-7, and the on-device
> verification rows in §5.
>
> **Known regression risk worth naming:** the `giftCardCode` heuristic from
> Bitwarden also matches a gift-card balance field. A payment form anchored on a
> real card number is unaffected, which is why the number is required before a
> form is treated as a card at all.

> **2026-09-30, session 2:** identity rule reworked to the Bitwarden model
> (domain-only for web, package-only for native apps, browsers never identity) —
> enforced in `AutofillMatchTarget` *and* in `fill_records_for_domain`; added
> the no-match "Generate password" row; shortened the search chip's inline
> subtitle (a long domain made the chip ~630 px wide and crowded other
> suggestions out of the keyboard strip); found on device that the framework
> hides a dataset which has no value for the *focused* field — a password-only
> row therefore appears when the password field is focused, which is the right
> context for it.

---

## 1. What NexxPass does today

The implementation is already closer to the commercial products than the
"partially working" status line suggests. In particular it does things neither
competitor advertises as plainly:

- **Field detection** — `LoginFormParser` + `AutofillFieldClassifier` treat a
  screen as a login only when a password field exists (plus a paired or focused
  identifier), with explicit OTP/search/URI/device-lock exclusions. This is
  Bitwarden/KeePassDX-grade parsing, unit-tested without `android.*`.
- **Browser handling** — the browser package is dropped as an identity so a
  credential captured through Chrome cannot match every site Chrome visits
  (`AutofillMatchTarget`). The Rust matcher also refuses to let a package note
  override a disagreeing URL.
- **Locked vault** — an "Unlock NexxPass" authentication row (dropdown + inline
  keys) opens `AutofillAuthActivity`, unlocks in place and returns a populated
  `FillResponse` through `EXTRA_AUTHENTICATION_RESULT`.
- **Autosave** — `SaveInfo` is only attached when a real password field exists,
  captures may be queued (encrypted with `EncryptedSharedPreferences`) while the
  vault is locked, then drained after unlock; multi-context `SaveRequest`
  scanning covers two-step logins; colliding captures surface an
  Update / Save as new / Discard confirmation instead of silently overwriting.

What it does **not** have yet, and where the competitors are visibly ahead, is
everything in §3 — above all a first-class match model (per-record URIs and app
identifiers), suggestion ranking/fallback rows, browser onboarding for Chrome's
native third-party autofill, and username-less/change-password save handling.

---

## 2. Side-by-side with 1Password and Bitwarden (Android, Sept 2026)

| Area | NexxPass today | Bitwarden | 1Password |
|---|---|---|---|
| Record identity | one `url` + notes heuristics + package-label guessing | multiple URIs per item, `http(s)://` and `androidapp://com.x.y`; per-URI match rule | per-item website + app identifiers; warns and offers to **link** an app/site when a fill has no matching identifier |
| Match rules | fixed heuristic (`domain_matches`) | Exact / Host / Base domain (default) / Starts with / Regex / Never + equivalent-domain list | base-domain matching with editor fixes and phishing warnings |
| Suggestion UI | inline (Android 11+) + dropdown datasets | inline or popup, user-selectable; always includes a "open vault/search" style row | keyboard-strip/dropdown suggestions, configurable placement, plus "Open 1Password" fallback |
| Fallback when nothing matches | **nothing is offered** | open-vault row | "Open 1Password" row, then Allow Once / Always Allow linking |
| Browser integration | browser package dropped; relies on compat structure | explicit "Use Chrome/Brave integration" toggles + onboarding; warns about Edge/Opera/Samsung iframe caveat | explicit Chrome/Brave steps ("Autofill using another service", Chrome 141+/Brave 1.83+), plus a browser-health flow |
| Autosave | framework `SaveInfo` + encrypted pending queue + conflict dialog | framework save UI; multi-screen not supported for custom fields/split logins | framework save plus **multi-screen credential-submission tracking** (2026); blocks saves with no username (beta) |
| Duplicate / update | same username + title/URL-substring → confirm dialog | update existing item, password history | create/update prompt, item-link update |
| Per-fill auth | vault-level unlock only | vault-level unlock (inline chip shows lock state) | vault-level; passkey user-verification prompts |
| Passkeys | ❌ | ✅ CredentialProviderService | ✅ CredentialProviderService |
| Extras | — | quick-action tiles via accessibility; autofill troubleshooting docs | "Autofill health check" screen; warns when no identifier matches; Android 15 private-space limitation documented |

Key platform context (matters for §3.3):

- Chrome 135+ natively supports third-party autofill services; users must pick
  **Settings → Autofill services → Autofill using another service**. Chrome's
  old compatibility mode is gone. Services are expected to onboard users to
  that setting — both competitors do.
- Android 14+ exposes Credential Manager / `CredentialProviderService` for
  passkeys; in Sept 2026 Android also shipped system-level password/passkey
  transfer between credential providers.
- Android 17 Advanced Protection can disable accessibility services (Bitwarden
  documents that quick tiles stop working); Android 15 private space apps cannot
  use the system autofill provider at all.

---

## 3. Findings and recommendations

Ordered by risk × effort. `P0` = correctness/security, `P1` = parity gaps users
will notice, `P2` = architecture/perf, `P3` = roadmap.

### P0-1 — Domain matching crosses registrable domains (phishing risk)

`domain_matches()` (`rust/src/api/autofill.rs`) falls back to comparing
`extract_domain_label()` values whenever both are ≥ 3 chars. The label extractor
has no public-suffix knowledge, so:

- `foo.github.io` and `bar.github.io` both extract label `github` → a credential
  saved for one GitHub Pages site is offered on **any** `*.github.io` site
  (`evil.github.io` included). Same for `*.s3.amazonaws.com`, `*.azurewebsites.net`,
  `*.co.uk` vs `*.de` brand collisions (`brand.co.uk` ↔ `brand.de`), etc.
- Works for convenience, too: `netflix.com` ↔ `netflix.net` would match, which
  Bitwarden's base-domain mode would not.

**Recommendation**

1. Replace the label fallback with **registrable-domain (eTLD+1) equality** using
   the Public Suffix List (bundle the PSL data in the Rust core; a static
   include is fine — it changes rarely).
2. Make subdomain matching **asymmetric**: a query for `a.b.example.com` may
   match a saved `example.com`; a saved `sub.example.com` must not match a query
   for `example.com` (siblings). Today it is bidirectional.
3. Keep label matching only as a **legacy fallback for records with no URL**
   (title-only records), never for URL↔URL comparison.
4. Add a Rust test per bullet: `foo.github.io` vs `bar.github.io` → no match;
   `brand.co.uk` vs `brand.de` → no match; `login.example.com` vs `example.com`
   → match; reverse → no match.

### P0-2 — One password fills *every* password field on the screen

`parseLogin` returns all password keys and `buildDataset`
(`AutofillDatasetBuilder.kt`) calls `setValue(id, password)` for **each**
of them and the same username for every username field. On a page containing a
login form *and* a signup form, or a change-password form (`old`, `new`,
`confirm`), all fields receive the saved password. Bitwarden/1Password fill the
focused field's form group only.

**Recommendation**

- Group fields by their nearest common container (`ViewNode` ancestor) and fill
  **only the group that contains the focused field**; if none is focused, fill
  the group that contains exactly one password field (login form) rather than
  every password field.
- Special-case signup/change-password layouts: 2–3 password fields with no
  username/idEntry that reads as a login → do not fill; surface a "Save this
  password?" path instead (§P1-6).
- Add a JVM test for "login form + signup form in one structure".

### P0-3 — `getWebScheme()` is API 28, called unguarded in a service that runs on API 26

`findWebDomain` (`AutofillValueExtractor.kt`) reads `node.webScheme`.
That getter was added in **API 28** (verified against Google's 27→28 API diff);
`onFillRequest` calls `extractDomain` outside any `try/catch` and the service is
`@RequiresApi(O)`. The merged debug manifest declares `minSdkVersion="24"`, so
on API 26/27 devices — where the autofill service *is* active — every fill
request can throw `NoSuchMethodError` and take the service process down.

**Recommendation**

- Guard it (`if (Build.VERSION.SDK_INT >= 28)`) or drop the branch.
- The branch itself is also questionable: when `webScheme` exists the code uses
  `node.text` and requires a `.` in it. There is no documented case where the
  domain is carried in `text`; prefer `webDomain` (optionally prefixed with
  `webScheme`) and verify with logcat on Chrome, Firefox and Samsung Internet.
- Record the **per-field** `webDomain` in `FieldSnapshot` rather than extracting
  one screen-level domain. Cross-origin iframes (login widgets,
  `accounts.google.com` embedded in a site) then attribute the credential to the
  frame that actually owns the field, and mixed-domain screens can be handled
  conservatively (only the focused field's domain is offered).

### P0-4 — Notes are treated as an identity signal

`fill_records_for_domain` matches `notes.to_lowercase().contains(domain)`.
Notes are free text; a record that merely *mentions* a domain is offered on it.
Both competitors treat explicit URIs as the only identity, and NexxPass itself
already needed `url_disagrees` guards because of this.

**Recommendation**: keep notes matching only for legacy records whose notes
match `Captured from <package>` exactly, and migrate those to a real field
(§4). Do not use substring matching over user notes.

### P0-5 — Every matching password is decrypted to build the response

`buildDataset` fetches `fillPassword` for each record with a password field, so
a page matching 30 records decrypts 30 passwords into framework-held `Dataset`
objects before the user has chosen anything, and builds 30 dropdown rows.
(Some of this is forced by the platform — values must exist at build time — but
the *count* is a free choice.)

**Recommendation**: rank and cap. Build at most ~3 datasets for the focused
field, ordered by match exactness (exact host > registrable domain > explicit
equivalent > title-only). Add one "More in NexxPass…" row that opens search.
That cuts decrypted plaintext and makes the dropdown usable; Bitwarden and
1Password both effectively show a short list plus a "see all" affordance.

### P1-1 — There is no fallback row when nothing (or too much) matches

When `records.isEmpty()` the response carries only `SaveInfo`, so the user sees
nothing at all — no way to search the vault and no indication that NexxPass is
installed. Competitors always render an entry point.

**Recommendation**: always append a dataset whose presentation says
"Search NexxPass…" (and "Unlock NexxPass…" when locked; today the locked row
exists only when a login form is detected). Handling it means one more
authentication-style dataset whose string value can be empty — on selection the
framework fills nothing but the tap is what opens the vault — plus
`AutofillAuthActivity` support for an "open vault to search" action. Manual fill
requests (`FillRequest.FLAG_MANUAL_REQUEST`) should always return this row,
regardless of parsing.

### P1-2 — Suggestion ordering is vault order

Datasets are added in decrypted-record order, so an inexact title-label match can
sit above an exact-host match. Once per-record match rules exist (§4), sort by
rule rank, then by `updated_at` (already available). Last-used ranking is not
observable by the service on Android; don't promise it, use recency of update.

### P1-3 — Chrome/Brave onboarding is missing

The app relies on `compatibility-package` declarations in
`autofill_service_config.xml`, which list Chrome/Brave with
`maxLongVersionCode=10000000000`. Chrome 135+ dropped compatibility mode in
favour of explicit "Autofill using another service"; if users don't flip that
setting, NexxPass gets nothing. Both competitors ship a guided step and a
health check for exactly this.

**Recommendation**

- Add an onboarding card in `AutofillSettingsScreen`: detect Chrome/Brave
  installed + version ≥ 135, deep-link
  `android.intent.action.VIEW` → `chrome://settings/autofillServices` is not
  reachable from outside; instead follow the competitor pattern — an intent to
  Chrome settings or an in-app illustrated step (`Settings → Autofill services →
  Autofill using another service`) with a "Done" confirmation.
- Audit the `compatibility-package` list for Chrome/Brave with Chrome 135 on a
  device: log whether fills arrive in compatibility mode
  (`FillRequest.FLAG_COMPATIBILITY_MODE_REQUEST`, API 29+) and whether the new
  path delivers `webDomain`. Cap the version range for Chrome if it still
  enables compatibility mode.
- Reuse that package list as the browser allow-list instead of (or as a cache
  seed for) the `queryIntentActivities` probe in `AutofillMatchTarget`.

### P1-4 — App identity is guessed, not stored

`package_matches` guesses the service from the package label
(`com.spotify.music` → `spotify`), then requires URL agreement. That is a
reasonable stopgap, but both competitors store the **exact package/identifier**
on the item (`androidapp://com.spotify.music`) and let the user link an app when
a fill has no identifier (1Password: "Allow Once / Always Allow"). Guessing
means false negatives (brand ≠ label, e.g. `com.google.android.gm`) and residual
false positives.

**Recommendation**: introduce an explicit `packages` (or URI-entry) field on
records; capture it from `onSaveRequest`; offer "Link this app" when a fill has
no matching identifier. Keep the label heuristic only as a fallback for
URIs/packages that are not present, until migration completes.

### P1-5 — Autosave: username-less and change-password cases

NexxPass saves whatever it captured. 1Password's Aug 2026 release explicitly
warns/blocks autosave with no username, and added multi-screen submission
tracking; NexxPass already scans all `SaveRequest` contexts (ahead of Bitwarden
there) but:

- An empty username produces a record that can never be offered again
  (`fill_records_for_domain` does not require a username, but the record is
  effectively unidentifiable in the list).
- A change-password form (`old`/`new`/`confirm`) is captured as a *new* login
  for the site, creating a duplicate instead of prompting to update.

**Recommendation**

- If `username` is empty at capture, keep the capture in the pending queue and
  ask in-app ("Add a username for <domain>") instead of saving silently; at
  minimum, mark the record `needs_details` and surface it in the vault list.
- Detect the change-password shape (≥ 2 password fields, no identifier field)
  and route to the Update flow: match the existing record for that registrable
  domain, prompt "Update password for <title>?".
- Consider `SaveInfo.FLAG_DELAY_SAVE` + a dedicated activity for genuinely
  multi-screen flows, so the save UI doesn't fire between steps.

### P1-6 — Duplicate detection is title-based

`_findExistingMatch` (`autofill_bridge.dart`) compares username plus
`item.title == recordTitle` or a `title.contains(url)` substring. Editing a
record's title breaks collision detection; two records for the same site under
different titles are never deduplicated. Once records carry explicit URLs
(§4), key the collision on **registrable domain + case-insensitive username**
(and compare app package for native captures).

### P1-7 — No autofill health check

1Password ships an "Autofill health check" that verifies the OS-level service,
browser toggles and unlock state, then deep-links to the broken setting. For a
prototype whose biggest risk is "nothing shows up and the user can't tell why",
this is cheap and high-value: it can read `AutofillManager.hasEnabledAutofillServices()`,
the `fill_enabled` pref, the bridge/engine readiness probe, and the Chrome
setting hint.

### P2-1 — Build an in-memory match index at unlock

Every fill and save currently reopens the DB, decrypts the manifest and
`load_all_decrypted()` (all records), then `fill_record_password` decrypts all
records again to find one uuid. Secrets are only in memory while unlocked, so a
session-scoped index of non-secret matching metadata
(`uuid → registrable domain, uris, packages, title, username, updated_at`) is
safe as long as it is cleared on lock (extend whatever `state::with_session`
uses). Fill matching then becomes a lookup, and password fetches become a
targeted decrypt. This also removes the "decrypt everything on every keystroke"
cost that will hurt large vaults.

### P2-2 — Pending-save queue hygiene

`EncryptedPrefsHelper` is encrypted and synchronized — good. Add expiry
(discard/flag captures older than N days), deduplicate identical captures
(SharedPreferences `Set` keyed by JSON string; a double-save of the same
credential queues twice), and make `drainPendingSaves` resilient to partially
corrupt entries (it currently keeps `null` entries re-queued forever).

### P2-3 — Small code issues

- `_recordsForPackage` (`autofill_bridge.dart`) has two identical return
  branches; the second is dead code — collapse.
- `AutofillSkipList` and `AutofillSavePlan` are well factored; keep them.
- `cleanDomain` splits on `:` before parsing, which mangles IPv6 hosts
  (`[::1]`). Handle bracketed hosts and strip `userinfo@` before matching, and
  add explicit handling for `localhost`/IPs (single-label hosts cannot be
  base-domain matched — Bitwarden recommends host matching for these).

### P3-1 — Roadmap items to note, not build now

- **Passkeys / CredentialProviderService** (Android 14+): both competitors are
  here; without it NexxPass cannot be a system passkey provider. Large effort
  (CBOR/WebAuthn in Rust), plan the record model for it (a record may hold both
  a password and a passkey credential).
- **System credential transfer** (Android, Sept 2026): if Google exposes a
  provider-side import hook, supporting it is a much better migration story than
  manual export.
- **Quick-action tile / accessibility fallback**: Bitwarden uses an
  accessibility service for tiles; note that Android 17 Advanced Protection can
  disable accessibility services, so keep it opt-in and non-essential.

---

## 4. Proposed record model change (the keystone)

Everything above that touches matching quality hinges on one schema change:
records need **explicit, multiple identifiers with match rules**, instead of
`url` + title/notes heuristics.

```text
RecordPlaintext {
  ... existing fields ...
  // replaces the single `url` for matching purposes (migrate url -> uris[0])
  uris: Vec<UriEntry>,          // e.g. [{ value: "https://github.com", rule: BaseDomain },
                                //       { value: "androidapp://com.github.android", rule: Exact }]
  // optional; URIs already cover packages if androidapp:// scheme is used
  packages: Vec<String>,
}

enum UriMatchRule { Exact, Host, BaseDomain, StartsWith, Regex, Never }
```

- Default rule `BaseDomain` with PSL — this is Bitwarden's default and the most
  defensible for Android, where the framework does not give reliable paths.
- `Never` exists so users can suppress a URL without deleting it.
- The editor UI lists URIs with a per-URI rule picker (Bitwarden parity), and
  the 1Password-style "this fill had no matching identifier — link it?" flow
  appends a URI/package.
- Migration: `url` becomes `uris[0]` with rule `BaseDomain`; `Captured from
  <pkg>` notes become `packages` entries; keep reading the old fields for one
  release.

Suggestion ranking then falls out naturally: `Exact` (100) > `Host` (90) >
`BaseDomain` (80) > `StartsWith`/`Regex` (60) > legacy title match (20).

---

## 5. On-device verification plan (closes the "pending" status)

1. **Field suggestion matrix** — Chrome (135+ native + old compat), Firefox,
   Samsung Internet, Edge, and a WebView app; log `webDomain`, hints,
   `FLAG_COMPATIBILITY_MODE_REQUEST`, and which fields got datasets.
2. **Multi-form page** (login + signup + newsletter on one page) — assert only
   the focused form's fields are filled.
3. **Cross-origin iframe login** (a site embedding an auth widget) — assert the
   suggested record matches the iframe's domain, and that a mixed-domain screen
   doesn't offer unrelated records.
4. **Save matrix** — first login (new record), repeat login with new password
   (update prompt), username-less capture (queue + ask), two-step login, and a
   save while locked (pending queue drain after unlock).
5. **Auto-lock interplay** — unlock in the autofill popup, return to the target
   app, submit, confirm the save still works (known issue in status.md §7).
6. **API-level pass** — run the fill path on API 26/27 (covers P0-3) and API 30+
   (inline chips).

---

## 6. Suggested order of work

1. P0-3 (crash guard) and P0-1 (PSL matching + asym subdomains) — small, high risk reduction.
2. P0-2 + P0-5 (focused-form fill, rank/cap) — correctness + security surface.
3. §4 data model (URIs/packages + match rules) with migration — unlocks P1-4/6 and ranking.
4. P1-1/P1-2 (fallback row, ordering) — the visible UX gap.
5. P1-3/P1-7 (Chrome onboarding + health check) — the "why is nothing happening" gap.
6. P1-5 (autosave guards), P2-1/2 (index + queue hygiene), then P3 roadmap.

---

## 7. Sources

- Android Developers — *Chrome on Android to support third-party autofill
  services natively* (Chrome 135, compatibility-mode removal):
  <https://android-developers.googleblog.com/2024/10/chrome-3p-autofill-services.html>
- Android Developers — *Build autofill services* (SaveInfo, authentication,
  compatibility flag): <https://developer.android.com/identity/autofill/autofill-services>
- Android API diff 27→28 (`AssistStructure.ViewNode.getWebScheme` added in API 28):
  <https://developer.android.com/sdk/api_diff/28/changes/android.app.assist.AssistStructure.ViewNode>
- Bitwarden Help — *Forming URIs for Autofill* (match rules, default base domain):
  <https://bitwarden.com/help/uri-match-detection/>
- Bitwarden Help — *Autofill from Android app* (inline/popup modes, Chrome/Brave
  integration, tiles, private-space caveat):
  <https://bitwarden.com/help/auto-fill-android/>
- 1Password Support — *Use 1Password to save logins and sign in on your Android
  device* (Chrome 141+/Brave 1.83+, linking apps, health check):
  <https://support.1password.com/android-autofill/>
- 1Password Blog — *Smarter autofill, phishing prevention, and more*
  (Aug 2026: multi-screen save tracking, username-less save warning):
  <https://1password.com/blog/1password-product-enhancements-smarter-autofill-phishing-prevention>
- Android Developers — *Integrate Credential Manager with your credential
  provider* (passkeys): <https://developer.android.com/identity/sign-in/credential-provider>

---

## 8. Credit cards, and what the accessibility fallback costs

### 8.1 Why cards are a separate record type

A login and a card are not the same record with extra fields. They match
differently (a card is identified by its number, a login by its username), they
are offered on different forms, and — most importantly — a card has no password
and a login has no number, so a combined shape would leave the vault holding
credentials that can never be validated. `RecordType::Card` + `CardData` keeps
the two apart at the storage layer, and `form_kind` keeps them apart at the
matcher, which refuses to offer a card on a login form and a login on a payment
form.

The parser requires a **card-number field** before treating a screen as
payment. That single requirement is what stops the `giftCardCode` heuristic (inherited
from Bitwarden) from turning a gift-card balance field into a payment form, and
it is also why `SaveInfo` requires only the number: a form the parser has already
identified as payment needs no second opinion about which field is the identity.

Card fields are filled with the separators stripped, because a field that
validates digits rejects `4111 1111 1111 1111`. A single expiry field gets the
combined `MMYY`; separate month/year spinners are filled by adapter index rather
than by text, since a spinner's value is a position, not a string.

Secrets follow the same rule as passwords: a card's number, code and holder name
are fetched one record at a time through `fillCard`, only after the user picks
it, and the byte buffers that carry them across the bridge are wiped in a
`finally` immediately after they are decoded.

### 8.2 The accessibility fallback, and why it is off by default

`AutofillService` receives whatever an app publishes as virtual views. An app
that draws its own form — a canvas, a native WebView, a Compose surface that
does not publish — publishes nothing, and the user gets no dropdown at all. This
is not a NexxPass bug; it is the shape of the framework API. Bitwarden solves it
with an `AccessibilityService`.

So does NexxPass now. `AccessibilityAutofillService` reads the node tree,
reuses `LoginFormParser.classify` and `CardFieldClassifier.classify` — the same
functions the autofill path uses, so the two mechanisms cannot disagree about
what a password field is — and offers the existing record picker when it finds a
form. The user always picks; nothing is written otherwise.

The permission is the reason this is opt-in and off by default:

- `canRetrieveWindowContent` lets the service read the text of **any screen on
  the device**. That is a much broader capability than "fill a login", and a
  user who grants it has granted something larger than the feature's name
  suggests. The service description in Settings says so in as many words.
- The picker activity is exported (the framework's `PendingIntent` needs it),
  so an untrusted launch could otherwise list the vault. A per-process random
  nonce, issued by the service and checked by the activity, is what separates a
  genuine pick from a forged one.
- Mitigations that are in place, so the blast radius is not simply "reads
  everything": only `typeWindowStateChanged` and `typeViewFocused` are
  requested, so no text-change or content events reach the service at all; the
  service ignores its own package, so it never observes the vault screens that
  list every record; the tree walk is depth-bounded, because a service that is
  always on must not be able to be made to recurse without limit; and no node
  handle is retained — nodes go stale when the event returns, so the form is
  remembered as a fingerprint and the tree is re-walked at fill time.

What this fallback does **not** do is choose a record on its own, offer anything
on a screen it has not classified as a form, or write a value the user did not
pick. Those are the three things an accessibility-based fill must never do, and
the last of them is enforced by the fact that the only entry point to a write is
a tap in the picker.

## 9. Multi-step login readiness (the Gmail shape: email → Next → password)

A two-step login spends minutes across navigations, in another app, with the
password field on a page that has no username on it at all. Four gaps make that
flow feel unfinished; what follows is what was built for each, and what the
platform will not let a service do.

### 9.1 Step one with nothing focused

Chromium always requests autofill on field focus, so this is invisible in
Chrome/Brave — but native apps (and any client that calls `requestAutofill`
early) do send unfocused requests, and those were answered with an *empty*
response: a lone identifier field qualified only while focused. `LoginFormParser`
now relaxes exactly that case: when nothing is focused, a lone identifier with
login evidence (an email/username-shaped value or hint) qualifies and the
response carries its rows; any focused non-identifier field still wins, and two
or more identifier fields still return nothing (a page with two identifier
fields is a search form or a signup, not a login). Unit-tested
(`LoginFormParserTest`, the focused/unfocused quartet).

### 9.2 Browser suggestion-UI quirks (compat chips)

Two browser-side behaviours shape what the user sees, neither reachable from the
service:

- **The 3-character rule.** Once the user types more than 3 characters into a
  browser field, the framework hides the underfield dropdown (`FillUi`:
  "Not showing fill UI because user entered more than 3 characters" — observed
  on-device). Datasets are already marked `MATCH_ANY_TEXT`, so rows return the
  moment the text still matches; nothing service-side can defeat the hide.
- **Inline chips** exist only when the client requests them (`inlineReq`) and
  the IME can render them — false on the emulator's AOSP keyboard, true on the
  phone's Brave. The response already attaches a spec per record when asked, so
  this needs no change.

`FillRequest.FLAG_DELAY_FILL` was considered and deliberately **not** added:
delaying every request to re-ask after the (slow) engine comes up would slow the
common case, while the cold-process case already answers correctly with the
"Unlock NexxPass" row and a completed auth re-runs the fill.

### 9.3 Cross-step memory — what the API lets a service observe

Android exposes no dataset-commit callback: the framework never tells a service
which dataset the user picked, and Chromium's fill requests in native mode
contain **no values at all** — only form controls, without values, and with no
page text (verified by dumping the live structure: a prefilled identifier
arrives `val=null`; the step-2 email displayed as a `<div>` is simply absent).
So a Gmail-style first visit cannot be remembered at step two through the
structure. What *is* observable is used (`AutofillRanking` +
`AutofillRecencyStore`, one domain→uuid+timestamp entry per domain, 64 pruned):

1. **Structure inference**, where the client provides it: a prefilled
   identifier value or the account a page displays as text (compat browsers,
   native apps) matches a record exactly → promoted first *and* recorded as
   last-used. Unit-tested (`AutofillRankingTest`).
2. **Search picks** — known by construction.
3. **Saves**: the submitted username names the account in use whether the
   capture writes directly, waits out a locked vault and is drained after the
   unlock, or holds for the update/discard answer — all three note the record.

Ranking applies before the `MAX_DROPDOWN_DATASETS` cap, so a promoted record
can never be the one cut. On-device (emulator, Brave, a local two-step test
site): a typed combined-form save notes recency → the next step-one dropdown
ranks that account first → the pick carries across the navigation, so step two
offers it first too → the fill lands the right password, and the save prompt is
correctly suppressed for dataset-applied values. The one thing no service can
do — first-visit Gmail on native Chromium — is not promised anywhere in the UI.

### 9.4 The vault must not lock mid-flow

A login flow outlives any sensible auto-lock, and unlocking *through* the
service must not bounce the user back to a locked vault. `AutofillSession` keeps
a 120-second flow window, refreshed by every fill request and every successful
cascade unlock; `shouldSuppressAutoLock` reports it to the Dart side, which
defers the lock and **retries every 5 seconds instead of dropping the attempt**
— the pre-deferral code silently disabled auto-lock for the rest of the
background episode. Verified with auto-lock set to "Immediately on exit":
backgrounding mid-flow logged `AppLifecycleObserver: Suppressing lock — autofill
session or flow active` on each retry, the step-two request still served
records with no unlock row, and once the window expired the retry loop landed
the lock — the next focus showed "Unlock to fill" again. `isAutofillUnlock`
keeps its older save-drain meaning for `unlock_screen.dart`; `FLAG_DELAY_FILL`
stays out (see 9.2).

## 10. Autofill without the background Flutter engine (plan)

**Goal.** A cold-start fill on Android runs Kotlin → Rust directly, without
starting the background Flutter engine (`AutofillEngineManager.createBackgroundEngine`
running `autofillMain` over `autofill_bridge.dart`), and loses nothing: sync,
auto-lock, the device Secret Key, passkeys and biometrics behave as today.
Every phase ships on its own, passes the CLAUDE.md §7 gate, and keeps the
engine as the fallback until phase 6.

### Phase 0: measure first
Timing and memory around `AutofillEngineManager`: time to the first fill
response and the process's memory, with the engine evicted (cold) and alive
(warm), on the reference phone (Galaxy S24 Ultra). Results go in §10.1. If a
cold fill is already under ~150 ms, phases 4–6 are not worth their risk;
phases 1–3 stand on their own. (Measured: they are; see §10.1.)

### Phase 1: one matcher, shared vectors
`docs/vectors/autofill-match.json` holds the cases: registrable-domain and
subdomain matches, Android packages and `androidapp://` URIs, the HTTPS →
HTTP downgrade rule (`autofillSchemeAllows`), which record types each form
kind accepts (login, card, identity), and Environment, SSH key and
authenticator records never offered. `cargo test` and `flutter test` both run
the file. The Dart-only rules move into `rust/src/vault/autofill_match.rs`;
once both agree on every case, Dart calls Rust and its copy is deleted.

**Done (25 Dec 2026).** `vault/autofill_match.rs` holds `FormKind` (parse,
`accepts`) and `scheme_allows`; `api::autofill::fill_records_for_request`
(domain, package, form kind, scheme) is the service's entry point, and the
bridge's `fillForPackage` passes the request through unchanged. The vectors
run in `tests/autofill_vectors.rs`; the Dart copy of the scheme rule is gone
(the Dart side now has no matching rules to keep in step, so its test pins
the pass-through instead). This fixed a live bug: the bridge mapped every
kind other than `card` / `any` to `login`, so an identity form reached Rust
as a login form and, after Kotlin's own identity filter, offered nothing.

### Phase 2: sync recording in Rust
Today `SyncEngine.enqueueLocalMutation` (Dart) reads the item version,
encrypts the blob with the sync key it holds in memory (passed to
`sync_encrypt_record`) and writes the outbox, so any writer without Dart (the
`nxp` CLI today, native autofill later) never uploads.

- **Keyring in `VAULT_STATE`.** On unlock Rust unseals the sync secrets
  (`sync_secrets_set` already stores them under the DEK): account id, the
  active key and version, and the optional pending key and version of a
  rotation in progress. `sync_secrets_set` / `sync_secrets_clear` refresh it
  at once, so linking an account or a rotation mid-session takes effect
  without a lock. Wiped on lock.
- **Rotation.** New writes encrypt under `pending ?? active`, as
  `sync_rotation.dart` requires today.
- **`sync_enabled` in SQLite.** Rust reads it from SQLite, so a cold start
  with no Dart knows whether to record anything. Dart's setting writes
  through. (Built in `sync_meta`, next to the other sync state, rather than
  `app_meta`.)
- **`record_local_mutation(conn, uuid)` for puts.** In the same transaction
  as the record write: read the version, compute the next one, encrypt,
  write the outbox row, capture the merge base. The skip rules (sync off,
  pull in progress, the suppress counter, conflict copies) move into Rust
  state that Dart sets. `add_record`, `update_record`, the folder and passkey
  writes call it; Dart's enqueue becomes a wrapper, then goes. The sync key no
  longer crosses FFI.
- **Deletes come second (2b).** A delete needs an Ed25519 `delete_proof` from
  the identity key, which Dart holds today. Autofill, passkeys and `nxp`
  never hard-delete, so 2a covers puts; 2b unseals the identity private key
  into `VAULT_STATE` too (off Dart's heap) and moves signed deletes.
  (Corrected when building it: the proof is signed when the row is *pushed*,
  `SyncClient.pushBatch`, not when it is queued. Recording a delete needs no
  key, so 2b moved recording only; the identity key stays with Dart's push.)
- **Exit.** Rust tests: a write with no Dart running reaches the outbox with
  the right version and key version, including mid-rotation. Existing sync
  tests pass. Two devices: an `nxp import` arrives on the phone.

**2a, step 1 done (25 Dec 2026).** `vault/sync_keyring.rs` reads the record
keys from the sealed secrets into the session (`VaultSession::sync_keyring`)
on first use; `sync_secrets_set` / `sync_secrets_clear` drop it, and the lock
drops it with the session. `sync_meta` holds `local_recording` and
`account_id`, which Dart writes through (`SettingsStore.publishLocalSyncConfig`,
on every change and after unlock). `api::sync_local::sync_record_local_put`
records a put for a record or a folder in one transaction, and Dart's
`enqueueLocalMutation` / `enqueueFolderMutation` puts call it, so no sync key
crosses FFI for an edit. If Rust's copy of the setting is off while Dart's is
on (the first unlock after an update), Dart writes it again and retries once.
Tests: `tests/sync_local_tests.rs`, including a second vault importing what
Rust recorded; live, an `nxp import` on the Mac reached the phone. The seed, repair and push-rebase paths keep encrypting in
Dart: they only ever run inside a Dart sync.

**2a, step 2 done (25 Dec 2026).** The vault's own saves record themselves:
`add_record`, `update_record`, `update_record_tags`, `trash_record`,
`restore_record`, `add_folder`, `update_folder`, `set_folder_favorite` and
`register_passkey` are wrappers that save and then call
`sync_local::record_local_write`, which never fails the save (an error is
logged and the reconcile sweep still covers never-synced items). Recording
runs just after the save commits, not inside its transaction, as Dart's did.
The skip rules now live in Rust:
- conflict copies: `sync_local_only` in SQLite, written through by
  `SyncConflictStore.publishLocalOnly` on every change and after unlock;
- writes Dart queues itself: `runWithoutLocalEnqueue` holds recording with a
  token (`sync_local_suppress_begin` / `_end`) that lapses after ten minutes;
- a pull needs no rule: it writes through `sync_commit_pull_page` and
  `sync_materialize_conflict_copy`, which never record. A user's edit made
  during a pull is now recorded; Dart used to drop it.
Dart's VaultService no longer queues puts after these saves; it reloads the
outbox and schedules a push (`SyncEngine.localWriteRecorded`). Explicit puts
(conflict resolution, repair) still go through `enqueueLocalMutation`, which
calls `sync_record_local_put`. New passkeys are now uploaded when they are
made; before, only the next session's reconcile sweep found a new passkey
record, and a passkey added to an existing (already synced) login was not
queued until that login's next edit. Signing in with a passkey (sign counter)
still records nothing, as before.

**2b done (25 Dec 2026).** `delete_record` (and the purges built on it:
`purge_record`, `purge_expired_trash`, including the one run at unlock) and
`delete_folder` record a delete through `sync_local::record_local_delete`: an
outbox row with no blob and the item's last server version as its base, and
the item's version moved on by one, in one transaction. Same skip rules as
puts. `enqueueLocalMutation` / `enqueueFolderMutation` deletes call
`sync_record_local_delete`; Dart re-reads the moved version
(`SyncVersionStore.refreshFromVault`). A pull applies a verified tombstone
under a hold (`runWithoutLocalEnqueue`) so it is not recorded back. The
unlock-time purge of expired trash now reaches the server; before, only a
purge started from the Trash screen did. `SyncEngine.recordMutation` is gone.

Every local write of a record or folder is now recorded by Rust; Dart keeps
only the push, the pull and the explicit repair and conflict-resolution
calls. That is phase 2's exit, so phase 4 can save from native code.

### Phase 3: one lock owner in Rust
`VAULT_STATE` holds the auto-lock deadline (monotonic), the lock mode
(timeout, on device lock, never) and `lock_epoch`, a counter raised on every
lock. `lifecycle_observer.dart` sets the policy and reports backgrounding;
Rust decides expiry. Kotlin checks the deadline before any fill, and its
screen-off / device-lock receivers call the native lock. A notifier locks
open Flutter screens when Rust or Kotlin locks. Argon2id stays outside the
state lock so an autofill unlock never stalls the UI.
**Exit.** Tests per lock mode, a Kotlin lock while Flutter is open, stale
results rejected by epoch; the phone's auto-lock unchanged.

**Done (26 Dec 2026).** `rust/src/vault/lock_policy.rs` holds `LockState`
(mode, deadline, background flag, grace window) next to the session under the
one `VAULT_STATE` mutex in `state.rs`, on a sleep-inclusive clock
(`CLOCK_BOOTTIME` on Android, `CLOCK_MONOTONIC_RAW` on Darwin). Every access
checks the deadline first and drops an expired session, raising
`LOCK_EPOCH`, so no caller (UI, autofill, passkeys, menu bar, extension, SSH
agent, `nxp`) can read past it even when Dart timers slept. The observer and
the autofill bridge push the policy (`vault_set_lock_policy`) and report
activity, background, foreground and device lock; Kotlin reaches Rust through
the live engine (`AutofillEngineManager.notifyDeviceLocked`,
`notifyGraceExtend`) rather than checking the deadline itself, which is the
same check. A fill or passkey step extends a grace window of at most 30 s, so
an *Immediately* lock never ends a pick mid-flight. `PasskeyCeremonySlot`
binds the relay's unlock to the epoch: any lock in between, or an epoch that
cannot be read, asks again. `ExternalLock.onLocked` sends open screens to
`/unlock`. Argon2id re-verification runs outside the state lock. Tests:
`lock_policy_tests.rs` (every mode, sleep expiry, grace, Argon2id not
blocking), `PasskeyCeremonySlotTest`, `lifecycle_observer_test.dart`. Still
to check on a phone: auto-lock behaves as before.

### Phase 4: plain JNI for the hot paths
Plain JNI in `rust/src/jni_api/`, built into the same `libnexxpass_core.so`
(no UniFFI or JNA: ~16 calls, and the point is start-up time). Every function
is a thin wrapper over the same `rust/src/api/*` the app uses, so caches,
sync recording, throttling and manifest checks cannot diverge. Secrets cross
as `ByteArray` and are zeroed on both sides; never a Java `String`.

| Call | Used by |
|---|---|
| `register_db_path(path)` | lazily, once; path from SharedPreferences, fallback `app_flutter/nexxpass.db` |
| `is_unlocked`, `lock`, `lock_epoch` | every entry point |
| `unlock_password(pw, device_key?)`, `unlock_biometric(secret)` | `VaultUnlockCascade` (Kotlin reads `DeviceKeyChannel` itself) |
| `get_biometric_auth_info()` | `VaultUnlockCascade` (Keystore alias, IV, wrapped secret) |
| `verify_master_password(pw, device_key?)` | re-prompts |
| `fill_for_package` / `fill_for_domain` | the fill response |
| `fill_password`, `fill_card`, `fill_identity` | `AutofillPickActivity` |
| `list_records()` | `AutofillSearchActivity` ("Search NexxPass") |
| `picked_record(uuid, app_uri_to_pin)` | usage bump and `android://<cert>@<pkg>` pinning |
| `save_credential(...)` | autosave, with the de-duplication rules moved to Rust |
| `generate_password(opts)` | the save dialog |

`useNativeAutofillBridge` (default on) chooses the path; anything not native
still goes to the engine.
**Exit.** JVM tests for the routing; on the phone, password / card /
identity fill, search, pick, save, Secret Key and biometric unlock from a
cold start with no Flutter engine (`dumpsys meminfo`), beating phase 0's
numbers.

### Phase 5: passkeys native
Preflight (create / assertion), attach-to-existing-login, complete create /
assertion and discovery move into Rust behind the same JNI layer. Fixed
AAGUID and PRF UV enforcement unchanged. `PasskeyCeremonySlot.Ceremony`
stores the `lock_epoch` it started under, and `consume()` requires the
current epoch to match, so a ceremony from before a lock cannot complete
even if a lock callback is missed. CXF export stays on the main engine.
**Exit.** Register and sign in with a passkey in Brave from a cold start
with no Flutter engine.

### Phase 6: remove the engine
After one release with no regressions: delete `createBackgroundEngine`,
`autofillMain`, what is left of `autofill_bridge.dart` and the flag. Update
`docs/architecture.md`, `docs/threat-model.md` (the JNI boundary) and
CLAUDE.md (§2 map, §5 Android invariants).

### Risks
| Risk | Guard |
|---|---|
| Autofill saves stop syncing | Phase 2 first; every later phase tested with a second device |
| Matchers diverge | Phase 1 vectors run in both suites |
| Lock state splits | One owner in Rust; `lock_epoch` on results and ceremonies |
| Rotation writes under the old key | Keyring holds pending + active; refresh on secrets set / clear |
| Secrets linger on the JVM heap | `ByteArray` only, zeroed; checklist item per JNI call |
| Device-specific regression | `useNativeAutofillBridge` falls back for one release |

### 10.1 Measurements (phase 0, 25 Dec 2026)

Galaxy S24 Ultra, Android 16, **profile** build (AOT Dart, as release), Brave
on `github.com/login`, tapping the username field. `engine:` and `fill:` are
the `NexxPassAutofill` log lines (`AutofillEngineManager.logEnginePath`,
`FillReply.send`); memory is `dumpsys meminfo` / `Debug.getPss()`.

| Case | Engine ready | Whole fill | PSS |
|---|---|---|---|
| App's own engine alive (app open) | 1 ms | 31 ms | ~181 MB (app with UI) |
| Background engine warm | 1 ms | 19–24 ms | — |
| Background engine evicted, vault unlocked: new engine | 29 ms | 64 ms | ~156 MB |
| Process stopped: new process, vault locked → unlock row | 112 ms | 154 ms | ~115 MB, ~99 MB settled |

`am send-trim-memory` is refused while the autofill service is bound (the
process counts as foreground), so the "evicted" row is the engine being
started in a live process, which is what eviction leads to.

**Reading.** The 250–600 ms figure does not hold for a release-mode engine:
an evicted engine costs ~30 ms and a brand-new process ~110 ms, and the
latter always ends in the unlock row, because a new process cannot hold an
unlocked vault. Debug builds (JIT) are far slower, which is where the
"1.3 s+" in the service's comments comes from. Every case is at or under
the ~150 ms bar, so **phases 4–6 are not justified by speed.** What is left
is memory: a process holding the engine sits around 100–160 MB, and
dropping the engine would save tens of MB on a fill-only process, so
phases 4–6 are a memory trade, to decide on their own. Phases 1–3 stand on
their own merits (one matcher; sync recording that works without Dart, which
fixes `nxp import` and the menu bar; one lock owner) and go ahead.

## 11. Blocked sites and plain-http pages (26 Dec 2026)

The blocklist (`SettingsStore.captureBlacklist`, Settings › Security ›
Blocked sites and apps) holds sites and app packages; an entry covers its
subdomains, and entries are cleaned to a bare host (scheme, path, port,
`*.`, trailing dot and `www.` removed). It is checked on every path:

| Path | Fill | Save |
|---|---|---|
| Android autofill | `fillForPackage` answers `blocked` and no records; the service sends no response | no SaveInfo |
| Browser extension | `searchCredentials` empty, `fillCredential` → `SITE_BLOCKED` | `CAPTURE_BLOCKED` |
| macOS AutoFill | the app marks the identity `autofill: false`; it stays in the menu bar only | — |

`fillForPackage` also answers `insecure` (plain http off this device) and
`saveAllowed` (`isUrlAllowedForCapture`). Android attaches SaveInfo only
when the save would be kept, so an http page with http captures off gets no
prompt it would then refuse. When it does prompt on an http page, the system
save sheet carries a warning line with an icon (`CustomDescription`, a text
description before Android 8.1), and so does the update dialog
(`SaveConfirmActivity`). On Android 11+ the sheet's **Never** button
(`SaveNeverReceiver`, unexported, immutable PendingIntent) adds the site, or
the app when there is no site, through the bridge's `blockCaptureSite`.

The https → http rule (`scheme_allows`) now looks at every address of a
record that matches the page, not only its main URL: a login saved as
`http://intranet.example` with an `https://intranet.example` URI is not
offered on the http page (vector "a login with any https address …").

The Android service keeps its own copy of the list
(`AutofillPrefs.PREF_BLOCKED_SITES`) and checks it before it asks the app
anything, so a blocked site gets nothing even while the vault is locked: no
"Unlock NexxPass" row and no save prompt (fill outcome `blocked-site`). The
app writes the copy at start and on every change (`setBlockedSites` on the
`autofill_host` channel); the save sheet's **Never** adds its entry itself,
since the app's screen may not be running. The check uses the site the
matcher sees: the verified domain (`OriginTrust`), else the app's package,
never a browser's own package. The app's own check still runs once unlocked,
so a stale copy can only fail closed.

The list is also where apps are blocked: Android's former **Excluded apps**
list is gone. An entry that is a package ID
(`AutofillSitePolicy.blockedPackages`) keeps NexxPass out of that whole app
before anything else is read (`AutofillSkipList.shouldSkip`), so a blocked
browser gets nothing on any page, as an excluded app did; domain entries are
matched per page. On Android the list (`blocklist_dialog.dart`, opened from
Security and from Autofill) can pick installed apps. At start the app moves
any old excluded apps onto it (`moveExcludedAppsToBlocklist`) and empties the
old list only once every entry is on the blocklist; until then the service
honours both (`AutofillPrefs.blockedPackages`).

Still device-only: the HTTP-capture switch. Not
synced yet: the blocklist itself (planned as encrypted vault items with real
deletes, so a site unblocked on one device stays unblocked).

