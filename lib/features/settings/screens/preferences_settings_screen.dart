import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/tokens.dart';
import '../providers/settings_provider.dart';
import '../widgets/settings_frosted_widgets.dart';

class PreferencesSettingsScreen extends ConsumerWidget {
  final bool showAppBar;
  const PreferencesSettingsScreen({super.key, this.showAppBar = true});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentThemeMode = ref.watch(themeModeProvider);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final body = ListView(
        padding: const EdgeInsets.fromLTRB(0, 8, 0, 48),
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
                    subtitle: const Text(
                      'Match device settings automatically',
                    ),
                    trailing: Radio<ThemeMode>(
                      value: ThemeMode.system,
                      activeColor: isDark ? Colors.white : AppColors.mainBlack,
                    ),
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
                    subtitle: const Text(
                      'Obsidian black & frosted glass styling',
                    ),
                    trailing: Radio<ThemeMode>(
                      value: ThemeMode.dark,
                      activeColor: isDark ? Colors.white : AppColors.mainBlack,
                    ),
                    onTap: () {
                      ref.read(themeModeProvider.notifier).state =
                          ThemeMode.dark;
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
                    subtitle: const Text(
                      'Crisp clean frosted glass styling',
                    ),
                    trailing: Radio<ThemeMode>(
                      value: ThemeMode.light,
                      activeColor: isDark ? Colors.white : AppColors.mainBlack,
                    ),
                    onTap: () {
                      ref.read(themeModeProvider.notifier).state =
                          ThemeMode.light;
                    },
                  ),
                ],
              ),
            ),
          ),
          const SettingsSectionHeader(title: 'PREVIEW'),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            child: FrostedSettingsCard(
              key: ValueKey(isDark),
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(
                          color: (isDark ? Colors.white : AppColors.mainBlack)
                              .withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: (isDark ? Colors.white : AppColors.mainBlack)
                                .withValues(alpha: 0.12),
                          ),
                        ),
                        child: Icon(
                          Icons.palette_outlined,
                          color: isDark ? Colors.white : AppColors.mainBlack,
                          size: 22,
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
                              'Real-time frosted glass & high-contrast layout',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: (isDark
                                        ? Colors.white
                                        : const Color(0xFF111114))
                                    .withValues(alpha: 0.65),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.05)
                          : Colors.black.withValues(alpha: 0.03),
                    borderRadius: BorderRadius.circular(12),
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
                        color: isDark ? Colors.white70 : AppColors.mainBlack,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Frosted glass overlays active across all dialogs and screens',
                          style: TextStyle(
                            fontSize: 12,
                            color: (isDark
                                    ? Colors.white
                                    : const Color(0xFF111114))
                                .withValues(alpha: 0.7),
                          ),
                        ),
                      ),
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
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: body,
      );
    }

    return Scaffold(
      appBar: buildFrostedAppBar(
        context: context,
        title: 'Preferences',
      ),
      body: body,
    );
  }
}
