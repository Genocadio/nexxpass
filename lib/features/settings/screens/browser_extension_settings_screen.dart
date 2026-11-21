import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_constants.dart';
import '../../../services/platform_service.dart';
import '../../../widgets/floating_pill_header.dart';
import '../providers/settings_provider.dart';
import '../widgets/settings_frosted_widgets.dart';

/// Browser Extension Settings Screen
/// 
/// Manages browser extension support including:
/// - Toggle to enable/disable browser extension support
/// - List of currently connected browsers
/// - Native messaging host status
/// - Browser extension permissions
class BrowserExtensionSettingsScreen extends ConsumerStatefulWidget {
  final bool showAppBar;

  const BrowserExtensionSettingsScreen({
    super.key,
    this.showAppBar = true,
  });

  @override
  ConsumerState<BrowserExtensionSettingsScreen> createState() =>
      _BrowserExtensionSettingsScreenState();
}

class _BrowserExtensionSettingsScreenState
    extends ConsumerState<BrowserExtensionSettingsScreen> {
  bool _allowAllBrowsers = false;

  @override
  void initState() {
    super.initState();
    _loadExtensionConfig();
  }

  Future<void> _loadExtensionConfig() async {
    final allowAll = await PlatformService.getAllowAllBrowsers();
    if (!mounted) return;
    setState(() {
      _allowAllBrowsers = allowAll;
    });
  }

  Widget _buildSectionCard({
    required String title,
    required List<Widget> children,
  }) {
    return FrostedSettingsCard(
      padding: const EdgeInsets.all(16),
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
          ),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    );
  }

  Future<List<ConnectedBrowser>> _loadConnectedBrowsers() async {
    final rows = await PlatformService.getConnectedBrowsers();
    return rows.map(ConnectedBrowser.fromJson).toList();
  }

  @override
  Widget build(BuildContext context) {
    final isMacOS = Theme.of(context).platform == TargetPlatform.macOS;

    final headerOffset = widget.showAppBar
        ? floatingHeaderTopOffset(context)
        : 16.0;

    return Scaffold(
      extendBodyBehindAppBar: widget.showAppBar,
      appBar: widget.showAppBar
          ? const FloatingPillAppBar(title: 'Browser Extension')
          : null,
      body: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(16, headerOffset, 16, 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildBrowserExtensionToggleSection(),
            const SizedBox(height: 24),
            _buildConnectedBrowsersSection(),
            const SizedBox(height: 24),
            _buildBrowserExtensionInfoSection(),
            const SizedBox(height: 24),
            if (isMacOS) _buildMacOSSetupGuideSection(),
          ],
        ),
      ),
    );
  }

  /// Browser extension support toggle
  Widget _buildBrowserExtensionToggleSection() {
    return Consumer(
      builder: (context, watch, _) {
        final isEnabled = ref.watch(
          settingsProvider.select((s) => s.isBrowserExtensionEnabled),
        );

        return _buildSectionCard(
          title: 'Browser Extension Support',
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Enable browser autofill',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w500,
                            ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Allow the NexxPass browser extension to access your vault for autofill.',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: Colors.grey,
                            ),
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: isEnabled ?? false,
                  onChanged: (value) async {
                    try {
                      await ref
                          .read(settingsProvider.notifier)
                          .setBrowserExtensionEnabled(value);

                      if (!context.mounted) return;

                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            value
                                ? 'Browser extension support enabled'
                                : 'Browser extension support disabled',
                          ),
                          duration: const Duration(seconds: 2),
                        ),
                      );
                    } catch (e) {
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Error: $e')),
                      );
                    }
                  },
                ),
              ],
            ),
            const Divider(height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Allow all browsers',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w500,
                            ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _allowAllBrowsers
                            ? 'All detected browsers can connect. Turn off to allow only registered browsers below.'
                            : 'Only registered browsers toggled on below can access your vault.',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: Colors.grey,
                            ),
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: _allowAllBrowsers,
                  onChanged: (isEnabled ?? false)
                      ? (value) async {
                          await PlatformService.setAllowAllBrowsers(value);
                          if (!mounted) return;
                          setState(() {
                            _allowAllBrowsers = value;
                          });
                        }
                      : null,
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  /// List of connected browsers
  Widget _buildConnectedBrowsersSection() {
    return FutureBuilder<List<ConnectedBrowser>>(
      future: _loadConnectedBrowsers(),
      builder: (context, snapshot) {
        final browsers = snapshot.data ?? [];
        final isLoading = snapshot.connectionState == ConnectionState.waiting;

        return _buildSectionCard(
          title: 'Connected Browsers',
          children: [
            if (isLoading)
              const Padding(
                padding: EdgeInsets.all(16),
                child: CircularProgressIndicator(),
              )
            else if (browsers.isEmpty)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Center(
                  child: Text(
                    'No connected browsers detected',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Colors.grey,
                        ),
                  ),
                ),
              )
            else
              ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: browsers.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final browser = browsers[index];
                  return _buildBrowserItem(context, browser);
                },
              ),
          ],
        );
      },
    );
  }

  /// Individual browser item
  Widget _buildBrowserItem(BuildContext context, ConnectedBrowser browser) {
    final idPreview = browser.extensionId.isEmpty
        ? 'Not registered'
        : (browser.extensionId.length > 12
            ? '${browser.extensionId.substring(0, 8)}...'
            : browser.extensionId);
    final sessionPreview = browser.sessionId.isNotEmpty
        ? 'Session ${browser.sessionId.substring(0, browser.sessionId.length >= 8 ? 8 : browser.sessionId.length)}'
        : 'No active session';

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
      child: Row(
        children: [
          // Browser icon
          _getBrowserIcon(browser.name),
          const SizedBox(width: 12),

          // Browser info
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  browser.name,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Extension ID: $idPreview',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Colors.grey,
                        fontFamily: 'Courier',
                      ),
                ),
                const SizedBox(height: 4),
                Text(
                  '$sessionPreview • ${browser.requestCount} req${browser.lastConnectedRaw.isNotEmpty ? ' • ${_formatTime(browser.lastConnected)}' : ''}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Colors.grey,
                      ),
                ),
              ],
            ),
          ),

          // Status, individual allow toggle & actions
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: browser.isConnected
                          ? (browser.isAllowed
                              ? Colors.green.withValues(alpha: 0.12)
                              : Colors.orange.withValues(alpha: 0.12))
                          : (browser.isAllowed && browser.isRegistered
                              ? Colors.blue.withValues(alpha: 0.12)
                              : Colors.grey.withValues(alpha: 0.12)),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      browser.isConnected
                          ? (browser.isAllowed
                              ? 'Connected'
                              : 'Connected • Blocked')
                          : (!browser.isRegistered
                              ? 'Unregistered'
                              : (browser.isAllowed ? 'Allowed' : 'Blocked')),
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: browser.isConnected
                                ? (browser.isAllowed
                                    ? Colors.green
                                    : Colors.orange)
                                : (browser.isAllowed && browser.isRegistered
                                    ? Colors.blue
                                    : Colors.grey),
                            fontWeight: FontWeight.w500,
                          ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Switch(
                    value: _allowAllBrowsers ? true : browser.isAllowed,
                    onChanged: _allowAllBrowsers
                        ? null
                        : (allowed) async {
                            await PlatformService.setBrowserAllowed(
                              browser.key,
                              allowed,
                            );
                            if (mounted) setState(() {});
                          },
                  ),
                ],
              ),
              PopupMenuButton(
                itemBuilder: (context) => [
                  PopupMenuItem(
                    child: const Text('View Details'),
                    onTap: () => _showBrowserDetails(context, browser),
                  ),
                  PopupMenuItem(
                    child: const Text('Revoke Access'),
                    onTap: () => _revokeBrowserAccess(context, browser),
                  ),
                ],
                child: const Icon(Icons.more_vert, size: 20),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Browser extension info section
  Widget _buildBrowserExtensionInfoSection() {
    return _buildSectionCard(
      title: 'About Browser Extension',
      children: [
        Text(
          'The NexxPass browser extension provides secure autofill for login forms across your favorite websites.',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 12),
        Text(
          'Features:',
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.bold,
              ),
        ),
        const SizedBox(height: 8),
        ...[
          'Automatic login form detection',
          'One-click credential autofill',
          'Password generation',
          'Credential search and filtering',
          'Secure communication via HMAC-SHA256',
          'No password caching',
          'Automatic session lock',
        ].map(
          (feature) => Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              children: [
                const Icon(Icons.check_circle_outline, size: 16),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    feature,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        ElevatedButton.icon(
          onPressed: () => _openBrowserExtensionStore(context),
          icon: const Icon(Icons.download),
          label: const Text('Install Extension'),
        ),
      ],
    );
  }

  /// macOS setup guide section
  Widget _buildMacOSSetupGuideSection() {
    return _buildSectionCard(
      title: 'Setup Guide (macOS)',
      children: [
        Text(
          'To use the browser extension with NexxPass:',
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.bold,
              ),
        ),
        const SizedBox(height: 12),
        _buildSetupStep(context, 1, 'Install the Extension',
            'Download NexxPass from the Chrome Web Store or Firefox Add-ons.'),
        _buildSetupStep(
          context,
          2,
          'Grant Permissions',
          'When prompted, grant the extension permissions to access your vault.',
        ),
        _buildSetupStep(
          context,
          3,
          'Keep NexxPass Running',
          'The desktop app must be running for the extension to work.',
        ),
        _buildSetupStep(
          context,
          4,
          'Visit a Login Page',
          'Navigate to any website with a login form and click the extension icon.',
        ),
        const SizedBox(height: 12),
        ElevatedButton.icon(
          onPressed: () => _showNativeHostInstallationGuide(context),
          icon: const Icon(Icons.help_outline),
          label: const Text('Troubleshooting'),
        ),
      ],
    );
  }

  /// Single setup step
  Widget _buildSetupStep(
    BuildContext context,
    int step,
    String title,
    String description,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Center(
              child: Text(
                step.toString(),
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                ),
                const SizedBox(height: 4),
                Text(
                  description,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Colors.grey,
                      ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // Helper methods

  Widget _getBrowserIcon(String browserName) {
    final iconData = switch (browserName.toLowerCase()) {
      'chrome' => Icons.language,
      'firefox' => Icons.language,
      'safari' => Icons.language,
      'edge' => Icons.language,
      _ => Icons.language,
    };

    return Icon(iconData, size: 32);
  }

  String _formatTime(DateTime dateTime) {
    final now = DateTime.now();
    final diff = now.difference(dateTime);

    if (diff.inMinutes < 1) {
      return 'Just now';
    } else if (diff.inHours < 1) {
      return '${diff.inMinutes}m ago';
    } else if (diff.inDays < 1) {
      return '${diff.inHours}h ago';
    } else if (diff.inDays < 7) {
      return '${diff.inDays}d ago';
    } else {
      return '${dateTime.month}/${dateTime.day}/${dateTime.year}';
    }
  }

  void _showBrowserDetails(BuildContext context, ConnectedBrowser browser) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Browser Details'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _detailRow('Browser:', browser.name),
            _detailRow('Extension ID:', browser.extensionId),
            _detailRow('Status:', browser.isConnected ? 'Connected' : 'Inactive'),
            _detailRow(
              'Last Connected:',
              _formatTime(browser.lastConnected),
            ),
            _detailRow('Connections:', browser.requestCount.toString()),
            if (browser.platform.isNotEmpty)
              _detailRow('Platform:', browser.platform),
          ],
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          FilledButton.icon(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('Close', maxLines: 1, softWrap: false),
          ),
        ],
      ),
    );
  }

  Widget _detailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 100,
            child: Text(
              label,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
          Expanded(
            child: SelectableText(value),
          ),
        ],
      ),
    );
  }

  void _revokeBrowserAccess(BuildContext context, ConnectedBrowser browser) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Revoke Access'),
        content: Text(
          'Are you sure you want to revoke access for ${browser.name}? The extension will need to re-authenticate the next time it connects.',
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('Cancel', maxLines: 1, softWrap: false),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () async {
              try {
                await PlatformService.revokeBrowserAccess(
                  browser.extensionId,
                  browser: browser.key,
                );
                if (!context.mounted) return;
                Navigator.pop(context);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Access revoked for ${browser.name}'),
                  ),
                );
                setState(() {}); // Refresh the browser list
              } catch (e) {
                if (!context.mounted) return;
                Navigator.pop(context);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Error: $e')),
                );
              }
            },
            icon: const Icon(Icons.link_off_rounded, size: 18),
            label: const Text('Revoke', maxLines: 1, softWrap: false),
          ),
        ],
      ),
    );
  }

  void _showNativeHostInstallationGuide(BuildContext context) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Native Messaging Host Installation'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'The native messaging host is a small application that enables secure communication between your browser and NexxPass.',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 16),
              Text(
                'Installation Steps:',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
              const SizedBox(height: 8),
              _buildSetupStep(
                context,
                1,
                'Download Host',
                'The host comes bundled with NexxPass. No additional download needed.',
              ),
              _buildSetupStep(
                context,
                2,
                'Register with Browser',
                'NexxPass automatically registers with Chrome and Firefox on first run.',
              ),
              _buildSetupStep(
                context,
                3,
                'Verify Installation',
                'Open the browser extension and check the status indicator.',
              ),
              const SizedBox(height: 16),
              Text(
                'If you encounter issues:',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
              const SizedBox(height: 8),
              _buildBulletPoint(
                'Restart NexxPass and your browser',
              ),
              _buildBulletPoint(
                'Check that browser extension support is enabled (toggle above)',
              ),
              _buildBulletPoint(
                'Verify NexxPass is running (check menu bar)',
              ),
            ],
          ),
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('Close', maxLines: 1, softWrap: false),
          ),
          FilledButton.icon(
            onPressed: () {
              // Open documentation
              PlatformService.openURL(AppConstants.browserExtensionDocsUrl);
            },
            icon: const Icon(Icons.open_in_new_rounded, size: 18),
            label: const Text('Docs', maxLines: 1, softWrap: false),
          ),
        ],
      ),
    );
  }

  Widget _buildBulletPoint(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('• ', style: TextStyle(fontWeight: FontWeight.bold)),
          Expanded(
            child: Text(text, style: Theme.of(context).textTheme.bodySmall),
          ),
        ],
      ),
    );
  }

  void _openBrowserExtensionStore(BuildContext context) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Install Browser Extension'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.language),
              title: const Text('Chrome Web Store'),
              subtitle: const Text('For Chrome and Chromium browsers'),
              onTap: () {
                PlatformService.openURL(AppConstants.chromeWebStoreUrl);
                Navigator.pop(context);
              },
            ),
            ListTile(
              leading: const Icon(Icons.language),
              title: const Text('Firefox Add-ons'),
              subtitle: const Text('For Firefox'),
              onTap: () {
                PlatformService.openURL(AppConstants.firefoxAddonsUrl);
                Navigator.pop(context);
              },
            ),
          ],
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          FilledButton.icon(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('Close', maxLines: 1, softWrap: false),
          ),
        ],
      ),
    );
  }
}

/// Model for connected browser information
class ConnectedBrowser {
  final String key;
  final String name;
  final String extensionId;
  final bool isRegistered;
  final bool isAllowed;
  final bool isConnected;
  final String sessionId;
  final String lastConnectedRaw;
  final DateTime lastConnected;
  final int requestCount;
  final String platform;

  ConnectedBrowser({
    required this.key,
    required this.name,
    required this.extensionId,
    required this.isRegistered,
    required this.isAllowed,
    required this.isConnected,
    required this.sessionId,
    required this.lastConnectedRaw,
    required this.lastConnected,
    required this.requestCount,
    this.platform = '',
  });

  factory ConnectedBrowser.fromJson(Map<String, dynamic> json) {
    final name = json['name'] as String? ?? 'Unknown';
    final rawLast = json['lastConnected'] as String? ?? '';
    return ConnectedBrowser(
      key: json['key'] as String? ?? name.toLowerCase(),
      name: name,
      extensionId: json['extensionId'] as String? ?? '',
      isRegistered: json['isRegistered'] as bool? ?? false,
      isAllowed: json['isAllowed'] as bool? ?? false,
      isConnected: json['isConnected'] as bool? ?? false,
      sessionId: json['sessionId'] as String? ?? '',
      lastConnectedRaw: rawLast,
      lastConnected: rawLast.isNotEmpty
          ? (DateTime.tryParse(rawLast) ?? DateTime.now())
          : DateTime.now(),
      requestCount: json['requestCount'] as int? ?? 0,
      platform: json['platform'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'key': key,
      'name': name,
      'extensionId': extensionId,
      'isRegistered': isRegistered,
      'isAllowed': isAllowed,
      'isConnected': isConnected,
      'sessionId': sessionId,
      'lastConnected': lastConnectedRaw,
      'requestCount': requestCount,
      'platform': platform,
    };
  }
}
