import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../widgets/floating_pill_header.dart';
import '../../../widgets/macos_ui_ref_kit.dart';
import '../../settings/providers/settings_provider.dart';
import '../autofill_platform_service.dart' show BrowserAutofillMode;
import '../providers/autofill_providers.dart';
import '../../../app/tokens.dart';
import '../../../core/utils/platform_ui.dart';
import '../../../widgets/app_toast.dart';
import '../../../widgets/rounded_spinner.dart';
import '../../../widgets/app_switch.dart';

/// Settings screen for AutoFill & Passkeys integration.
class AutofillSettingsScreen extends ConsumerStatefulWidget {
  final bool showAppBar;
  const AutofillSettingsScreen({super.key, this.showAppBar = true});

  @override
  ConsumerState<AutofillSettingsScreen> createState() =>
      _AutofillSettingsScreenState();
}

class _AutofillSettingsScreenState
    extends ConsumerState<AutofillSettingsScreen> {
  /// Coming back from Android or browser settings: re-read what changed.
  late final AppLifecycleListener _lifecycle = AppLifecycleListener(
    onResume: () {
      if (mounted) refreshAutofillState(ref);
    },
  );

  @override
  void initState() {
    super.initState();
    _lifecycle;
    Future.microtask(() => refreshAutofillState(ref));
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _setFillEnabled(bool enabled) async {
    final service = ref.read(autofillPlatformServiceProvider);
    ref.read(autofillFillEnabledProvider.notifier).state = enabled;
    try {
      await service.setFillEnabled(enabled);
    } catch (_) {
      // Best-effort — the toggle is persisted natively.
    }
  }

  Future<void> _handleToggleFill(bool enabled) async {
    await _setFillEnabled(enabled);
  }

  Future<void> _setInlineSuggestions(bool inline) async {
    ref.read(autofillInlineSuggestionsProvider.notifier).state = inline;
    try {
      await ref
          .read(autofillPlatformServiceProvider)
          .setInlineSuggestions(inline);
    } catch (_) {
      // Best-effort — the choice is persisted natively.
    }
  }

  Future<void> _openBrowserSettings(BrowserAutofillMode browser) async {
    final opened = await ref
        .read(autofillPlatformServiceProvider)
        .openBrowserAutofillSettings(browser.packageName);
    if (!opened && mounted) {
      AppToast.snack(
        context,
        SnackBar(content: Text('Could not open ${browser.label}')),
      );
    }
  }

  Future<void> _setSaveOffers(bool enabled) async {
    ref.read(autofillSaveOffersProvider.notifier).state = enabled;
    try {
      await ref
          .read(autofillPlatformServiceProvider)
          .setSaveOffersEnabled(enabled);
    } catch (_) {
      // Best-effort — the choice is persisted natively.
    }
  }

  static final RegExp _packageNamePattern = RegExp(
    r'^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$',
  );

  Future<void> _addExcludedPackage(String rawPackage) async {
    final normalized = rawPackage.trim().toLowerCase();
    if (!_packageNamePattern.hasMatch(normalized)) return;
    final current = ref.read(autofillExcludedPackagesProvider);
    if (current.contains(normalized)) return;
    final next = <String>[...current, normalized]..sort();
    ref.read(autofillExcludedPackagesProvider.notifier).state = next;
    try {
      final persisted = await ref
          .read(autofillPlatformServiceProvider)
          .setExcludedPackages(next);
      if (mounted) {
        ref.read(autofillExcludedPackagesProvider.notifier).state = persisted;
      }
    } catch (_) {
      // Best-effort — state already updated optimistically.
    }
  }

  Future<void> _removeExcludedPackage(String packageName) async {
    final current = ref.read(autofillExcludedPackagesProvider);
    final next = current.where((p) => p != packageName).toList();
    ref.read(autofillExcludedPackagesProvider.notifier).state = next;
    try {
      final persisted = await ref
          .read(autofillPlatformServiceProvider)
          .setExcludedPackages(next);
      if (mounted) {
        ref.read(autofillExcludedPackagesProvider.notifier).state = persisted;
      }
    } catch (_) {
      // Best-effort.
    }
  }

  Future<void> _showAddExcludedAppDialog() async {
    final service = ref.read(autofillPlatformServiceProvider);
    final selectedPackage = await showDialog<String>(
      context: context,
      builder: (_) => _AddExcludedAppDialog(
        installedAppsFuture: service.listInstalledApps(),
        alreadyExcluded: ref.read(autofillExcludedPackagesProvider),
        packageNamePattern: _packageNamePattern,
      ),
    );
    if (selectedPackage != null && selectedPackage.isNotEmpty) {
      await _addExcludedPackage(selectedPackage);
    }
  }

  Future<void> _openSettings() async {
    final service = ref.read(autofillPlatformServiceProvider);
    try {
      await service.openSettings();
    } catch (_) {
      if (mounted) {
        AppToast.snack(
          context,
          SnackBar(
            content: Text(
              isMacOSUi
                  ? 'Could not open AutoFill settings'
                  : 'Could not open autofill settings',
            ),
          ),
        );
      }
    }
  }

  Widget _buildMacosUiRefAutofill(
    BuildContext context, {
    required bool active,
    required bool fillEnabled,
    required bool inlineSuggestions,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final accent = MacosUiTokens.accent(isDark);
    final allowInsecure = ref.watch(allowInsecureCapturesProvider);

    return Material(
      color: Colors.transparent,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(36, 16, 36, 28),
        children: [
          Text(
            'AutoFill',
            style: theme.textTheme.headlineSmall?.copyWith(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
            ),
          ),
          const MacosSectionLabel('macOS AutoFill'),
          MacosSettingsCard(
            children: [
              MacosSettingsRow(
                title: 'Use NexxPass for AutoFill',
                subtitle: active
                    ? 'Enabled in System Settings › AutoFill & Passwords'
                    : 'Enable in System Settings › AutoFill & Passwords',
                trailing: MacosGlassPillButton(
                  label: 'Open System Settings',
                  onPressed: _openSettings,
                ),
              ),
              MacosSettingsRow(
                title: 'Passwords & passkeys',
                trailing: AppSwitch(
                  value: fillEnabled,
                  activeTrackColor: accent,
                  onChanged: _handleToggleFill,
                ),
              ),
              MacosSettingsRow(
                title: 'Show inline suggestions',
                subtitle: 'Key button inside login fields',
                isLast: true,
                trailing: AppSwitch(
                  value: inlineSuggestions,
                  activeTrackColor: accent,
                  onChanged: _setInlineSuggestions,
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
                  value: allowInsecure,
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final isMac = !kIsWeb && theme.platform == TargetPlatform.macOS;
    final isAndroid = !kIsWeb && theme.platform == TargetPlatform.android;
    final activeSnapshot = ref.watch(autofillActiveProvider);
    final fillEnabled = ref.watch(autofillFillEnabledProvider);
    final inlineSuggestions = ref.watch(autofillInlineSuggestionsProvider);
    final excludedPackages = ref.watch(autofillExcludedPackagesProvider);

    final active = switch (activeSnapshot) {
      AsyncData(:final value) => value,
      _ => false,
    };

    if (isMac && !widget.showAppBar) {
      return _buildMacosUiRefAutofill(
        context,
        active: active,
        fillEnabled: fillEnabled,
        inlineSuggestions: inlineSuggestions,
      );
    }

    final Widget body;

    if (isMac) {
      body = ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        children: [
          // macOS Active Status Banner Card
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: isDark ? AppPalette.surfaceDark : AppPalette.canvasLight,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.12)
                    : Colors.black.withValues(alpha: 0.08),
                width: 1.0,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: AppColors.success.withValues(
                          alpha: isDark ? 0.22 : 0.14,
                        ),
                        borderRadius: AppRadius.radiusSm,
                      ),
                      child: Icon(
                        Icons.check_circle_rounded,
                        size: 20,
                        color: AppColors.stateText(
                          AppColors.success,
                          isDark: isDark,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                'AutoFill & Passkeys Active',
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14.5,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.success.withValues(
                                    alpha: 0.15,
                                  ),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  'DEFAULT ON MAC',
                                  style: TextStyle(
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.stateText(
                                      AppColors.success,
                                      isDark: isDark,
                                    ),
                                    letterSpacing: 0.5,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'NexxPass is configured to manage and fill logins, passwords, and passkeys. AutoFill is enabled by default in the app.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              fontSize: 12.5,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),

                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.settings_outlined, size: 16),
                    label: const Text(
                      'Open macOS Passwords Settings (Optional)',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                    onPressed: _openSettings,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          // Toggles Section
          Text(
            'AUTOFILL & PASSKEY PREFERENCES',
            style: theme.textTheme.labelSmall?.copyWith(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
              letterSpacing: 0.6,
            ),
          ),
          const SizedBox(height: 8),

          Container(
            decoration: BoxDecoration(
              color: isDark ? AppPalette.surfaceDark : AppPalette.canvasLight,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.08)
                    : Colors.black.withValues(alpha: 0.06),
              ),
            ),
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(AppRadius.md),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  AppSwitchListTile(
                    secondary: Icon(
                      CupertinoIcons.lock_shield,
                      color: scheme.primary,
                    ),
                    title: const Text('Auto-fill Passwords & Credentials'),
                    subtitle: const Text('Fill logins when you click a form'),
                    value: fillEnabled,
                    onChanged: _handleToggleFill,
                  ),
                  Divider(
                    height: 1,
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.07)
                        : Colors.black.withValues(alpha: 0.07),
                  ),
                  AppSwitchListTile(
                    secondary: const Icon(
                      CupertinoIcons.viewfinder_circle,
                      color: AppColors.success,
                    ),
                    title: const Text('Passkeys & FIDO2 WebAuthn Requests'),
                    subtitle: const Text(
                      'Create and use passkeys in Safari and browsers',
                    ),
                    value: fillEnabled,
                    onChanged: _handleToggleFill,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),

          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              'System-wide AutoFill needs a signed build (System Settings › Passwords).',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                fontSize: 11.5,
                height: 1.35,
              ),
            ),
          ),
          const SizedBox(height: 18),
        ],
      );
    } else {
      // Mobile / Android layout
      body = ListView(
        padding: EdgeInsets.only(
          top: widget.showAppBar ? floatingHeaderTopOffset(context) : 0,
          bottom: 32,
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Text(
              'Autofill lets NexxPass fill saved credentials into other '
              'apps and browsers. Filling always requires an unlocked vault.',
              style: theme.textTheme.bodyMedium,
            ),
          ),
          const Divider(),
          ListTile(
            leading: Icon(
              active ? Icons.tune_outlined : Icons.warning_amber_outlined,
              color: active ? null : theme.colorScheme.error,
            ),
            title: const Text('Autofill provider'),
            subtitle: Text(
              active
                  ? 'NexxPass is the active autofill provider.'
                  : 'Not active. Enable NexxPass in Android Settings.',
            ),
            trailing: switch (activeSnapshot) {
              AsyncLoading() => const SizedBox(
                width: 16,
                height: 16,
                child: RoundedSpinner(strokeWidth: 2),
              ),
              _ => null,
            },
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: FilledButton.tonalIcon(
              icon: const Icon(Icons.settings_outlined),
              label: Text(
                active
                    ? 'Open Android autofill settings'
                    : 'Enable in Android Settings',
              ),
              onPressed: _openSettings,
            ),
          ),
          if (isAndroid && active)
            for (final browser
                in ref.watch(browserAutofillStatusProvider).value ??
                    const <BrowserAutofillMode>[])
              if (!browser.usesAutofillService)
                _BrowserModeTile(
                  browser: browser,
                  onOpen: () => _openBrowserSettings(browser),
                ),
          const Divider(),
          AppSwitchListTile(
            secondary: const Icon(CupertinoIcons.arrow_2_circlepath),
            title: const Text('Suggest credentials in other apps'),
            subtitle: const Text('Off hides all suggestions'),
            value: fillEnabled,
            onChanged: _setFillEnabled,
          ),
          if (isAndroid) ...[
            const Divider(),
            AppSwitchListTile(
              key: const Key('autofill_save_offers'),
              secondary: const Icon(Icons.save_alt_rounded),
              title: const Text('Offer to save'),
              subtitle: const Text('Ask to save new logins, cards and details'),
              value: ref.watch(autofillSaveOffersProvider),
              onChanged: _setSaveOffers,
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.keyboard_outlined),
              title: const Text('Suggestion style'),
              subtitle: Text(
                inlineSuggestions
                    ? 'Keyboard toolbar — chips in the suggestion strip above '
                          'the keyboard.'
                    : 'Below the field — a dropdown list under the form field.',
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: SegmentedButton<bool>(
                segments: const [
                  ButtonSegment<bool>(
                    value: true,
                    icon: Icon(Icons.keyboard_alt_outlined),
                    label: Text('Keyboard'),
                  ),
                  ButtonSegment<bool>(
                    value: false,
                    icon: Icon(Icons.arrow_downward),
                    label: Text('Below field'),
                  ),
                ],
                selected: <bool>{inlineSuggestions},
                onSelectionChanged: (selection) =>
                    _setInlineSuggestions(selection.first),
              ),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.block_outlined),
              title: const Text('Excluded apps'),
              subtitle: Text(
                excludedPackages.isEmpty
                    ? 'Never suggest or prompt to save in apps you add here.'
                    : '${excludedPackages.length} ${excludedPackages.length == 1 ? 'app' : 'apps'} excluded from autofill & save prompts.',
              ),
              trailing: TextButton.icon(
                key: const Key('autofill_add_excluded_app'),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Add'),
                onPressed: _showAddExcludedAppDialog,
              ),
            ),
            if (excludedPackages.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: excludedPackages
                      .map(
                        (pkg) => InputChip(
                          label: Text(pkg),
                          deleteIcon: const Icon(Icons.close_rounded, size: 16),
                          onDeleted: () => _removeExcludedPackage(pkg),
                        ),
                      )
                      .toList(),
                ),
              ),
          ],
          const Divider(),
          const ListTile(
            leading: Icon(Icons.shield_outlined),
            title: Text('How matching works'),
            subtitle: Text(
              'Sites match by domain, apps by signing key. Look-alikes get nothing.',
            ),
          ),
        ],
      );
    }

    if (!widget.showAppBar) {
      return Scaffold(backgroundColor: Colors.transparent, body: body);
    }

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: const FloatingPillAppBar(title: 'Autofill & Passkeys'),
      body: body,
    );
  }
}

class _AddExcludedAppDialog extends StatefulWidget {
  final Future<List<Map<String, String>>> installedAppsFuture;
  final List<String> alreadyExcluded;
  final RegExp packageNamePattern;

  const _AddExcludedAppDialog({
    required this.installedAppsFuture,
    required this.alreadyExcluded,
    required this.packageNamePattern,
  });

  @override
  State<_AddExcludedAppDialog> createState() => _AddExcludedAppDialogState();
}

class _AddExcludedAppDialogState extends State<_AddExcludedAppDialog> {
  final _controller = TextEditingController();
  String _query = '';
  String? _validationError;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submitManual() {
    final normalized = _controller.text.trim().toLowerCase();
    if (!widget.packageNamePattern.hasMatch(normalized)) {
      setState(() {
        _validationError = 'Enter a valid package ID (e.g. com.app.name)';
      });
      return;
    }
    Navigator.of(context).pop(normalized);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Exclude App from Autofill'),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              decoration: InputDecoration(
                labelText: 'App name or package ID',
                hintText: 'e.g. com.example.bank',
                errorText: _validationError,
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                isDense: true,
              ),
              onChanged: (value) {
                setState(() {
                  _query = value.trim().toLowerCase();
                  _validationError = null;
                });
              },
              onSubmitted: (_) => _submitManual(),
            ),
            const SizedBox(height: 12),
            FutureBuilder<List<Map<String, String>>>(
              future: widget.installedAppsFuture,
              builder: (context, snapshot) {
                final apps = snapshot.data ?? const [];
                final filtered = apps
                    .where((app) {
                      final pkg = (app['packageName'] ?? '').toLowerCase();
                      final label = (app['label'] ?? '').toLowerCase();
                      if (widget.alreadyExcluded.contains(pkg)) return false;
                      if (_query.isEmpty) return true;
                      return label.contains(_query) || pkg.contains(_query);
                    })
                    .take(25)
                    .toList();

                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: RoundedSpinner(strokeWidth: 2),
                      ),
                    ),
                  );
                }
                if (filtered.isEmpty) {
                  return Text(
                    'Enter an Android package ID above (e.g. com.example.app) and tap Exclude.',
                    style: Theme.of(context).textTheme.bodySmall,
                  );
                }
                return ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: filtered.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final app = filtered[index];
                      final pkg = app['packageName'] ?? '';
                      final label = app['label'] ?? pkg;
                      return ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          pkg,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        trailing: const Icon(
                          Icons.add_circle_outline_rounded,
                          size: 20,
                        ),
                        onTap: () => Navigator.of(context).pop(pkg),
                      );
                    },
                  ),
                );
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submitManual, child: const Text('Exclude')),
      ],
    );
  }
}

/// A browser that fills with its own autofill, so NexxPass never sees its
/// forms, and the one setting that changes that.
class _BrowserModeTile extends StatelessWidget {
  const _BrowserModeTile({required this.browser, required this.onOpen});

  final BrowserAutofillMode browser;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      key: Key('browser_mode_${browser.packageName}'),
      leading: Icon(Icons.public_off_outlined, color: theme.colorScheme.error),
      title: Text('${browser.label} isn\'t using NexxPass'),
      subtitle: Text(
        'In ${browser.label}: Settings › Autofill services › '
        'Autofill using another service.',
      ),
      trailing: TextButton(onPressed: onOpen, child: const Text('Open')),
    );
  }
}
