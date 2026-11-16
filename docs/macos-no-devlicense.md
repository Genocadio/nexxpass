# macOS Build Without Developer License

## Changes Made

The following developer-license-dependent features have been disabled for macOS builds:

### 1. **Application Groups Entitlement** (both Release & Debug)
- **File**: `macos/Runner/Release.entitlements`, `macos/Runner/DebugProfile.entitlements`
- **Key**: `com.apple.security.application-groups`
- **Purpose**: Shared container for inter-process communication between the main app and the Credential Provider extension
- **Status**: ✅ Disabled (commented out)

### 2. **Credential Provider Extension** 
- **File**: `macos/CredentialProviderExtension/NexxPassCredentialProvider.entitlements`
- **Keys**: 
  - `com.apple.developer.authentication-services.autofill-credential-provider`
  - `com.apple.security.application-groups`
- **Purpose**: Native macOS passkey support via `ASCredentialProviderViewController`
- **Status**: ✅ Disabled (commented out)

---

## Impact Assessment

### ❌ **Disabled Features**
- **Native macOS Credential Provider for Passkeys**: Users cannot use the native macOS passkey autofill in Safari or other applications
- **Inter-Process Communication**: The main app and credential provider extension cannot share vault data via app groups

### ✅ **Still Functional**
- All vault operations (create, unlock, lock, CRUD)
- Password autofill (via non-native clipboard-based fallback if implemented)
- Master password unlock
- Biometric-style unlock (via local keychain, not shared)
- UI menus and settings
- All encryption and security features
- Import/export functionality

---

## Passkey Support Without Developer License

You **can still support passkeys** without a developer license or native macOS APIs. Here are your options:

### Option 1: **Browser-Native WebAuthn** (Recommended)
The best approach for passkey support without special entitlements:

- **Safari, Chrome, Firefox** all support WebAuthn natively
- Users can authenticate with passkeys directly through their browser
- Your app doesn't need special platform APIs—the browser handles the security

**Implementation**:
1. Create a web page (or WebView) with WebAuthn ceremony logic
2. The browser uses the platform's native security features to sign challenges
3. Store the public key in your encrypted vault
4. Verify signatures in your Rust core

**Example flow**:
```
User → Your Web Page → Browser WebAuthn API → OS Security (Touch ID/Face ID/Passkey)
                           ↓
                    Signature returned → Rust Core verification
```

### Option 2: **KeePass DX Style** (Custom Implementation)
Implement the WebAuthn ceremony yourself in Rust without OS-level APIs:

- **Pros**: Full control, works offline
- **Cons**: More complex, doesn't use platform security features for signing
- **Use case**: Export passkeys, implement in software

**Architecture**:
1. Store passkey credentials (public key, credential ID) in encrypted vault
2. Browser sends challenge to your app
3. Your Rust core generates the authenticator response
4. Browser submits response to server

### Option 3: **Wait for Developer License**
When you eventually get a developer license, the existing code is already in place:
- `macos/CredentialProviderExtension/` has full implementation
- Simply uncomment entitlements and rebuild
- No code changes needed

---

## How to Restore Developer License Features

When you obtain a developer license:

1. **Restore Release entitlements**:
   ```xml
   <key>com.apple.security.application-groups</key>
   <array>
       <string>group.com.nexxserve.nexxpass</string>
   </array>
   ```

2. **Restore Credential Provider entitlements**:
   ```xml
   <key>com.apple.developer.authentication-services.autofill-credential-provider</key>
   <true/>
   <key>com.apple.security.application-groups</key>
   <array>
       <string>group.com.nexxserve.nexxpass</string>
   </array>
   ```

3. Rebuild and sign with your developer certificate
4. No code changes required—everything is already implemented

---

## Files Modified

- `macos/Runner/Release.entitlements` — Disabled app groups
- `macos/Runner/DebugProfile.entitlements` — Disabled app groups
- `macos/CredentialProviderExtension/NexxPassCredentialProvider.entitlements` — Disabled credential provider + app groups

## Files Not Modified (Still Functional)

- `macos/Runner/AppDelegate.swift` — Menu system fully operational
- `macos/Runner/MainFlutterWindow.swift` — UI/Flutter layers unaffected
- `rust/src/vault/fido2.rs` — Passkey core logic intact
- `lib/screens/passkey/` — Passkey ceremony logic intact

---

## Testing Recommendations

1. **Verify app launches** without entitlements errors
2. **Test vault operations**: Create, unlock, manage credentials
3. **Test UI menus**: All menu bar and dock actions should work
4. **Plan passkey strategy**: Choose how to support passkeys (Options 1-3 above)

