# PROJECT_MAP.md — NexxPass

## Top-Level Ownership Boundaries
| Path | Language / Role | Key Responsibilities |
|---|---|---|
| `rust/src/` | Rust (`nexxpass_core`) | Single source of truth for vault crypto (Argon2id, XChaCha20-Poly1305), SQLite v2 envelopes, BLAKE3 manifest, FIDO2/WebAuthn + PRF, 3-way sync merge, importers, CXF, SSH/CLI vault ops. DEK never crosses FFI. |
| `cli/` | Rust (`nxp` CLI) | Environment secrets CLI (`nxp`); holds no vault crypto and no entitlements. |
| `lib/` | Flutter / Dart | UI, state (`flutter_riverpod`), routing (`go_router`), sync orchestration (`lib/services/sync/`), browser extension bridge (`lib/services/browser_extension/`). |
| `macos/` | Swift + build scripts | Native windowing, Menu Bar Quick-Access (`⇧⌘K`), Touch ID biometrics, `nexxpass_native_host`, `NexxPassCredentialProvider.appex`, `FillPeer.swift` (shared by app + `.appex`), `MacOSSocketAgent.swift` (SSH + CLI sockets). |
| `android/` | Kotlin + XML | `AutofillService`, `AccessibilityAutofillService`, `CredentialProviderService` (Android 14+ passkeys), `KeystorePrefs`/`SealedValues`, StrongBox biometrics, `BackgroundSync` (`WorkManager`), CXP/CXF transfer. |
| `browser_extension/` | JS (MV3 + JSDoc TS) | Chromium & Firefox extension: autofill, form capture, page-world WebAuthn passkey hook, X25519+AES-GCM native messaging IPC. |
| `test/`, `integration_test/` | Dart tests | Unit, widget, and UI contrast (`test/ui/contrast_audit_test.dart`, `test/ui/contrast_screens.dart`) tests. |
| `docs/` | Markdown | Evergreen specs, threat model, architecture, platform guides, and `status.md`. |
| `../NexxPassSync/` | Rust (`axum` + `sqlx`) | Zero-knowledge sync server (`NPSSv1`), PostgreSQL migrations, Caddy/Docker deploy. Keep protocol synced with `lib/services/sync/`. |

## Decomposed Module Layout (Key Hot Paths)
- **Rust API (`rust/src/api/`)**: domain modules (`types`, `vault`, `records`, `record_cache`, `folders`, `attachments`, `trash`, `organization`, `biometric`, `passwords`, `autofill`, `match_ranks`, `fido2`, `usage`, `sync`, `sync_attachments`, `sync_merge`, `sync_pull`, `import`, `import_merge`, `import_apply`, `export`, `ssh_agent`, internal `convert`/`internal`, `tests.rs`). Dart imports all via `lib/core/rust_api.dart`.
- **Rust DB (`rust/src/database/`)**: `mod.rs`, `schema.rs`, `vault_rows.rs`, `meta.rs`, `sync_outbox.rs`, `sync_state.rs`, `tests.rs`.
- **Rust Importers & CXF**: `rust/src/vault/importers/` (`mod.rs`, `common.rs`, `nexxpass.rs`, `bitwarden.rs`, `universal_csv.rs`, `onepassword/`), `rust/src/vault/cxf/` (`mod.rs`, `import*.rs`, `export*.rs`).
- **Flutter Screens + `part` files**:
  - `lib/features/vault/screens/vault_home_screen.dart` + `lib/features/vault/widgets/home/*` (listener callbacks stay on state class).
  - `lib/features/vault/screens/record_edit_screen.dart` + `lib/features/vault/widgets/edit/*` (extensions call `_setState`).
  - `lib/features/vault/screens/record_detail_screen.dart` + `lib/features/vault/widgets/detail/*`.
  - `lib/features/settings/screens/sync_settings_screen.dart` + `lib/features/settings/widgets/sync/*`.
  - `lib/features/settings/widgets/import_data_dialog.dart` + `lib/features/settings/widgets/import/*`.
  - `lib/features/onboarding/screens/link_account_screen.dart` + `lib/features/onboarding/widgets/link/*`.
  - Developer one-switch setups: `lib/features/developer_setup/developer_setup.dart` (Dart) ↔ `macos/Runner/MacOSDeveloperSetup.swift` (files); switches live in the SSH Agent and Command Line panes.
- **Flutter Services**:
  - `lib/services/sync/sync_engine.dart` + `part` files (`sync_run`, `sync_pull_coordinator`, `sync_push_coordinator`, `sync_attachment_sync`, `sync_scheduler`, `sync_seed`, `sync_local_repair`, `sync_device_enrollment`).
  - `lib/services/vault_service.dart` + `lib/services/vault/` (`rust_vault_service.dart`, private mixins, `vault_error_mapping.dart`).
  - `lib/services/browser_extension_bridge.dart` + `lib/services/browser_extension/` (`bridge_ipc_crypto`, `bridge_matching`, `bridge_credentials`, `bridge_save_credential`, `bridge_passkeys`).
- **macOS (`macos/Runner/`)**: `MainFlutterWindow.swift` + `MacOSPlatformChannelHandler`, `MacOSAutofillHandler`, `MacOSBiometricHandler`, `MacOSMenuBar{Agent,Views,Style}`, `MacOSQuickAccessViewController` (+ extensions), `MacOSBackgroundAndLoginManager`, `MacOSSocketAgent`, `MacOSSshAgent`, `MacOSCliAgent`, `FillPeer.swift` (all registered in `project.pbxproj`).
- **Android (`android/.../`)**: `MainActivity.kt` + `BiometricChannelHandler`, `ClipboardChannelHandler`, `PlatformSecurityHelper`, `transfer/CredentialTransferBridge`; `autofill/NexxPassAutofillService.kt` + `AutofillEngineManager`, `AutofillPrefs`, `AutofillStructureParser`, `AutofillValueExtractor`, `Autofill*DatasetBuilder`, `AutofillSave{InfoBuilder,Coordinator}`.

## Do-Not-Edit Generated Paths
- `lib/core/rust/frb_generated*` — regenerate with `flutter_rust_bridge_codegen`
- `**/*.freezed.dart`, `**/*.g.dart` — regenerate with `dart run build_runner build`
