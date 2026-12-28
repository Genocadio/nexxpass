import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../widgets/floating_pill_header.dart';
import '../../../widgets/macos_ui_ref_kit.dart';
import '../autofill_platform_service.dart' show BrowserAutofillMode;
import '../providers/autofill_providers.dart';
import '../../settings/providers/settings_provider.dart';
import '../../settings/widgets/blocklist_dialog.dart';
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
  }) {
    final theme = Theme.of(context);
    final accent = MacosUiTokens.accentOf(context);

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
              // Inline suggestions are an Android keyboard feature; the
              // Mac ignores the setting, so it is not offered here. HTTP
              // captures are a browser matter: Settings › Browsers.
              MacosSettingsRow(
                title: 'Passwords & passkeys',
                isLast: true,
                trailing: AppSwitch(
                  value: fillEnabled,
                  activeTrackColor: accent,
                  onChanged: _handleToggleFill,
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
    final blocked = ref.watch(captureBlacklistProvider);

    final active = switch (activeSnapshot) {
      AsyncData(:final value) => value,
      _ => false,
    };

    if (isMac && !widget.showAppBar) {
      return _buildMacosUiRefAutofill(
        context,
        active: active,
        fillEnabled: fillEnabled,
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
            // One list for sites and apps (Security has it too): an app on
            // it gets no fill and no save prompt anywhere, browsers included.
            ListTile(
              key: const Key('autofill_blocklist'),
              leading: const Icon(Icons.block_outlined),
              title: const Text('Blocked sites and apps'),
              subtitle: Text(
                blocked.isEmpty
                    ? 'No filling or saving on sites and apps you add here.'
                    : '${blocked.length} blocked '
                          '${blocked.length == 1 ? 'entry' : 'entries'}',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showBlocklistDialog(context),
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
