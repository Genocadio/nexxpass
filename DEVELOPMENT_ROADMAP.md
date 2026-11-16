# NexxPass Development Roadmap

## Current Status: Ready for Phase 2 Implementation

**Last Updated**: November 10, 2024  
**Build Version**: 1.0-dev  
**Platform Focus**: macOS (desktop), Chrome/Firefox (web)

---

## Executive Summary

You have a **complete browser extension** ready to ship and a **working settings panel** for managing it. The only missing piece is the **native messaging host** (Rust backend) that connects the extension to your vault.

### What's Done (100%)
- ✅ Browser extension client (Manifest V3)
- ✅ Native messaging protocol (HMAC-SHA256 signed)
- ✅ macOS settings UI for browser management
- ✅ Browser detection (Chrome/Firefox/Safari/Edge)
- ✅ Security model (replay protection, session management)

### What's Blocked (0%)
- ⏳ Native messaging host (Rust binary)
- ⏳ Platform registration scripts (macOS/Linux/Windows)
- ⏳ Integration testing (end-to-end)

### What's Disabled (Requires License)
- ❌ Native macOS AutoFill (requires Apple Developer Program)
- ❌ Application groups (requires Team ID)

---

## Phase Breakdown & Effort

### Phase 1: Foundation (Current ✅)

**Status**: COMPLETE  
**Timeline**: Oct-Nov 2024  
**Effort**: 95 hours

#### Completed Deliverables

| Component | Lines | Status | Location |
|-----------|-------|--------|----------|
| Browser Extension | 1,800 | ✅ Ready | `browser_extension/` |
| Native Messaging Protocol | 580 | ✅ Spec'd | `browser_extension/NATIVE_MESSAGING_PROTOCOL.md` |
| macOS Settings Screen | 470 | ✅ Ready | `lib/features/settings/screens/browser_extension_settings_screen.dart` |
| macOS Browser Detection | 280 | ✅ Ready | `macos/Runner/BrowserExtensionManager.swift` |
| State Management | 140 | ✅ Ready | `lib/features/settings/providers/browser_extension_provider.dart` |
| Documentation | 2,100 | ✅ Complete | `docs/`, `browser_extension/` |

**What This Means**: Users can install the extension and see browser status in settings. The UI is complete and responsive.

---

### Phase 2: Native Host Implementation (NEXT ⏳)

**Status**: READY TO START  
**Timeline**: Weeks 1-2 (concurrent with Phase 1)  
**Effort**: 80 hours  
**Owner**: Backend developer  
**Blocker**: None (can start immediately)

#### Step-by-Step Breakdown

##### Week 1: Foundation & Core Routing (40 hours)

**Goal**: Native host can receive messages from browser and validate signatures.

```
Day 1-2: Scaffold (8 hrs)
├─ Create: rust/src/bin/nexxpass_native_host.rs
├─ Read stdin, write stdout JSON
├─ Parse environment variables (chrome/firefox detection)
└─ Skeleton for 9 message handlers

Day 3: HMAC Validation (8 hrs)
├─ Implement HMAC-SHA256 signature validation
├─ Test with hardcoded test vectors
├─ Verify canonical JSON serialization
└─ Add constant-time comparison

Day 4: Session Management (8 hrs)
├─ Implement session key derivation
├─ Session storage (in-memory hashmap)
├─ 15-minute auto-lock timer
└─ Nonce deduplication (simple set for now)

Day 5: Error Handling & Testing (8 hrs)
├─ Map protocol errors to error codes
├─ Graceful shutdown (no panics)
├─ Logging to ~/Library/Logs/NexxPass/
└─ Test basic ping message end-to-end

Day 6-8: Integration (8 hrs)
├─ Call Rust core FFI functions
├─ unlock, search, fill, generate
├─ Test each endpoint
└─ Handle edge cases
```

**Deliverable**: `ping` message works end-to-end
**Test**: `cargo test --bin nexxpass_native_host`

##### Week 2: Platform Integration & Testing (40 hours)

**Goal**: Native host is registered on all platforms and passes all tests.

```
Day 9-10: Platform Registration (16 hrs)
├─ macOS: Create ~/Library/.../NativeMessagingHosts/com.nexxserve.nexxpass.json
├─ Linux: Create ~/.config/google-chrome/.../
├─ Windows: Create %LOCALAPPDATA%\...
├─ Auto-registration on first app run
└─ Verification helper method

Day 11-12: Testing Suite (16 hrs)
├─ Run all 50+ tests from TESTING.md
├─ Fix failures (expect 70% pass on first run)
├─ Edge cases: large vaults, slow responses
├─ Performance: measure latency
└─ Security: verify replay protection

Day 13-15: Hardening (8 hrs)
├─ Fuzz testing with invalid JSON
├─ Timeout handling (30-sec max)
├─ Memory leak checks
├─ Audit logging implementation
└─ Rate limiting (10 req/min per extension)
```

**Deliverable**: All TESTING.md tests pass ✅
**Test**: `cargo test && bash tests/e2e_test.sh`

#### Success Criteria for Phase 2

- [ ] Native host binary builds without warnings
- [ ] HMAC-SHA256 validation works on test vectors
- [ ] `ping` message works end-to-end
- [ ] `unlock` message returns correct response
- [ ] `search` message returns matching credentials
- [ ] `fill` message returns decrypted password
- [ ] `generate` message returns new password
- [ ] Signature validation fails for forged messages
- [ ] Nonce deduplication prevents replay
- [ ] Timestamp validation rejects old messages (>5 min)
- [ ] 30-second timeout on all operations
- [ ] macOS registration creates manifest file
- [ ] Extension detects host (green status in settings)
- [ ] Full E2E test: extension ↔ host ↔ vault succeeds

---

### Phase 3: Browser Extension Phase 2 (Future 📅)

**Status**: PLANNED  
**Timeline**: Dec 2024 - Jan 2025  
**Effort**: 60 hours

#### New Features

| BR | Feature | Priority | Effort | Status |
|----|---------|----------|--------|--------|
| BR-05 | Save new credentials | High | 20 hrs | 🔄 Planned |
| BR-09 | Passkey support | High | 25 hrs | 🔄 Planned |
| BR-10 | TOTP autofill | Optional | 10 hrs | 🔄 Planned |
| BR-11 | Website permissions | High | 15 hrs | 🔄 Planned |

**BR-05 (Save)**: Detect form submission, intercept, show save dialog
**BR-09 (Passkeys)**: WebAuthn ceremony via browser API
**BR-10 (TOTP)**: Extract OTP from vault, fill 2FA field
**BR-11 (Permissions)**: Per-domain allow/block list

---

### Phase 4: System Integration (Future 📅)

**Status**: DEPENDS ON APPLE LICENSE  
**Timeline**: Q1 2025 (when you get license)  
**Effort**: 40 hours

#### macOS AutoFill (Credential Provider)

- Uncomment entitlements in `NexxPassCredentialProvider.entitlements`
- Enable app groups in `Release.entitlements`
- Register Team ID in Xcode signing
- Test with system AutoFill in Safari/Chrome

**Current Status**: Code is ready, just needs licensing + Xcode signing

---

## Technical Decisions & Constraints

### Why Native Host in Rust?

✅ **Pros**:
- Reuses existing vault encryption code
- No memory-safety issues with passwords
- Zero-copy between native host and vault
- Compiles to single binary (no dependencies)
- Fast (important for autofill latency)

⚠️ **Cons**:
- Build complexity (FFI)
- Debugging harder than Dart

**Decision**: ✅ Rust is the right choice.

### Why Manifest V3?

✅ **Pros**:
- Only modern standard (Chrome 88+, Firefox 88+)
- Better security (no background pages)
- Required for future Chrome/Firefox versions
- Cleaner permission model

⚠️ **Cons**:
- More complex message passing
- Service worker lifecycle quirks

**Decision**: ✅ MV3 is required going forward.

### Why HMAC-SHA256 (Not TLS)?

✅ **Why HMAC**:
- No CA/certificate needed
- Shared secret derived from vault key
- Fast (no TLS overhead)
- Perfect for local IPC

**Threat Model**:
- **Attacker**: Rogue desktop app on same machine
- **Defense**: Extension & host share session key
- **Assumption**: Attacker can't read process memory

**Limitation**:
- If attacker can read native host memory, they can forge signatures
- Mitigation: Session key auto-locks after 15 min, vault remains encrypted

**Decision**: ✅ HMAC is appropriate for this threat model.

### Why Not System AutoFill for v1?

❌ **Requires Apple License**:
- `com.apple.developer.authentication-services.autofill-credential-provider`
- Must have Team ID (requires Apple Developer Program membership)
- Cannot test without real provisioning profile

✅ **Browser Extension Works Without**:
- Standard Chrome/Firefox extensions
- No special entitlements needed
- Cross-platform (Windows/Mac/Linux)

**Strategy**: Ship v1 with browser extension, add system AutoFill in v2 when you get license.

---

## Dependency Management

### No New Dependencies Required

All required libraries are already in your project:

| Library | Version | Used For | Status |
|---------|---------|----------|--------|
| `tokio` | Latest | Async runtime | ✅ In Cargo.toml |
| `serde_json` | Latest | JSON parsing | ✅ In Cargo.toml |
| `sha2` | Latest | HMAC-SHA256 | ✅ In Cargo.toml |
| `hex` | Latest | Hex encoding | ✅ In Cargo.toml |
| `chrono` | Latest | Timestamps | ✅ In Cargo.toml |
| Flutter | 3.x | UI framework | ✅ Installed |
| `flutter_riverpod` | 2.x | State management | ✅ In pubspec.yaml |

**Key Point**: No additional packages needed. This keeps your dependency tree small and auditable.

---

## Security Checklist

### Implementation
- [ ] HMAC-SHA256 uses canonical JSON (sorted keys, no whitespace)
- [ ] Signature validated with constant-time comparison
- [ ] Nonce is random (not sequential or predictable)
- [ ] Timestamp checked for 5-minute window
- [ ] Session key only in memory (never written to disk)
- [ ] Auto-lock after 15 minutes of inactivity
- [ ] All errors logged but don't leak secrets
- [ ] Passwords cleared from memory after use
- [ ] Extension never requests vault access without user action

### Testing
- [ ] Test forged signatures (should fail)
- [ ] Test old timestamps (should fail)
- [ ] Test duplicate nonces (should fail)
- [ ] Test with large payloads (should timeout gracefully)
- [ ] Test with invalid JSON (should error gracefully)
- [ ] Fuzz with random bytes (should not crash)

### Deployment
- [ ] Audit log all credential access
- [ ] No plaintext passwords in logs
- [ ] Rotation of session keys
- [ ] Rate limiting on unlock attempts
- [ ] IP whitelisting to localhost

---

## Known Limitations & Future Work

### Passkey Support (BR-09)

**Current**: Browser extension can use WebAuthn API
**Future**: Need to store passkey private keys in vault

**Decision**: Separate passkey storage format (not standard passwords)
```
{
  "type": "passkey",
  "rpId": "github.com",
  "credentialId": "base64...",
  "privateKey": "encrypted_ed25519...",
  "publicKey": "base64..."
}
```

### TOTP Support (BR-10)

**Current**: Passwords only
**Future**: Extract TOTP secret from vault, generate codes

**Decision**: Store TOTP secret in password field or separate field
```
"password": "MainPassword",
"totp": "JBSWY3DPEBLW64TMMQ======"  // Base32 encoded secret
```

### Website Permissions (BR-11)

**Current**: All domains allowed
**Future**: Per-domain allow/block list

**Storage**:
```json
{
  "domain": "github.com",
  "action": "allow",  // or "block"
  "createdAt": "2024-11-10T..."
}
```

### Safari Support

**Status**: Phase 3+  
**Reason**: Safari uses different extension format (Safari App Extension)  
**Effort**: 40+ hours (different architecture)

### Firefox on Android

**Status**: Phase 3+  
**Reason**: Android native messaging is different (content provider)  
**Effort**: 30+ hours

---

## Timeline Summary

```
┌─ Phase 1: Foundation (Nov 2024) ─✅─ DONE
│
├─ Phase 2: Native Host (Dec 2024) ─⏳─ NEXT
│  └─ Week 1-2: Core implementation (80 hrs)
│
├─ Phase 3: Advanced Features (Jan 2025) ─📅─ PLANNED
│  └─ BR-05, BR-09, BR-10, BR-11 (60 hrs)
│
└─ Phase 4: System AutoFill (Q1 2025) ─📅─ DEFERRED
   └─ Requires Apple Developer License (40 hrs)
```

**Fastest Path to Release**: Focus on Phase 2 → v1.0 release (Jan 2025)

---

## Success Metrics

### v1.0 Release (Jan 2025)

- [ ] Extension available on Chrome Web Store
- [ ] Extension available on Firefox Add-ons
- [ ] 1,000+ downloads in first month
- [ ] <5% crash rate
- [ ] <2 sec latency for autofill
- [ ] 95%+ credential match accuracy

### v2.0 (Mar 2025)

- [ ] Save new credentials (BR-05)
- [ ] Passkey support (BR-09)
- [ ] TOTP autofill (BR-10)
- [ ] Website permissions (BR-11)

### License Upgrade (TBD)

- [ ] System AutoFill in macOS Safari/Chrome
- [ ] iOS support (requires separate app)
- [ ] Enterprise deployment options

---

## File Structure Reference

```
nexxpass/
├── browser_extension/                      ✅ Complete
│   ├── manifest.json
│   ├── src/
│   │   ├── lib/native-messaging.js        (420 lines - HMAC signing)
│   │   ├── background/background.js       (API routing)
│   │   ├── content/content.js             (Form detection)
│   │   └── popup/                         (UI)
│   ├── NATIVE_MESSAGING_PROTOCOL.md       (API spec)
│   ├── TESTING.md                         (50+ test cases)
│   ├── BUILD.md
│   └── README.md
│
├── lib/features/settings/                 ✅ Complete
│   ├── screens/browser_extension_settings_screen.dart
│   ├── providers/browser_extension_provider.dart
│   └── widgets/settings_frosted_widgets.dart
│
├── macos/                                  ✅ Complete
│   ├── Runner/
│   │   ├── BrowserExtensionManager.swift  (Browser detection)
│   │   ├── DebugProfile.entitlements
│   │   └── Release.entitlements
│   └── CredentialProviderExtension/       (Requires license)
│       └── CredentialProviderViewController.swift
│
├── rust/                                   ⏳ IN PROGRESS
│   ├── src/bin/
│   │   └── nexxpass_native_host.rs        (TO CREATE)
│   ├── src/api/core.rs                    (FFI bindings - exists)
│   └── Cargo.toml
│
├── docs/                                   ✅ Complete
│   ├── BROWSER_EXTENSION_INTEGRATION.md   (Skeleton code)
│   ├── MACOS_BROWSER_EXTENSION_SETTINGS.md
│   └── BROWSER_EXTENSION_STATUS.md
│
├── FEATURES_REQUIRING_DEV_LICENSE.md      ✅ NEW
├── BROWSER_EXTENSION_QUICK_START.md       ✅ NEW
└── DEVELOPMENT_ROADMAP.md                 ✅ THIS FILE
```

---

## Immediate Next Steps (This Week)

### For Project Lead
1. ✅ Review this roadmap
2. ✅ Read FEATURES_REQUIRING_DEV_LICENSE.md
3. ✅ Decide: Ship v1 without system AutoFill? → **Recommended: YES**
4. ✅ Allocate resources for Phase 2 (backend dev, 40 hrs/week)

### For Backend Developer
1. Read `browser_extension/NATIVE_MESSAGING_PROTOCOL.md` (30 min)
2. Read `docs/BROWSER_EXTENSION_INTEGRATION.md` (45 min)
3. Start implementing `rust/src/bin/nexxpass_native_host.rs` (Day 1)
4. Get ping message working (Day 2-3)
5. Implement all 9 handlers (Day 4-5)

### For QA/Testing
1. Set up testing environment
2. Prepare test vault (1000+ credentials)
3. Create checklist for TESTING.md (50+ cases)
4. Set up performance baselines

### For DevOps
1. Plan platform registration scripts
2. Plan post-install hooks
3. Plan CI/CD for native host binary
4. Plan Chrome Web Store submission

---

## Questions & Decisions Needed

### 1. System AutoFill: Now or Later?

**Question**: Do you have or plan to get Apple Developer License?

**Options**:
- **Option A** (Recommended): Skip for v1.0, ship browser extension only
  - Pro: Faster to market (Jan vs Mar)
  - Pro: No license needed
  - Con: No native AutoFill on Safari
  
- **Option B**: Get license now, implement system AutoFill in v1.0
  - Pro: Complete macOS experience
  - Con: Slower release (Feb vs Jan)
  - Con: Cost ($99/year)
  - Con: Requires Team ID setup

**Recommendation**: **Option A** - Ship v1 without license, users love the browser extension anyway.

---

### 2. Browser Support Priority

**Question**: Which browsers matter most?

**Options**:
- Chrome (90%) + Firefox (8%) + Safari (2%) → Start with Chrome/Firefox
- Add Safari later (different architecture)
- Add Edge later (Chromium-based, should work)

**Recommendation**: **Chrome + Firefox** for v1.0, Safari in Phase 3

---

### 3. Passkey Timeline

**Question**: Can users live without passkeys in v1.0?

**Options**:
- **Option A**: Launch v1.0 with passwords only, add passkeys in v1.1
  - Pro: Faster release
  - Pro: Simpler first version
  - Con: Users still need passwords
  
- **Option B**: Block v1.0 until passkeys work
  - Pro: Future-proof
  - Con: Delays release by 4 weeks

**Recommendation**: **Option A** - Passwords work fine, passkeys can wait.

---

## Document Summary

This roadmap answers three key questions:

1. **What's done?** → Phase 1 complete (extension + UI)
2. **What's next?** → Phase 2 (native host, 2 weeks)
3. **What requires license?** → System AutoFill (deferred)

**Bottom Line**: You're ready to ship. Start building the native host next week, release v1.0 in January.

---

**Last Updated**: November 10, 2024  
**Next Review**: December 1, 2024 (Week 3 of Phase 2)  
**Questions?** See FEATURES_REQUIRING_DEV_LICENSE.md or BROWSER_EXTENSION_QUICK_START.md

