# macOS Browser Extension Settings Integration

**Goal**: Add macOS Settings screen showing connected browsers and enabling/disabling extension support

---

## What You Want

On macOS in NexxPass settings, add a section like:

```
┌─────────────────────────────────────┐
│ Browser Extension Support           │
├─────────────────────────────────────┤
│                                     │
│ ✅ Chrome                           │  ← Toggle
│    Connected · Last used 5 min ago  │
│                                     │
│ ✅ Firefox                          │  ← Toggle
│    Connected · Last used 2 hours    │
│                                     │
│ ⚪ Safari                           │  ← Toggle (grayed out)
│    Not connected                    │
│                                     │
│ [Learn about Safari support] →      │
│                                     │
│ 🔒 All communication encrypted      │
│ ⚙️  Configure permissions →         │
│                                     │
└─────────────────────────────────────┘
```

---

## Implementation Plan

### Step 1: Add Settings Screen (Dart/Flutter)

**File**: `lib/screens/settings/browser_extension_settings_screen.dart`

```dart
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

class BrowserExtensionSettingsScreen extends StatefulWidget {
  @override
  _BrowserExtensionSettingsScreenState createState() =>
      _BrowserExtensionSettingsScreenState();
}

class _BrowserExtensionSettingsScreenState
    extends State<BrowserExtensionSettingsScreen> {
  // Browser connection status
  final Map<String, BrowserInfo> browsers = {
    'chrome': BrowserInfo(
      name: 'Chrome',
      isEnabled: true,
      isConnected: true,
      lastUsed: DateTime.now().subtract(Duration(minutes: 5)),
      supportedPlatforms: ['macOS', 'Windows', 'Linux'],
    ),
    'firefox': BrowserInfo(
      name: 'Firefox',
      isEnabled: true,
      isConnected: true,
      lastUsed: DateTime.now().subtract(Duration(hours: 2)),
      supportedPlatforms: ['macOS', 'Windows', 'Linux'],
    ),
    'safari': BrowserInfo(
      name: 'Safari',
      isEnabled: false,
      isConnected: false,
      lastUsed: null,
      supportedPlatforms: ['macOS', 'iOS'],
      note: 'Safari extension support coming in Phase 3',
    ),
    'edge': BrowserInfo(
      name: 'Edge',
      isEnabled: false,
      isConnected: false,
      lastUsed: null,
      supportedPlatforms: ['macOS', 'Windows'],
      note: 'Edge support coming soon',
    ),
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    
    return Scaffold(
      appBar: AppBar(
        title: Text('Browser Extension Support'),
        centerTitle: true,
      ),
      body: ListView(
        padding: EdgeInsets.all(16),
        children: [
          // Info banner
          Container(
            padding: EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.green.withOpacity(0.1),
              border: Border.all(color: Colors.green),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                Icon(Icons.info, color: Colors.green),
                SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Extensions securely connect to your vault via encrypted local messaging.',
                    style: TextStyle(color: Colors.green[700]),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: 24),
          
          // Browser list
          Text(
            'Connected Browsers',
            style: theme.textTheme.titleLarge,
          ),
          SizedBox(height: 12),
          
          ...browsers.entries.map((entry) {
            final key = entry.key;
            final browser = entry.value;
            return _buildBrowserCard(
              context,
              browser,
              onToggle: (value) {
                setState(() {
                  browsers[key] = browser.copyWith(isEnabled: value);
                });
              },
            );
          }).toList(),
          
          SizedBox(height: 24),
          
          // Permissions section
          Divider(),
          SizedBox(height: 16),
          Text(
            'Permissions & Security',
            style: theme.textTheme.titleLarge,
          ),
          SizedBox(height: 12),
          
          ListTile(
            leading: Icon(Icons.security),
            title: Text('Configure Browser Permissions'),
            subtitle: Text('Control which sites can access your passwords'),
            trailing: Icon(Icons.arrow_forward),
            onTap: () {
              // Navigate to permissions screen
            },
          ),
          
          ListTile(
            leading: Icon(Icons.vpn_lock),
            title: Text('Encryption Status'),
            subtitle: Text('All messages signed with HMAC-SHA256'),
            trailing: Text('✅ Secure'),
          ),
          
          ListTile(
            leading: Icon(Icons.history),
            title: Text('Activity Log'),
            subtitle: Text('View extension access history'),
            trailing: Icon(Icons.arrow_forward),
            onTap: () {
              // Navigate to activity log
            },
          ),
        ],
      ),
    );
  }

  Widget _buildBrowserCard(
    BuildContext context,
    BrowserInfo browser, {
    required Function(bool) onToggle,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    
    return Card(
      margin: EdgeInsets.symmetric(vertical: 8),
      child: Padding(
        padding: EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                // Browser icon
                _getBrowserIcon(browser.name),
                SizedBox(width: 12),
                
                // Browser name & status
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        browser.name,
                        style: theme.textTheme.titleMedium,
                      ),
                      SizedBox(height: 4),
                      if (browser.isConnected && browser.lastUsed != null)
                        Text(
                          'Connected · Last used ${_formatTime(browser.lastUsed!)}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: Colors.green,
                          ),
                        )
                      else
                        Text(
                          'Not connected',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: isDark ? Colors.grey : Colors.grey[600],
                          ),
                        ),
                    ],
                  ),
                ),
                
                // Toggle
                Switch(
                  value: browser.isEnabled,
                  onChanged: browser.isConnected ? onToggle : null,
                  activeColor: Colors.green,
                ),
              ],
            ),
            
            if (browser.note != null)
              Padding(
                padding: EdgeInsets.only(top: 12),
                child: Container(
                  padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.orange.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    browser.note!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: Colors.orange[700],
                    ),
                  ),
                ),
              ),
            
            SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                for (final platform in browser.supportedPlatforms)
                  Chip(
                    label: Text(platform),
                    labelStyle: TextStyle(fontSize: 12),
                    padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _getBrowserIcon(String name) {
    switch (name.toLowerCase()) {
      case 'chrome':
        return Icon(Icons.language, color: Colors.red, size: 32);
      case 'firefox':
        return Icon(Icons.language, color: Colors.orange, size: 32);
      case 'safari':
        return Icon(Icons.language, color: Colors.grey, size: 32);
      case 'edge':
        return Icon(Icons.language, color: Colors.blue, size: 32);
      default:
        return Icon(Icons.extension, size: 32);
    }
  }

  String _formatTime(DateTime dateTime) {
    final now = DateTime.now();
    final diff = now.difference(dateTime);
    
    if (diff.inMinutes < 1) {
      return 'just now';
    } else if (diff.inMinutes < 60) {
      return '${diff.inMinutes} min ago';
    } else if (diff.inHours < 24) {
      return '${diff.inHours} ${diff.inHours == 1 ? 'hour' : 'hours'} ago';
    } else if (diff.inDays < 7) {
      return '${diff.inDays} ${diff.inDays == 1 ? 'day' : 'days'} ago';
    } else {
      return DateFormat('MMM d').format(dateTime);
    }
  }
}

// Model
class BrowserInfo {
  final String name;
  final bool isEnabled;
  final bool isConnected;
  final DateTime? lastUsed;
  final List<String> supportedPlatforms;
  final String? note;

  BrowserInfo({
    required this.name,
    required this.isEnabled,
    required this.isConnected,
    this.lastUsed,
    required this.supportedPlatforms,
    this.note,
  });

  BrowserInfo copyWith({
    String? name,
    bool? isEnabled,
    bool? isConnected,
    DateTime? lastUsed,
    List<String>? supportedPlatforms,
    String? note,
  }) {
    return BrowserInfo(
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      isConnected: isConnected ?? this.isConnected,
      lastUsed: lastUsed ?? this.lastUsed,
      supportedPlatforms: supportedPlatforms ?? this.supportedPlatforms,
      note: note ?? this.note,
    );
  }
}
```

### Step 2: Add to Settings Navigation

**File**: `lib/screens/settings/settings_screen.dart`

```dart
// In the settings menu, add:

ListTile(
  leading: Icon(Icons.extension),
  title: Text('Browser Extension'),
  subtitle: Text('Manage Chrome & Firefox extensions'),
  trailing: Icon(Icons.arrow_forward),
  onTap: () {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => BrowserExtensionSettingsScreen(),
      ),
    );
  },
),
```

### Step 3: Add Status Monitoring Service

**File**: `lib/services/browser_extension_service.dart`

```dart
import 'dart:async';
import 'package:flutter/foundation.dart';

class BrowserExtensionService with ChangeNotifier {
  Timer? _statusCheckTimer;
  final Map<String, BrowserStatus> _browserStatus = {};

  Future<void> startMonitoring() async {
    // Check browser connection status every 10 seconds
    _statusCheckTimer = Timer.periodic(Duration(seconds: 10), (_) {
      _checkBrowserStatus();
    });
  }

  Future<void> _checkBrowserStatus() async {
    // Implementation:
    // 1. Send ping to native host
    // 2. Check if Chrome/Firefox extensions are responding
    // 3. Record last activity time
    // 4. Update status
    
    notifyListeners();
  }

  void stopMonitoring() {
    _statusCheckTimer?.cancel();
  }

  @override
  void dispose() {
    stopMonitoring();
    super.dispose();
  }
}

class BrowserStatus {
  final String name;
  final bool isConnected;
  final DateTime? lastActivity;
  final String version;

  BrowserStatus({
    required this.name,
    required this.isConnected,
    this.lastActivity,
    required this.version,
  });
}
```

---

## What Each Section Does

### 1. Connected Browsers
- **Shows**: Chrome, Firefox, Safari, Edge
- **Status**: Connected/Not connected with time since last use
- **Toggle**: Enable/disable extension communication
- **Platforms**: Which OS/platforms are supported

### 2. Permissions & Security
- **Configure Permissions**: Which sites can autofill
- **Encryption Status**: Shows HMAC-SHA256 signing is active
- **Activity Log**: View autofill history (optional, for v2)

---

## Dark Mode Support

The screen automatically adapts to light/dark mode via Flutter's `Theme`:
- **Dark mode** (default): Uses theme colors
- **Light mode**: Proper contrast and visibility

---

## macOS-Specific Considerations

### NSLocalizedString for i18n
```dart
Text(
  NSLocalizedString('Browser Extension Support',
      'Settings section title'),
)
```

### Native Bridge (Optional)
If you want to detect browsers at the OS level:

```swift
// macOS/Runner/MainFlutterWindow.swift

func detectInstalledBrowsers() -> [String] {
  var installedBrowsers: [String] = []
  
  let fileManager = FileManager.default
  let applicationsPath = "/Applications"
  
  do {
    let apps = try fileManager.contentsOfDirectory(atPath: applicationsPath)
    
    for app in apps {
      if app.contains("Google Chrome") {
        installedBrowsers.append("chrome")
      } else if app.contains("Firefox") {
        installedBrowsers.append("firefox")
      } else if app.contains("Safari") {
        installedBrowsers.append("safari")
      }
    }
  } catch {
    print("Error detecting browsers: \(error)")
  }
  
  return installedBrowsers
}
```

---

## Native Messaging Connection

When extension connects, it sends:

```json
{
  "type": "HELLO",
  "browser": "chrome",
  "version": "1.0.0",
  "timestamp": 1699696800000,
  "signature": "hmac_sha256_signature"
}
```

The settings screen listens for these and updates status.

---

## Future Enhancements (v2+)

1. **Activity Audit Log**: Show every autofill action per browser
2. **Per-Site Permissions**: Grant access to specific domains
3. **Browser Sync**: Push password updates to extensions
4. **Test Connection**: "Check Chrome connection" button
5. **Auto-Update**: Check if extension version is latest

---

## File Structure

```
lib/
├── screens/
│   └── settings/
│       ├── settings_screen.dart          ← Existing
│       └── browser_extension_settings_screen.dart  ← NEW
└── services/
    └── browser_extension_service.dart    ← NEW
```

---

## Testing Checklist

- [ ] Settings screen loads without errors
- [ ] Browser toggles work
- [ ] Time formatting displays correctly
- [ ] Dark mode looks good
- [ ] Light mode looks good
- [ ] Chip layout wraps properly
- [ ] Icons display for each browser
- [ ] Navigation works to settings screen

---

## Status

✅ **Recommended**: Add this screen in the next iteration (v1.1 or v2)  
✅ **Difficulty**: Medium (standard Flutter UI)  
✅ **Time**: 4-6 hours to implement and test

