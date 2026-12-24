import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../services/system_theme_service.dart';
import '../../../widgets/macos_ui_ref_kit.dart';
import '../providers/settings_provider.dart';
import '../widgets/settings_frosted_widgets.dart';
import '../../../core/utils/platform_ui.dart';
import '../../../app/tokens.dart';
import '../../../core/constants/settings_store.dart';
import '../../../widgets/app_switch.dart';

class PreferencesSettingsScreen extends ConsumerWidget {
  final bool showAppBar;
  const PreferencesSettingsScreen({super.key, this.showAppBar = true});

  Widget _buildMacosUiRefGeneral(BuildContext context, WidgetRef ref) {
    final currentThemeMode = ref.watch(themeModeProvider);
    final currentAccentSetting = ref.watch(accentColorSettingProvider);
    final launchAtLogin = ref.watch(launchAtLoginProvider);
    final keepInBackground = ref.watch(keepInBackgroundProvider);
    final menuBarEnabled = ref.watch(menuBarEnabledProvider);
    final websiteIcons = ref.watch(websiteIconsEnabledProvider);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final accent = MacosUiTokens.accent(isDark);

    const swatches = <(String, String, Color?)>[
      ('monochrome', 'NexxPass (Black & White)', Color(0xFF111114)),
      ('system', 'Multicolor (System)', null),
      ('blue', 'Blue', Color(0xFF0A63D6)),
      ('purple', 'Purple', Color(0xFF8944AB)),
      ('pink', 'Pink', Color(0xFFD4376E)),
      ('red', 'Red', Color(0xFFD12F2F)),
      ('orange', 'Orange', Color(0xFFD9730D)),
      ('green', 'Green', Color(0xFF2F9E44)),
      ('graphite', 'Graphite', Color(0xFF6B6B70)),
    ];

    return Material(
      color: Colors.transparent,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(36, 16, 36, 28),
        children: [
          Text(
            'General',
            style: theme.textTheme.headlineSmall?.copyWith(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
            ),
          ),
          const SizedBox(height: 16),
          MacosSettingsCard(
            children: [
              MacosSettingsRow(
                title: 'Appearance',
                subtitle: 'Light, dark, or match macOS',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    MacosChoiceChip(
                      label: 'System',
                      selected: currentThemeMode == ThemeMode.system,
                      onTap: () => ref.read(themeModeProvider.notifier).state =
                          ThemeMode.system,
                    ),
                    const SizedBox(width: 6),
                    MacosChoiceChip(
                      label: 'Light',
                      selected: currentThemeMode == ThemeMode.light,
                      onTap: () => ref.read(themeModeProvider.notifier).state =
                          ThemeMode.light,
                    ),
                    const SizedBox(width: 6),
                    MacosChoiceChip(
                      label: 'Dark',
                      selected: currentThemeMode == ThemeMode.dark,
                      onTap: () => ref.read(themeModeProvider.notifier).state =
                          ThemeMode.dark,
                    ),
                  ],
                ),
              ),
              MacosSettingsRow(
                title: 'Accent color',
                subtitle: 'Matches macOS System Settings',
                trailing: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final (key, label, color) in swatches)
                      Tooltip(
                        message: label,
                        child: GestureDetector(
                          onTap: () =>
                              ref
                                      .read(accentColorSettingProvider.notifier)
                                      .state =
                                  key,
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 140),
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              borderRadius: AppRadius.radiusSm,
                              color: color,
                              gradient: color == null
                                  ? const SweepGradient(
                                      colors: [
                                        Color(0xFFD12F2F),
                                        Color(0xFFD9730D),
                                        Color(0xFFC99A00),
                                        Color(0xFF2F9E44),
                                        Color(0xFF0A63D6),
                                        Color(0xFF8944AB),
                                        Color(0xFFD12F2F),
                                      ],
                                    )
                                  : null,
                              border: Border.all(
                                color: currentAccentSetting == key
                                    ? (isDark ? Colors.white : Colors.white)
                                    : Colors.transparent,
                                width: currentAccentSetting == key ? 3 : 0,
                              ),
                              boxShadow: currentAccentSetting == key
                                  ? [
                                      BoxShadow(
                                        color: (color ?? accent).withValues(
                                          alpha: 0.55,
                                        ),
                                        blurRadius: 6,
                                        spreadRadius: 1,
                                      ),
                                    ]
                                  : null,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              MacosSettingsRow(
                title: 'Show website icons',
                subtitle: 'Cached on this Mac',
                trailing: AppSwitch(
                  value: websiteIcons,
                  activeTrackColor: accent,
                  onChanged: (v) =>
                      ref.read(websiteIconsEnabledProvider.notifier).state = v,
                ),
              ),
              MacosSettingsRow(
                title: 'Show in menu bar',
                trailing: AppSwitch(
                  value: menuBarEnabled,
                  activeTrackColor: accent,
                  onChanged: (v) async {
                    ref.read(menuBarEnabledProvider.notifier).state = v;
                    await SystemThemeService.setMenuBarEnabled(v);
                  },
                ),
              ),
              const _MacSystemNoticesRow(),
              MacosSettingsRow(
                title: 'Open at login',
                trailing: AppSwitch(
                  value: launchAtLogin,
                  activeTrackColor: accent,
                  onChanged: (v) async {
                    ref.read(launchAtLoginProvider.notifier).state = v;
                    await SystemThemeService.setLaunchAtLogin(v);
                  },
                ),
              ),
              MacosSettingsRow(
                title: 'Keep running in background',
                subtitle: 'Stay active when the main window is closed',
                isLast: true,
                trailing: AppSwitch(
                  value: keepInBackground,
                  activeTrackColor: accent,
                  onChanged: (v) async {
                    ref.read(keepInBackgroundProvider.notifier).state = v;
                    await SystemThemeService.setKeepInBackground(v);
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentThemeMode = ref.watch(themeModeProvider);
    final currentAccentSetting = ref.watch(accentColorSettingProvider);
    final effectiveAccent = ref.watch(accentColorProvider);
    final launchAtLogin = ref.watch(launchAtLoginProvider);
    final keepInBackground = ref.watch(keepInBackgroundProvider);
    final menuBarEnabled = ref.watch(menuBarEnabledProvider);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isMacOS = isMacOSUi;

    if (isMacOS && !showAppBar) {
      return _buildMacosUiRefGeneral(context, ref);
    }

    final body = ListView(
      padding: EdgeInsets.fromLTRB(
        0,
        showAppBar ? floatingHeaderTopOffset(context) : 8,
        0,
        48,
      ),
      children: [
        const SettingsSectionHeader(title: 'THEME & APPEARANCE'),
        FrostedSettingsCard(
          child: RadioGroup<ThemeMode>(
            groupValue: currentThemeMode,
            onChanged: (val) {
              if (val != null) {
                ref.read(themeModeProvider.notifier).state = val;
              }
            },
            child: Column(
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(
                    icon: Icons.brightness_auto_outlined,
                  ),
                  title: const Text(
                    'System default',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text('Match device settings automatically'),
                  trailing: Radio<ThemeMode>(value: ThemeMode.system),
                  onTap: () {
                    ref.read(themeModeProvider.notifier).state =
                        ThemeMode.system;
                  },
                ),
                const Divider(height: 1, indent: 52),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(
                    icon: Icons.dark_mode_outlined,
                  ),
                  title: const Text(
                    'Dark mode',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text('Deep obsidian & frosted glass styling'),
                  trailing: Radio<ThemeMode>(value: ThemeMode.dark),
                  onTap: () {
                    ref.read(themeModeProvider.notifier).state = ThemeMode.dark;
                  },
                ),
                const Divider(height: 1, indent: 52),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(
                    icon: Icons.light_mode_outlined,
                  ),
                  title: const Text(
                    'Light mode',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text('Crisp clean frosted glass styling'),
                  trailing: Radio<ThemeMode>(value: ThemeMode.light),
                  onTap: () {
                    ref.read(themeModeProvider.notifier).state =
                        ThemeMode.light;
                  },
                ),
              ],
            ),
          ),
        ),

        const SettingsSectionHeader(title: 'ACCENT COLOR'),
        FrostedSettingsCard(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: RadioGroup<String>(
            groupValue: currentAccentSetting,
            onChanged: (val) {
              if (val != null) {
                ref.read(accentColorSettingProvider.notifier).state = val;
              }
            },
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(
                    icon: Icons.auto_awesome_motion_outlined,
                  ),
                  title: const Text(
                    'System accent color',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    isMacOS
                        ? 'Defaults to current macOS system theme (e.g. Blue)'
                        : 'Match system color palette automatically',
                  ),
                  trailing: const Radio<String>(value: 'system'),
                  onTap: () {
                    ref.read(accentColorSettingProvider.notifier).state =
                        'system';
                  },
                ),
                const Divider(height: 16, indent: 52),
                Padding(
                  padding: const EdgeInsets.only(top: 8, bottom: 8),
                  child: Text(
                    'PALETTE SWATCHES',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.5,
                      color: theme.colorScheme.onSurface.withValues(
                        alpha: 0.55,
                      ),
                    ),
                  ),
                ),
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    _AccentColorChip(
                      name: 'NexxPass (Black & White)',
                      color: isDark
                          ? const Color(0xFFF5F5F7)
                          : const Color(0xFF111114),
                      isSelected:
                          currentAccentSetting == 'obsidian' ||
                          currentAccentSetting == 'monochrome' ||
                          (currentAccentSetting == 'system' &&
                              effectiveAccent.toARGB32() ==
                                  const Color(0xFF111114).toARGB32()),
                      isExplicit:
                          currentAccentSetting == 'obsidian' ||
                          currentAccentSetting == 'monochrome',
                      onTap: () =>
                          ref.read(accentColorSettingProvider.notifier).state =
                              'obsidian',
                    ),
                    _AccentColorChip(
                      name: 'Blue (macOS)',
                      color: const Color(0xFF007AFF),
                      isSelected:
                          currentAccentSetting == 'blue' ||
                          (currentAccentSetting == 'system' &&
                              effectiveAccent.toARGB32() ==
                                  const Color(0xFF007AFF).toARGB32()),
                      isExplicit: currentAccentSetting == 'blue',
                      onTap: () =>
                          ref.read(accentColorSettingProvider.notifier).state =
                              'blue',
                    ),
                    _AccentColorChip(
                      name: 'Purple',
                      color: const Color(0xFFAF52DE),
                      isSelected:
                          currentAccentSetting == 'purple' ||
                          (currentAccentSetting == 'system' &&
                              effectiveAccent.toARGB32() ==
                                  const Color(0xFFAF52DE).toARGB32()),
                      isExplicit: currentAccentSetting == 'purple',
                      onTap: () =>
                          ref.read(accentColorSettingProvider.notifier).state =
                              'purple',
                    ),
                    _AccentColorChip(
                      name: 'Pink',
                      color: const Color(0xFFFF2D55),
                      isSelected:
                          currentAccentSetting == 'pink' ||
                          (currentAccentSetting == 'system' &&
                              effectiveAccent.toARGB32() ==
                                  const Color(0xFFFF2D55).toARGB32()),
                      isExplicit: currentAccentSetting == 'pink',
                      onTap: () =>
                          ref.read(accentColorSettingProvider.notifier).state =
                              'pink',
                    ),
                    _AccentColorChip(
                      name: 'Red',
                      color: const Color(0xFFFF3B30),
                      isSelected:
                          currentAccentSetting == 'red' ||
                          (currentAccentSetting == 'system' &&
                              effectiveAccent.toARGB32() ==
                                  const Color(0xFFFF3B30).toARGB32()),
                      isExplicit: currentAccentSetting == 'red',
                      onTap: () =>
                          ref.read(accentColorSettingProvider.notifier).state =
                              'red',
                    ),
                    _AccentColorChip(
                      name: 'Orange',
                      color: const Color(0xFFFF9500),
                      isSelected:
                          currentAccentSetting == 'orange' ||
                          (currentAccentSetting == 'system' &&
                              effectiveAccent.toARGB32() ==
                                  const Color(0xFFFF9500).toARGB32()),
                      isExplicit: currentAccentSetting == 'orange',
                      onTap: () =>
                          ref.read(accentColorSettingProvider.notifier).state =
                              'orange',
                    ),
                    _AccentColorChip(
                      name: 'Yellow',
                      color: const Color(0xFFFFCC00),
                      isSelected:
                          currentAccentSetting == 'yellow' ||
                          (currentAccentSetting == 'system' &&
                              effectiveAccent.toARGB32() ==
                                  const Color(0xFFFFCC00).toARGB32()),
                      isExplicit: currentAccentSetting == 'yellow',
                      onTap: () =>
                          ref.read(accentColorSettingProvider.notifier).state =
                              'yellow',
                    ),
                    _AccentColorChip(
                      name: 'Green',
                      color: const Color(0xFF34C759),
                      isSelected:
                          currentAccentSetting == 'green' ||
                          (currentAccentSetting == 'system' &&
                              effectiveAccent.toARGB32() ==
                                  const Color(0xFF34C759).toARGB32()),
                      isExplicit: currentAccentSetting == 'green',
                      onTap: () =>
                          ref.read(accentColorSettingProvider.notifier).state =
                              'green',
                    ),
                    _AccentColorChip(
                      name: 'Graphite',
                      color: const Color(0xFF8E8E93),
                      isSelected:
                          currentAccentSetting == 'graphite' ||
                          (currentAccentSetting == 'system' &&
                              effectiveAccent.toARGB32() ==
                                  const Color(0xFF8E8E93).toARGB32()),
                      isExplicit: currentAccentSetting == 'graphite',
                      onTap: () =>
                          ref.read(accentColorSettingProvider.notifier).state =
                              'graphite',
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),

        if (isMacOS) ...[
          const SettingsSectionHeader(title: 'STARTUP & BACKGROUND (MACOS)'),
          FrostedSettingsCard(
            child: Column(
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(
                    icon: Icons.power_settings_new_rounded,
                  ),
                  title: const Text(
                    'Open NexxPass at Login',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text('Start in the menu bar when you log in'),
                  trailing: AppSwitch(
                    value: launchAtLogin,
                    onChanged: (val) {
                      ref.read(launchAtLoginProvider.notifier).state = val;
                      if (val) {
                        ref.read(keepInBackgroundProvider.notifier).state =
                            true;
                        ref.read(menuBarEnabledProvider.notifier).state = true;
                      }
                    },
                  ),
                  onTap: () {
                    final next = !launchAtLogin;
                    ref.read(launchAtLoginProvider.notifier).state = next;
                    if (next) {
                      ref.read(keepInBackgroundProvider.notifier).state = true;
                      ref.read(menuBarEnabledProvider.notifier).state = true;
                    }
                  },
                ),
                const Divider(height: 1, indent: 52),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(icon: Icons.bolt_rounded),
                  title: const Text(
                    'Keep Running in Background',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Keep AutoFill and sync running with the window closed',
                  ),
                  trailing: AppSwitch(
                    value: keepInBackground,
                    onChanged: (val) {
                      ref.read(keepInBackgroundProvider.notifier).state = val;
                    },
                  ),
                  onTap: () {
                    ref.read(keepInBackgroundProvider.notifier).state =
                        !keepInBackground;
                  },
                ),
                const Divider(height: 1, indent: 52),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(icon: Icons.menu_rounded),
                  title: const Text(
                    'Show in Menu Bar',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text('Quick access from the menu bar'),
                  trailing: AppSwitch(
                    value: menuBarEnabled,
                    onChanged: (val) {
                      ref.read(menuBarEnabledProvider.notifier).state = val;
                    },
                  ),
                  onTap: () {
                    ref.read(menuBarEnabledProvider.notifier).state =
                        !menuBarEnabled;
                  },
                ),
                const Divider(height: 1, indent: 52),
                const _SystemNoticesTile(),
                const Divider(height: 1, indent: 52),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(
                    icon: Icons.open_in_new_rounded,
                  ),
                  title: const Text(
                    'Open macOS Login Items Settings…',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text('Login items and background access'),
                  trailing: const Icon(Icons.chevron_right_rounded, size: 20),
                  onTap: () {
                    SystemThemeService.openLoginItemsSettings();
                  },
                ),
              ],
            ),
          ),
        ],

        const SettingsSectionHeader(title: 'PREVIEW'),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 200),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          child: FrostedSettingsCard(
            key: ValueKey('${isDark}_${effectiveAccent.toARGB32()}'),
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary.withValues(
                          alpha: 0.12,
                        ),
                        borderRadius: BorderRadius.circular(AppRadius.md),
                        border: Border.all(
                          color: theme.colorScheme.primary.withValues(
                            alpha: 0.24,
                          ),
                          width: 1.2,
                        ),
                      ),
                      child: Icon(
                        Icons.palette_outlined,
                        color: theme.colorScheme.primary,
                        size: 24,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            currentThemeMode == ThemeMode.system
                                ? 'System Theme (${isDark ? "Dark Active" : "Light Active"})'
                                : (currentThemeMode == ThemeMode.dark
                                      ? 'Obsidian Dark'
                                      : 'Frosted Light'),
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'Active accent: ${_accentName(currentAccentSetting, effectiveAccent)}',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: theme.colorScheme.onSurface.withValues(
                                alpha: 0.65,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.05)
                        : Colors.black.withValues(alpha: 0.03),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.1)
                          : Colors.black.withValues(alpha: 0.06),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.auto_awesome_outlined,
                        size: 16,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Native buttons, focus rings, toggles, and highlights adopt this theme',
                          style: TextStyle(
                            fontSize: 12,
                            color: theme.colorScheme.onSurface.withValues(
                              alpha: 0.7,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 10,
                    children: [
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          FilledButton(
                            onPressed: () {},
                            child: const Text('Primary Action'),
                          ),
                          OutlinedButton(
                            onPressed: () {},
                            child: const Text('Secondary'),
                          ),
                        ],
                      ),
                      AppSwitch(value: true, onChanged: (_) {}),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );

    if (!showAppBar) {
      return Scaffold(backgroundColor: Colors.transparent, body: body);
    }

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: buildFrostedAppBar(context: context, title: 'Preferences'),
      body: body,
    );
  }

  static String _accentName(String setting, Color color) {
    if (setting == 'system') {
      if (color.toARGB32() == const Color(0xFF007AFF).toARGB32()) {
        return 'System (Blue)';
      }
      return 'System Default';
    }
    return setting.substring(0, 1).toUpperCase() + setting.substring(1);
  }
}

class _AccentColorChip extends StatelessWidget {
  final String name;
  final Color color;
  final bool isSelected;
  final bool isExplicit;
  final VoidCallback onTap;

  const _AccentColorChip({
    required this.name,
    required this.color,
    required this.isSelected,
    required this.isExplicit,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isLightColor = color.computeLuminance() > 0.55;

    return Tooltip(
      message: name,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: color,
            borderRadius: AppRadius.radiusSm,
            border: Border.all(
              color: isSelected
                  ? (isDark ? Colors.white : Colors.black)
                  : (isDark
                        ? Colors.white.withValues(alpha: 0.2)
                        : Colors.black.withValues(alpha: 0.15)),
              width: isSelected ? 2.5 : 1.2,
            ),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: color.withValues(alpha: 0.45),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: isSelected
              ? Center(
                  child: Icon(
                    Icons.check_rounded,
                    size: 16,
                    color: isLightColor ? Colors.black : Colors.white,
                  ),
                )
              : null,
        ),
      ),
    );
  }
}

/// macOS: vault notices (sync problems, expiring cards) as system
/// notifications while NexxPass is in the background.
class _SystemNoticesTile extends StatefulWidget {
  const _SystemNoticesTile();

  @override
  State<_SystemNoticesTile> createState() => _SystemNoticesTileState();
}

class _SystemNoticesTileState extends State<_SystemNoticesTile> {
  bool _on = SettingsStore.systemNotices;

  void _set(bool v) {
    SettingsStore.systemNotices = v;
    setState(() => _on = v);
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: const Key('system_notices'),
      contentPadding: EdgeInsets.zero,
      leading: const SettingsIconBadge(icon: Icons.notifications_none_rounded),
      title: const Text(
        'Notifications',
        style: TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: const Text('Sync problems and expiring cards'),
      trailing: AppSwitch(value: _on, onChanged: _set),
      onTap: () => _set(!_on),
    );
  }
}

/// The same switch as [_SystemNoticesTile], in the macOS settings window.
class _MacSystemNoticesRow extends StatefulWidget {
  const _MacSystemNoticesRow();

  @override
  State<_MacSystemNoticesRow> createState() => _MacSystemNoticesRowState();
}

class _MacSystemNoticesRowState extends State<_MacSystemNoticesRow> {
  bool _on = SettingsStore.systemNotices;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return MacosSettingsRow(
      key: const Key('system_notices'),
      title: 'Notifications',
      subtitle: 'Sync problems and expiring cards',
      trailing: AppSwitch(
        value: _on,
        activeTrackColor: MacosUiTokens.accent(isDark),
        onChanged: (v) {
          SettingsStore.systemNotices = v;
          setState(() => _on = v);
        },
      ),
    );
  }
}
