import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../settings/screens/browser_extension_settings_screen.dart';
import '../../../widgets/floating_pill_header.dart';
import '../providers/autofill_providers.dart';

/// Settings screen for AutoFill & Passkeys integration.
class AutofillSettingsScreen extends ConsumerStatefulWidget {
  final bool showAppBar;
  final VoidCallback? onOpenBrowserExtension;
  const AutofillSettingsScreen({
    super.key,
    this.showAppBar = true,
    this.onOpenBrowserExtension,
  });

  @override
  ConsumerState<AutofillSettingsScreen> createState() =>
      _AutofillSettingsScreenState();
}

class _AutofillSettingsScreenState
    extends ConsumerState<AutofillSettingsScreen> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() => refreshAutofillState(ref));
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

  Future<void> _openSettings() async {
    final service = ref.read(autofillPlatformServiceProvider);
    try {
      await service.openSettings();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              !kIsWeb && Platform.isMacOS
                  ? 'Could not open macOS AutoFill settings.'
                  : 'Could not open Android autofill settings.',
            ),
          ),
        );
      }
    }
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

    final active = switch (activeSnapshot) {
      AsyncData(:final value) => value,
      _ => false,
    };

    final Widget body;

    if (isMac) {
      body = ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        children: [
          // macOS Active Status Banner Card
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: isDark
                  ? const Color(0xFF1B1B26)
                  : const Color(0xFFF0F0F5),
              borderRadius: BorderRadius.circular(14),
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
                        color: const Color(0xFF34C759).withValues(alpha: isDark ? 0.22 : 0.14),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.check_circle_rounded,
                        size: 20,
                        color: Color(0xFF34C759),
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
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF34C759).withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: const Text(
                                  'DEFAULT ON MAC',
                                  style: TextStyle(
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFF34C759),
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
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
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
              color: isDark ? const Color(0xFF1B1B26) : const Color(0xFFF7F7FA),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.08)
                    : Colors.black.withValues(alpha: 0.06),
              ),
            ),
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  SwitchListTile.adaptive(
                    secondary: Icon(CupertinoIcons.lock_shield, color: scheme.primary),
                    title: const Text('Auto-fill Passwords & Credentials'),
                    subtitle: const Text(
                      'Suggest and fill saved usernames and passwords when clicking into login forms.',
                    ),
                    value: fillEnabled,
                    onChanged: _handleToggleFill,
                  ),
                  Divider(
                    height: 1,
                    color: isDark
                      ? Colors.white.withValues(alpha: 0.07)
                      : Colors.black.withValues(alpha: 0.07),
                  ),
                  SwitchListTile.adaptive(
                    secondary: const Icon(
                      CupertinoIcons.viewfinder_circle,
                      color: Color(0xFF34C759),
                    ),
                    title: const Text('Passkeys & FIDO2 WebAuthn Requests'),
                    subtitle: const Text(
                      'Allow NexxPass to register new passkeys and authenticate passkey sign-in prompts across Safari and browsers.',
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
              'Note: AutoFill is enabled by default in NexxPass. Once signed with an Apple Developer certificate, system-wide AutoFill across external macOS apps will also be enabled in macOS System Settings > Passwords.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                fontSize: 11.5,
                height: 1.35,
              ),
            ),
          ),
          const SizedBox(height: 18),

          // Browser Extension & Integration
          Text(
            'BROWSER EXTENSION & INTEGRATION',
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
              color: isDark ? const Color(0xFF1B1B26) : const Color(0xFFF7F7FA),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.08)
                    : Colors.black.withValues(alpha: 0.06),
              ),
            ),
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                leading: const Icon(
                  CupertinoIcons.globe,
                  color: Color(0xFF5856D6),
                ),
                title: const Text('Browser Extension & Native Messaging'),
                subtitle: const Text(
                  'Manage Chrome, Firefox, and Edge extensions, extension IDs, and allowed browsers.',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  if (widget.onOpenBrowserExtension != null) {
                    widget.onOpenBrowserExtension!();
                  } else {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const BrowserExtensionSettingsScreen(),
                      ),
                    );
                  }
                },
              ),
            ),
          ),
          const SizedBox(height: 18),

          // Security & Quick Access
          Text(
            'SECURITY & SHORTCUTS',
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
              color: isDark ? const Color(0xFF1B1B26) : const Color(0xFFF7F7FA),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.08)
                    : Colors.black.withValues(alpha: 0.06),
              ),
            ),
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  ListTile(
                    leading: const Icon(
                      Icons.shield_outlined,
                      color: Color(0xFF007AFF),
                    ),
                    title: const Text('Phishing Protection & Domain Matching'),
                    subtitle: const Text(
                      'Credentials only auto-fill on exact website domain matches. Untrusted or cross-domain phishing attempts are rejected automatically.',
                    ),
                  ),
                  Divider(
                    height: 1,
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.07)
                        : Colors.black.withValues(alpha: 0.07),
                  ),
                  const ListTile(
                    leading: Icon(
                      Icons.keyboard_command_key_rounded,
                      color: Color(0xFFAF52DE),
                    ),
                    title: Text('Quick Search & Copy (⌘F)'),
                    subtitle: Text(
                      'Press ⌘F in NexxPass at any time to instantly search, copy, or view any login, card, or passkey.',
                    ),
                  ),
                ],
              ),
            ),
          ),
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
                child: CircularProgressIndicator(strokeWidth: 2),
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
          const Divider(),
          SwitchListTile.adaptive(
            secondary: const Icon(CupertinoIcons.arrow_2_circlepath),
            title: const Text('Suggest credentials in other apps'),
            subtitle: const Text(
              'When off, NexxPass shows no autofill suggestions. The OS '
              'provider setting is unchanged.',
            ),
            value: fillEnabled,
            onChanged: _setFillEnabled,
          ),
          if (isAndroid) ...[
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
          ],
          const Divider(),
          const ListTile(
            leading: Icon(Icons.shield_outlined),
            title: Text('How matching works'),
            subtitle: Text(
              'Records match the site domain of the page being filled. '
              'Native apps without a URL fall back to all vault records. '
              'Cross-domain (phishing) matches are rejected.',
            ),
            isThreeLine: true,
          ),
        ],
      );
    }

    if (!widget.showAppBar) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: body,
      );
    }

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: const FloatingPillAppBar(title: 'Autofill & Passkeys'),
      body: body,
    );
  }
}
