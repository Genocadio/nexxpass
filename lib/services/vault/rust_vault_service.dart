part of '../vault_service.dart';

/// Production vault service backed by the Rust core via flutter_rust_bridge.
class RustVaultService extends VaultService
    with
        _RustVaultSessionState,
        _RustVaultMacAutofill,
        _RustVaultRecords,
        _RustVaultFolders,
        _RustVaultPasskeys,
        _RustVaultTransfer {
  bool _dbPathRegistered = false;

  Future<String> get _dbPath async {
    final dir = await getApplicationDocumentsDirectory();
    return '${dir.path}/$_kVaultFileName';
  }

  /// Registers the vault path with the Rust core exactly once. All locked-state
  /// biometric/meta calls go through this first.
  @override
  Future<void> registerDbPath() async {
    if (_dbPathRegistered) return;
    final path = await _dbPath;
    await rust.setDbPath(path: path);
    _dbPathRegistered = true;
  }

  @override
  bool isUnlocked() => _isUnlocked;

  /// Hands this device's Secret Key to Rust before a master-password check,
  /// when the vault needs one. See [DeviceKeyService].
  Future<void> _provideDeviceKey() async {
    await registerDbPath();
    await DeviceKeyService.instance.provideIfRequired();
  }

  @override
  Future<bool> deviceKeyRequired() async {
    await registerDbPath();
    return DeviceKeyService.instance.isRequired();
  }

  @override
  Future<void> enableDeviceKey(Uint8List masterPassword) async {
    await registerDbPath();
    try {
      await DeviceKeyService.instance.enable(masterPassword);
    } on DeviceKeyStoreException {
      rethrow;
    } catch (e) {
      throw _mapError(e);
    } finally {
      _safeZero(masterPassword);
    }
  }

  @override
  Future<void> disableDeviceKey(Uint8List masterPassword) async {
    await registerDbPath();
    try {
      await DeviceKeyService.instance.disable(masterPassword);
    } catch (e) {
      throw _mapError(e);
    } finally {
      _safeZero(masterPassword);
    }
  }

  @override
  Future<bool> isUnlockedAsync() async {
    try {
      _isUnlocked = await rust.isUnlocked();
    } catch (_) {
      // Rust bridge not initialized (e.g. pure widget tests)
    }
    return _isUnlocked;
  }

  /// Memoized `vaultExists` probe. The GoRouter redirect asks on **every**
  /// navigation, and each ask was a path_provider channel call plus an FFI
  /// round-trip guarded by a 1-second timeout. The answer only ever changes
  /// when a vault is created, so it is cached here (and invalidated on
  /// failure, so a bad probe is retried rather than cached forever).
  Future<bool>? _vaultExistsFuture;

  @override
  Future<bool> vaultExists() => _vaultExistsFuture ??= _probeVaultExists();

  Future<bool> _probeVaultExists() async {
    try {
      final path = await _dbPath;
      return await rust.vaultExists(dbPath: path);
    } catch (_) {
      _vaultExistsFuture = null;
      rethrow;
    }
  }

  static void _safeZero(Uint8List? bytes) {
    if (bytes == null) return;
    try {
      bytes.fillRange(0, bytes.length, 0);
    } catch (_) {
      // Ignore if unmodifiable
    }
  }

  @override
  Future<void> createVault(Uint8List password) async {
    final path = await _dbPath;
    try {
      await rust.createVault(dbPath: path, masterPassword: password);
      // The cached probe (if one is in flight or already resolved) is now
      // wrong: a vault exists from this moment on.
      _vaultExistsFuture = Future.value(true);
    } catch (e) {
      throw _mapError(e);
    } finally {
      _safeZero(password);
    }
  }

  @override
  Future<void> unlockVault(
    Uint8List password, {
    Uint8List? fallbackPassword,
  }) async {
    final started = Stopwatch()..start();
    final path = await _dbPath;
    try {
      await _provideDeviceKey();
      try {
        await rust.unlockVault(dbPath: path, masterPassword: password);
      } catch (e) {
        if (fallbackPassword != null &&
            _mapError(e) is InvalidMasterPasswordError) {
          await rust.unlockVault(
            dbPath: path,
            masterPassword: fallbackPassword,
          );
        } else {
          rethrow;
        }
      }
      _isUnlocked = true;
      perfLog('vault.unlockRust completed in ${started.elapsedMilliseconds}ms');
      try {
        await SettingsStore.loadSecureKeys();
        if (SettingsStore.syncEnabled) {
          await SyncCrypto.instance.init();
        }
        await SettingsStore.publishLocalSyncConfig();
        await SyncConflictStore.instance.publishLocalOnly();
      } catch (e) {
        debugPrint(
          '[VaultService] Sync credentials could not be loaded after unlock: $e',
        );
        SyncEngine.instance.stateNotifier.value = SyncState.error;
      }
      perfLog(
        'vault.unlockTotal completed in ${started.elapsedMilliseconds}ms',
      );
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
        unawaited(syncMacAutofill());
      }
    } catch (e) {
      _isUnlocked = false;
      throw _mapError(e);
    } finally {
      _safeZero(password);
      if (fallbackPassword != null) {
        _safeZero(fallbackPassword);
      }
    }
  }

  @override
  Future<void> migrateVaultToV2(Uint8List masterPassword) async {
    final path = await _dbPath;
    try {
      await rust.migrateVaultToV2(dbPath: path, masterPassword: masterPassword);
    } catch (e) {
      throw _mapError(e);
    } finally {
      masterPassword.fillRange(0, masterPassword.length, 0);
    }
  }

  @override
  Future<void> lockVault() async {
    try {
      await rust.lockVault();
    } catch (e) {
      throw _mapError(e);
    } finally {
      _isUnlocked = false;
      SyncEngine.instance.stopLiveEvents();
      UsageService.instance.reset();
      // SSH agent approvals last at most until the vault locks.
      SshAgentService.instance.forgetApprovals();
      CliAgentService.instance.forgetApprovals();
      SettingsStore.clearSensitiveCaches();
      SyncCrypto.instance.clearMemoryCaches();
      SecureStorageService.instance.clearMemoryCaches();
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
        AutofillPlatformService.instance.registerOnDemandPasswordHandler(null);
        unawaited(
          AutofillPlatformService.instance.syncCredentialIdentities(const []),
        );
      }
    }
  }

  @override
  Future<void> wipeLocalVault() async {
    try {
      await lockVault();
    } catch (_) {
      _isUnlocked = false;
      UsageService.instance.reset();
      SettingsStore.clearSensitiveCaches();
      SyncCrypto.instance.clearMemoryCaches();
      SecureStorageService.instance.clearMemoryCaches();
    }
    try {
      final path = await _dbPath;
      for (final suffix in ['', '-wal', '-shm']) {
        final file = File('$path$suffix');
        if (await file.exists()) {
          await file.delete();
        }
      }
    } catch (e) {
      debugPrint('[VaultService] Failed to delete local vault files: $e');
    }
    _vaultExistsFuture = Future.value(false);
    unawaited(PlatformService.setVaultUnlocked(false));
    unawaited(PlatformService.setVaultExists(false));
  }

  @override
  Future<void> changeMasterPassword({
    required Uint8List oldPassword,
    required Uint8List newPassword,
    Uint8List? fallbackOldPassword,
  }) async {
    final path = await _dbPath;
    try {
      await _provideDeviceKey();
      try {
        await rust.changeMasterPassword(
          dbPath: path,
          oldPassword: oldPassword,
          newPassword: newPassword,
        );
      } catch (e) {
        if (fallbackOldPassword != null &&
            _mapError(e) is InvalidMasterPasswordError) {
          await rust.changeMasterPassword(
            dbPath: path,
            oldPassword: fallbackOldPassword,
            newPassword: newPassword,
          );
        } else {
          rethrow;
        }
      }
    } catch (e) {
      throw _mapError(e);
    } finally {
      _safeZero(oldPassword);
      _safeZero(newPassword);
      if (fallbackOldPassword != null) {
        _safeZero(fallbackOldPassword);
      }
    }
  }

  @override
  Future<String> coreVersion() => rust.coreVersion();

  // ── Biometric unlock (Task 3) ────────────────────────────────────────────

  @override
  Future<bool> biometricSlotExists() async {
    await registerDbPath();
    return rust.biometricSlotExists();
  }

  @override
  Future<List<int>> enrollBiometricSlot(Uint8List masterPassword) async {
    await registerDbPath();
    try {
      await _provideDeviceKey();
      return await rust.enrollBiometricSlot(masterPassword: masterPassword);
    } catch (e) {
      throw _mapError(e);
    } finally {
      _safeZero(masterPassword);
    }
  }

  @override
  Future<void> unlockWithBiometricSecret(Uint8List secret) async {
    final started = Stopwatch()..start();
    await registerDbPath();
    try {
      await rust.unlockWithBiometricSecret(secret: secret);
      _isUnlocked = true;
      perfLog(
        'vault.unlockBiometricRust completed in ${started.elapsedMilliseconds}ms',
      );
      try {
        await SettingsStore.loadSecureKeys();
        if (SettingsStore.syncEnabled) {
          await SyncCrypto.instance.init();
        }
        await SettingsStore.publishLocalSyncConfig();
        await SyncConflictStore.instance.publishLocalOnly();
      } catch (e) {
        debugPrint(
          '[VaultService] Sync credentials could not be loaded after biometric unlock: $e',
        );
        SyncEngine.instance.stateNotifier.value = SyncState.error;
      }
      perfLog(
        'vault.unlockBiometricTotal completed in ${started.elapsedMilliseconds}ms',
      );
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
        unawaited(syncMacAutofill());
      }
    } catch (e) {
      _isUnlocked = false;
      throw _mapError(e);
    } finally {
      _safeZero(secret);
    }
  }

  @override
  Future<void> removeBiometricSlot() async {
    await registerDbPath();
    await rust.removeBiometricSlot();
  }

  @override
  Future<int> lastMasterUnlockTimestamp() async {
    await registerDbPath();
    try {
      return (await rust.lastMasterUnlockTimestamp()).toInt();
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<bool> requiresMasterPassword() async {
    await registerDbPath();
    try {
      return await rust.requiresMasterPassword();
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> saveBiometricMeta({
    required String keyAlias,
    required Uint8List gcmIv,
    required Uint8List wrappedSecret,
    required int enrolledAt,
    required String backing,
  }) async {
    await registerDbPath();
    await rust.saveBiometricMeta(
      keyAlias: keyAlias,
      gcmIv: gcmIv,
      wrappedSecret: wrappedSecret,
      enrolledAt: enrolledAt,
      backing: backing,
    );
  }

  @override
  Future<rust.BiometricMeta?> loadBiometricMeta() async {
    await registerDbPath();
    try {
      return await rust.loadBiometricMeta();
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> clearBiometricMeta() async {
    await registerDbPath();
    await rust.clearBiometricMeta();
  }

  @override
  Future<int> reverificationIntervalDays() async {
    await registerDbPath();
    return rust.reverificationIntervalDays();
  }

  @override
  Future<void> setReverificationIntervalDays(int days) async {
    await registerDbPath();
    await rust.setReverificationIntervalDays(days: days);
  }

  @override
  Future<bool> pinFallbackEnabled() async {
    await registerDbPath();
    return rust.pinFallbackEnabled();
  }

  @override
  Future<void> setPinFallbackEnabled(bool enabled) async {
    await registerDbPath();
    await rust.setPinFallbackEnabled(enabled: enabled);
  }

  // ── Autofill (Task 4) ─────────────────────────────────────────────────────

  @override
  Future<void> verifyMasterPassword(
    List<int> password, {
    List<int>? fallbackPassword,
  }) async {
    try {
      await _provideDeviceKey();
      await rust.verifyMasterPassword(password: password);
    } catch (e) {
      if (fallbackPassword != null &&
          _mapError(e) is InvalidMasterPasswordError) {
        await rust.verifyMasterPassword(password: fallbackPassword);
      } else {
        throw _mapError(e);
      }
    }
  }

  // ── Unlock-attempt throttling ──────────────────────────────────────────────

  @override
  Future<rust.UnlockPolicyConfig> unlockPolicy() async {
    await registerDbPath();
    try {
      return await rust.unlockPolicy();
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> setUnlockPolicy(rust.UnlockPolicyConfig policy) async {
    try {
      await rust.setUnlockPolicy(policy: policy);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<rust.UnlockThrottleState> unlockThrottleState() async {
    await registerDbPath();
    try {
      return await rust.unlockThrottleState();
    } catch (e) {
      throw _mapError(e);
    }
  }
}

/// Session flag shared by the service and its mixins.
mixin _RustVaultSessionState on VaultService {
  bool _isUnlocked = false;
}
