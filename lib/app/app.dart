import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../core/constants/app_constants.dart';
import 'lifecycle_observer.dart';
import 'router.dart';
import 'theme.dart';

/// Root application widget for NexxPass.
class NexxPassApp extends ConsumerStatefulWidget {
  const NexxPassApp({super.key});

  @override
  ConsumerState<NexxPassApp> createState() => _NexxPassAppState();
}

class _NexxPassAppState extends ConsumerState<NexxPassApp> {
  late final AppLifecycleObserver _lifecycleObserver;

  @override
  void initState() {
    super.initState();
    _lifecycleObserver = AppLifecycleObserver(ref);
  }

  @override
  void dispose() {
    _lifecycleObserver.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(appRouterProvider);

    return Listener(
      onPointerDown: (_) => _lifecycleObserver.resetInactivityTimer(),
      behavior: HitTestBehavior.translucent,
      child: MaterialApp.router(
        title: AppConstants.appName,
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.system,
        routerConfig: router,
      ),
    );
  }
}

