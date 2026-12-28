# ARCHITECTURE.md — NexxPass Critical Invariants

Read only the sections relevant to the layer you are modifying. Never regress any invariant below.

## 1. Vault & Rust Core (`rust/src/`)
- SQLite v2 stores padded XChaCha20-Poly1305 envelopes keyed only by integer row IDs; **BLAKE3 manifest verification** must fail closed (`VaultIntegrityError`) on any missing/tampered row.
- Record encryption/decryption and DEK (`Zeroizing<[u8; 32]>`) stay inside `VAULT_STATE` in Rust; raw DEK never crosses FFI.
- **Device Secret Key** (`vault/device_key.rs`, slot type `0x04`, `docs/vault-format.md` §10): every master-password check goes through `verify_master_password_throttled`, mixing the key for `0x04` slots and returning `DeviceKeyMissing` before throttle/KDF if absent. Enabling stores & reads back the key before vault dependency; never enters vault file, exports, backups, or sync.
- Preserve fixed product AAGUID (`f73cfca6-65db-4109-b343-2fd549433015`) and WebAuthn PRF UV-enforcement in `rust/src/vault/fido2.rs`.

## 2. Sync (`NPSSv1` + `../NexxPassSync`)
- Zero bearer tokens/cookies: canonical Ed25519 signing + clock-adjusted timestamp (`SyncLease`) + nonce on every authenticated call.
- Preserve signed tombstones (`delete_proof`), O(1) 128-bit checkpoint digest + client `checkpoint_mac`, atomic Rust `syncCommitPullPage`, 3-way field-level merge (`sync_merge.rs`, keeping login tuples atomic and merging environment records per variable), `SyncLiveEvents` SSE reconnect catch-up, and `SyncRotation` crash-safe pending key storage.
- Keep `NexxPassSync` post-auth per-device/per-account rate limits, `StreamCounter` caps, `#![forbid(unsafe_code)]`, and `unwrap_used`/`expect_used = "deny"` intact.

## 3. macOS (`macos/`, `cli/`)
- **Apple Dev Cert Boundary**: Native AutoFill/Passkeys entitlement (`com.apple.developer.authentication-services.autofill-credential-provider`) is gated behind `NEXXPASS_APPEX_PROFILE` in `macos/build_credential_provider.sh`. Keep `.appex` compiling universal (`-parse-as-library -application-extension -Xlinker -e -Xlinker _NSExtensionMain`) and `build_native_host.sh` carrying **zero entitlements**.
- Both sides of App Group `fill` socket verify peers via `FillPeer.check` (`LOCAL_PEERTOKEN` audit token + bundle path + Team ID).
- Preserve browser native messaging parent-browser verification (Apple Team ID pinning + TOFU) and ephemeral X25519+AES-GCM IPC.
- Preserve `NSPasteboard` concealed/transient/auto-generated + `.currentHostOnly` + `changeCount`-verified auto-clear.
- **Touch ID (`MacOSBiometricHandler.swift`)**: `LAPolicy` must match factors enrolled in Keychain access control (Touch ID, opt-in `.watch`, opt-in `.devicePasscode`); never offer login password unless enrolled; factor changes require re-enrolment.
- **SSH Agent (`MacOSSshAgent.swift`, `lib/features/ssh_agent/`, `rust/src/{api,vault}/ssh_agent.rs`)**: private keys never leave Rust; keep `getpeereid` same-user check, approval before every signature (cache only per key+program+purpose, never forwarded, cleared on lock), session-bind taint (verifiable host keys only; unsupported types like RSA declined not tainted), login-only signing on forwarded connections, 64-connection cap, read-only refusal of add/remove/lock, fail-closed `SSH_AGENT_FAILURE`. Never replace non-symlink `~/.nxp-ssh.sock` or unlink while listener answers. Developer setups (`MacOSDeveloperSetup.swift`: `~/.ssh/config`, shell startup file, `~/.gitconfig`): edit only NexxPass's marked block, in place, removed only when unchanged; sandbox grants those exact files and their `.nexxpass-backup`, never their folders (`~/.ssh/`); leave linked, damaged, non-UTF-8 or hand-set files untouched; Git settings live in NexxPass's included file, never inline; uninstall removes every block. Shares `MacOSSocketAgent.swift` with CLI socket.
- **`nxp` CLI (`MacOSCliAgent.swift`, `lib/features/cli_agent/`, `cli/`, `docs/cli-env.md`)**: off by default; locked vault answers only `status`; `get` requires system prompt (remembered only per project+stage+kernel folder+program path+purpose, never for protected stages, cleared on lock); every `import` asks; sanitize client-sent text before display; `nxp` holds no vault crypto/entitlements. Environment records stay out of autofill and CXF.

- **Blocklist** (`SettingsStore.captureBlacklist`, `docs/autofill-review.md` §11): enforced on every fill and save path (Android `fillForPackage`, extension `searchCredentials`/`fillCredential`/`saveCredential`, macOS identities `autofill: false`); `blockSite` only ever blocks the sender tab's own site; https records never offered on http pages (`scheme_allows`, every matching address). Android keeps a local copy (`PREF_BLOCKED_SITES`) checked before the vault is asked, so locked fills skip blocked sites too.
- **Passkeys are ES256 only**: creation is declined when `pubKeyCredParams` lists algorithms without -7 (extension hook, Android begin-create, macOS appex, Rust `parse_creation_options`).

## 4. Android (`android/`)
- Never trust `AssistStructure.ViewNode.webDomain` without `OriginTrust` (pinned browser cert or SSRF-hardened `AssetLinks`).
- Preserve lazy decryption on pick (`AutofillPickActivity` + `AutofillPickGuard`), `AutofillLaunchGuard` tokens on exported activities, Chromium compat-mode inline-chip handling, `FLAG_SECURE`, `filterTouchesWhenObscured`, StrongBox-first Keystore biometrics, `KeystorePrefs`/`SealedValues`, `AlarmManager` clipboard clear, and zero-knowledge `BackgroundSync` (`WorkManager` never touches storage when locked).

## 5. UI Legibility & Live Reactivity (`lib/`, `macos/Runner/MacOSMenuBarStyle.swift`)
- Secondary text/icons use `colorScheme.onSurfaceVariant`, never `outline`. Text/icons on accent or error fill use `onPrimary` / `MacosUiTokens.onAccentOf(context)` / `onError`, never literal `Colors.white` (accent is white in dark mode). The accent itself is the user's pick: read `colorScheme.primary` / `MacosUiTokens.accentOf(context)`, never a fixed ink (`AppPalette.accent`) for accent UI. State colours go through `AppColors.stateText`.
- `test/ui/contrast_audit_test.dart` enforces ≥ 4.5:1 text (3:1 large/icons) across both themes & platforms; register new screens in `test/ui/contrast_screens.dart`.
- No manual refresh buttons: follow `recordsProvider` / `SyncEngine` notifiers / app resume / slow poll; reload quietly without blanking, retry with backoff, apply restore/delete/revoke optimistically with rollback.
- `MacOSMenuBarStyle.swift` mirrors `AppPalette` / `AppRadius` (`lib/app/tokens.dart`) — change both together; no system blue or hand-picked greys.
- Tooltips use `tooltipTheme` (explicit `textStyle`, never Material default).
- **macOS certificate-only settings** (system AutoFill page/menu, Release Touch ID unlock) are shown only when the app is team-signed: `systemAutofillAvailableProvider` / `biometricUnlockAvailableProvider`, fed by `SystemThemeService.macTeamSigned` (`getSigningInfo`). See `docs/macos-no-devlicense.md` › What the app shows.
- **Leaving sync / erasing** goes through `OffboardingService` (+ `offboarding_dialogs.dart`) from every screen: keep-vault leave on a non-last device must use `handleDeviceRevoked()` (clears all sync keys), never `disableSyncKeepLocalVault()` (last device only, keeps the account for recovery). Erase always needs the master password. A server-reported revoke never wipes.
