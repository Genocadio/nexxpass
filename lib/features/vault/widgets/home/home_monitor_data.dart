part of '../../screens/vault_home_screen.dart';

// Vault home: password health data, breach scans and record warnings.

extension _VaultHomeMonitorData on _VaultHomeScreenState {
  Future<void> _loadMonitorData(List<rust.RecordListItem> records) async {
    if (!mounted) return;
    if (_loadingMonitor) {
      _monitorAuditQueued = true;
      return;
    }
    _setState(() => _loadingMonitor = true);
    try {
      final health = await VaultService.instance.passwordHealth();
      // One Rust pass covers cards (last day of the expiry month), passports
      // and licences (their stored expiry dates) — dates live inside the
      // encrypted payloads, so the audit has to run unlocked either way.
      final expiring = await VaultService.instance.expiringRecords(30);
      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final ninetyDaysSec = 90 * 86400;

      // Stale logins: not updated in 90+ days
      final stale = records.where((r) {
        final isLogin = r.recordType == 'login' || r.recordType.isEmpty;
        return isLogin && (nowSec - r.updatedAt > ninetyDaysSec);
      }).toList();

      final warnings = _buildRecordWarningsMap(
        health: health,
        stale: stale,
        expiring: expiring,
        breached: _breachedRecords,
      );

      if (mounted) {
        _setState(() {
          _passwordHealth = health;
          _staleLogins = stale;
          _expiring = expiring;
          _recordWarnings = warnings;
          _loadingMonitor = false;
        });
        if (records.isNotEmpty) {
          _scheduleAutoBreachScan();
        }
      }
    } catch (_) {
      if (mounted) _setState(() => _loadingMonitor = false);
    }
    if (_monitorAuditQueued && mounted) {
      _monitorAuditQueued = false;
      await _loadMonitorData(ref.read(recordsProvider));
    }
  }

  /// Schedules a debounced, silent incremental breach scan after unlock,
  /// local edits, or sync pulls, and keeps a low-resource periodic background
  /// schedule (checks every 30 minutes; refreshes cached hashes every 8 hours
  /// = 3x daily). Unchanged passwords within the 8-hour window resolve from
  /// the local hash cache with 0 network calls.
  void _scheduleAutoBreachScan() {
    // Avoid real network calls during Flutter widget tests.
    if (WidgetsBinding.instance.runtimeType.toString().contains(
      'TestWidgets',
    )) {
      return;
    }
    _autoBreachTimer?.cancel();
    _autoBreachTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted || _scanningBreaches) return;
      final currentRecords = ref.read(recordsProvider);
      if (currentRecords.isEmpty) return;
      unawaited(_runBreachScan(currentRecords));
    });
    _periodicBreachTimer ??= Timer.periodic(const Duration(minutes: 30), (_) {
      if (!mounted || _scanningBreaches) return;
      if (!VaultService.instance.isUnlocked()) return;
      final currentRecords = ref.read(recordsProvider);
      if (currentRecords.isEmpty) return;
      unawaited(_runBreachScan(currentRecords));
    });
  }

  /// Returns the deduplicated set of record UUIDs that currently have at least
  /// one actionable security issue (breached, weak, reused, old, or expiring).
  Set<String> _uniqueFlaggedUuids(rust.PasswordHealth? health) {
    final flagged = <String>{};
    for (final b in _breachedRecords) {
      flagged.add(b.uuid);
    }
    if (health != null) {
      for (final w in health.weak) {
        flagged.add(w.uuid);
      }
      for (final group in health.reused) {
        for (final item in group.items) {
          flagged.add(item.uuid);
        }
      }
    }
    for (final s in _staleLogins) {
      flagged.add(s.uuid);
    }
    for (final e in _expiring) {
      flagged.add(e.uuid);
    }
    return flagged;
  }

  /// Runs a silent, zero-knowledge k-Anonymity breach scan via HIBP Pwned
  /// Passwords Range API. New/changed passwords are checked immediately;
  /// unchanged passwords reuse the 8-hour (3x/day) incremental hash cache.
  Future<void> _runBreachScan(List<rust.RecordListItem> records) async {
    if (!mounted || _scanningBreaches) return;
    _autoBreachTimer?.cancel();
    _scanningBreaches = true;
    _breachScanHadErrors = false;

    try {
      final result = await BreachCheckService.instance.scanRecords(
        records,
        background: true,
        forceRefresh: false,
      );

      if (!mounted) {
        _scanningBreaches = false;
        return;
      }
      final health = _passwordHealth;
      final warnings = health != null
          ? _buildRecordWarningsMap(
              health: health,
              stale: _staleLogins,
              expiring: _expiring,
              breached: result.breached,
            )
          : _recordWarnings;

      _setState(() {
        _breachedRecords = result.breached;
        _lastBreachScan = result.scannedAt;
        _breachScanHadErrors = result.hadNetworkErrors;
        _recordWarnings = warnings;
        _scanningBreaches = false;
      });
    } catch (_) {
      _scanningBreaches = false;
      if (!mounted) return;
      _setState(() {
        _breachScanHadErrors = true;
      });
    }
  }

  Map<String, _RecordWarningInfo> _buildRecordWarningsMap({
    required rust.PasswordHealth health,
    required List<rust.RecordListItem> stale,
    required List<rust.ExpiringItem> expiring,
    List<BreachedRecord> breached = const [],
  }) {
    final reasonsByUuid = <String, List<String>>{};
    final severityByUuid = <String, int>{};
    final iconByUuid = <String, IconData>{};

    void addIssue(String uuid, int severity, IconData icon, String reason) {
      reasonsByUuid.putIfAbsent(uuid, () => <String>[]).add(reason);
      if ((severityByUuid[uuid] ?? 0) < severity) {
        severityByUuid[uuid] = severity;
        iconByUuid[uuid] = icon;
      }
    }

    for (final item in breached) {
      final countLabel = item.breachCount == 1
          ? '1 data breach'
          : '${_formatBreachCount(item.breachCount)} data breaches';
      addIssue(
        item.uuid,
        4,
        CupertinoIcons.exclamationmark_shield_fill,
        'Leaked in $countLabel',
      );
    }

    for (final item in health.weak) {
      final detail = item.crackTime.isNotEmpty
          ? 'Weak password (${item.crackTime})'
          : 'Weak password';
      addIssue(
        item.uuid,
        3,
        CupertinoIcons.exclamationmark_triangle_fill,
        detail,
      );
    }

    for (final group in health.reused) {
      final count = group.items.length;
      for (final item in group.items) {
        addIssue(
          item.uuid,
          2,
          CupertinoIcons.exclamationmark_circle_fill,
          'Reused password (shared on $count accounts)',
        );
      }
    }

    for (final item in expiring) {
      final detail = item.daysLeft < 0
          ? 'Expired ${_expiryKindLabel(item.kind).toLowerCase()}'
          : 'Expiring in ${item.daysLeft} days';
      addIssue(item.uuid, 2, CupertinoIcons.calendar_badge_minus, detail);
    }

    for (final item in stale) {
      addIssue(
        item.uuid,
        1,
        CupertinoIcons.clock_fill,
        'Old password (unchanged 90+ days)',
      );
    }

    return {
      for (final entry in reasonsByUuid.entries)
        entry.key: _RecordWarningInfo(
          severity: severityByUuid[entry.key]!,
          icon: iconByUuid[entry.key]!,
          tooltip: entry.value.join(' · '),
        ),
    };
  }

  String _monitorCategoryTitle(
    _MonitorCategory category,
    rust.PasswordHealth? health,
  ) => switch (category) {
    _MonitorCategory.leaked => 'Leaked Passwords (${_breachedRecords.length})',
    _MonitorCategory.weak => 'Weak Passwords (${health?.weak.length ?? 0})',
    _MonitorCategory.reused => 'Reused Passwords (${health?.reusedCount ?? 0})',
    _MonitorCategory.stale => 'Long Time No Change (${_staleLogins.length})',
    _MonitorCategory.expiring => 'Expiring Soon (${_expiring.length})',
    _MonitorCategory.noTwoFactor => 'Without 2FA (${health?.noTwoFactor ?? 0})',
  };

  int _computeHealthScore(
    rust.PasswordHealth? health,
    int staleCount,
    int expiringCardsCount,
  ) {
    if (health == null || health.total == 0) return 100;
    double totalWeight = 0;
    for (int i = 0; i < health.scoreCounts.length; i++) {
      totalWeight += health.scoreCounts[i] * (i / 4.0);
    }
    double avgStrengthScore = (totalWeight / health.total) * 100;

    double reusePenalty = (health.reused.length * 8.0).clamp(0.0, 25.0);
    double weakPenalty = (health.weak.length * 10.0).clamp(0.0, 30.0);
    double stalePenalty = (staleCount * 2.0).clamp(0.0, 15.0);
    double cardPenalty = (expiringCardsCount * 5.0).clamp(0.0, 10.0);
    double noTwoFactorPenalty = (health.noTwoFactor * 1.5).clamp(0.0, 15.0);

    double finalScore =
        avgStrengthScore -
        reusePenalty -
        weakPenalty -
        stalePenalty -
        cardPenalty -
        noTwoFactorPenalty;
    return finalScore.clamp(10, 100).round();
  }

  // ── 3. GENERATOR TAB ───────────────────────────────────────────────────
}

String _formatBreachCount(int count) {
  if (count >= 1000000) {
    return '${(count / 1000000).toStringAsFixed(1)}M';
  }
  if (count >= 1000) {
    return '${(count / 1000).toStringAsFixed(1)}k';
  }
  return '$count';
}

/// The label a reminder row shows for an expiring item's kind.
String _expiryKindLabel(String kind) => switch (kind) {
  'card' => 'Card',
  'passport' => 'Passport',
  'license' => 'Driver\'s licence',
  _ => 'Document',
};
