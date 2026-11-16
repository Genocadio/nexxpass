# Features Requiring macOS Developer License

## Summary

Your NexxPass macOS app has **2 major features** that require an Apple Developer Program membership ($99/year). Both are currently **disabled** in the codebase.

---

## 1. AutoFill/Credential Provider Extension (DISABLED ❌)

### What It Is
The native macOS AutoFill feature that lets users fill passwords directly in Safari, Chrome, and other browsers without the app UI.

### Where It's Disabled
- **File**: `macos/CredentialProviderExtension/NexxPassCredentialProvider.entitlements`
- **Lines 7-14**: Entitlements commented out with `<!-- DISABLED: Requires developer license -->`

### Required Entitlements (currently disabled)
```xml
<key>com.apple.developer.authentication-services.autofill-credential-provider</key>
<true/>
<key>com.apple.security.application-groups</key>
<array>
    <string>group.com.nexxserve.nexxpass</string>
</array>
```

### Why It's Needed
- `autofill-credential-provider`: Apple's special entitlement to hook into system autofill
- `application-groups`: Allows the main app and the extension to share a sandboxed container

### Code Impact
**Location**: `macos/CredentialProviderExtension/CredentialProviderViewController.swift`
- Class: `CredentialProviderViewController : ASCredentialProviderViewController`
- Method: `prepareCredentialList()` - searches vault for matching credentials
- Method: `provideCredential()` - fills password or passkey
- App Group Container: `group.com.nexxserve.nexxpass` (lines 70-74)

**Status**: Full implementation exists but **non-functional** without the entitlement.

---

## 2. Application Groups Sharing (DISABLED ❌)

### What It Is
A mechanism for the main app and extensions (including the credential provider) to share data via a common sandboxed container.

### Where It's Disabled
- **File 1**: `macos/Runner/Release.entitlements` (lines 11-16)
- **File 2**: `macos/Runner/DebugProfile.entitlements` (lines 15-20)

### Required Entitlement (currently disabled)
```xml
<key>com.apple.security.application-groups</key>
<array>
    <string>group.com.nexxserve.nexxpass</string>
</array>
```

### Code Impact
**Location**: `macos/Runner/MainFlutterWindow.swift` (lines 358-386)
- Class: `MacOSAutofillHandler` 
- Method: `sharedContainerDirectory()` - tries to access `group.com.nexxserve.nexxpass`
- Status: Will **fail silently** or throw error without the entitlement

---

## What You CAN Do Without a Dev License ✅

### 1. Browser Extension (Chrome/Firefox)
- ✅ Full browser extension with native messaging
- ✅ Popup UI for password search & autofill
- ✅ Form detection and auto-fill detection
- ✅ Native messaging to desktop app (via HTTP local socket or stdin/stdout)
- ✅ Password generation
- ✅ Credential search

**No special license needed** - works as a standard Chrome/Firefox extension.

---

## How to Disable AutoFill Features for Now

### Option A: Minimal (Keep code, just disable)
Already done ✅ - Entitlements are commented out, code will simply not execute the AutoFill UI when app runs.

### Option B: Remove Code Entirely
If you want to clean up and remove credential provider code:

```bash
# 1. Delete the extension target (not recommended unless you really need space)
rm -rf macos/CredentialProviderExtension

# 2. Remove from Xcode project:
# - Open macos/Runner.xcodeproj
# - Right-click "CredentialProviderExtension" target
# - Delete → Remove Reference
```

**Recommendation**: Keep the code as-is. It's good to have the implementation ready for when you get the license.

---

## Future: Passkeys Without macOS Native AutoFill

### Your Question: "Can I use passkeys with KeePass DX mode instead of macOS native?"

**Short Answer**: Yes, absolutely!

### Browser Extension Passkey Flow (No License Needed)
```
User wants to sign up with passkey at GitHub.com
                    ↓
1. Website shows "Sign in with passkey" button
2. Browser detects WebAuthn request
3. NexxPass extension intercepts (content script)
4. Extension shows passkey modal: "Use KeePass stored key?"
5. User approves
6. Extension calls WebAuthn API with private key
7. Website verifies signature, user logged in
```

### Two Approaches:

#### Approach A: Pure Browser Extension (Simpler, Recommended for v1)
- **Storage**: KeePass (via native messaging)
- **UI**: Extension popup
- **Authentication**: WebAuthn API in browser
- **License Needed**: ❌ None
- **Works on**: Windows, macOS, Linux (any browser)
- **Implementation**:
  1. Store passkey private key in KeePass vault
  2. Extension calls native host (your Rust app) to retrieve key
  3. Native host retrieves from vault (Rust core)
  4. Extension uses `navigator.credentials.create()` / `navigator.credentials.get()`
  5. Browser handles the actual cryptography

#### Approach B: macOS Native AutoFill with Passkeys (Requires License)
- **Storage**: macOS Keychain + app container
- **UI**: System AutoFill (native modal)
- **Authentication**: ASCredentialProviderViewController
- **License Needed**: ✅ Yes ($99/year Apple Developer)
- **Works on**: macOS only
- **Advantage**: Seamless OS-level integration

### Recommendation for v1.0
**Use Approach A** (browser extension only):
- ✅ No license required
- ✅ Works on all platforms (Windows/Mac/Linux)
- ✅ Users already expect extension popups
- ✅ KeePass integration is straightforward
- ⏱️ Faster to market

Then migrate to Approach B when you get the dev license.

---

## Your Project Spec: Feedback

Your spec is **excellent** and very well structured. Here's my assessment:

### ✅ Strengths
1. **Clear architecture** - Manifest V3, native messaging, clean separation
2. **Security-first** - HMAC-SHA256, replay protection, session management
3. **Realistic requirements** - 12 features, prioritized clearly (Critical/High/Optional)
4. **Proper scope** - Phase 1 (core autofill), Phase 2 (passkeys/TOTP), Phase 3+ (advanced)
5. **Good risk awareness** - BR-09 (passkeys) marked as "separate phase" (correct!)

### ⚠️ Notes & Adjustments

#### For v1.0 (Before License)
```
BR-01: ✅ Connect to existing password manager     [Critical]
BR-02: ✅ Detect username and password fields     [Critical]
BR-03: ✅ Find matching credentials by website     [Critical]
BR-04: ✅ User-approved autofill                   [Critical]
BR-05: 🔄 Save new or changed credentials         [High] - Doable but needs form detection
BR-06: ✅ Generate passwords                       [High]
BR-07: ✅ Search vault entries                     [High]
BR-08: ✅ Support multiple accounts per website   [High] - with UI refinement
BR-09: ✅ Passkey support (browser API only)      [High] - No license needed via Approach A
BR-10: 🔄 TOTP autofill                           [Optional] - Needs TOTP extraction
BR-11: ❌ Website-specific permissions            [High] - Need permissions UI + storage
BR-12: ✅ Lock/unlock status                      [Critical]
```

#### Priority Adjustment for v1.0 (No License)
1. **Do first** (Week 1-2): BR-01-04, BR-06-07, BR-12 (core autofill flow)
2. **Do next** (Week 3): BR-05 (save), BR-08 (multiple accounts UI)
3. **Do after v1.0** (Phase 2): BR-09 (passkeys - see Approach A above), BR-10 (TOTP), BR-11 (permissions)

#### Security Additions I'd Suggest
- **Signature Validity Window**: 5-min (you mentioned, good)
- **Nonce Deduplication**: Use bloom filter if many requests (Rust core)
- **IP Whitelisting**: Only localhost `127.0.0.1:PORT` (already implied)
- **Rate Limiting**: 10 attempts/min per extension process (prevent brute force)
- **Audit Log**: Every autofill logged to Rust vault (compliance + debugging)

#### Browser Support Expansion
- ✅ Chrome 90+, Firefox 88+ in v1.0
- 🔄 Firefox on Android (Phase 2) - uses similar native messaging
- 🔄 Safari (Phase 3+) - different model, requires Safari App Extension
- ⏸️ Edge (Phase 3+) - Chromium-based, likely works, needs testing

---

## Timeline Estimate (No License)

```
Phase 1: Browser Extension (Weeks 1-4)
  ├─ Week 1: Core autofill (BR-01-04, BR-12)          [40 hrs]
  ├─ Week 2: Generate + Search (BR-06-07)             [20 hrs]
  ├─ Week 3: Save credentials (BR-05)                 [20 hrs]
  └─ Week 4: Polish + testing                         [20 hrs]
  
Phase 2: Advanced Features (Weeks 5-8)
  ├─ Week 5: Passkey support (browser API)            [30 hrs]
  ├─ Week 6: TOTP autofill                            [15 hrs]
  └─ Week 7: Website permissions UI                   [25 hrs]

Total without License: ~170 hours (4-5 months solo)
```

---

## To Summarize

### What You Have Now
- ✅ Full credential provider code (ready for license)
- ✅ Browser extension code (ready to use now)
- ✅ macOS settings UI for browser extensions (ready)
- ✅ Native messaging protocol (ready)

### What Needs Dev License
- ❌ AutoFill in Safari/Chrome via system autofill
- ❌ Application groups entitlement for sandboxed sharing

### What Works Without License
- ✅ Browser extension (Chrome/Firefox)
- ✅ Passkeys via WebAuthn API
- ✅ Everything in your spec except system AutoFill

### Next Step
Implement the **native messaging host** (Rust) to connect extension ↔ vault. This is the critical piece that makes everything work.

---

## File Summary

| File | Feature | Status |
|------|---------|--------|
| `CredentialProviderViewController.swift` | macOS AutoFill | Implemented, **disabled** (license needed) |
| `NexxPassCredentialProvider.entitlements` | AutoFill entitlements | **Commented out** |
| `Release.entitlements` | App groups (main app) | **Commented out** |
| `DebugProfile.entitlements` | App groups (debug) | **Commented out** |
| `BrowserExtensionSettingsScreen.dart` | Browser extension UI | Ready to use ✅ |
| `browser_extension/` | Extension code | Ready to use ✅ |
