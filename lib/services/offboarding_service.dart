import 'package:flutter/foundation.dart';

import '../core/constants/settings_store.dart';
import 'sync/sync_client.dart';
import 'sync/sync_crypto.dart';
import 'sync/sync_engine.dart';
import 'sync/sync_outbox.dart';
import 'vault_service.dart';

/// How leaving sync ended, for the message the screen shows.
enum LeaveSyncOutcome {
  /// This was the last device: sync is off, the vault stays, and the server
  /// copy is deleted after [LeaveSyncResult.graceDays] days.
  lastDeviceKept,

  /// Other devices still sync: this one left, every sync key is gone and
  /// the vault stays.
  leftKept,

  /// This device left and its vault was erased.
  erased,
}

class LeaveSyncResult {
  const LeaveSyncResult(this.outcome, {this.graceDays = 10});
  final LeaveSyncOutcome outcome;
  final int graceDays;
}

/// Leaving sync and erasing this device: shared by Sync settings, the
/// devices list, Security and the macOS uninstaller, so each one leaves the
/// same way. Erasing is the caller's decision after the master password;
/// this never asks for it.
class OffboardingService {
  OffboardingService._();
  static final OffboardingService instance = OffboardingService._();

  /// Replaces the server client [newClient] makes, in tests.
  @visibleForTesting
  static SyncClient Function()? clientFactoryForTesting;

  /// A client for screens that have none of their own (Security, About).
  /// The caller closes it.
  SyncClient newClient() => clientFactoryForTesting?.call() ?? SyncClient();

  /// Local changes not yet uploaded. Zero when sync is off: there is
  /// nothing to lose to other devices then.
  Future<int> pendingChanges() async {
    if (!SettingsStore.syncEnabled) return 0;
    try {
      await SyncOutbox.instance.reload();
      return (await SyncOutbox.instance.getPending()).length;
    } catch (e) {
      debugPrint('[Offboarding] could not read pending changes: $e');
      return 0;
    }
  }

  /// Tells the server this device is leaving, best effort: offline, the
  /// device still leaves locally and the server retires it later.
  Future<Map<String, dynamic>?> revokeThisDevice(SyncClient client) async {
    final deviceId = SettingsStore.syncDeviceId.isNotEmpty
        ? SettingsStore.syncDeviceId
        : SyncCrypto.instance.deviceId;
    if (deviceId.isEmpty || !SettingsStore.syncRegisteredOnServer) return null;
    try {
      return await client.revokeDevice(deviceId);
    } catch (e) {
      debugPrint('[Offboarding] could not revoke this device: $e');
      return null;
    }
  }

  /// Leaves sync. [erase] also deletes the vault on this device; otherwise
  /// it stays, and when other devices still sync, every sync key goes too
  /// ([SyncEngine.handleDeviceRevoked]), so this device keeps its own data
  /// and nothing of the account. On the last device the account is kept for
  /// its recovery window ([SyncEngine.disableSyncKeepLocalVault]).
  Future<LeaveSyncResult> leaveSync({
    required SyncClient client,
    required bool erase,
    bool? lastDeviceHint,
  }) async {
    final resp = await revokeThisDevice(client);
    final wasLast = (resp?['was_last_device'] as bool?) ?? lastDeviceHint;
    final graceDays = (resp?['deletion_grace_days'] as num?)?.toInt() ?? 10;
    final engine = SyncEngine.instance;
    if (erase) {
      await engine.handleDeviceRevoked(wipeLocalVault: true);
      return LeaveSyncResult(LeaveSyncOutcome.erased, graceDays: graceDays);
    }
    if (wasLast == true) {
      await engine.disableSyncKeepLocalVault();
      return LeaveSyncResult(
        LeaveSyncOutcome.lastDeviceKept,
        graceDays: graceDays,
      );
    }
    await engine.handleDeviceRevoked();
    // Leaving on purpose is not a sync failure.
    engine.stateNotifier.value = SyncState.idle;
    return LeaveSyncResult(LeaveSyncOutcome.leftKept, graceDays: graceDays);
  }

  /// Erases the vault on this device, synced or not: leaves sync first when
  /// it is on, so no session is left behind on the server. The app then
  /// returns to setup ([SyncEngine.localVaultWipedNotifier]).
  Future<void> eraseThisDevice({required SyncClient client}) async {
    if (SettingsStore.syncEnabled) {
      await leaveSync(client: client, erase: true);
      return;
    }
    await VaultService.instance.wipeLocalVault();
    SyncEngine.instance.localVaultWipedNotifier.value = true;
  }
}
