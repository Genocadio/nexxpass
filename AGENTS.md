# AGENTS.md — NexxPass Operating Contract

Governs all code changes, refactoring, dead-code removal, and docs in **NexxPass** (`/Users/pro/work/password/nexxpass`) and its protocol integration with **NexxPassSync** (`../NexxPassSync`).

## 1. Non-Negotiable Principles
1. **Zero Feature Loss**: Refactoring must be strictly behavior-preserving (never drop platform workarounds, compat paths, or edge-case guards).
2. **Fail Closed on Security**: Never weaken Keychain `SecAccessControl`, `OriginTrust`/`webDomain`, BLAKE3 manifests, peer verification, or crypto checks.
3. **Never Read or Edit Generated Files**: Never hand-edit `lib/core/rust/frb_generated*`, `*.freezed.dart`, `*.g.dart`, lockfiles, or build outputs. Regenerate FRB via `flutter_rust_bridge_codegen`.
4. **No Dead Code or Root Doc Sprawl**: Remove obsolete code/helpers cleanly; never create root `*_SUMMARY.md` / `*_STATUS.md` files (keep root to `README.md`, `AGENTS.md`, `CLAUDE.md`; evergreen specs live in `docs/`).
5. **Docs Stay in Sync**: Update canonical `docs/` and `AI_CONTEXT/` when architecture, security boundaries, or build steps change.

## 2. Progressive Context Index (Read ONLY When Relevant)
- **Locating modules, decomposed files, or generated paths** → `AI_CONTEXT/PROJECT_MAP.md`
- **Security & platform invariants (Rust, Sync, macOS, Android, UI)** → `AI_CONTEXT/ARCHITECTURE.md`
- **File size targets, dead-code audit checklist, doc map** → `AI_CONTEXT/CONVENTIONS.md`
- **Resuming or handing off active work** → `AI_CONTEXT/CURRENT_WORK.md`
- **Deep evergreen specs** → `docs/` (`architecture.md`, `crypto-spec.md`, `vault-format.md`, `BROWSER_EXTENSION_INTEGRATION.md`, `macos-no-devlicense.md`, `autofill-review.md`, `credential-transfer.md`, `ssh-agent.md`, `cli-env.md`, `zero-knowledge-sync-server-plan.md`, `status.md`)

## 3. Verification Gate (Run Narrowest Scope First, Full Relevant Gate Before Completion)
- **Rust core (`rust/`)**: `cargo test <name>` → full: `cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test`
- **nxp CLI (`cli/`)**: `cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test`
- **Flutter/Dart (root)**: `dart analyze <file> && flutter test <test_file> --reporter compact` → full: `flutter analyze && flutter test`
- **Android JVM (`android/`)**: `./gradlew :app:testDebugUnitTest`
- **Browser extension (`browser_extension/`)**: `npm test && npm run typecheck && npm run test:e2e`
- **macOS native helpers (root, on macOS)**: `bash macos/build_native_host.sh && bash macos/build_credential_provider.sh` (if splitting Swift files in `macos/Runner/`, update `project.pbxproj` and run `flutter build macos --debug`)
- **Sync protocol changes (`../NexxPassSync/backend/`)**: `cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test`

## 4. Token & Workflow Discipline
- Search surgically; never read `build/`, `target/`, `.dart_tool/`, `node_modules/`, `ui_ref/`, lockfiles, generated Dart/FRB files, or real `.env` files (`.env.example` is fine).
- **This applies to shell commands too** (`cat`, `head`, `less`, unfiltered `grep -r`): tool deny-lists only cover file-read tools.
- **No auto-screenshots, device runs, or Playwright E2E**: Never take screenshots, run on physical devices/emulators (`flutter run`, `adb`), or launch Playwright E2E (`npm run test:e2e`) unless explicitly requested; default to fast unit/analyze/cargo checks and state what wasn't verified on device/browser. When visual/device checks are requested, keep shots minimal and `handoff` right after.
- Each rule has one home: this file (invariants, commands) or `AI_CONTEXT/` (detail). Tool-specific files (`.claude/rules/`, skills) only point here—edit rules here, not there.
- Use `code-explorer` for multi-file lookups and `test-specialist` for verbose compiler/test failures when available.
- **Push config & commit message (`push` script)**: Maintain untracked `.push.yml` (create via `push --init` if missing; update `branch:` whenever switching or requesting a new branch—`push` creates it if absent—and add scratch dirs to `exclude:`). After code changes, maintain untracked `AI_CONTEXT/COMMIT_MSG.md` (overwrite if missing or starting with `<!-- COMMITTED:`; update/append new changes if still uncommitted). When asked to commit or push, always use `push` (`push -c` for commit-only, `push` for commit+push)—never raw `git commit`/`git push`.
- Before ending or switching tools (Claude / Antigravity / Freebuff / OpenCode / Codex), update `AI_CONTEXT/CURRENT_WORK.md` (<= 40 lines, local only—git-ignored).
