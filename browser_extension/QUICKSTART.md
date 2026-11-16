# NexxPass Browser Extension - Quick Start

Get the browser extension running in 5 minutes.

## 1. Load in Chrome (Easiest)

```bash
# No build needed! Just:
# 1. Open chrome://extensions/
# 2. Enable "Developer mode" (top right)
# 3. Click "Load unpacked"
# 4. Select the browser_extension/ folder
```

Done! You should see NexxPass icon in toolbar.

## 2. Check It Works

```bash
# A) Click the extension icon
# You should see: "NexxPass Not Available" (NexxPass app not running yet)

# B) Open Developer Tools on background script:
# chrome://extensions/ → NexxPass → "Inspect views" → "background service worker"
# Run in console:
await nativeMessaging.ping()
# Expected: Error "NEXXPASS_NOT_RUNNING" (correct behavior)
```

## 3. Test Form Detection

```bash
# 1. Navigate to: https://github.com/login
# 2. Right-click on password field → Inspect
# 3. Look for <div class="nexxpass-autofill-overlay">
# 4. You should see a 🔐 button above the password field

# 4. Open console, check for:
# "[NexxPass] Content script started"
# "[NexxPass] Found 1 forms on page"
```

## 4. Next: Implement Native Host

The extension is ready! Now you need to implement the server side.

See: `docs/BROWSER_EXTENSION_INTEGRATION.md`

## Quick Troubleshooting

| Issue | Fix |
|-------|-----|
| Icon doesn't appear | Refresh: `chrome://extensions/` → reload button |
| Form detection fails | Make sure content script loaded (check console) |
| Native host error | Normal if NexxPass isn't running yet |
| Popup won't open | Try hard refresh: Cmd+Shift+R |

## File Structure Cheat Sheet

```
src/
├── popup/            ← What user sees when clicking icon
├── background/       ← Orchestrates everything (always running)
├── content/          ← Runs on every page (form detection)
└── lib/              ← Shared utilities (native messaging)
```

## Making Changes

### Change popup UI
1. Edit `src/popup/popup.html`
2. Reload extension: `chrome://extensions/` → reload

### Add a button to autofill overlay
1. Edit `src/content/content.js` → `_attachAutofillOverlay()`
2. Reload extension

### Test native messaging
1. Open background worker inspector
2. Run: `nativeMessaging.searchCredentials('github.com')`
3. Should fail (NexxPass not running) - that's expected

## Next Steps

1. **Understand the protocol**: Read `NATIVE_MESSAGING_PROTOCOL.md`
2. **Implement native host**: See `docs/BROWSER_EXTENSION_INTEGRATION.md`
3. **Test end-to-end**: See `TESTING.md`
4. **Build for release**: See `BUILD.md`

## Chrome DevTools Tips

### View background script logs
```
chrome://extensions/ → NexxPass → "Inspect views"
```

### View content script logs
```
Right-click page → Inspect → Console
(logs from that specific page)
```

### Debug popup
```
Right-click NexxPass icon → "Inspect popup"
(opens popup inspector while it's open)
```

### Monitor native messaging
```
Background inspector → Console:
chrome.runtime.onNativeMessage.addListener(...)
```

## Common Commands

```bash
# Load fresh in Chrome (if you modify code)
# chrome://extensions/ → toggle off/on
# Or: Click reload button next to extension

# Test in Firefox instead
npm run dev -- --firefox

# Lint code (check for issues)
npm run lint

# Package for distribution
npm run pack:chrome
# Creates: nexxpass-chrome.zip (ready for Chrome Web Store)
```

## API Quick Reference

### In popup or content script:
```javascript
// Search for credentials
const response = await chrome.runtime.sendMessage({
  type: 'searchCredentials',
  domain: 'github.com'
});

// Unlock vault
const response = await chrome.runtime.sendMessage({
  type: 'unlockVault',
  reason: 'user_action'
});

// Generate password
const response = await chrome.runtime.sendMessage({
  type: 'generatePassword',
  options: { length: 16 }
});
```

### In background script:
```javascript
// Direct native messaging
const response = await nativeMessaging.searchCredentials('github.com');

// Check vault status
const status = await nativeMessaging.getVaultStatus();

// Unlock from background
const result = await nativeMessaging.unlockVault('search_request');
```

## Architecture at a Glance

```
User clicks password field → Content script shows 🔐 button
User clicks 🔐 button → Popup opens
User clicks credential → Background script asks native host
Native host asks Rust core for password
Rust core returns encrypted password to native host
Native host sends to extension (no signature needed, already validated)
Extension fills form
Form ready to submit ✓
```

## Security Notes

- Passwords never stored in extension
- Every request signed with HMAC-SHA256
- Session expires after 15 minutes
- Domain mismatches prevent phishing

## Still Stuck?

1. Check `README.md` for full docs
2. Review `NATIVE_MESSAGING_PROTOCOL.md` for API
3. See `TESTING.md` for debugging procedures
4. Open GitHub issue if needed

---

**You're all set!** The extension code is ready. Implement the native host server-side and you're golden. 🚀

