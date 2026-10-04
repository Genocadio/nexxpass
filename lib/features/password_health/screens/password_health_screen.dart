import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../../core/errors/vault_errors.dart';
import '../../../core/rust/api/core.dart' as rust;
import '../../../services/vault_service.dart';

/// Password analytics: weak, reused and 2FA-less logins.
///
/// The Rust core audits the vault and never returns a password — every row
/// here is identification + verdict only, which is what makes it safe to
/// render (and to log) without any secret-handling discipline.
class PasswordHealthScreen extends StatefulWidget {
  const PasswordHealthScreen({super.key});

  @override
  State<PasswordHealthScreen> createState() => _PasswordHealthScreenState();
}

class _PasswordHealthScreenState extends State<PasswordHealthScreen> {
  rust.PasswordHealth? _health;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final health = await VaultService.instance.passwordHealth();
      if (mounted) {
        setState(() {
          _health = health;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e is VaultError
              ? e.userMessage
              : 'Could not audit your passwords.';
        });
      }
    }
  }

  void _openRecord(String uuid) {
    context.push('/vault/record/$uuid');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final health = _health;

    return Scaffold(
      appBar: AppBar(title: const Text('Password health')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? _ErrorState(message: _error!, onRetry: _load)
              : health == null || health.total + health.empty == 0
                  ? const _EmptyState()
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          _SummaryGrid(health: health),
                          const SizedBox(height: 8),
                          if (health.weak.isNotEmpty) ...[
                            _SectionHeader(
                              title: 'Weak passwords',
                              subtitle:
                                  '${health.weak.length} guessable in practice',
                            ),
                            for (final item in health.weak)
                              _HealthRow(
                                item: item,
                                verdict: _scoreLabel(item.score),
                                tone: theme.colorScheme.error,
                                showTwoFactor: true,
                                onTap: () => _openRecord(item.uuid),
                              ),
                          ],
                          if (health.reused.isNotEmpty) ...[
                            _SectionHeader(
                              title: 'Reused passwords',
                              subtitle:
                                  '${health.reusedCount} entries share a password',
                            ),
                            for (final group in health.reused)
                              _ReuseGroup(
                                group: group,
                                onOpen: _openRecord,
                              ),
                          ],
                          if (health.noTwoFactor > 0) ...[
                            _SectionHeader(
                              title: 'Without 2FA',
                              subtitle:
                                  '${
                                    health.noTwoFactor
                                  } logins rely on the password alone',
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(
                                'Open an entry from Weak or Reused — or search '
                                'your vault — and link an authenticator key to '
                                'close this gap.',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: theme.colorScheme.outline,
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(height: 24),
                        ],
                      ),
                    ),
    );
  }
}

String _scoreLabel(int score) => switch (score) {
  0 => 'Crackable in seconds',
  1 => 'Crackable in minutes',
  2 => 'Fair',
  3 => 'Strong',
  _ => 'Very strong',
};

class _SummaryGrid extends StatelessWidget {
  final rust.PasswordHealth health;
  const _SummaryGrid({required this.health});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final stats = <(String, String, IconData, Color?)>[
      (
        '${health.total}',
        'with password',
        Icons.password_outlined,
        null,
      ),
      (
        '${health.weak.length}',
        'weak',
        Icons.warning_amber_rounded,
        health.weak.isEmpty ? null : theme.colorScheme.error,
      ),
      (
        '${health.reusedCount}',
        'reused',
        Icons.copy_all_outlined,
        health.reused.isEmpty ? null : theme.colorScheme.error,
      ),
      (
        '${health.noTwoFactor}',
        'no 2FA',
        Icons.shield_outlined,
        health.noTwoFactor == 0 ? null : theme.colorScheme.tertiary,
      ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = (constraints.maxWidth - 12) / 2;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final (value, label, icon, tone) in stats)
              SizedBox(
                width: width,
                child: Card(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(icon, size: 20, color: tone),
                        const SizedBox(height: 8),
                        Text(
                          value,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: tone,
                          ),
                        ),
                        Text(
                          label,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.outline,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  final String subtitle;
  const _SectionHeader({required this.title, required this.subtitle});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: theme.textTheme.titleMedium),
          Text(
            subtitle,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
        ],
      ),
    );
  }
}

/// One audited entry: identification, verdict, and a tap-through to the
/// record so the fix (generate a new password) is one screen away.
class _HealthRow extends StatelessWidget {
  final rust.PasswordHealthItem item;
  final String verdict;
  final Color tone;
  final bool showTwoFactor;
  final VoidCallback onTap;
  const _HealthRow({
    required this.item,
    required this.verdict,
    required this.tone,
    required this.showTwoFactor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (item.username.isNotEmpty)
              Text(
                item.username,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
            Text(
              item.hasTwoFactor || !showTwoFactor
                  ? verdict
                  : '$verdict · no 2FA',
              style: theme.textTheme.bodySmall?.copyWith(color: tone),
            ),
          ],
        ),
        trailing: Icon(Icons.chevron_right, color: theme.colorScheme.outline),
        onTap: onTap,
      ),
    );
  }
}

/// All entries sharing one password. Each row opens its own record: fixing
/// reuse means changing each member in turn.
class _ReuseGroup extends StatelessWidget {
  final rust.PasswordReuseGroup group;
  final void Function(String uuid) onOpen;
  const _ReuseGroup({required this.group, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Same password, ${group.items.length} entries',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
            for (final item in group.items)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: item.username.isEmpty
                    ? null
                    : Text(
                        item.username,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall,
                      ),
                trailing: Icon(
                  Icons.chevron_right,
                  color: theme.colorScheme.outline,
                ),
                onTap: () => onOpen(item.uuid),
              ),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.verified_user_outlined,
              size: 56,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: 16),
            Text(
              'Nothing to audit yet',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              'Saved logins will be checked for weak, reused and '
              '2FA-less passwords here.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const _ErrorState({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 48, color: theme.colorScheme.error),
            const SizedBox(height: 16),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              icon: const Icon(Icons.refresh),
              label: const Text('Try again'),
              onPressed: onRetry,
            ),
          ],
        ),
      ),
    );
  }
}
