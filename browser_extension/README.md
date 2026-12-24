# NexxPass Browser Extension

A secure browser extension for Chrome and Firefox that integrates with the NexxPass desktop password manager. Provides seamless credential autofill, search, and password generation.

## Features

- **BR-01**: Secure communication with NexxPass desktop app via native messaging
- **BR-02**: Automatic login form detection and field analysis
- **BR-03**: Credential search by domain or query string
- **BR-04**: User-approved credential autofill
- **BR-05**: Save new or updated credentials (Phase 2)
- **BR-06**: Password generation through NexxPass
- **BR-07**: Full vault search and metadata viewing
- **BR-08**: Support for multiple accounts per website
- **BR-09**: Passkey support via WebAuthn (Phase 2)
- **BR-10**: TOTP autofill (Phase 2)
- **BR-11**: Website-specific permissions and domain rules
- **BR-12**: Vault lock/unlock status and connection monitoring

## Architecture

```
┌─────────────────────────────────────────┐
│      Browser (Chrome / Firefox)         │
│  ┌──────────────────────────────────┐  │
│  │  NexxPass Browser Extension      │  │
│  │  ┌────────────┐  ┌────────────┐ │  │
│  │  │   Popup    │  │  Content   │ │  │
│  │  │   (UI)     │  │  Script    │ │  │
│  │  └────┬───────┘  └────┬───────┘ │  │
│  │       └──────┬─────────┘         │  │
│  │              │                   │  │
│  │     ┌────────▼──────────┐       │  │
│  │     │ Background Worker │       │  │
│  │     │ (orchestration)   │       │  │
│  │     └────────┬──────────┘       │  │
│  └────────────┬──────────────────┬──┘
│               │                  │
│    ┌──────────▼───────┐    ┌─────▼──────┐
│    │ Native Messaging │    │ Storage    │
│    │    Client        │    │  (Chrome)  │
│    └──────────┬───────┘    └────────────┘
│               │
└───────────────┼──────────────────────────┐
                │ Native IPC (stdio)        │
┌───────────────▼──────────────────────────┐
│    NexxPass Desktop Application          │
│  ┌──────────────────────────────────┐   │
│  │  Native Messaging Host           │   │
│  │  (validates HMAC, relays to FFI) │   │
│  └──────────────┬───────────────────┘   │
│                 │                       │
│  ┌──────────────▼───────────────────┐   │
│  │  Rust Core (FFI Bridge)          │   │
│  │  ┌──────────────────────────┐    │   │
│  │  │ domain_matches()         │    │   │
│  │  │ searchCredentials()      │    │   │
│  │  │ unlockVault()            │    │   │
│  │  │ fillCredential()         │    │   │
│  │  │ saveCredential()         │    │   │
│  │  └──────────────────────────┘    │   │
│  └──────────────────────────────────┘   │
└─────────────────────────────────────────┘
```

## Installation (Development)

### Prerequisites
- Node.js 16+ and npm
- Chrome 90+ or Firefox 142+
- NexxPass desktop app installed and running

### Setup

```bash
# Clone the repo
cd nexxpass/browser_extension

# Install dependencies (if any)
npm install

# Build extension (currently no build step needed for MV3)
# Files are served as-is
```

### Load Extension

#### Chrome
1. Open `chrome://extensions/`
2. Enable "Developer mode" (top right)
3. Click "Load unpacked"
4. Select the `browser_extension/` directory
5. Extension should appear in your toolbar

#### Firefox
1. Open `about:debugging#/runtime/this-firefox`
2. Click "Load Temporary Add-on..."
3. Navigate to `browser_extension/manifest.json`
4. Extension should appear in your toolbar

## Usage

### Basic Workflow

1. **Visit a website** with a login form
2. **Click the NexxPass icon** in the toolbar (or use the autofill button on password fields)
3. **Choose "Unlock Vault"** if locked (or search for a credential)
4. **Select a credential** from the list
5. Form is automatically filled with username and password

### Advanced Features

- **Search**: Use the search box in the popup to find credentials by query
- **Generate Password**: Click "Generate Password" button to create a new password
- **View All**: See all credentials in your vault
- **Status**: The status indicator shows whether your vault is locked or unlocked

## Files and Directory Structure

```
browser_extension/
├── manifest.json                 # MV3 manifest
├── NATIVE_MESSAGING_PROTOCOL.md  # Message format spec
├── README.md                     # This file
├── src/
│   ├── background/
│   │   └── background.js         # Service worker (orchestration)
│   ├── content/
│   │   └── content.js            # Content script (form detection)
│   ├── popup/
│   │   ├── popup.html            # Popup UI
│   │   ├── popup.css             # Popup styles
│   │   └── popup.js              # Popup controller
│   └── lib/
│       └── native-messaging.js   # Native messaging client
└── assets/
    └── icons/                    # Extension icons
        ├── icon-16.png
        ├── icon-48.png
        └── icon-128.png
```

## Configuration

### Native Messaging Host Registration

The extension communicates with NexxPass via the native messaging API. NexxPass must register a native host:

**macOS** (`~/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.nexxserve.nexxpass.json`):
```json
{
  "name": "com.nexxserve.nexxpass",
  "description": "NexxPass native messaging host",
  "path": "/Applications/NexxPass.app/Contents/MacOS/nexxpass_native_host",
  "type": "stdio",
  "allowed_origins": [
    "chrome-extension://YOUR_EXTENSION_ID/",
    "moz-extension://YOUR_EXTENSION_ID/"
  ]
}
```

(See `NATIVE_MESSAGING_PROTOCOL.md` for Linux/Windows paths)

### Manifest Changes

Update `manifest.json` with your extension ID after loading it:

```json
{
  "allowed_origins": [
    "chrome-extension://abc123def456.../",
    "moz-extension://abc123def456-.../"
  ]
}
```

## Security Considerations

1. **HMAC-SHA256 Authentication**: All requests to NexxPass are signed with HMAC-SHA256 using a vault session key
2. **Timeout**: Requests timeout after 30 seconds
3. **Replay Protection**: Each message includes a unique nonce and timestamp
4. **No Password Caching**: Passwords are never stored in extension memory—they're obtained from NexxPass only when needed
5. **Vault State**: Extension tracks vault lock/unlock status and prompts for unlock only when necessary
6. **Domain Matching**: Uses the same domain matching logic as NexxPass to prevent phishing

## Native Messaging API

The extension communicates with NexxPass through a defined message protocol. See `NATIVE_MESSAGING_PROTOCOL.md` for details.

### Example Request
```javascript
{
  "version": "1.0",
  "id": "550e8400-e29b-41d4-a716-446655440000",
  "action": "searchCredentials",
  "params": { "domain": "github.com" },
  "timestamp": 1694529600000,
  "nonce": "a1b2c3d4e5f6g7h8",
  "signature": "abc123def456..."
}
```

### Example Response
```javascript
{
  "version": "1.0",
  "id": "550e8400-e29b-41d4-a716-446655440000",
  "success": true,
  "data": {
    "credentials": [
      {
        "id": "uuid-1",
        "title": "GitHub (personal)",
        "domain": "github.com",
        "username": "alice",
        "password": "(encrypted)",
        "favorite": true
      }
    ]
  },
  "timestamp": 1694529600001
}
```

## Implementation Phases

### Phase 1 (Current)
- ✅ Native messaging protocol
- ✅ Form detection (BR-02)
- ✅ Autofill UI (BR-04)
- ✅ Credential search (BR-03, BR-07)
- ✅ Password generation (BR-06)
- ✅ Vault status monitoring (BR-12)

### Phase 2 (Future)
- [ ] Credential save/update (BR-05)
- [ ] Passkey support (BR-09)
- [ ] TOTP autofill (BR-10)
- [ ] Website-specific permissions (BR-11)
- [ ] Options page with advanced settings
- [ ] Sync functionality

## Troubleshooting

### Extension doesn't appear in toolbar
- Make sure the extension is enabled in `chrome://extensions/`
- Try reloading the extension (toggle off/on)

### "NexxPass Not Available" message
- Make sure the NexxPass desktop app is running
- Check that native messaging host is registered in the correct directory
- See the native host registration paths in `NATIVE_MESSAGING_PROTOCOL.md`

### Autofill not working
- Make sure the vault is unlocked
- Verify that the password field is detected (should show 🔐 button)
- Check the browser console for error messages

### Signature validation errors
- Ensure NexxPass is sending the correct session key to the extension
- Check that system time is in sync (messages expire after 5 minutes)

## Development

### Debugging
1. Open extension's background script: `chrome://extensions/` → NexxPass → "Inspect views" → background service worker
2. Open popup inspector: Right-click popup → "Inspect"
3. Open content script inspector: Right-click page → "Inspect" → console

### Testing Native Messaging
Use the background worker console to test:

```javascript
await nativeMessaging.ping()
await nativeMessaging.searchCredentials('github.com')
```

### Modifying the Popup
- Edit `src/popup/popup.html` for structure
- Edit `src/popup/popup.css` for styles
- Edit `src/popup/popup.js` for logic
- Reload extension in `chrome://extensions/` to see changes

## Contributing

This extension is part of the NexxPass project. See the main README for contribution guidelines.

## License

MIT License — see the [LICENSE](../LICENSE) file in the repository root.

## Resources

- [Chrome Extension Docs](https://developer.chrome.com/docs/extensions/)
- [Firefox WebExtensions API](https://developer.mozilla.org/en-US/docs/Mozilla/Add-ons/WebExtensions)
- [Native Messaging Protocol](NATIVE_MESSAGING_PROTOCOL.md)
- [NexxPass Main Repo](https://github.com/nexxserve/nexxpass)
