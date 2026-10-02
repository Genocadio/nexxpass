import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../features/authentication/screens/create_vault_screen.dart';
import '../features/authentication/screens/unlock_screen.dart';
import '../features/autofill/screens/autofill_settings_screen.dart';
import '../features/onboarding/screens/onboarding_screen.dart';
import '../features/password_generator/screens/password_generator_screen.dart';
import '../features/settings/screens/settings_screen.dart';
import '../features/vault/screens/record_detail_screen.dart';
import '../features/vault/screens/record_edit_screen.dart';
import '../features/vault/screens/vault_home_screen.dart';
import '../services/vault_service.dart';

/// App router provider managing all application routes.
final appRouterProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    initialLocation: '/onboarding',
    redirect: (context, state) async {
      final loc = state.matchedLocation;

      // Allow onboarding and auth routes through unconditionally.
      if (loc == '/onboarding' || loc == '/create-vault' || loc == '/unlock') {
        return null;
      }

      // For any vault/settings/other route, check if a vault exists.
      // If no vault exists, send to onboarding (not unlock).
      try {
        final exists = await VaultService.instance
            .vaultExists()
            .timeout(const Duration(seconds: 1));
        if (!exists) {
          return '/onboarding';
        }
      } catch (_) {
        // If the check fails, allow through — the screen will handle errors.
      }

      // Vault exists but is locked — redirect to unlock.
      if (!VaultService.instance.isUnlocked()) {
        return '/unlock';
      }
      return null;
    },
    routes: [
      GoRoute(
        path: '/',
        redirect: (context, state) => '/onboarding',
      ),
      GoRoute(
        path: '/onboarding',
        builder: (context, state) => const OnboardingScreen(),
      ),
      GoRoute(
        path: '/create-vault',
        builder: (context, state) => const CreateVaultScreen(),
      ),
      GoRoute(
        path: '/unlock',
        builder: (context, state) => const UnlockScreen(),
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
            ),
          ),
        ],
      ),
      GoRoute(
        path: '/password-generator',
        builder: (context, state) => const PasswordGeneratorScreen(),
      ),
      GoRoute(
        path: '/settings',
        builder: (context, state) => const SettingsScreen(),
      ),
      GoRoute(
        path: '/autofill',
        builder: (context, state) => const AutofillSettingsScreen(),
      ),
    ],
  );
});
