# CLAUDE.md — NexxPass Engineering & Refactoring Guide

This file governs all code changes, refactoring, dead-code removal, and documentation updates in **NexxPass** (`/Users/pro/work/password/nexxpass`) and its integration with **NexxPassSync** (`../NexxPassSync`).

---

## 1. Non-Negotiable Principles

1. **Zero Feature Loss**: Refactoring must be strictly behavior-preserving. Never drop, simplify away, or silently degrade existing features, platform workarounds (e.g., Chromium compat-mode inline-chip handling, macOS `LOCAL_PEERTOKEN` checks, FIDO CXP/CXF transfer, WebAuthn PRF), or edge-case guards.
2. **Fail Closed on Security**: Never introduce silent fallbacks that weaken security (e.g., stripping Keychain `SecAccessControl`, trusting unverified `webDomain`, skipping BLAKE3 manifest checks, or downgrading cryptographic verification).
3. **Small, Cohesive Modules**: Prefer clear, single-responsibility files over monoliths. Keep business logic pure and unit-testable, separate from platform/UI shells.
4. **No Dead Code, No Clutter**: Remove unused code, obsolete plumbing, duplicate helpers, and stale status docs as part of the change—never leave commented-out code blocks or shadow implementations behind.
5. **Docs Stay in Sync**: Whenever architecture, build steps, security boundaries, or platform capabilities change, update the canonical docs in the same commit/PR.

---

## 2. Repository Map & Ownership Boundaries

| Path | Language / Role | Ownership Rules |
|---|---|---|
| `rust/src/` | Rust (`nexxpass_core`) | Single source of truth for vault crypto (Argon2id, XChaCha20-Poly1305), SQLite v2 envelopes, BLAKE3 tamper-evident manifest, FIDO2/WebAuthn + PRF, 3-way sync merge, importers, CXF. DEK stays inside `VAULT_STATE` and never crosses FFI. |
| `lib/` | Flutter / Dart | UI, state (`flutter_riverpod`), routing (`go_router`), sync orchestration (`lib/services/sync/`), browser extension bridge. Never hand-edit `lib/core/rust/frb_generated*` or `*.freezed.dart`. |
| `macos/` | Swift + build scripts | Native windowing, Menu Bar Quick-Access (`⇧⌘K`), Touch ID biometrics, `nexxpass_native_host`, `NexxPassCredentialProvider.appex`, `FillPeer.swift` (compiled into both app and `.appex`). |
| `android/` | Kotlin + XML | `AutofillService`, `AccessibilityAutofillService`, `CredentialProviderService` (Android 14+ passkeys), `KeystorePrefs`/`SealedValues`, StrongBox biometrics, `BackgroundSync` (`WorkManager`), CXP/CXF export. |
| `browser_extension/` | JS (MV3 + JSDoc TS check) | Chromium & Firefox extension: autofill, form capture, page-world WebAuthn passkey hook, X25519+AES-GCM native messaging IPC. |
| `docs/` | Markdown specs | Evergreen technical specifications, threat model, architecture, and platform guides. |
| `../NexxPassSync/` | Rust (`axum` + `sqlx`) | Zero-knowledge sync server (`NPSSv1`), PostgreSQL migrations, Caddy/Docker deploy. Keep protocol changes strictly synchronized with `lib/services/sync/`. |

---

## 3. Clean Code & File Structure Standards

### Target File Sizes & Modularity
- **Target size**: ~150–500 LOC per source file. Treat **> 800 LOC** as a refactor trigger when adding features.
- **No god-objects**: Platform entrypoints (`MainFlutterWindow.swift`, `MainActivity.kt`, `NexxPassAutofillService.kt`, `vault_home_screen.dart`) should act as thin coordinators wiring focused modules—not hold parsing, crypto, UI dialogs, and IPC inline.
- **Co-locate by feature/domain**: Group related files under domain folders (`autofill/`, `passkey/`, `security/`, `sync/`, `importers/`), keeping pure logic free of OS/UI dependencies so it runs in fast JVM / Dart / Rust unit tests (e.g., `SealedValues.kt` separated from `KeystorePrefs.kt`).
- **One source of truth across processes/targets**: Shared verification logic (like `macos/Runner/FillPeer.swift`) must be compiled into both sides rather than copy-pasted.

### Approved Decomposition Map for Existing Monoliths
When refactoring any oversized file below, split along these boundaries **without changing public APIs, FRB signatures, method-channel names, or user-visible behavior**:

| Monolith (Current LOC) | Target Decomposition |
|---|---|
| `rust/src/api/core.rs` | **Done**: one module per domain under `rust/src/api/` (`types`, `vault`, `records`, `record_cache`, `folders`, `attachments`, `trash`, `organization`, `biometric`, `passwords`, `autofill`, `match_ranks`, `fido2`, `usage`, `sync`, `sync_attachments`, `sync_merge`, `sync_pull`, `import`, `import_merge`, `import_apply`, `export`, plus internal `convert` and `internal`; tests in `tests.rs`). FRB generates one Dart file per module; Dart imports them all through `lib/core/rust_api.dart`. |
| `lib/features/vault/screens/vault_home_screen.dart` | **Done**: screen and state (~530 LOC: fields, lifecycle, menu commands, `build`) with `part` files in `lib/features/vault/widgets/home/`: data (`home_data`, `home_monitor_data`), desktop (`home_desktop_layout`, `home_desktop_sidebar`, `home_desktop_panes`), `home_dashboard`, `home_list_page`, `home_notices`, folders (`home_folders`, `home_folder_menu`), password health (`home_monitor_tab`, `home_monitor_macos` + `home_monitor_macos_entries`, `home_monitor_details`, `home_monitor_widgets`), `home_settings`, `home_add_and_saves`, `home_add_panel`, `home_compact_generator`, `home_record_cards`. Listener callbacks stay on the state class (extension tear-offs are not stable for `removeListener`). |
| `lib/features/vault/screens/record_edit_screen.dart` | **Done**: screen and state (~730 LOC: fields, controllers, lifecycle, `build`) with `part` files in `lib/features/vault/widgets/edit/`: `edit_load_save.dart`, `edit_payloads.dart`, `edit_identity_fields.dart`, `edit_card_fields.dart`, `edit_type_fields.dart`, `edit_totp_link.dart` (+ link picker), `edit_folder_attachments.dart`, `edit_kind_selector.dart`, `edit_editor_view.dart` (mobile), `edit_macos_view.dart` (macOS, over `edit_macos_kit.dart` and `edit_macos_type_fields.dart`), `edit_password_generator.dart`. Extensions call `_setState` (a forwarder, since `setState` is protected). |
| `lib/features/vault/screens/record_detail_screen.dart` | **Done**: screen and state (~730 LOC: loading, favourite, copy, `build`) with `part` files in `lib/features/vault/widgets/detail/`: `detail_chrome.dart`, `detail_actions.dart`, `detail_type_sections.dart` (per-type field tiles), `detail_macos_view.dart`, `detail_attachments_card.dart`, `detail_field_tiles.dart` (TOTP / field / URL / secret / password tiles), `detail_card_tile.dart`. State helpers live in private extensions on the state class. |
| `macos/Runner/MainFlutterWindow.swift` | **Done**: window only (~250 LOC); `MacOSPlatformChannelHandler.swift`, `MacOSAutofillHandler.swift`, `MacOSBiometricHandler.swift`, `MacOSMenuBarAgent.swift`, `MacOSMenuBarViews.swift`, `MacOSMenuBarStyle.swift` (palette mirroring `AppPalette`), `MacOSQuickAccessViewController.swift` (+ `+Rows`, `+Generator`, `+AddEntry`, `+Unlock` extensions), `MacOSBackgroundAndLoginManager.swift`, all registered in `project.pbxproj`. |
| `rust/src/vault/importers.rs` | **Done**: `rust/src/vault/importers/` — `mod.rs` (types, `parse_import_payload`, format detection), `common.rs`, `nexxpass.rs`, `bitwarden.rs`, `universal_csv.rs` (one parser covers Chrome, Firefox, Safari, Bitwarden and 1Password CSV), `onepassword/` (`mod.rs`, `credentials.rs`, `card_identity.rs`), tests in `tests/` by format. |
| `android/.../autofill/NexxPassAutofillService.kt` | **Done**: service shell (~580 LOC: fill entry, unlock row, lifecycle) over `AutofillEngineManager.kt`, `AutofillPrefs.kt`, `AutofillStructureParser.kt` (also the `Parsed*` form types), `AutofillValueExtractor.kt`, `AutofillDatasetBuilder.kt` (login) + `AutofillCardDatasetBuilder.kt` + `AutofillIdentityDatasetBuilder.kt`, `AutofillSaveInfoBuilder.kt`, `AutofillSaveCoordinator.kt`. |
| `lib/services/sync/sync_engine.dart` | **Done**: `SyncEngine` (state, lifecycle, public facade, ~590 LOC) with `part` files holding private extensions: `sync_run.dart`, `sync_pull_coordinator.dart`, `sync_push_coordinator.dart` (+ conflict payload helpers), `sync_attachment_sync.dart`, `sync_scheduler.dart`, `sync_seed.dart`, `sync_local_repair.dart`, `sync_device_enrollment.dart`. |
| `android/.../MainActivity.kt` | **Done**: activity (~650 LOC: engine, channel wiring, passkey hand-off, `secure_storage` / `autofill_host` / `device_lock` handlers) over `BiometricChannelHandler.kt`, `ClipboardChannelHandler.kt`, `PlatformSecurityHelper.kt` (`FLAG_SECURE` + the shared crypto worker) and `transfer/CredentialTransferBridge.kt` (CXP/CXF). |
| `lib/features/settings/screens/sync_settings_screen.dart` | **Done**: screen and state (~590 LOC: lifecycle, device loading, `build`) with `part` files in `lib/features/settings/widgets/sync/`: `sync_pairing_actions`, `sync_account_actions` (revoke, turn off, rotate key), `sync_devices_list`, and the dialogs `sync_pairing_dialog`, `sync_pairing_auth_dialog`, `sync_invite_qr_dialog`. |
| `lib/features/settings/widgets/import_data_dialog.dart` | **Done**: dialog and state (~340 LOC: fields, derived getters, `build`) with `part` files in `lib/features/settings/widgets/import/`: `import_file_source`, `import_scan_apply`, `import_dialog_body`, `import_folder_choice`, `import_conflict_review`, `import_summary_views`. |
| `lib/features/onboarding/screens/link_account_screen.dart` | **Done**: screen and state (~680 LOC: lifecycle, `build`) with `part` files in `lib/features/onboarding/widgets/link/`: `link_pairing_session`, `link_scan_join`, `link_recovery_import`, `link_password_dialogs`. |
| `lib/services/vault_service.dart` | **Done**: the `VaultService` interface (~395 LOC) with `part` files in `lib/services/vault/`: `rust_vault_service.dart` (`RustVaultService`: session, unlock, biometric, policy) composed from private mixins `rust_vault_mac_autofill`, `rust_vault_records`, `rust_vault_folders`, `rust_vault_passkeys`, `rust_vault_transfer`, plus `vault_error_mapping.dart`. |
| `lib/services/browser_extension_bridge.dart` | **Done**: `BrowserExtensionBridge` (~450 LOC: sessions, init, menu bar, `handleRequest` dispatch) with library-private functions in `lib/services/browser_extension/`: `bridge_ipc_crypto` (handshake, AES-GCM, request verification), `bridge_matching`, `bridge_credentials`, `bridge_save_credential`, `bridge_passkeys`. |
| `rust/src/vault/cxf.rs` | **Done**: `rust/src/vault/cxf/` — `mod.rs` (docs, exporter constants, `looks_like_cxf`, re-exports of `parse` / `build`), `import.rs`, `import_credentials.rs`, `export.rs`, `export_credentials.rs`, tests in `tests.rs`. |
| `rust/src/database/mod.rs` | **Done**: `rust/src/database/` — `mod.rs` (row types, `AppMeta`, re-exports so `crate::database::*` paths are unchanged), `schema.rs` (open, create, migrate), `vault_rows.rs` (header, records, folders, attachments, manifests), `meta.rs` (app / biometric meta, sealed sync secrets, usage stats), `sync_outbox.rs` (outbox, quarantine, merge bases, versions), `sync_state.rs` (watermark, pull commit, digest), tests in `tests.rs`. |

---

## 4. Dead Code & Unnecessary Code Removal Protocol

Before deleting **any** symbol, file, method channel, or dependency, run this checklist:

1. **Cross-Layer Reference Audit**: Search across **all** layers—Dart (`lib/`), Rust (`rust/`), Swift (`macos/`), Kotlin (`android/`), JS (`browser_extension/`), manifests (`AndroidManifest.xml`, `Info.plist`, `*.entitlements`, `manifest.json`), build scripts (`macos/build_*.sh`, `project.pbxproj`, `build.gradle.kts`), and `test/`.
   - Method channels and FRB bindings are string-dispatched; always grep for channel names and method strings on *both* sides before removing handlers.
2. **Known Cleanup Candidates (Verify Before Removing)**:
   - `LegacyEncryptedPrefs.kt` and `androidx.security:security-crypto:1.1.0-alpha06` in `android/app/build.gradle.kts` **only after** the migration window to `KeystorePrefs` is declared closed.
   - Unused imports, dead helper methods, orphaned widgets, and stale `// TODO` or debug print blocks.
3. **Refactoring Safety Rule**:
   - Move/extract code in one clean commit, verify all test suites pass, then remove obsolete wrappers/dead code in a follow-up step so diffs stay easy to review and bisect.

---

## 5. Critical Invariants (Do Not Regress)

### Vault & Rust Core
- Local SQLite v2 stores padded XChaCha20-Poly1305 envelopes keyed only by integer row IDs; **BLAKE3 manifest verification** must fail closed (`VaultIntegrityError`) on any missing/tampered row.
- Keep record encryption/decryption and DEK (`Zeroizing<[u8; 32]>`) inside Rust; never pass raw DEK across FFI.
- Device Secret Key (`vault/device_key.rs`, slot type `0x04`, `docs/vault-format.md` §10): every master-password check goes through `verify_master_password_throttled`, which mixes the key in for a `0x04` slot and returns `DeviceKeyMissing` before the throttle and KDF when none was provided. Enabling stores and reads back the key before the vault depends on it; the key never goes into the vault file, exports, backups or sync.
- Preserve fixed product AAGUID (`f73cfca6-65db-4109-b343-2fd549433015`) and WebAuthn PRF UV-enforcement in `rust/src/vault/fido2.rs`.

### Sync (`NPSSv1` + `NexxPassSync`)
- Zero bearer tokens/cookies: all authenticated requests use canonical Ed25519 signing + timestamp (clock-adjusted via `SyncLease`) + nonce.
- Preserve signed tombstones (`delete_proof`), O(1) 128-bit checkpoint digest + client `checkpoint_mac`, atomic Rust `syncCommitPullPage`, 3-way field-level merge (`sync_merge.rs` keeping login tuples atomic), `SyncLiveEvents` SSE reconnect catch-up, and `SyncRotation` crash-safe pending key storage.
- Keep `NexxPassSync` post-auth per-device/per-account rate limits and `StreamCounter` caps intact (`#![forbid(unsafe_code)]`, `unwrap_used = "deny"`, `expect_used = "deny"`).

### macOS
- **Apple Dev Certificate Boundary**: Native AutoFill/Passkeys entitlement (`com.apple.developer.authentication-services.autofill-credential-provider`) is gated behind `NEXXPASS_APPEX_PROFILE` in `macos/build_credential_provider.sh`. Keep `build_credential_provider.sh` compiling universal (`-parse-as-library -application-extension -Xlinker -e -Xlinker _NSExtensionMain`) and `build_native_host.sh` carrying **zero entitlements**.
- Both sides of the App Group `fill` socket must verify peers via `FillPeer.check` (`LOCAL_PEERTOKEN` audit token + bundle path + Team ID).
- Keep browser native messaging parent-browser verification (Apple Team ID pinning + TOFU) and ephemeral X25519+AES-GCM IPC intact.
- Keep `NSPasteboard` concealed/transient/auto-generated + `.currentHostOnly` + `changeCount`-verified auto-clear intact.
- Touch ID unlock (`MacOSBiometricHandler.swift`): the unlock prompt's `LAPolicy` must match the factors fixed into the Keychain access control at enrolment (Touch ID, opt-in `.watch`, opt-in `.devicePasscode`); never offer the login password unless the fallback was enrolled, and changing a factor means enrolling again.
- SSH agent (`MacOSSshAgent.swift`, `lib/features/ssh_agent/`, `rust/src/{api,vault}/ssh_agent.rs`): private keys never leave Rust; keep the `getpeereid` same-user check, approval before every signature (cache only per key + program + purpose, never for forwarded connections, cleared on lock), session-bind taint (verifiable host keys only; unsupported types such as RSA are declined, not tainted), login-only signing over forwarded connections, the 64-connection cap, read-only refusal of add/remove/lock, and fail-closed `SSH_AGENT_FAILURE` on any error. Never replace a non-symlink at `~/.nxp-ssh.sock`, and never remove the socket or link while a listener still answers on it (a second instance shares the container path). Both this and the CLI socket run on `MacOSSocketAgent.swift`: a change there changes both.
- `nxp` CLI (`MacOSCliAgent.swift`, `lib/features/cli_agent/`, `cli/`, `docs/cli-env.md`): off by default; a locked vault answers only `status`; values (`get`) need the system prompt, remembered only per project + stage + kernel-reported folder + program path + purpose, never for a protected stage, cleared on lock; every `import` asks; client-sent text is sanitised before it is shown. `nxp` holds no vault crypto and no entitlements. Environment records stay out of autofill and CXF, and `sync_merge.rs` merges them per variable.

### Android
- Never trust `AssistStructure.ViewNode.webDomain` without `OriginTrust` (pinned browser cert or SSRF-hardened `AssetLinks`).
- Keep lazy decryption on pick (`AutofillPickActivity` + `AutofillPickGuard`), `AutofillLaunchGuard` tokens on exported activities, Chromium compat-mode inline-chip handling, `FLAG_SECURE`, `filterTouchesWhenObscured`, StrongBox-first Keystore biometrics, `KeystorePrefs`/`SealedValues`, `AlarmManager` clipboard clearing, and zero-knowledge `BackgroundSync` (`WorkManager` never touches storage when locked).

### UI legibility (light and dark, Android and macOS)
- Secondary text and icons use `colorScheme.onSurfaceVariant`, never `outline` (a 24% border tone).
- Anything drawn on the accent or error fill uses `onPrimary` / `MacosUiTokens.onAccent` / `onError`, never a literal `Colors.white`: the accent is white in dark mode.
- Words and icons in a state colour (green / amber / red) go through `AppColors.stateText`.
- `test/ui/contrast_audit_test.dart` renders the main screens and toasts in both modes on both platforms, opens every tooltip, hovers every clickable element on macOS, and fails on text under 4.5:1 (3:1 for large text and icons); add new screens to `test/ui/contrast_screens.dart`.
- No manual refresh buttons: screens follow the vault and sync on their own (`recordsProvider`, `SyncEngine` notifiers, app resume, a slow poll for server-only data), reload quietly without blanking what is shown, retry failures with backoff, and apply restore / delete / revoke optimistically with a rollback on error.
- The macOS menu bar window is AppKit: its colours and corners come only from `macos/Runner/MacOSMenuBarStyle.swift`, which mirrors `AppPalette` / `AppRadius` (`lib/app/tokens.dart`). Change both together; no system blue or hand-picked greys.
- Tooltip colours come from `tooltipTheme` (light text on a dark badge in light mode, on a lighter grey badge in dark mode); never leave its `textStyle` to Material's default.

---

## 6. Documentation Hygiene & Consolidation Policy

### Strict Anti-Sprawl Rule
- **NEVER create new root-level status/changelog/handoff markdown files** (no `*_SUMMARY.md`, `*_STATUS*.md`, `*_FINAL.md`, `TODAY_*.md`, `*_QUICK_START.md`, `*_CHECKLIST.md`).
- Only two markdown files belong in the repository root:
  - `README.md` — concise project overview, architecture summary, quick build/test instructions, and index to `docs/`.
  - `CLAUDE.md` — this engineering/agent guide.
- All technical documentation lives in `docs/` with clear, evergreen filenames (one doc per topic, no duplicates).

### Root Doc Consolidation
The historical status/summary files that used to sit in the repository root
(19 `.md`, 2 `.txt`), in `browser_extension/` (9) and a duplicate in `docs/`
were audited and removed; their surviving facts now live in `README.md`,
`docs/macos-no-devlicense.md`, `docs/BROWSER_EXTENSION_INTEGRATION.md` and
`docs/status.md`. Where facts belong:
- Overview & quick start → `README.md`
- Architecture & file layout → `docs/architecture.md`
- Crypto & vault format → `docs/crypto-spec.md`, `docs/vault-format.md`
- Browser extension setup, protocol, packaging & icons → `docs/BROWSER_EXTENSION_INTEGRATION.md` (`browser_extension/` keeps only its short `README.md` and `src/content/README.md`)
- macOS dev-cert boundary & `.appex` build → `docs/macos-no-devlicense.md`
- Android autofill & passkeys → `docs/autofill-review.md`
- Credential transfer (CXP/CXF) → `docs/credential-transfer.md`
- macOS SSH agent & Git signing → `docs/ssh-agent.md`
- Environments & the `nxp` command → `docs/cli-env.md`
- Sync protocol → `docs/zero-knowledge-sync-server-plan.md` (identical copy in `../NexxPassSync/`)
- Current project status / roadmap → `docs/status.md`

---

## 7. Mandatory Verification Gate

Every refactoring, dead-code removal, or feature change **must** pass all relevant checks before completion:

```bash
# 1. Rust core (from nexxpass/rust)
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo test

# 1b. nxp CLI (from nexxpass/cli)
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo test

# 2. Flutter / Dart (from nexxpass/)
flutter analyze
flutter test

# 3. Android JVM unit tests (from nexxpass/android)
./gradlew :app:testDebugUnitTest

# 4. Browser extension (from nexxpass/browser_extension)
npm test
npm run typecheck
npm run test:e2e

# 5. macOS native helpers & appex build (on macOS, from nexxpass/)
bash macos/build_native_host.sh
bash macos/build_credential_provider.sh

# 6. NexxPassSync server (when sync code changes, from NexxPassSync/backend)
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo test
```

> **If you touch Rust FRB APIs (`rust/src/api/`)**: regenerate bindings via `flutter_rust_bridge_codegen` rather than hand-editing `lib/core/rust/frb_generated*`.
> **If you split Swift files in `macos/Runner/`**: add/remove file references in `macos/Runner.xcodeproj/project.pbxproj` and verify `flutter build macos --debug` succeeds.
