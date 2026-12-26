import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../features/authentication/screens/create_vault_screen.dart';
import '../features/authentication/screens/unlock_screen.dart';
import '../features/autofill/screens/autofill_settings_screen.dart';
import '../features/onboarding/screens/initial_sync_screen.dart';
import '../features/onboarding/screens/link_account_screen.dart';
import '../features/onboarding/screens/onboarding_screen.dart';
import '../features/onboarding/screens/quick_setup_screen.dart';
import '../features/password_generator/screens/password_generator_screen.dart';
import '../features/password_health/screens/password_health_screen.dart';
import '../features/settings/screens/settings_screen.dart';
import '../features/vault/screens/record_detail_screen.dart';
import '../features/vault/screens/record_edit_screen.dart';
import '../features/vault/screens/trash_screen.dart';
import '../features/vault/screens/vault_home_screen.dart';
import '../features/vault/providers/vault_provider.dart';
import '../services/vault_service.dart';

/// App router provider managing all application routes.
final appRouterProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    initialLocation: '/onboarding',
    // Synchronous on purpose: this runs on *every* navigation, and the
    // previous version awaited a path-provider + FFI probe (wrapped in a 1 s
    // timeout) each time. The answer now comes from [vaultExistsProvider],
    // which bootstrap seeds once before the first frame.
    redirect: (context, state) {
      final loc = state.matchedLocation;

      // If the vault is already unlocked (e.g. from the macOS Menu Bar or
      // browser extension), leave the unlock screen for the vault.
      if (loc == '/unlock' && VaultService.instance.isUnlocked()) {
        return '/vault';
      }

      // Allow onboarding and auth routes through unconditionally.
      if (loc == '/onboarding' ||
          loc == '/create-vault' ||
          loc == '/unlock' ||
          loc == '/link-account') {
        return null;
      }

      // No vault on disk → onboarding, not unlock. Unknown (`null`) means
      // bootstrap has not probed yet: allow through and let the screen
      // report any real failure, as the old probe-failure path did.
      if (ref.read(vaultExistsProvider) == false) {
        return '/onboarding';
      }

      // Vault exists but is locked — redirect to unlock.
      if (!VaultService.instance.isUnlocked()) {
        return '/unlock';
      }
      return null;
    },
    routes: [
      GoRoute(path: '/', redirect: (context, state) => '/onboarding'),
      GoRoute(
        path: '/onboarding',
        builder: (context, state) => const OnboardingScreen(),
      ),
      GoRoute(
        path: '/create-vault',
        builder: (context, state) => const CreateVaultScreen(),
      ),
      GoRoute(
        path: '/link-account',
        builder: (context, state) => const LinkAccountScreen(),
      ),
      GoRoute(
        path: '/initial-sync',
        builder: (context, state) => const InitialSyncScreen(),
      ),
      GoRoute(
        path: '/unlock',
        builder: (context, state) => const UnlockScreen(),
      ),
      // Right after creating a vault; needs it unlocked like /vault.
      GoRoute(
        path: '/setup',
        builder: (context, state) => const QuickSetupScreen(),
      ),
      GoRoute(
        path: '/vault',
        builder: (context, state) => const VaultHomeScreen(),
        routes: [
          GoRoute(
            path: 'record/:uuid',
            builder: (context, state) {
              final uuid = state.pathParameters['uuid']!;
              return RecordDetailScreen(uuid: uuid);
            },
          ),
          GoRoute(
            path: 'record/:uuid/edit',
            builder: (context, state) {
              final uuid = state.pathParameters['uuid']!;
              // `?focus=totp` opens the editor with the 2FA field focused —
              // the detail screen's "Add 2FA" action.
              final focusTotp = state.uri.queryParameters['focus'] == 'totp';
              return RecordEditScreen(uuid: uuid, focusTotp: focusTotp);
            },
          ),
          GoRoute(
            path: 'new',
            builder: (context, state) => RecordEditScreen(
              uuid: null,
              // The dock's add menu names the kind to create: `login`,
              // `card`, `identity` or `authenticator`.
              initialKind: state.uri.queryParameters['type'],
              initialFolderUuid: state.uri.queryParameters['folder'],
            ),
          ),
        ],
      ),
      GoRoute(path: '/trash', builder: (context, state) => const TrashScreen()),
      GoRoute(
        path: '/password-generator',
        builder: (context, state) => const PasswordGeneratorScreen(),
      ),
      GoRoute(
        path: '/password-health',
        builder: (context, state) => const PasswordHealthScreen(),
      ),
      GoRoute(
        path: '/settings',
        builder: (context, state) => const SettingsScreen(),
        routes: [
          GoRoute(
            path: 'security',
            builder: (context, state) => const SecuritySettingsScreen(),
          ),
          GoRoute(
            path: 'data',
            builder: (context, state) => const ImportExportSettingsScreen(),
          ),
          GoRoute(
            path: 'import-export',
            builder: (context, state) => const ImportExportSettingsScreen(),
          ),
          GoRoute(
            path: 'preferences',
            builder: (context, state) => const PreferencesSettingsScreen(),
          ),
          GoRoute(
            path: 'about',
            builder: (context, state) => const AboutSettingsScreen(),
          ),
        ],
      ),
      GoRoute(
        path: '/autofill',
        builder: (context, state) => const AutofillSettingsScreen(),
      ),
      GoRoute(
        path: '/browser-extension',
        builder: (context, state) => const BrowserExtensionSettingsScreen(),
      ),
    ],
  );
});
