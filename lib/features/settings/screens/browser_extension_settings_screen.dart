import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/constants/settings_store.dart';
import '../../../services/platform_service.dart';
import '../../../widgets/floating_pill_header.dart';
import '../../../widgets/macos_ui_ref_kit.dart';
import '../providers/settings_provider.dart';
import '../widgets/settings_frosted_widgets.dart';
import '../../../app/tokens.dart';
import '../../../widgets/app_toast.dart';
import '../../../widgets/rounded_spinner.dart';
import '../../../widgets/app_switch.dart';

/// Browser Extension Settings Screen
///
/// Manages browser extension support including:
/// - Toggle to enable/disable browser extension support
/// - List of currently connected browsers
/// - Native messaging host status
/// - Browser extension permissions
class BrowserExtensionSettingsScreen extends ConsumerStatefulWidget {
  final bool showAppBar;

  const BrowserExtensionSettingsScreen({super.key, this.showAppBar = true});

  @override
  ConsumerState<BrowserExtensionSettingsScreen> createState() =>
      _BrowserExtensionSettingsScreenState();
}

class _BrowserExtensionSettingsScreenState
    extends ConsumerState<BrowserExtensionSettingsScreen> {
  bool _allowAllBrowsers = false;
  String _accessMode = 'ask'; // 'off' | 'ask' | 'allow_all'
  List<ConnectedBrowser> _browsers = const [];
  bool _loadingBrowsers = true;

  @override
  void initState() {
    super.initState();
    _loadExtensionConfig();
  }

  Future<void> _loadExtensionConfig() async {
    try {
      final allowAll = await PlatformService.getAllowAllBrowsers();
      final rows = await PlatformService.getConnectedBrowsers();
      final browsers = rows.map(ConnectedBrowser.fromJson).toList();
      final enabled =
          ref.read(settingsProvider).isBrowserExtensionEnabled ??
          SettingsStore.browserExtensionEnabled;
      final savedMode = SettingsStore.browserAccessMode;
      // Migrate legacy 'custom' mode cleanly to 'ask' (policy-only modes).
      final normalizedSaved =
          (savedMode == 'off' || savedMode == 'ask' || savedMode == 'allow_all')
          ? savedMode
          : null;
      final resolvedMode =
          normalizedSaved ??
          (!enabled ? 'off' : (allowAll ? 'allow_all' : 'ask'));
      if (!mounted) return;
      setState(() {
        _allowAllBrowsers = allowAll;
        _accessMode = resolvedMode;
        _browsers = browsers;
        _loadingBrowsers = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingBrowsers = false;
      });
    }
  }

  /// Updates ONLY the connection policy ('off' | 'ask' | 'allow_all')
  /// without modifying or wiping existing allowed browser sessions.
  Future<void> _setAccessMode(String mode) async {
    setState(() => _accessMode = mode);
    SettingsStore.browserAccessMode = mode;
    try {
      if (mode == 'off') {
        await ref
            .read(settingsProvider.notifier)
            .setBrowserExtensionEnabled(false);
        await PlatformService.setAllowAllBrowsers(false);
        if (mounted) setState(() => _allowAllBrowsers = false);
      } else if (mode == 'allow_all') {
        await ref
            .read(settingsProvider.notifier)
            .setBrowserExtensionEnabled(true);
        await PlatformService.setAllowAllBrowsers(true);
        if (mounted) setState(() => _allowAllBrowsers = true);
      } else {
        // 'ask'
        await ref
            .read(settingsProvider.notifier)
            .setBrowserExtensionEnabled(true);
        await PlatformService.setAllowAllBrowsers(false);
        if (mounted) setState(() => _allowAllBrowsers = false);
      }
      await _loadExtensionConfig();
    } catch (e) {
      if (!mounted) return;
      AppToast.snack(context, SnackBar(content: Text('Error: $e')));
    }
  }

  /// Revokes and removes a single allowed browser extension session.
  Future<void> _revokeBrowserSession(ConnectedBrowser browser) async {
    try {
      await PlatformService.revokeBrowserAccess(
        browser.extensionId.isNotEmpty ? browser.extensionId : browser.key,
        browser: browser.key,
      );
      await _loadExtensionConfig();
    } catch (e) {
      if (!mounted) return;
      AppToast.snack(context, SnackBar(content: Text('Error: $e')));
    }
  }

  String _browserSubtitle(ConnectedBrowser browser) {
    if (browser.isConnected) {
      return browser.extensionId.isNotEmpty
          ? 'Allowed · Active session'
          : 'Allowed · Connected';
    }
    return 'Allowed · Extension session';
  }

  Widget _buildMacosUiRefScreen(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final accent = MacosUiTokens.accentOf(context);

    Widget radioIndicator(bool selected) {
      return AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        width: 20,
        height: 20,
        decoration: BoxDecoration(
          borderRadius: AppRadius.radiusXs,
          color: isDark ? AppPalette.surfaceDark : Colors.white,
          border: Border.all(
            color: selected
                ? accent
                : (isDark
                      ? Colors.white.withValues(alpha: 0.35)
                      : const Color(0xFF9A9AA2)),
            width: selected ? 6 : 2,
          ),
        ),
      );
    }

    Widget modeRow({
      required String mode,
      required String title,
      required String subtitle,
      bool isLast = false,
    }) {
      final selected = _accessMode == mode;
      return InkWell(
        onTap: () => _setAccessMode(mode),
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            border: isLast
                ? null
                : Border(
                    bottom: BorderSide(color: MacosUiTokens.hairline(isDark)),
                  ),
          ),
          child: Row(
            children: [
              radioIndicator(selected),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: scheme.onSurface,
                      ),
                    ),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    Widget glassCard({required Widget child}) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
        decoration: BoxDecoration(
          color: isDark
              ? AppPalette.surfaceDark.withValues(alpha: 0.68)
              : Colors.white.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: MacosUiTokens.paneBorder(isDark)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.24 : 0.06),
              blurRadius: 24,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: child,
      );
    }

    // Show currently allowed Chromium & Gecko extension sessions (no Safari).
    final allowedBrowsers = _browsers.where((b) {
      final key = b.key.toLowerCase();
      if (key == 'safari') return false;
      return b.isAllowed;
    }).toList();

    return Material(
      color: Colors.transparent,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(36, 16, 36, 28),
        children: [
          // Header: Browsers + "Install Extension" glass pill button
          Row(
            children: [
              Expanded(
                child: Text(
                  'Browsers',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                  ),
                ),
              ),
              MacosGlassPillButton(
                label: 'Install Extension',
                icon: CupertinoIcons.arrow_down_circle,
                onPressed: () => _openBrowserExtensionStore(context),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Connection policy radio card (3 modes: Off / Ask each time / Allow all)
          glassCard(
            child: Column(
              children: [
                modeRow(
                  mode: 'off',
                  title: 'Off',
                  subtitle: 'No browser extension support',
                ),
                modeRow(
                  mode: 'ask',
                  title: 'Ask each time',
                  subtitle: 'New browsers ask first',
                ),
                modeRow(
                  mode: 'allow_all',
                  title: 'Allow all',
                  subtitle: 'Let extensions connect without asking',
                  isLast: true,
                ),
              ],
            ),
          ),

          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Allowed extensions',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              IconButton(
                onPressed: _loadExtensionConfig,
                tooltip: 'Refresh sessions',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  CupertinoIcons.refresh,
                  size: 15,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),

          // Allowed extension sessions with Delete / Revoke button
          glassCard(
            child: _loadingBrowsers
                ? const Padding(
                    padding: EdgeInsets.all(20),
                    child: Center(child: RoundedSpinner()),
                  )
                : allowedBrowsers.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Column(
                      children: [
                        Icon(
                          CupertinoIcons.globe,
                          size: 28,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'No allowed extensions yet',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'Approved Chromium and Firefox extension sessions will appear here.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  )
                : Column(
                    children: [
                      for (var i = 0; i < allowedBrowsers.length; i++)
                        Builder(
                          builder: (context) {
                            final b = allowedBrowsers[i];
                            final isLast = i == allowedBrowsers.length - 1;
                            final redTone = MacosUiTokens.statusRed(isDark);
                            return Container(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              decoration: BoxDecoration(
                                border: isLast
                                    ? null
                                    : Border(
                                        bottom: BorderSide(
                                          color: MacosUiTokens.hairline(isDark),
                                        ),
                                      ),
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 34,
                                    height: 34,
                                    decoration: BoxDecoration(
                                      borderRadius: AppRadius.radiusSm,
                                      color: isDark
                                          ? AppPalette.raisedDark
                                          : const Color(0xFF5F5F64),
                                    ),
                                    child: const Icon(
                                      CupertinoIcons.globe,
                                      size: 16,
                                      color: Colors.white,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          b.name,
                                          style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w500,
                                            color: scheme.onSurface,
                                          ),
                                        ),
                                        Text(
                                          _browserSubtitle(b),
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: scheme.onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Material(
                                    color: Colors.transparent,
                                    child: InkWell(
                                      onTap: () => _revokeBrowserSession(b),
                                      borderRadius: BorderRadius.circular(
                                        AppRadius.sm,
                                      ),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 6,
                                        ),
                                        decoration: BoxDecoration(
                                          color: redTone.withValues(
                                            alpha: isDark ? 0.16 : 0.10,
                                          ),
                                          borderRadius: AppRadius.radiusXs,
                                          border: Border.all(
                                            color: redTone.withValues(
                                              alpha: isDark ? 0.35 : 0.24,
                                            ),
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              CupertinoIcons.trash,
                                              size: 13,
                                              color: redTone,
                                            ),
                                            const SizedBox(width: 5),
                                            Text(
                                              'Remove',
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                                color: redTone,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                    ],
                  ),
          ),

          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Removing an extension revokes its session immediately. Changing the policy above keeps existing allowed sessions intact.',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => _showNativeHostInstallationGuide(context),
                child: Text(
                  'Troubleshooting',
                  style: TextStyle(fontSize: 12, color: accent),
                ),
              ),
            ],
          ),
          const MacosSectionLabel('Behavior'),
          MacosSettingsCard(
            children: [
              MacosSettingsRow(
                title: 'Allow insecure HTTP captures',
                subtitle: 'Off blocks http:// sites',
                isLast: true,
                trailing: AppSwitch(
                  value: ref.watch(allowInsecureCapturesProvider),
                  activeTrackColor: accent,
                  onChanged: (v) =>
                      ref.read(allowInsecureCapturesProvider.notifier).state =
                          v,
                ),
              ),
            ],
          ),
        ],
      ),
    );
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
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w600),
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

    if (isMacOS && !widget.showAppBar) {
      return _buildMacosUiRefScreen(context);
    }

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
            if (isMacOS) ...[
              const SizedBox(height: 24),
              _buildMacOSSetupGuideSection(),
            ],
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
                        style: Theme.of(context).textTheme.bodyMedium
                            ?.copyWith(fontWeight: FontWeight.w500),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Allow the NexxPass browser extension to access your vault for autofill.',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                AppSwitch(
                  value: isEnabled ?? false,
                  onChanged: (value) async {
                    try {
                      await ref
                          .read(settingsProvider.notifier)
                          .setBrowserExtensionEnabled(value);

                      if (!context.mounted) return;

                      AppToast.snack(
                        context,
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
                      AppToast.snack(
                        context,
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
                        style: Theme.of(context).textTheme.bodyMedium
                            ?.copyWith(fontWeight: FontWeight.w500),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _allowAllBrowsers
                            ? 'All detected browsers can connect. Turn off to allow only registered browsers below.'
                            : 'Only registered browsers toggled on below can access your vault.',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                AppSwitch(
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
            const Divider(height: 24),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => _openBrowserExtensionStore(context),
                icon: const Icon(Icons.download_outlined),
                label: const Text('Install Extension'),
              ),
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
                child: RoundedSpinner(),
              )
            else if (browsers.isEmpty)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Center(
                  child: Text(
                    'No connected browsers detected',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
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
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(fontWeight: FontWeight.w500),
                ),
                const SizedBox(height: 4),
                Text(
                  'Extension ID: $idPreview',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontFamily: 'Courier',
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '$sessionPreview • ${browser.requestCount} req${browser.lastConnectedRaw.isNotEmpty ? ' • ${_formatTime(browser.lastConnected)}' : ''}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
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
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: browser.isConnected
                          ? (browser.isAllowed
                                ? AppColors.success.withValues(alpha: 0.12)
                                : AppColors.warningStrong.withValues(
                                    alpha: 0.12,
                                  ))
                          : (browser.isAllowed && browser.isRegistered
                                ? AppColors.recordNeutral.withValues(
                                    alpha: 0.12,
                                  )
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
                                  ? AppColors.success
                                  : AppColors.warningStrong)
                            : (browser.isAllowed && browser.isRegistered
                                  ? AppColors.recordNeutral
                                  : Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant),
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  AppSwitch(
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

  /// macOS setup guide section
  Widget _buildMacOSSetupGuideSection() {
    return _buildSectionCard(
      title: 'Setup Guide (macOS)',
      children: [
        Text(
          'To use the browser extension with NexxPass:',
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        _buildSetupStep(
          context,
          1,
          'Grant Permissions',
          'When prompted, grant the extension permissions to access your vault.',
        ),
        _buildSetupStep(
          context,
          2,
          'Keep NexxPass Running',
          'The desktop app must be running for the extension to work.',
        ),
        _buildSetupStep(
          context,
          3,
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
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Center(
              child: Text(
                step.toString(),
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onPrimary,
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
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(fontWeight: FontWeight.w500),
                ),
                const SizedBox(height: 4),
                Text(
                  description,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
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
            _detailRow(
              'Status:',
              browser.isConnected ? 'Connected' : 'Inactive',
            ),
            _detailRow('Last Connected:', _formatTime(browser.lastConnected)),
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
          Expanded(child: SelectableText(value)),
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
                AppToast.snack(
                  context,
                  SnackBar(content: Text('Access revoked for ${browser.name}')),
                );
                setState(() {}); // Refresh the browser list
              } catch (e) {
                if (!context.mounted) return;
                Navigator.pop(context);
                AppToast.snack(context, SnackBar(content: Text('Error: $e')));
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
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(fontWeight: FontWeight.bold),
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
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              _buildBulletPoint('Restart NexxPass and your browser'),
              _buildBulletPoint(
                'Check that browser extension support is enabled (toggle above)',
              ),
              _buildBulletPoint('Verify NexxPass is running (check menu bar)'),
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
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final accent = MacosUiTokens.accentOf(context);

    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: isDark ? 0.36 : 0.18),
      builder: (dialogContext) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: Container(
          width: 400,
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            color: isDark
                ? AppPalette.surfaceDark.withValues(alpha: 0.96)
                : Colors.white.withValues(alpha: 0.95),
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: MacosUiTokens.paneBorder(isDark)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.16),
                blurRadius: 32,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Install Browser Extension',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Choose your browser engine to install NexxPass.',
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              MacosSettingsCard(
                children: [
                  MacosSettingsRow(
                    title: 'Chromium Browsers',
                    subtitle: 'Chrome, Brave, Edge, Arc, Vivaldi',
                    leading: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        borderRadius: AppRadius.radiusSm,
                        color: accent,
                      ),
                      child: Icon(
                        CupertinoIcons.globe,
                        size: 16,
                        color: AppPalette.on(accent),
                      ),
                    ),
                    trailing: Icon(
                      CupertinoIcons.chevron_right,
                      size: 14,
                      color: scheme.onSurfaceVariant,
                    ),
                    onTap: () {
                      PlatformService.openURL(AppConstants.chromeWebStoreUrl);
                      Navigator.pop(dialogContext);
                    },
                  ),
                  MacosSettingsRow(
                    title: 'Firefox & Gecko Browsers',
                    subtitle: 'Firefox, Zen, LibreWolf',
                    isLast: true,
                    leading: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        borderRadius: AppRadius.radiusSm,
                        color: MacosUiTokens.statusAmber(isDark),
                      ),
                      child: const Icon(
                        CupertinoIcons.flame,
                        size: 16,
                        color: Colors.white,
                      ),
                    ),
                    trailing: Icon(
                      CupertinoIcons.chevron_right,
                      size: 14,
                      color: scheme.onSurfaceVariant,
                    ),
                    onTap: () {
                      PlatformService.openURL(AppConstants.firefoxAddonsUrl);
                      Navigator.pop(dialogContext);
                    },
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerRight,
                child: MacosGlassPillButton(
                  label: 'Close',
                  onPressed: () => Navigator.pop(dialogContext),
                ),
              ),
            ],
          ),
        ),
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
