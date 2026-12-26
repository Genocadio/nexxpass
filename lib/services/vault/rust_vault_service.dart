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

  int _lastKnownEpoch = 0;

  void _clearLockedMemoryCaches() {
    SyncEngine.instance.stopLiveEvents();
    UsageService.instance.reset();
    // SSH and CLI agent approvals last at most until the vault locks.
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

  void _handleUnexpectedRustLock() {
    final wasUnlocked = _isUnlocked;
    _isUnlocked = false;
    if (wasUnlocked) {
      _clearLockedMemoryCaches();
      ExternalLock.onLocked?.call();
    }
  }

  @override
  void handleRustVaultLocked() => _handleUnexpectedRustLock();

  @override
  Future<bool> isUnlockedAsync() async {
    final wasUnlocked = _isUnlocked;
    try {
      final unlocked = await rust.isUnlocked();
      if (wasUnlocked && !unlocked) {
        _handleUnexpectedRustLock();
      } else {
        _isUnlocked = unlocked;
      }
    } catch (_) {
      // Rust bridge not initialized (e.g. pure widget tests)
    }
    return _isUnlocked;
  }

  @override
  Future<void> setLockPolicy({
    required int timeoutSeconds,
    required bool lockOnScreenLock,
  }) async {
    try {
      await rust.vaultSetLockPolicy(
        timeoutSeconds: timeoutSeconds,
        lockOnScreenLock: lockOnScreenLock,
      );
    } catch (_) {
      // Best-effort when Rust bridge is not initialized.
    }
  }

  @override
  Future<void> noteActivity() async {
    try {
      await rust.vaultNoteActivity();
    } catch (_) {}
  }

  @override
  Future<bool> noteBackground() async {
    final wasUnlocked = _isUnlocked;
    try {
      final stillUnlocked = await rust.vaultNoteBackground();
      if (wasUnlocked && !stillUnlocked) {
        _handleUnexpectedRustLock();
      } else {
        _isUnlocked = stillUnlocked;
      }
      return stillUnlocked;
    } catch (_) {
      return _isUnlocked;
    }
  }

  @override
  Future<bool> noteForeground() async {
    final wasUnlocked = _isUnlocked;
    try {
      final stillUnlocked = await rust.vaultNoteForeground();
      if (wasUnlocked && !stillUnlocked) {
        _handleUnexpectedRustLock();
      } else {
        _isUnlocked = stillUnlocked;
      }
      return stillUnlocked;
    } catch (_) {
      return _isUnlocked;
    }
  }

  @override
  Future<bool> onDeviceLocked() async {
    final wasUnlocked = _isUnlocked;
    try {
      final locked = await rust.vaultOnDeviceLocked();
      if (locked) {
        if (wasUnlocked) {
          _handleUnexpectedRustLock();
        } else {
          _isUnlocked = false;
        }
      }
      return locked;
    } catch (_) {
      return !_isUnlocked;
    }
  }

  /// Takes the epoch of the session just opened as the baseline. Read
  /// straight from Rust: going through [lockEpoch] would compare it with the
  /// baseline of the previous session, which every lock since has raised, and
  /// treat this fresh unlock as an unexpected lock.
  Future<void> _adoptCurrentLockEpoch() async {
    try {
      _lastKnownEpoch = (await rust.vaultLockEpoch()).toInt();
    } catch (_) {
      _lastKnownEpoch = 0;
    }
  }

  @override
  Future<int> lockEpoch() async {
    try {
      final epoch = (await rust.vaultLockEpoch()).toInt();
      if (_isUnlocked && _lastKnownEpoch > 0 && epoch > _lastKnownEpoch) {
        _lastKnownEpoch = epoch;
        _handleUnexpectedRustLock();
      } else {
        _lastKnownEpoch = epoch;
      }
      return epoch;
    } catch (_) {
      return _lastKnownEpoch > 0 ? _lastKnownEpoch : 1;
    }
  }

  @override
  Future<void> extendGrace(int ms) async {
    if (ms <= 0) return;
    try {
      await rust.vaultExtendGrace(ms: BigInt.from(ms));
    } catch (_) {}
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
      await setLockPolicy(
        timeoutSeconds: SettingsStore.autoLockTimeout,
        lockOnScreenLock: SettingsStore.lockOnScreenLock,
      );
      await _adoptCurrentLockEpoch();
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
      _clearLockedMemoryCaches();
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
      await setLockPolicy(
        timeoutSeconds: SettingsStore.autoLockTimeout,
        lockOnScreenLock: SettingsStore.lockOnScreenLock,
      );
      await _adoptCurrentLockEpoch();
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
