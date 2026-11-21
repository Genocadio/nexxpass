# NexxPass Browser Extension - Quick Start Guide

## For Users Without Developer License

This guide covers setting up the **NexxPass browser extension** (Chrome/Firefox) without the macOS developer license. This works perfectly for password autofill and credential management—you just can't use the native macOS AutoFill yet.

---

## What You Can Do Now ✅

- [x] Install NexxPass extension in Chrome or Firefox
- [x] Search and autofill passwords from vault
- [x] Generate new passwords
- [x] Save new credentials
- [x] Support multiple accounts per website
- [x] View vault lock/unlock status in the extension
- [x] Manage browser extension permissions in NexxPass settings

## What's Disabled Without License ❌

- [ ] System AutoFill in Safari/Chrome (requires `com.apple.developer.authentication-services.autofill-credential-provider` entitlement)
- [ ] Application groups data sharing (requires `com.apple.security.application-groups` entitlement)
- [ ] Native macOS credential provider extension

**But don't worry**: The browser extension works great on its own!

---

## Installation Steps

### Step 1: Launch NexxPass Desktop App

Open NexxPass on macOS. The app must be running for the browser extension to communicate with your vault.

### Step 2: Enable Browser Extension Support

1. Open NexxPass settings
2. Go to **"Settings" → "Browser Extension"**
3. Toggle **"Enable browser autofill"** to ON
4. You should see status: "Native Messaging Host: Connected"

### Step 3: Install the Extension (Chrome)

#### Option A: Load as Unpacked (Development)

```bash
# 1. Clone or get the extension files
git clone <nexxpass-repo>
cd nexxpass/browser_extension

# 2. Open Chrome
open -a "Google Chrome"

# 3. Go to chrome://extensions/
# 4. Enable "Developer mode" (top right)
# 5. Click "Load unpacked"
# 6. Select the "browser_extension" folder
# 7. Copy the Extension ID that appears (you'll need this)
```

#### Option B: Install from Chrome Web Store (v1.0+)

When v1.0 is released, you can install directly:
- Open Chrome
- Go to Chrome Web Store
- Search for "NexxPass"
- Click "Add to Chrome"

### Step 4: Configure Extension Permissions

After loading the extension:

1. **Copy your Extension ID**
   - In `chrome://extensions/`, find the NexxPass extension
   - Copy the ID (looks like: `abcdefghijklmnopqrstuvwxyzabcdef`)

2. **Update the manifest.json** (development only)
   ```json
   "externally_connectable": {
     "ids": ["YOUR_EXTENSION_ID_HERE"]
   }
   ```

3. **In NexxPass Settings**, the extension should now appear in "Connected Browsers"

### Step 5: Install the Extension (Firefox)

#### Option A: Load Temporarily (Development)

```bash
# 1. Go to about:debugging#/runtime/this-firefox
# 2. Click "Load Temporary Add-on"
# 3. Select the manifest.json from browser_extension/
# 4. Extension loads with a temporary ID
```

#### Option B: Package as XPI

```bash
cd browser_extension
zip -r nexxpass-extension.xpi * -x "*.git*" "*.md"

# Then go to about:addons and drag the .xpi onto the page
```

---

## How It Works: Architecture

```
┌─────────────────────────────────────────────────┐
│         Browser (Chrome / Firefox)              │
├─────────────────────────────────────────────────┤
│                                                 │
│  ┌──────────────────────────────────────────┐  │
│  │     NexxPass Extension                   │  │
│  ├──────────────────────────────────────────┤  │
│  │ Popup (Search & Autofill UI)             │  │
│  │ Content Script (Detect password forms)   │  │
│  │ Background Worker (Message routing)      │  │
│  └──────────────────────────────────────────┘  │
│            ↓ Native Messaging                   │
├─────────────────────────────────────────────────┤
│    NexxPass Desktop App (macOS)                │
├─────────────────────────────────────────────────┤
│                                                 │
│  ┌──────────────────────────────────────────┐  │
│  │    Native Messaging Host (Rust)          │  │
│  │ - Validates HMAC-SHA256 signatures       │  │
│  │ - Manages sessions                       │  │
│  │ - Calls vault APIs                       │  │
│  └──────────────────────────────────────────┘  │
│            ↓ FFI                                │
│  ┌──────────────────────────────────────────┐  │
│  │    NexxPass Rust Core                    │  │
│  │ - Vault encryption/decryption            │  │
│  │ - Domain matching                        │  │
│  │ - Credential search                      │  │
│  │ - Password generation                    │  │
│  └──────────────────────────────────────────┘  │
│            ↓ File I/O                          │
│  ┌──────────────────────────────────────────┐  │
│  │    Vault File (Encrypted)                │  │
│  └──────────────────────────────────────────┘  │
│                                                 │
└─────────────────────────────────────────────────┘
```

### Message Flow (Example: Google Login)

1. **User visits**: google.com
2. **Content script detects**: Username and password fields
3. **User clicks**: NexxPass icon in popup
4. **Extension popup opens**: Shows matching credentials from vault
5. **User selects**: "john@gmail.com" entry
6. **Extension sends** (signed with HMAC-SHA256):
   ```json
   {
     "action": "fill",
     "params": {
       "username": "john@gmail.com",
       "password": "secure_password_123"
     },
     "timestamp": "2024-11-10T14:30:45.123Z",
     "nonce": "abc123def456...",
     "signature": "hmac_sha256_hex_encoded..."
   }
   ```
7. **Native Host validates**: Signature, timestamp, nonce
8. **Native Host returns**: Vault sends credentials
9. **Extension autofills**: Username and password fields
10. **User presses**: Enter to login

---

## Troubleshooting

### Issue: Extension Not Showing in Settings

**Solution**:
```
1. Ensure NexxPass desktop app is running
2. Check: Settings → Browser Extension → toggle is ON
3. Restart Chrome/Firefox
4. Check the extension has permission to access localhost
5. Look in browser console (F12) for errors
```

### Issue: "Native Messaging Host Not Installed"

**This is NORMAL during development!** The message means:
- NexxPass desktop app is running ✅
- But the native messaging host binary isn't registered yet
- This gets set up when installing the native host (Phase 2)

**For now**: The settings screen is just showing the status. The extension still works if the desktop app is running.

### Issue: Extension Can't Find My Credentials

**Check**:
1. Vault is unlocked in NexxPass desktop app
2. Domain in credential matches website (e.g., `github.com` for github.com)
3. Check extension popup console for errors
4. Try searching manually in the popup

### Issue: "HMAC Signature Validation Failed"

**This is a security check**. Means:
- Extension and desktop app are out of sync
- Try restarting both
- Ensure both are running the same version

If it persists:
```
Check logs: ~/Library/Logs/NexxPass/
Look for "signature_validation_failed" entries
```

### Issue: Extension Hangs When Searching

**Solution**:
```
1. Check NexxPass desktop app is still running
2. Press Escape to cancel the search
3. Wait 30 seconds (request timeout)
4. Try again
```

---

## Features: What Works in v1.0

| Feature | Status | Notes |
|---------|--------|-------|
| **Search vault** | ✅ Ready | Full-text search in popup |
| **Autofill password** | ✅ Ready | Form detection + fill |
| **Autofill username** | ✅ Ready | Searches by domain |
| **Generate password** | ✅ Ready | Custom length/rules |
| **Save new credential** | 🔄 Coming | Form submission detection |
| **Passkey support** | 🔄 Coming | WebAuthn integration |
| **TOTP autofill** | 🔄 Coming | 2FA code generation |
| **Domain warnings** | ✅ Ready | Shows if domain doesn't match |
| **Multiple accounts** | ✅ Ready | Disambiguate per website |
| **Lock/unlock status** | ✅ Ready | Shows in popup badge |
| **Session timeout** | ✅ Ready | 15-min auto-lock |
| **System AutoFill** | ❌ License | Requires Apple dev account |

---

## Security Model

### How Your Data Stays Secure

1. **Passwords never leave the desktop**
   - Only credentials matching the current domain are sent
   - Passwords are decrypted only when user approves

2. **HMAC-SHA256 Authentication**
   - Every message from extension is signed with a session key
   - Desktop app validates signature before accessing vault
   - Prevents rogue apps from spoofing the extension

3. **Session Key Management**
   - Session key derived from vault master key after unlock
   - Key is stored only in memory (never on disk)
   - Auto-locks after 15 minutes of inactivity
   - New unlock required = new session key

4. **Replay Protection**
   - Every message includes timestamp + nonce
   - Desktop app rejects messages older than 5 minutes
   - Prevents attacker from replaying old messages

5. **Domain Matching**
   - Vault credentials are filtered by domain
   - e.g., "github.com" credentials don't appear for "github.io"
   - Matching done in desktop app (trusted code), not extension

### Permissions Requested by Extension

```json
{
  "permissions": [
    "nativeMessaging",      // Talk to desktop app
    "activeTab",            // Know current website
    "scripting",            // Inject form detection code
    "webRequest"            // Detect form submissions (future)
  ],
  "host_permissions": [
    "<all_urls>"            // Works on all websites (safe: no data sent)
  ]
}
```

**Why `<all_urls>`?**
- Extension needs to inject form detection on any website
- But data is ONLY sent when user explicitly clicks "autofill"
- No background tracking or data collection

---

## Keyboard Shortcuts

| Shortcut | Action | Platform |
|----------|--------|----------|
| `Cmd+Shift+Y` | Open extension popup | macOS Chrome |
| `Ctrl+Shift+Y` | Open extension popup | Linux/Windows Chrome |
| `Cmd+Shift+L` | Open extension popup | macOS Firefox |
| `Escape` | Close popup | All |
| `Enter` | Fill selected credential | All |
| `Cmd+K` | Focus search box | macOS |
| `Ctrl+K` | Focus search box | Linux/Windows |

---

## Next Steps

### For Users
1. ✅ Install extension (this guide)
2. ⏳ Wait for v1.0 release (native host implementation)
3. ⏳ Optional: Get Apple dev license for system AutoFill

### For Developers

If you want to help with development:

1. **Review the protocol** (30 min)
   - Read: `browser_extension/NATIVE_MESSAGING_PROTOCOL.md`
   - Understand: Message format, error codes, auth model

2. **Test the extension** (1 hour)
   - Follow: `browser_extension/TESTING.md`
   - Run: 50+ test cases

3. **Implement native host** (40+ hours)
   - Start with: `docs/BROWSER_EXTENSION_INTEGRATION.md`
   - Build: Rust binary that validates signatures and accesses vault
   - Test with: Simple `ping` message first

---

## Getting Help

### Documentation Files
- `NATIVE_MESSAGING_PROTOCOL.md` - Message format & API
- `TESTING.md` - Test cases & debugging
- `BUILD.md` - Build & packaging instructions
- `DEPLOYMENT.md` - App Store distribution

### Common Questions

**Q: Do I need a developer license?**
A: Not for the browser extension! Only for native macOS AutoFill.

**Q: Will this work with 1Password/LastPass?**
A: No, it only works with NexxPass vault. But you can still use both simultaneously.

**Q: Is the extension safe?**
A: Yes! HMAC-SHA256 signing + session keys + domain filtering prevent unauthorized access.

**Q: Can you see my passwords?**
A: No. Passwords are only decrypted on your desktop when you explicitly autofill. No telemetry or tracking.

**Q: Does the extension work offline?**
A: No, desktop app must be running and connected. But no internet required—it's all local.

---

## Version History

- **v1.0** (Expected Jan 2025)
  - Core autofill (BR-01 through BR-08, BR-12)
  - Password generation
  - Credential search
  - Domain matching
  - Session management

- **v1.1** (Expected Feb 2025)
  - Save new credentials (BR-05)
  - Passkey support - WebAuthn (BR-09)
  - TOTP autofill (BR-10)

- **v2.0** (Expected Q2 2025)
  - Website-specific permissions (BR-11)
  - System AutoFill on macOS (requires license)
  - Safari support (requires separate extension)
  - Performance optimizations for large vaults

---

## License

NexxPass Browser Extension © 2024-2026 NexxServe. Licensed under the MIT License — see the [LICENSE](LICENSE) file in the repository root.

---

**Last Updated**: November 2024
**Status**: Ready for development
**Contributing**: See CONTRIBUTING.md for guidelines

---

## Next Page: Installation on Different Platforms

Want platform-specific instructions? See:
- [Chrome Installation Guide](./docs/CHROME_SETUP.md)
- [Firefox Installation Guide](./docs/FIREFOX_SETUP.md)
- [macOS Specific Setup](./docs/MACOS_SETUP.md)
