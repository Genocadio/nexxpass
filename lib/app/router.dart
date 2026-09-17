import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../features/authentication/screens/create_vault_screen.dart';
import '../features/authentication/screens/unlock_screen.dart';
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
      // Allow onboarding and auth routes through unconditionally.
      final loc = state.matchedLocation;
      if (loc == '/onboarding' || loc == '/create-vault' || loc == '/unlock') {
        return null;
      }
      // Any vault route requires unlocked state.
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
              return RecordEditScreen(uuid: uuid);
            },
          ),
          GoRoute(
            path: 'new',
            builder: (context, state) => const RecordEditScreen(uuid: null),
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
    ],
  );
});
