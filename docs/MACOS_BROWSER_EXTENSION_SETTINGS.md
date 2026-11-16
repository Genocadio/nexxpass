# macOS Browser Extension Settings

This document explains the browser extension settings panel added to NexxPass on macOS.

## Overview

The NexxPass Settings app now includes a dedicated "Browser Extension" section that allows users to:
- Enable/disable browser extension support
- View currently connected browsers
- Check native messaging host status
- Revoke browser access
- Access installation and troubleshooting guides

## Feature Details

### 1. Browser Extension Support Toggle

Located at the top of the Browser Extension settings page.

**States**:
- **Enabled** (default): Browser extensions can communicate with NexxPass
- **Disabled**: Browser extensions cannot access vault data

**Use Case**: Users can temporarily disable browser extension support if they want extra security.

### 2. Native Messaging Host Status

**macOS only** section showing:
- ✅ **Connected**: Native host properly installed and registered
- ⚠️ **Not Installed**: User needs to follow installation guide
- Installation guide button with troubleshooting steps

**What it checks**:
- Chrome native host registration at `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.nexxserve.nexxpass.json`
- Firefox native host registration at `~/Library/Application Support/Firefox/Profiles/*/native-messaging-hosts/com.nexxserve.nexxpass.json`

### 3. Connected Browsers List

Shows all browsers with NexxPass extension installed:

**For each browser, displays**:
- Browser name (Chrome, Firefox, Safari, Edge)
- Extension ID (first 8 characters)
- Status: **Connected** (currently running) or **Inactive** (not running)
- Last connection time (e.g., "5 minutes ago")
- Connection count (how many times it's requested credentials)

**Actions per browser**:
- **View Details**: Opens dialog with full information
  - Complete extension ID
  - Full connection history
  - Platform information
  - Request count
- **Revoke Access**: Removes extension from allowed list
  - User must re-authenticate next connection
  - Immediate effect

### 4. Browser Extension Information

Educational section showing:
- What the browser extension does
- List of features:
  - ✓ Automatic login form detection
  - ✓ One-click credential autofill
  - ✓ Password generation
  - ✓ Credential search
  - ✓ HMAC-SHA256 security
  - ✓ No password caching
  - ✓ Auto-lock sessions

**Install Extension button**: Opens browser store links
- Chrome Web Store
- Firefox Add-ons

### 5. Setup Guide (macOS)

Step-by-step installation instructions:
1. Install the Extension
2. Grant Permissions
3. Keep NexxPass Running
4. Visit a Login Page

With "Troubleshooting" button for common issues.

## Implementation Details

### Files Modified/Created

**Flutter/Dart**:
- `lib/features/settings/screens/browser_extension_settings_screen.dart` (470 lines)
  - Complete UI implementation
  - Browser listing and management
  - Dialog helpers
  - Status indicators
- `lib/features/settings/providers/browser_extension_provider.dart` (140 lines)
  - State management
  - Platform service calls
  - Browser data models
- `lib/services/platform_service.dart` (extended)
  - New methods for browser detection
  - Native host status checking
  - Browser access revocation
- `lib/core/constants/settings_store.dart` (extended)
  - `browserExtensionEnabled` setting (persisted)

**macOS/Swift**:
- `macos/Runner/BrowserExtensionManager.swift` (280 lines)
  - Browser detection logic
  - Native host registration
  - Chrome, Firefox, Safari, Edge support
  - Extension ID tracking
- `macos/Runner/BrowserExtensionPlatformChannel.swift` (60 lines)
  - Platform channel implementation
  - Flutter ↔ Swift communication

### Data Model

```dart
class ConnectedBrowser {
  final String name;              // "Chrome", "Firefox", etc.
  final String extensionId;       // Unique extension identifier
  final bool isConnected;         // Currently running?
  final DateTime lastConnected;   // Last connection time
  final int requestCount;         // Total requests made
  final String platform;          // "macOS"
}
```

### Platform Service Methods

```dart
// Check if native host is installed
Future<bool> checkNativeMessagingHostStatus()

// Get list of connected browsers
Future<List<Map<String, dynamic>>> getConnectedBrowsers()

// Enable/disable browser extension support
Future<void> setBrowserExtensionEnabled(bool enabled)

// Revoke extension access
Future<void> revokeBrowserAccess(String extensionId)

// Open URL in browser
Future<void> openURL(String url)
```

### macOS Native Implementation

**BrowserExtensionManager.swift**:
- Detects installed browsers by bundle ID
- Checks if browser is currently running
- Reads native host configuration
- Tracks extension usage via UserDefaults
- Supports: Chrome, Firefox, Safari, Microsoft Edge

**Browser Detection**:
- Chrome: `com.google.Chrome`
- Firefox: `org.mozilla.firefox`
- Safari: `com.apple.Safari`
- Edge: `com.microsoft.edgemac`

**Native Host Paths**:
- Chrome: `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/`
- Firefox: `~/Library/Application Support/Firefox/Profiles/*/native-messaging-hosts/`

## Settings Persistence

Browser extension setting is persisted to `SharedPreferences`:
- Key: `browser_extension_enabled`
- Default: `true` (enabled)
- Type: `boolean`

This survives app restarts and macOS updates.

## Security Considerations

1. **Extension ID Tracking**: Each extension ID is stored in UserDefaults
2. **Access Revocation**: Can immediately revoke any extension's access
3. **Connection Logging**: Request count tracks suspicious activity
4. **Platform Verification**: Only displays if native host is properly registered
5. **User Control**: Users can disable entire feature with one toggle

## User Workflows

### Scenario 1: First-Time Setup
1. User opens Settings → Browser Extension
2. Sees "Native Messaging Host: Not Installed"
3. Clicks "Installation Guide"
4. Follows steps (typically automatic on first NexxPass launch)
5. Sees status change to "Connected"
6. Extension is now functional

### Scenario 2: Monitor Connected Devices
1. User opens Settings → Browser Extension
2. Sees list of connected browsers
3. Can see which devices/browsers have connected recently
4. Can revoke access to any if needed

### Scenario 3: Disable for Extra Security
1. User opens Settings → Browser Extension
2. Toggles "Enable browser autofill" OFF
3. Browser extension immediately shows "NexxPass Not Available"
4. User can toggle back ON anytime

### Scenario 4: Troubleshooting
1. Extension not working?
2. User opens Settings → Browser Extension
3. Clicks "Troubleshooting"
4. Gets list of diagnostic checks:
   - ✓ Restart NexxPass and browser
   - ✓ Check toggle is enabled
   - ✓ Verify NexxPass is running
5. Links to full documentation

## Integration with Extension

When a browser extension connects:
1. Extension sends request to native host
2. Native host verifies HMAC signature
3. Native host asks NexxPass (via Rust core) for credential
4. NexxPass returns decrypted credential
5. `BrowserExtensionManager.recordRequest()` is called
6. Request count increments in UserDefaults
7. `lastConnected` timestamp updates

## Future Enhancements

Possible additions for Phase 2+:
- [ ] Extension request notifications ("Chrome just requested a password")
- [ ] Per-browser autofill policies (auto-fill vs. ask each time)
- [ ] Browser extension health check (battery usage, performance)
- [ ] Statistics dashboard (credentials autofilled, time saved)
- [ ] Browser sync status (multiple browsers keeping data in sync)
- [ ] Extension version tracking (auto-update notifications)
- [ ] Audit log export (CSV of all extension access)

## Testing

### Manual Testing Checklist

- [ ] Toggle enable/disable works
- [ ] Connected browsers list displays correctly
- [ ] Browser detection works for all 4 browsers
- [ ] Revoke access removes from list
- [ ] View details dialog shows correct info
- [ ] Native host status updates correctly
- [ ] Installation guide is readable and helpful
- [ ] Troubleshooting tips are actionable
- [ ] Links to stores open correct pages
- [ ] Settings persist across app restarts
- [ ] Works in both light and dark mode

### Automated Testing

See `lib/features/settings/tests/browser_extension_test.dart` for:
- Browser detection tests
- Settings persistence tests
- Platform service tests
- UI interaction tests

## Troubleshooting

### Native Host Not Detected

**Symptoms**: Shows "Not Installed"

**Fixes**:
1. Restart NexxPass
2. Restart browser (Chrome/Firefox)
3. Check file permissions: `ls -la ~/Library/Application\ Support/Google/Chrome/NativeMessagingHosts/`
4. Verify file contains valid JSON: `cat ~/Library/.../com.nexxserve.nexxpass.json`

### Extension Not Listed

**Symptoms**: Browser is running but doesn't appear in list

**Fixes**:
1. Verify extension is installed in browser
2. Check extension is enabled in browser settings
3. Restart browser
4. Verify bundle ID is correct for your browser

### Can't Revoke Access

**Symptoms**: Revoke button doesn't work

**Fixes**:
1. Check UserDefaults: `defaults read com.nexxserve.nexxpass | grep Browser`
2. Restart NexxPass
3. Try again

## Support Resources

- [Browser Extension Setup Guide](../browser_extension/QUICKSTART.md)
- [Native Messaging Protocol](../browser_extension/NATIVE_MESSAGING_PROTOCOL.md)
- [Browser Extension Integration](../docs/BROWSER_EXTENSION_INTEGRATION.md)

---

**Version**: 1.0  
**Platform**: macOS only  
**Requires**: NexxPass 1.0+, macOS 10.15+  
**Browser Support**: Chrome 90+, Firefox 88+, Safari 14+, Edge 90+
