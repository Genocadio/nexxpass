import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PlatformInt64;
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/core/rust/frb_generated.dart';
import 'package:nexxpass/features/autofill/external_lock.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Rust stand-in for unlock / lock: every lock raises the epoch, as
/// `rust/src/vault/lock_policy.rs` does.
class _LockRustApiFake implements RustLibApi {
  BigInt epoch = BigInt.one;
  bool unlocked = false;

  @override
  Future<void> crateApiVaultSetDbPath({required String path}) async {}

  @override
  Future<bool> crateApiDeviceKeyDeviceKeyRequired() async => false;

  @override
  Future<void> crateApiVaultUnlockVault({
    required String dbPath,
    required List<int> masterPassword,
  }) async => unlocked = true;

  @override
  Future<void> crateApiVaultLockVault() async {
    if (unlocked) epoch += BigInt.one;
    unlocked = false;
  }

  @override
  Future<BigInt> crateApiVaultVaultLockEpoch() async => epoch;

  @override
  Future<void> crateApiVaultVaultSetLockPolicy({
    required PlatformInt64 timeoutSeconds,
    required bool lockOnScreenLock,
  }) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => '/tmp',
        );
  });

  test(
    'unlocking after a lock opens the vault instead of locking it again',
    () async {
      SharedPreferences.setMockInitialValues({});
      await SettingsStore.init();
      final rust = _LockRustApiFake();
      RustLib.initMock(api: rust);
      final vault = RustVaultService();
      var externalLocks = 0;
      ExternalLock.onLocked = () => externalLocks++;
      addTearDown(() => ExternalLock.onLocked = null);

      await vault.unlockVault(Uint8List.fromList('pw'.codeUnits));
      expect(vault.isUnlocked(), isTrue);

      // An auto-lock raises the epoch past the first session's baseline.
      await vault.lockVault();
      expect(vault.isUnlocked(), isFalse);

      await vault.unlockVault(Uint8List.fromList('pw'.codeUnits));
      expect(vault.isUnlocked(), isTrue);
      expect(await vault.lockEpoch(), rust.epoch.toInt());
      expect(
        vault.isUnlocked(),
        isTrue,
        reason: 'a fresh unlock is not a lock',
      );
      expect(externalLocks, 0);

      // A lock Rust makes on its own is still noticed.
      rust.epoch += BigInt.one;
      await vault.lockEpoch();
      expect(vault.isUnlocked(), isFalse);
      expect(externalLocks, 1);
    },
  );
}
