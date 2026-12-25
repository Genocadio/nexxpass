part of '../../screens/vault_home_screen.dart';

// Vault home: the rows of the macOS password-health tab.

/// One row of the macOS password-health list.
typedef _MacosMonitorEntry = ({
  String uuid,
  String title,
  String subtitle,
  String statusLabel,
  String actionLabel,
  bool primaryAction,
  Color color,
  IconData icon,
  int severity,
  int? strengthLevel,
});

extension _VaultHomeMonitorMacosEntries on _VaultHomeScreenState {
  /// Flagged records for the active category, filtered by the search query
  /// and sorted by severity or name.
  List<_MacosMonitorEntry> _macosMonitorEntries(
    rust.PasswordHealth? health, {
    required Color redTone,
    required Color amberTone,
    required Color purpleTone,
    required Color tealTone,
  }) {
    final entries = <_MacosMonitorEntry>[];

    final activeFilter = _monitorCategory;
    if (activeFilter == null || activeFilter == _MonitorCategory.leaked) {
      for (final item in _breachedRecords) {
        final countLabel = item.breachCount == 1
            ? '1 data breach'
            : '${_formatBreachCount(item.breachCount)} data breaches';
        entries.add((
          uuid: item.uuid,
          title: item.title,
          subtitle:
              '${item.username.isNotEmpty ? "${item.username} · " : ""}seen in $countLabel',
          statusLabel: 'Leaked',
          actionLabel: 'Change',
          primaryAction: true,
          color: redTone,
          icon: CupertinoIcons.exclamationmark_shield_fill,
          severity: 5,
          strengthLevel: 1,
        ));
      }
    }

    if (health != null &&
        (activeFilter == null || activeFilter == _MonitorCategory.weak)) {
      for (final item in health.weak) {
        entries.add((
          uuid: item.uuid,
          title: item.title,
          subtitle:
              '${item.username.isNotEmpty ? "${item.username} · " : ""}${item.crackTime.isNotEmpty ? item.crackTime : "Weak password"}',
          statusLabel: 'Weak',
          actionLabel: 'Strengthen',
          primaryAction: true,
          color: amberTone,
          icon: CupertinoIcons.lock,
          severity: 4,
          strengthLevel: 1,
        ));
      }
    }

    if (health != null &&
        (activeFilter == null || activeFilter == _MonitorCategory.reused)) {
      for (final group in health.reused) {
        for (final item in group.items) {
          entries.add((
            uuid: item.uuid,
            title: item.title,
            subtitle:
                '${item.username.isNotEmpty ? "${item.username} · " : ""}same password on ${group.items.length} accounts',
            statusLabel: 'Reused',
            actionLabel: 'Review',
            primaryAction: false,
            color: purpleTone,
            icon: CupertinoIcons.doc_on_doc,
            severity: 3,
            strengthLevel: 2,
          ));
        }
      }
    }

    if (activeFilter == null || activeFilter == _MonitorCategory.expiring) {
      for (final item in _expiring) {
        entries.add((
          uuid: item.uuid,
          title: item.title,
          subtitle:
              '${_expiryKindLabel(item.kind)} · ${item.daysLeft < 0 ? "expired" : "expires"} ${item.expiresOn}',
          statusLabel: 'Expiring',
          actionLabel: 'Renew',
          primaryAction: item.daysLeft < 0,
          color: redTone,
          icon: CupertinoIcons.calendar,
          severity: item.daysLeft < 0 ? 4 : 2,
          strengthLevel: null,
        ));
      }
    }

    if (activeFilter == null || activeFilter == _MonitorCategory.stale) {
      for (final item in _staleLogins) {
        entries.add((
          uuid: item.uuid,
          title: item.title,
          subtitle: item.username.isNotEmpty
              ? '${item.username} · unchanged for 90+ days'
              : 'Unchanged for 90+ days',
          statusLabel: 'Old',
          actionLabel: 'Rotate',
          primaryAction: false,
          color: tealTone,
          icon: CupertinoIcons.clock,
          severity: 1,
          strengthLevel: 3,
        ));
      }
    }

    final q = _monitorSearchQuery.trim().toLowerCase();
    final filteredEntries = entries.where((e) {
      if (q.isEmpty) return true;
      return e.title.toLowerCase().contains(q) ||
          e.subtitle.toLowerCase().contains(q) ||
          e.statusLabel.toLowerCase().contains(q);
    }).toList();

    if (_monitorSortByName) {
      filteredEntries.sort(
        (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
      );
    } else {
      filteredEntries.sort((a, b) => b.severity.compareTo(a.severity));
    }

    return filteredEntries;
  }
}
