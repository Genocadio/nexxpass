part of 'sync_engine.dart';

/// When sync runs: live events, the periodic timer, rate-limit back-off,
/// rotation checks and the Android background job.
extension _SyncScheduler on SyncEngine {
  /// About once an hour, see whether a rotation started or finished on
  /// another device. Items under a new key also trigger this, but a
  /// completed rotation is otherwise invisible until then.
  Future<void> _maybeCheckRotation() async {
    if (!_liveAllowed || _rotating) return;
    final last = _lastRotationCheck;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(hours: 1)) {
      return;
    }
    _lastRotationCheck = DateTime.now();
    await _rotation.follow();
  }

  /// A background job's request: sync only if the keys are in memory.
  Future<String> _syncForBackgroundJob() async {
    if (!SettingsStore.syncEnabled || !VaultService.instance.isUnlocked()) {
      return 'skipped';
    }
    await triggerSync(silent: true);
    return switch (stateNotifier.value) {
      SyncState.error || SyncState.offline => 'failed',
      _ => 'synced',
    };
  }

  void _onLiveEvent(SyncLiveEvent event) {
    switch (event) {
      case SyncLiveChanged(:final seq):
        // Our own push also produces an event; once pulled past it, skip.
        if (seq != null && seq <= SettingsStore.syncWatermarkSeq) return;
      case SyncLiveRevoked():
        break;
    }
    // A burst of commits (a batch from another device) becomes one pull.
    _liveDebounce?.cancel();
    _liveDebounce = Timer(const Duration(milliseconds: 400), () {
      unawaited(triggerSync(silent: true));
    });
  }

  /// Opens the live stream if everything it needs is in place; closes it
  /// otherwise. Called after each sync and on lifecycle changes.
  void _updateLiveEvents() {
    final wanted =
        _inForeground &&
        SettingsStore.syncEnabled &&
        SettingsStore.syncRegisteredOnServer &&
        SettingsStore.syncDeviceId.isNotEmpty &&
        VaultService.instance.isUnlocked() &&
        _liveAllowed;
    if (wanted) {
      _live.start();
    } else {
      _live.stop();
    }
    _background.setPeriodic(
      SettingsStore.syncEnabled && SettingsStore.syncRegisteredOnServer,
    );
  }

  void _startPeriodicTimer() {
    _periodicTimer?.cancel();
    _periodicTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      // With the live stream up, polling is only a safety net: every 15 min.
      _periodicTicks++;
      if (_live.isConnected && _periodicTicks % 3 != 0) return;
      if (SettingsStore.syncEnabled && VaultService.instance.isUnlocked()) {
        debugPrint('[SyncEngine] Periodic sync timer fired.');
        unawaited(triggerSync(silent: true));
      }
    });
  }

  /// The server said "too many requests": stay quiet (no error banner) and
  /// sync again once its window has passed. Bounded so a bad header can
  /// neither spin nor park sync for long.
  void _scheduleRateLimitRetry(int? retryAfterSeconds) {
    final seconds = (retryAfterSeconds ?? 30).clamp(5, 600);
    debugPrint('[SyncEngine] Rate limited; retrying in ${seconds}s.');
    stateNotifier.value = SyncState.idle;
    _rateLimitTimer?.cancel();
    _rateLimitTimer = Timer(Duration(seconds: seconds), () {
      unawaited(triggerSync(silent: true));
    });
  }
}
