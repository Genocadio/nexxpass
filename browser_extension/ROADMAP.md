# NexxPass Browser Extension - Roadmap

## Phase 1: Foundation ✅ COMPLETE (Nov 2024)

### Architecture & Protocol
- [x] Design browser extension architecture
- [x] Design native messaging protocol (HMAC-SHA256)
- [x] Document security model
- [x] Plan phase 2-3 features

### Core Extension Code (MV3)
- [x] Manifest V3 setup (Chrome + Firefox)
- [x] Background service worker (state management)
- [x] Content script (form detection)
- [x] Popup UI with all layouts
- [x] Native messaging client library

### Required Features
- [x] BR-01: Native messaging connection ✅
- [x] BR-02: Login form detection ✅
- [x] BR-03: Credential search by domain ✅
- [x] BR-04: User-approved autofill ✅
- [x] BR-06: Password generation ✅
- [x] BR-07: Full vault search ✅
- [x] BR-12: Lock/unlock status ✅

### Documentation
- [x] NATIVE_MESSAGING_PROTOCOL.md (API spec)
- [x] BROWSER_EXTENSION_INTEGRATION.md (server setup)
- [x] README.md (user guide)
- [x] BUILD.md (deployment)
- [x] TESTING.md (test suite)
- [x] QUICKSTART.md (dev guide)

### Deliverables
- **3,900+ lines** of clean, documented code
- **1:1 ready-to-code** native host specification
- **Complete test suite** with 50+ test cases
- **Multi-platform support** (Chrome, Firefox, Windows, macOS, Linux)

---

## Phase 2: Integration & Advanced Features (Dec 2024 - Jan 2025)

### Server-Side (Native Host)
- [ ] Implement `nexxpass_native_host.rs` binary
  - [ ] HMAC-SHA256 signature validation
  - [ ] Session management (15-min timeout)
  - [ ] FFI bridge to Rust core
  - [ ] Audit logging
- [ ] Platform-specific registration
  - [ ] macOS: `/Applications/NexxPass.app/...`
  - [ ] Linux: `~/.config/google-chrome/...`
  - [ ] Windows: `%LOCALAPPDATA%\Google\Chrome\...`
- [ ] Vault state sharing (with Flutter app)

### Extension Features
- [x] BR-05: Save new credentials
  - [ ] Detect form submission
  - [ ] Capture username/password
  - [ ] Offer to save prompt
  - [ ] Save to vault via native host
- [ ] BR-08: Support multiple accounts per site
  - [x] Already in code, just needs testing
- [ ] BR-11: Website-specific permissions
  - [ ] Domain allow/block list
  - [ ] Per-domain autofill settings
  - [ ] Remember user choices

### Advanced Security
- [ ] Rate limiting on unlock attempts
- [ ] Anomaly detection (unusual access patterns)
- [ ] Full audit logging
- [ ] Permissions review UI

### Testing & QA
- [ ] Full end-to-end testing
  - [ ] All 50+ test cases (see TESTING.md)
  - [ ] Cross-browser (Chrome, Firefox)
  - [ ] All platforms (Windows, macOS, Linux)
- [ ] Performance testing
  - [ ] Large vault (1000+ credentials)
  - [ ] Memory usage
  - [ ] CPU usage
- [ ] Security audit
  - [ ] Signature validation
  - [ ] Session management
  - [ ] XSS prevention

### Beta Release
- [ ] Load testing
- [ ] User feedback (internal)
- [ ] Bug fixes from beta
- [ ] Version 1.0 release

---

## Phase 3: Passkeys & Modern Auth (Feb - Mar 2025)

### Passkey Support (BR-09)
- [ ] WebAuthn ceremony implementation
  - [ ] Registration flow
  - [ ] Authentication flow
  - [ ] Challenge handling
- [ ] Browser native WebAuthn support
  - [ ] Chrome: Native support
  - [ ] Firefox: Native support
  - [ ] Platform authenticators (Touch ID, Windows Hello, etc.)
- [ ] Storage model
  - [ ] Public key + credential ID in vault
  - [ ] Private key: NEVER stored
- [ ] UI for passkey management
  - [ ] Register new passkey
  - [ ] View registered passkeys
  - [ ] Delete passkey

### TOTP Support (BR-10)
- [ ] TOTP field detection
  - [ ] Recognize OTP input fields
  - [ ] Time-based one-time password generation
- [ ] Auto-fill TOTP codes
  - [ ] Clipboard copy + auto-clear after 30 sec
  - [ ] Manual entry option
- [ ] TOTP backup codes
  - [ ] Store encrypted in vault
  - [ ] Recovery access

### Website Permissions (BR-11)
- [ ] Granular permission model
  - [ ] Always autofill / Ask every time / Never
  - [ ] Per-domain settings
  - [ ] Global defaults
- [ ] Permission UI
  - [ ] Grant/deny prompts
  - [ ] Permission management page
- [ ] Privacy controls
  - [ ] User can see which sites accessed vault
  - [ ] Revoke access from specific sites

---

## Phase 4: Polish & Ecosystem (Apr - May 2025)

### Cross-Browser Sync
- [ ] Share credentials between Chrome and Firefox extensions
- [ ] Optional cloud sync (encrypted)
- [ ] Conflict resolution

### Firefox Add-ons Store
- [ ] Official release on Mozilla Add-ons
- [ ] Proper permissions justification
- [ ] Privacy policy for store

### Chrome Web Store
- [ ] Official release on Chrome Web Store
- [ ] Store listing optimization
- [ ] User reviews & ratings

### Options Page
- [ ] Advanced settings UI
- [ ] General settings
  - [ ] Auto-lock timeout
  - [ ] Autofill behavior
  - [ ] Clipboard auto-clear
- [ ] Security settings
  - [ ] Master password change
  - [ ] Session timeout
- [ ] About & help
  - [ ] Version info
  - [ ] Support links
  - [ ] Changelog

### Accessibility & Localization
- [ ] A11y audit (WCAG 2.1)
- [ ] Screen reader support
- [ ] Keyboard navigation
- [ ] i18n: English, Spanish, German, French, Chinese

### Community & Support
- [ ] Documentation site
- [ ] Video tutorials
- [ ] FAQ
- [ ] Community forum
- [ ] Bug bounty program

---

## Feature Comparison Matrix

| Feature | Phase | Status | Priority | Notes |
|---------|-------|--------|----------|-------|
| **Foundation** | | | | |
| Native messaging | 1 | ✅ | Critical | HMAC-SHA256 auth |
| Form detection | 1 | ✅ | Critical | Works on SPAs |
| Autofill | 1 | ✅ | Critical | Core feature |
| Vault status | 1 | ✅ | High | Lock/unlock indicator |
| Password generator | 1 | ✅ | High | Client ready |
| Credential search | 1 | ✅ | High | Domain + query |
| **Management** | | | | |
| Save credentials | 2 | 📋 | High | Detect form submit |
| Multiple accounts/site | 2 | 📋 | High | Already coded |
| Website permissions | 2 | 📋 | High | Domain allow/block |
| Audit logging | 2 | 📋 | High | Security trail |
| **Modern Auth** | | | | |
| Passkey registration | 3 | 📋 | High | WebAuthn protocol |
| Passkey authentication | 3 | 📋 | High | Browser native |
| TOTP autofill | 3 | 📋 | Medium | Time-based codes |
| TOTP backup codes | 3 | 📋 | Medium | Recovery |
| **Polish** | | | | |
| Options page | 4 | 📋 | Medium | Settings UI |
| Localization | 4 | 📋 | Medium | 5+ languages |
| Cross-browser sync | 4 | 📋 | Low | Chrome ↔ Firefox |
| Cloud sync | 4 | 📋 | Low | Optional, encrypted |
| Public release | 4 | 📋 | Critical | Store listings |

---

## Timeline

```
Nov 2024    Phase 1 ✅ (Architecture, core extension)
Dec 2024    Phase 2 (Native host, save credentials, testing)
Jan 2025    Phase 2 (Polish, beta release)
Feb 2025    Phase 3 (Passkeys, TOTP)
Mar 2025    Phase 3 (Finalize, v1.1 release)
Apr 2025    Phase 4 (Options page, stores)
May 2025    Phase 4 (i18n, public release)
```

---

## Development Estimates

| Phase | Effort | Team Size | Duration |
|-------|--------|-----------|----------|
| 1 (Foundation) | 80h | 1 person | 2 weeks ✅ |
| 2 (Integration) | 120h | 1-2 people | 4-6 weeks |
| 3 (Passkeys) | 100h | 1-2 people | 4 weeks |
| 4 (Polish) | 80h | 1 person | 4 weeks |
| **Total** | **380h** | **1-2** | **4 months** |

---

## Risk & Mitigation

| Risk | Impact | Mitigation |
|------|--------|-----------|
| Native host doesn't build | High | Start Phase 2 immediately, clear spec |
| Signature validation bugs | Critical | Extensive security testing |
| Cross-browser issues | Medium | Test early and often on both |
| Large vault performance | Medium | Implement pagination + caching |
| User adoption slow | Medium | Public marketing, good UX |
| Competitor action | Low | Focus on privacy/security differentiator |

---

## Success Metrics (v1.0)

- [ ] 500+ downloads in first month
- [ ] 4.5+ star rating on stores
- [ ] < 1% crash rate
- [ ] < 100ms form detection
- [ ] < 500ms credential search (1000+ items)
- [ ] Zero security breaches in beta
- [ ] 90%+ user retention at 30 days

---

## Post-Launch Roadmap

### v1.1 (Jun 2025)
- [ ] Performance improvements
- [ ] Additional browser support (Edge, Opera)
- [ ] Enhanced security features
- [ ] User feedback incorporation

### v1.2 (Q3 2025)
- [ ] Cloud sync (optional)
- [ ] Emergency access (share vault with trusted person)
- [ ] Advanced reporting (password health)
- [ ] API for third-party integrations

### v2.0 (Q4 2025)
- [ ] Biometric unlock (platform-native)
- [ ] Hardware key support (FIDO2 hardware tokens)
- [ ] Team vaults (shared credentials)
- [ ] Advanced threat detection

---

## Contributing

See main NexxPass repository for contribution guidelines.

Priority areas for contributors:
1. Phase 2 native host implementation
2. Test case implementation
3. Platform-specific fixes
4. Localization

---

**Last Updated**: November 10, 2024  
**Next Review**: December 1, 2024

