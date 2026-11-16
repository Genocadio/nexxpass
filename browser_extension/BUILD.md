# NexxPass Browser Extension - Build & Deployment Guide

## Prerequisites

- Node.js 16+ and npm
- Chrome 90+ or Firefox 88+
- NexxPass desktop app with native messaging host (see `docs/BROWSER_EXTENSION_INTEGRATION.md`)

## Development Setup

### 1. Install Dependencies

```bash
cd browser_extension
npm install
```

### 2. Run in Development Mode

#### Chrome
```bash
# Option A: Using web-ext (easier)
npm run dev

# Option B: Manual loading
# 1. Open chrome://extensions/
# 2. Enable "Developer mode"
# 3. Click "Load unpacked"
# 4. Select the browser_extension/ directory
```

#### Firefox
```bash
npm run dev -- --firefox
```

### 3. Test the Extension

1. Visit a website with a login form (e.g., github.com)
2. Look for the NexxPass icon in your toolbar
3. Click it and verify you see the vault status
4. If vault is locked, click "Unlock Vault"
5. Search for or select a credential
6. The form should be auto-filled

## Building for Distribution

### Chrome Web Store

```bash
# Build optimized package
npm run build

# This generates nexxpass-chrome.zip in dist/
```

Then upload to Chrome Web Store:
1. Go to https://chrome.google.com/webstore/devconsole
2. Upload the ZIP file
3. Fill in store listing details
4. Submit for review

### Firefox Add-ons

```bash
# Build for Firefox
npm run build-firefox

# This generates nexxpass-firefox.zip in dist/
```

Then submit to Mozilla Add-ons:
1. Go to https://addons.mozilla.org/
2. Upload the ZIP file
3. Complete extension details
4. Submit for review

## Manual Packaging

```bash
# Create distribution packages
npm run pack:chrome
npm run pack:firefox

# Creates:
# - nexxpass-chrome.zip
# - nexxpass-firefox.zip
```

## Code Validation

```bash
# Lint for web-ext compliance
npm run lint

# Run tests
npm run test

# Full validation
npm run validate
```

## File Structure Checklist

Before deploying, ensure:

```
browser_extension/
├── manifest.json          ✓ Valid MV3 manifest
├── package.json           ✓ Dependencies listed
├── src/
│   ├── background/
│   │   └── background.js  ✓ Service worker
│   ├── content/
│   │   └── content.js     ✓ Content script
│   ├── popup/
│   │   ├── popup.html     ✓ Popup UI
│   │   ├── popup.css      ✓ Styles
│   │   └── popup.js       ✓ Popup logic
│   └── lib/
│       └── native-messaging.js  ✓ Client library
└── assets/
    └── icons/             ✓ All sizes (16, 48, 128)
```

## Important Before Submission

### 1. Update Extension ID

After loading in Chrome/Firefox for the first time:
- Get your extension ID from `chrome://extensions/` or about:debugging
- Update `NATIVE_MESSAGING_PROTOCOL.md` with your actual extension ID
- Ensure native host registry includes your extension ID in `allowed_origins`

### 2. Update App Icons

Replace placeholder icons in `assets/icons/`:
- `icon-16.png` (16×16)
- `icon-48.png` (48×48)
- `icon-128.png` (128×128)

Use high-quality icon with transparent background.

### 3. Privacy Policy

Create a privacy policy addressing:
- No data is collected or transmitted except to NexxPass app
- Passwords are never sent to remote servers
- Vault remains on user's device
- HTTPS/TLS usage

Store at: `privacy-policy.md` or link to website

### 4. Permissions Justification

Declare why each permission is needed:

| Permission | Reason |
|-----------|--------|
| `webRequest` | Monitor page loads to detect auth forms |
| `tabs` | Access current tab for autofill |
| `scripting` | Inject content script into pages |
| `nativeMessaging` | Communicate with NexxPass app |
| `storage` | Store session state and settings |
| `clipboardWrite` | Copy passwords to clipboard |
| `<all_urls>` | Detect forms on any website |

### 5. Content Security Policy

Manifest includes restrictive CSP:
```json
"content_security_policy": {
  "extension_pages": "script-src 'self'; object-src 'self';"
}
```

This prevents inline scripts and external code.

### 6. Version Management

Update version in `manifest.json` and `package.json`:
```json
{
  "version": "1.0.0"
}
```

Use semantic versioning (MAJOR.MINOR.PATCH).

## Testing Checklist

- [ ] Extension loads without errors
- [ ] Native messaging host accessible
- [ ] Vault lock/unlock status displays correctly
- [ ] Form detection works on major sites (github.com, google.com, etc.)
- [ ] Autofill fills username and password correctly
- [ ] Search functionality works
- [ ] Password generation works
- [ ] Error handling graceful (no crashes)
- [ ] HMAC signatures validated correctly
- [ ] No sensitive data logged to console
- [ ] Passwords not stored in localStorage
- [ ] Works in private/incognito mode
- [ ] Works on both Chrome and Firefox (if distributing both)

## Performance Considerations

- **Content script**: Minimal overhead, only scans for forms
- **Background worker**: Stays in memory, processes requests
- **Native messaging**: Async, doesn't block UI
- **Storage**: Uses Chrome's efficient storage API

### Optimization Tips

1. **Defer native messaging**: Don't call until needed (form detected)
2. **Cache vault metadata**: Update every 30 seconds, not per request
3. **Lazy load popup**: Load JS only when popup opens
4. **Minimize permissions**: Only request what's necessary

## Troubleshooting Build Issues

### "web-ext not found"
```bash
npm install -g web-ext
```

### "Invalid manifest"
```bash
npm run lint
# Fix errors listed
```

### "Extension loads but crashes immediately"
1. Check background script console: `chrome://extensions/` → inspect
2. Look for JavaScript syntax errors
3. Verify all imports are available

### "Native messaging fails to connect"
1. Verify native host is registered (see platform-specific paths)
2. Check native host permissions: `chmod +x /path/to/nexxpass_native_host`
3. Test native host directly: `echo '{"action":"ping"}' | /path/to/nexxpass_native_host`

## Release Process

### Steps
1. Update version numbers (`manifest.json`, `package.json`)
2. Run full validation: `npm run validate`
3. Create release notes in `CHANGELOG.md`
4. Tag release in git: `git tag -a v1.0.0`
5. Build packages: `npm run pack:chrome && npm run pack:firefox`
6. Upload to stores (Chrome Web Store, Firefox Add-ons)
7. Wait for review (1-3 days typically)

### Documentation Updates
- Update `README.md` if features changed
- Update `NATIVE_MESSAGING_PROTOCOL.md` if API changed
- Publish release notes on GitHub

## Debugging Tips

### View extension logs
```javascript
// In background script inspector
chrome.runtime.onMessage.addListener((msg, sender, response) => {
  console.log('Message from', sender.url, 'action:', msg.type);
});
```

### Test native messaging directly
```javascript
// In background script inspector
const response = await chrome.runtime.sendNativeMessage(
  'com.nexxserve.nexxpass',
  { version: '1.0', action: 'ping', timestamp: Date.now(), nonce: 'test', signature: '' }
);
console.log(response);
```

### Network inspection
1. Right-click → Inspect → Network tab
2. Native messaging is not visible in Network (not HTTP)
3. Check console for error messages

## Security Checklist

- [ ] No hardcoded secrets or API keys
- [ ] No plaintext passwords in logs or storage
- [ ] HMAC signatures validated for all requests
- [ ] HTTPS/TLS for any external calls
- [ ] Input validation on all user input
- [ ] XSS protection (use textContent, not innerHTML)
- [ ] Audit logging for credential access
- [ ] Rate limiting on unlock attempts
- [ ] Clear error messages (no stack traces to user)

## Support

For questions or issues:
- Check `browser_extension/README.md`
- See `NATIVE_MESSAGING_PROTOCOL.md` for API details
- Review `docs/BROWSER_EXTENSION_INTEGRATION.md` for server setup
- File GitHub issue at [NexxPass Repo](https://github.com/nexxserve/nexxpass)

