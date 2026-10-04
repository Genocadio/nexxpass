import 'dart:async';

import 'package:flutter/foundation.dart';

/// One shared ticker for every TOTP widget currently on screen.
///
/// Each visible clock ring used to own a `Timer.periodic` — a 300-entry vault
/// meant 300 timers, each waking the isolate four times a second. This is a
/// single 250 ms timer that starts with the first listener and stops with the
/// last, and listeners do their own change detection, so a tick that changes
/// nothing costs one callback and no frame.
final class TotpTicker extends ChangeNotifier {
  TotpTicker._();

  /// The app-wide ticker. Listeners start it; the last removal stops it.
  static final TotpTicker instance = TotpTicker._();

  /// How often listeners are woken: fast enough that a ring reads as a
  /// sweeping hand, slow enough that a screenful of them costs nothing.
  static const interval = Duration(milliseconds: 250);

  Timer? _timer;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    _timer ??= Timer.periodic(interval, (_) => notifyListeners());
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _timer?.cancel();
      _timer = null;
    }
  }
}
