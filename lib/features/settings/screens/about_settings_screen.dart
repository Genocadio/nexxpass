import 'package:flutter/material.dart';

import '../../../services/vault_service.dart';
import '../../../widgets/app_logo.dart';
import '../widgets/settings_frosted_widgets.dart';

class AboutSettingsScreen extends StatefulWidget {
  final bool showAppBar;
  const AboutSettingsScreen({super.key, this.showAppBar = true});

  @override
  State<AboutSettingsScreen> createState() => _AboutSettingsScreenState();
}

class _AboutSettingsScreenState extends State<AboutSettingsScreen> {
  String _coreVer = 'Loading…';

  @override
  void initState() {
    super.initState();
    _loadCoreVersion();
  }

  Future<void> _loadCoreVersion() async {
    try {
      final ver = await VaultService.instance.coreVersion();
      if (mounted) setState(() => _coreVer = ver);
    } catch (_) {
      if (mounted) setState(() => _coreVer = 'NexxPass Rust Core');
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryColor = isDark ? Colors.white : const Color(0xFF111114);

    final body = ListView(
        padding: const EdgeInsets.fromLTRB(0, 8, 0, 48),
        children: [
          // Frosted App Monogram & Info Banner
          FrostedSettingsCard(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
            child: Center(
              child: Column(
                children: [
                  Container(
                    width: 72,
                    height: 72,
                    decoration: BoxDecoration(
                      color: primaryColor.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(
                        color: primaryColor.withValues(alpha: 0.14),
                        width: 1.5,
                      ),
                    ),
                    child: Center(
                      child: AppLogo(
                        size: 44,
                        color: primaryColor,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'NexxPass',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                      letterSpacing: -0.5,
                      color: primaryColor,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: primaryColor.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      'Version 0.1.0',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: primaryColor.withValues(alpha: 0.8),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Zero-Knowledge, Offline-First Security',
                    style: TextStyle(
                      fontSize: 13,
                      color: primaryColor.withValues(alpha: 0.60),
                    ),
                  ),
                ],
              ),
            ),
          ),

          const SettingsSectionHeader(title: 'ARCHITECTURE & ENCRYPTION'),
          FrostedSettingsCard(
            child: Column(
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(
                    icon: Icons.memory_outlined,
                  ),
                  title: const Text(
                    'Rust Core',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(_coreVer),
                ),
                const Divider(height: 1, indent: 52),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(
                    icon: Icons.enhanced_encryption_outlined,
                  ),
                  title: const Text(
                    'Encryption Standards',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Protected by Argon2id + XChaCha20-Poly1305',
                  ),
                  isThreeLine: false,
                ),
                const Divider(height: 1, indent: 52),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(
                    icon: Icons.lock_outline,
                  ),
                  title: const Text(
                    'Zero-Knowledge Vault',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Data is encrypted and decrypted locally. Master keys never leave device RAM.',
                  ),
                ),
              ],
            ),
          ),

          const SettingsSectionHeader(title: 'PRIVACY & INTEGRITY'),
          FrostedSettingsCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'No trackers. No cloud telemetry. 100% offline-first storage backed by encrypted SQLite and hardened Rust cryptography.',
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.45,
                    color: primaryColor.withValues(alpha: 0.70),
                  ),
                ),
              ],
            ),
          ),
        ],
      );

    if (!widget.showAppBar) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: body,
      );
    }

    return Scaffold(
      appBar: buildFrostedAppBar(
        context: context,
        title: 'About',
      ),
      body: body,
    );
  }
}
