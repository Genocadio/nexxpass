# CONVENTIONS.md — NexxPass
<!-- Detail behind AGENTS.md §1 & AI_CONTEXT/ARCHITECTURE.md. Do not repeat invariants already stated there. -->

## File Size & Modularity
- Target **150–500 LOC** per source file; treat **> 800 LOC** as a split trigger when adding features.
- Keep platform entrypoints (`MainFlutterWindow.swift`, `MainActivity.kt`, `NexxPassAutofillService.kt`, `vault_home_screen.dart`) as thin coordinators over pure, unit-testable domain modules.
- Co-locate by feature/domain (`autofill/`, `passkey/`, `security/`, `sync/`, `importers/`).
- Share cross-process verification logic rather than copy-pasting (e.g. `macos/Runner/FillPeer.swift` compiled into both app and `.appex`).
- In `part`-decomposed Flutter screens, keep listener callbacks on the state class (extension tear-offs break `removeListener`).
- When adding/splitting Swift files in `macos/Runner/`, update `project.pbxproj` and run `flutter build macos --debug`.

## Dead-Code Removal Protocol
1. **Cross-Layer Audit**: Before deleting any symbol, file, method channel, or dependency, grep across Dart (`lib/`), Rust (`rust/`, `cli/`), Swift (`macos/`), Kotlin (`android/`), JS (`browser_extension/`), manifests (`AndroidManifest.xml`, `Info.plist`, `*.entitlements`, `manifest.json`), build scripts (`macos/build_*.sh`, `project.pbxproj`, `build.gradle.kts`), and `test/`.
2. **Known Conditional Cleanup**: Remove `LegacyEncryptedPrefs.kt` and `androidx.security:security-crypto:1.1.0-alpha06` only after the migration window to `KeystorePrefs` is explicitly closed.
3. **Two-Step Safety**: Extract/move code + pass tests first, then delete obsolete wrappers in a clean follow-up.

## Tests
- Add new Flutter screens to `test/ui/contrast_screens.dart` so `test/ui/contrast_audit_test.dart` checks light/dark contrast on macOS and Android.
- Bug fixes must include a deterministic regression test (no real network calls or wall-clock sleeps); run targeted tests first (`AGENTS.md` §3).

## Documentation Hygiene
- **Allowed root markdown**: `README.md`, `AGENTS.md`, `CLAUDE.md` only; `browser_extension/` keeps only its short `README.md` and `src/content/README.md` (full extension docs live in `docs/BROWSER_EXTENSION_INTEGRATION.md`).
- **Canonical doc destinations**: `docs/architecture.md`, `docs/crypto-spec.md`, `docs/vault-format.md`, `docs/BROWSER_EXTENSION_INTEGRATION.md`, `docs/macos-no-devlicense.md`, `docs/autofill-review.md`, `docs/credential-transfer.md`, `docs/ssh-agent.md`, `docs/cli-env.md`, `docs/zero-knowledge-sync-server-plan.md`, `docs/status.md`.
