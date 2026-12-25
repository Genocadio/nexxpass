# Android Performance & Stability Plan

**Status:** Implemented (`P0-1`..`P0-6`, `P1-1`..`P1-3`, `P1-5`..`P1-7`). Ready for device-matrix benchmark validation (§6).
**Scope:** Cold start, unlock, vault navigation/listing, autofill responsiveness, and
device stability on **low-end Android hardware**.
**Related:** [`security.md`](security.md), [`status.md`](status.md),
[`security-review-2026-10.md`](security-review-2026-10.md) §§ "Stability and efficiency",
"Android platform review".

---

## 1. Non-negotiable constraints

Every optimisation below is subject to all four rules. If a change violates any of
them, it is rejected regardless of the speed gain.

### 1.1 No security compromise

- **KDF parameters stay Argon2id, 64 MiB, t=3, p=4** (`rust/src/vault/header.rs:77-79`).
  They are AAD-bound to the vault header (`rust/src/vault/crypto.rs:26-41`), so even
  changing them requires a verified DEK re-wrap migration. "Make it faster" is not a
  reason to weaken offline guessing resistance.
- Do **not** remove or skip `verify_vault_integrity()` (`rust/src/api/internal.rs`, called from `vault.rs` unlock),
  manifest verification (`rust/src/vault/manifest.rs:278-329`), AEAD AAD binding,
  unlock throttling (`rust/src/vault/throttle.rs`), or DEK zeroization
  (`rust/src/vault/state.rs:63-67,156-161`). Optimise *how* they run, not *whether*.
- Do **not** introduce new long-lived plaintext secrets in Dart or the JVM. The
  existing accepted crossings (biometric secret `S`, sync signing keys in Dart) stay
  documented and are not expanded.
- Do **not** set `panic = "abort"` in the Rust release profile — flutter_rust_bridge
  relies on `catch_unwind` to convert panics into typed Dart exceptions.
- Tightening R8 rules must preserve JNI symbols, `RustLib*`, FRB entrypoints, and all
  manifest entrypoints (`android/app/proguard-rules.pro:5-30`).
- Clipboard auto-clear (minimum 10 s), `FLAG_SECURE`, backup exclusions, passkey UV and
  origin checks are unchanged.

### 1.2 No user-experience compromise

- No feature removal, no new confirmation steps, no changed results. Search results,
  record ordering, autofill matching and passkey behaviour must be byte-for-byte
  equivalent after the change.
- Debounce is bounded: search debounce **≤ 150 ms** — it may not feel sluggish.
- Visual changes are fallbacks, not deletions: if a `BackdropFilter` is replaced on
  low-end devices, use an opaque or lower-sigma equivalent that preserves the design;
  verify on screen before and after.
- Autofill bridge timeouts stay at the current 1.2 s probe / 2.5 s query / 20 s unlock
  caps. Deferring any work may not push a first fill past those caps.
- Fallback password unlock keeps its current semantics even though it costs a second KDF.

### 1.3 Less jank in navigation

- 60 fps = **16.7 ms/frame**; 120 fps = 8.3 ms. Target: no list build or record-open
  path exceeds one frame budget on the reference low-end device.
- Prefer selective `ref.watch`, `const` constructors, `RepaintBoundary` around expensive
  subtrees, and `ListView.builder` over large eager lists. `setState` on the home
  screen must not rebuild unrelated tabs or the whole 7,231-line widget tree.
- Track jank with `SchedulerBinding.addTimingsCallback` behind a build flag; report
  frames over 16.7 ms, never content.

### 1.4 The app must not be buggy on devices

- Add a SQLite `busy_timeout` and verify concurrent sync + UI writes on real hardware.
- Fix engine lifecycle churn: the autofill engine must not be released at
  `TRIM_MEMORY_RUNNING_LOW` while the app is still foregrounded.
- Gate on: crash-free sessions ≥ 99.5 %, ANR rate < 0.2 %, no "database is locked"
  errors, no cold autofill timeout, across the device matrix in §5.

---

## 2. Baseline — what is measured vs claimed

| Metric | Current evidence | Status |
|---|---|---|
| Cold autofill start | ~1.3 s (emulator, API 37) — `docs/status.md:638-657` | Emulator only |
| Warm autofill query | 3–20 ms; cold 100–300 ms — same | Emulator only |
| Autofill search picker | 343 ms to first frame — same | Emulator only |
| Unlock / KDF latency | Not measured on any device | **Gap** |
| 500-record scroll jank | Not measured | **Gap** |
| Large-vault sync throughput | Not measured | **Gap** |
| ANR / crash rate | Not measured | **Gap** |

Timing code already exists (`lib/services/vault_service.dart:864-872`,
`lib/features/vault/screens/vault_home_screen.dart:310-339,410-420,441-447`) but
`lib/main.dart:29-31` nulls out `debugPrint` in release, so none of it is observable in
production. **Item P0-1 is therefore a prerequisite for everything else.**

---

## 3. Real catches — verified findings

### 3.1 Cold start

- `lib/app/bootstrap.dart:56-60` awaits `SettingsStore.init()` then `RustLib.init()`
  **sequentially** before setting `_ready` at `:91-95`. The first frame is a spinner.
- `bootstrap.dart:74-85` performs a `vaultExists()` probe with a 2 s timeout; `app.dart:72`
  awaits `vaultExists()` again (which hits the in-memory `_vaultExistsFuture` cache in
  `VaultService`, so it does not touch disk twice, though `registerDbPath()` at `app.dart:71`
  still runs unawaited during initial route mount).
- `app.dart:65` → `android/.../transfer/CredentialTransferBridge.kt` (`registerCredentialExport`):
  `BitmapFactory.decodeResource` and `RegisterExportRequest.create(...)` (which bundles a
  WASM matcher from library assets) run synchronously on the **main thread** during startup
  before `ProviderEventsManager.create(...).registerExportAsync(...)` hands off to
  `cryptoExecutor`.
- Kotlin crypto work is already offloaded via `cryptoExecutor` (`PlatformSecurityHelper.kt`);
  the credential-export prep is the outlier.

### 3.2 Unlock

The KDF itself is **not** on the UI isolate: FRB dispatches to a Rust thread pool
(`rust/src/frb_generated.rs:3806-3833`), with `unlock_vault` at `:3828`. Also, `argon2`
(`v0.5.3` in `Cargo.lock`) has no `parallel`/rayon feature, so `p=4` lanes execute
single-threaded without spawning competing worker threads on 2 GB devices. Good. But
`rust/src/api/vault.rs` (unlock) then does:

1. `verify_vault_integrity()` at `:1704` (impl `:6829-6855`) — loads all
   records/folders/attachments into memory, hashes every ciphertext with BLAKE3 against the
   manifest, and then **AEAD-decrypts every folder and full attachment BLOB** (`:6850-6855`).
   On a vault with large or numerous attachments, loading and decrypting every attachment
   blob at unlock causes unnecessary I/O and RAM spikes even though attachment integrity is
   already covered by the manifest's BLAKE3 hash check and AEAD is verified when an
   attachment is opened.
2. `rust/src/vault/manifest.rs:316-321` — `db_attachments.iter().find(...)` inside a
   loop: **O(records × attachments)**. Records and folders already use `HashMap`
   lookups at `:286-287,350-351`; attachments are the omission.
3. `warm_caches_after_unlock()` (`record_cache.rs`) → `load_all_decrypted()`
   (`:6869-6884`, `:2095-2110`) runs a **second** `SELECT rid, envelope FROM records` query
   (`load_all_envelopes`) and decrypts **every record**, despite `verify_vault_integrity()`
   having just loaded `envelopes` at `:6842` and despite the comment at `:6845-6848`
   implying full decryption is avoided. Note also that simply deleting
   `warm_caches_after_unlock()` without passing the loaded envelopes or coordinating with the
   first screen does not save work on app unlock, because `/vault` immediately calls
   `list_records()`, `listTrashedRecords()`, `passwordHealth()`, and `expiringRecords()`,
   which would hit a cold cache and trigger `load_all_decrypted()` anyway.
4. `vault_service.dart:463-465` awaits `SettingsStore.loadSecureKeys()` and
   `SyncCrypto.instance.init()` (Dart Ed25519/X25519) before unlock returns.
5. `vault_service.dart:451-456` — fallback password triggers a second full KDF + integrity pass.
6. `unlock_screen.dart:42-49` already guards against two concurrent KDFs from the
   keyboard's "done" key — keep that guard.

### 3.3 Vault navigation / list

- `vault_home_screen.dart:424-435` (`_publishRecords`) and `:1087-1096`
  (`ref.listen(recordsProvider, ...)`) both call `_loadFolders()`, which at `:501-528`
  makes another Rust `listFolders()` call, runs `records.every(...)`, calls `setState`
  with the full folder list, and fires `_migrateRootRecords()` (`:528`). Note: gating
  `_loadFolders()` must preserve initial load, explicit folder CRUD, remote sync updates,
  and root-record migration so root records and deleted folders are still handled.
- `:2060-2067` writes `searchQueryProvider` on every keystroke with no debounce.
- O(n) filtering/sorting inside build: `:2431-2434`, `:3043`, `:3222`, `:3339`,
  `:3868`, plus many `where(...)` calls elsewhere.
- Roughly **30 `BackdropFilter` blurs** in this one file (sigma 12–30, e.g. `:2111`,
  `:2112`, `:2443`, `:3266`, `:5341`) plus more in `app_dock.dart`, `record_detail_screen.dart`
  and settings widgets. This is the main GPU/compositor cost on cheap SoCs.
- `ListView.builder` is used at `:2536-2550` and `:3369` — good; several raw
  `ListView(...)` sites (`:695`, `:2148`, `:2979`, `:3046`, `:3059`, `:3082`) need checking
  before assuming they are short.

### 3.4 SQLite and device stability

- `rust/src/database/schema.rs` (`open_db`): schema init cached per path behind a `Mutex`
  (`INITIALIZED_DATABASES`), with an early return at `:177-179` on subsequent opens;
  `journal_mode=WAL` only on first open. **No `busy_timeout` found.** Because SQLite's
  `busy_timeout` is per-connection (unlike `journal_mode=WAL`), it must be applied on
  **every** connection open before the `:177` early return (and in `open_db_v2` at `:194`).
- Every Rust API call opens a **new connection** (every `database::open` in `rust/src/api/`); no pooling.
- `database/vault_rows.rs` (`load_all_envelopes`) — `SELECT rid, envelope FROM records`, no LIMIT/pagination.
- `records.rs` — `list_records()` decrypts all records, warms caches, then
  **clones the entire cached `Vec<RecordListItem>`** on every call (`:2116-2119,2128-2131`).
- v2 schema is `(rid, envelope)` only (`database/schema.rs`, `create_v2_schema`) — no indexes for
  content filtering; all search/sort happens after decryption.

### 3.5 Autofill & sync

- Up to **5 sequential blocking bridge round-trips per fill**: `isUnlocked`
  (`NexxPassAutofillService.handleFill`), then `fillForPackage` in the
  `build*FillResponseForStructure` functions (`AutofillDatasetBuilder.kt`,
  `AutofillCardDatasetBuilder.kt`, `AutofillIdentityDatasetBuilder.kt`), and then
  inside the dataset loop a separate synchronous `fetchPassword` / `fetchCard` /
  `fetchIdentity` call for each matched record (up to `MAX_DROPDOWN_DATASETS = 3`), or
  `generatePassword` when no records match. Each call blocks the worker thread on a
  `CountDownLatch` while hopping across the main looper
  (`AutofillEngineManager.queryBridgeSync`).
- One shared background engine cached and released on trim/15 min idle
  (`AutofillEngineManager`).
- `onTrimMemory` in `NexxPassAutofillService.kt` triggers at
  `level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW`, which releases the background
  engine **while the app is still running** — a source of cold-start churn on low-RAM devices.
- Accessibility path is already capped at 512 nodes on a background worker (A6 fix).
- Recovery KDF already runs in `Isolate.run` (`account_recovery_service.dart:285,439`) — good.

### 3.6 Build

- R8 minify + resource shrink enabled (`android/app/build.gradle.kts:84-85`), but
  `proguard-rules.pro:41-64` retains all of `io.flutter.**`, `androidx.security.**`,
  `androidx.biometric.**`, `androidx.credentials.**`, `androidx.autofill.**`.
- No ABI splits (universal APK), no `[profile.release]` in `rust/Cargo.toml`, no
  `org.gradle.parallel`/`caching` in `android/gradle.properties` (build-time only).

---

## 4. Traps to avoid

| Trap | Why |
|---|---|
| Lowering Argon2id memory/iterations "for speed" | Weakens offline resistance and requires an AAD-bound DEK re-wrap migration. Not a performance task. |
| `panic = "abort"` in Cargo release profile | Breaks FRB's `catch_unwind`; panics would cross the FFI boundary unmanaged. |
| Deleting integrity/manifest checks to speed unlock | Silently removes tamper detection. Optimise lookup structures instead. |
| Caching decrypted records in Dart to avoid bridge calls | Expands the plaintext surface outside Rust's `Zeroizing` memory. |
| Removing all `BackdropFilter` calls | Visual regression; use a conditional low-end fallback and verify on screen. |
| Long search debounce (>150 ms) | Feels broken to users; defeats the point of the optimisation. |
| Blanket `-keep class io.flutter.**` removal without a release-device smoke test | Can strip JNI/FRB entrypoints and break autofill or passkeys at runtime. |
| Treating emulator timings as device evidence | Emulator storage/CPU/GPU differ qualitatively from low-end hardware. |

---

## 5. Ranked work plan

### P0 — low risk, high impact, do first

| # | Change | Evidence | Acceptance criteria |
|---|---|---|---|
| P0-1 | Release-safe instrumentation: gate existing Stopwatches, add cold-start/unlock/fill/jank timers | `main.dart:29-31` | Timers visible in debug/flag build; no secret or content logged |
| P0-2 | `Future.wait([SettingsStore.init(), RustLib.init()])` | `bootstrap.dart:56-60` | First frame unchanged or earlier; tests for init ordering pass |
| P0-3 | `HashMap` for attachment lookup in manifest verification | `manifest.rs:316-321` | All tamper tests pass; unlock time improves on 200+ attachment vault |
| P0-4 | Debounce search ≤150 ms | `vault_home_screen.dart:2060-2067` | Identical results; no perceptible lag |
| P0-5 | Gate `_loadFolders()` to initial load, folder mutations, and remote sync deltas (preserving `_migrateRootRecords()`) | `vault_home_screen.dart:424-435,501-528,1087-1095` | Folder chips and root-record migration stay correct across create/rename/move/delete/sync |
| P0-6 | Set per-connection SQLite `busy_timeout` before early return in `open_db` and in `open_db_v2`; test concurrent sync + UI writes | `database/schema.rs` (`open_db`, `open_db_v2`) | Applied to every connection; no "database is locked" under concurrent load on device |

### P1 — medium effort

| # | Change | Evidence | Risk / gate |
|---|---|---|---|
| P1-1 | Reduce or conditionally replace large blurs on low-end | `vault_home_screen.dart:2111,3266,5341` + ~30 sites | Visual A/B before merge |
| P1-2 | Move credential-export icon decode & `RegisterExportRequest.create` off main thread | `transfer/CredentialTransferBridge.kt` | Framework APIs may need Looper; test API 26/28/30/34 |
| P1-3 | Reuse envelopes loaded in `verify_vault_integrity()` for cache warming; avoid eager AEAD decryption of all attachment blobs at unlock (keep manifest BLAKE3 verification, verify attachment AEAD on open) | `core.rs:1704,1730,2095-2110,6842-6855` | All tamper tests pass; first autofill and `/vault` load stay under budget without double SQLite read |
| P1-4 | Paginated/limited list API; stop cloning full cached list | `records.rs` (`list_records`), `database/vault_rows.rs` (`load_all_envelopes`) | UI pagination design needed |
| P1-5 | Tighten R8 keeps; add `strip="symbols"`, `lto="thin"`, `codegen-units=1` to release profile | `proguard-rules.pro:41-64`, `Cargo.toml` | Full release-device smoke test of autofill, passkeys, biometrics |
| P1-6 | Release autofill engine only at `TRIM_MEMORY_MODERATE/COMPLETE` | `NexxPassAutofillService.onTrimMemory` | No memory regression on 2 GB devices |
| P1-7 | Batch autofill secret retrieval (or include top-3 dataset values in `fillForPackage`) to cut 5 sequential bridge hops down to ≤2 | `AutofillDatasetBuilder.kt`, `AutofillCardDatasetBuilder.kt`, `AutofillIdentityDatasetBuilder.kt` (fill responses and datasets) | Secrets only returned when unlocked and limited to capped top datasets; match & fill behaviour identical |

### P2 — larger decisions

- Split the 7,231-line home screen into smaller selective-watch widgets so a tab change
  does not rebuild unrelated trees.
- Evaluate KDF parallelism **only** as an explicit, documented, migration-backed user choice.
- Add a device-based benchmark suite (cold start, unlock, 500-record scroll, fill
  latency) as a CI gate on a low-end reference device.

---

## 6. Verification plan

1. **Reference device matrix:** 2 GB RAM / Android 8 or 10 (budget SoC), Android 12,
   Android 14+ for passkeys; plus the existing emulator for regression parity.
2. **Measure before and after** each P0/P1 item with the P0-1 instrumentation. Proposed
   budgets to validate (not current measurements): cold start to usable vault < 3 s,
   unlock < 2 s, first autofill < 2.5 s, list frame overrun rate < 1 %.
3. **Stability gates:** crash-free sessions ≥ 99.5 %, ANR < 0.2 %, zero locked-database
   errors, zero cold autofill timeouts, 200 process-death/resume cycles through
   sync and unlock.
4. **Security regression gates:** full `cargo test`, `flutter test`, Android unit tests,
   plus device smoke of tamper detection, wrong-password throttle, biometric re-enrolment
   invalidation, clipboard clearing, passkey UV and origin validation. No security test
   may be skipped or weakened to land a performance change.
5. **UX regression gates:** screenshot/diff on low-end for the blur fallbacks; search
   result equality test; autofill match equality test.

---

## 7. Open questions (not verified in this pass)

- The full effect of commit `3b9c68b` ("Android performance & autofill search") on
  `AutofillSearchActivity` warm vs cold startup was not benchmarked on device here.
- Sync polling intervals, isolate usage, JSON/AES-GCM work location, and attachment
  base64 encoding were not inspected.
- Favicon/image cache behaviour, remaining `ListView(...)` sites, `ChangeNotifier`/
  `StreamSubscription`/timer leaks, and benchmark/CI infrastructure are unchecked.

**Definition of done for this plan:** every item above is either implemented with its
acceptance criteria passing on the device matrix, or explicitly deferred with a reason
recorded here. No item lands by lowering a security control or degrading a user-visible behaviour.
