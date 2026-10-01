import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/rust/api/core.dart' as rust;
import '../../../services/vault_service.dart';
import '../../../services/clipboard_service.dart';
import '../../../widgets/totp_code_view.dart';
import '../../../widgets/vault_favicon.dart';
import '../providers/vault_provider.dart';

class RecordDetailScreen extends ConsumerStatefulWidget {
  final String uuid;
  const RecordDetailScreen({super.key, required this.uuid});

  @override
  ConsumerState<RecordDetailScreen> createState() => _RecordDetailScreenState();
}

class _RecordDetailScreenState extends ConsumerState<RecordDetailScreen> {
  rust.Record? _record;
  bool _loading = true;
  bool _passwordVisible = false;
  String? _copyConfirmation;

  @override
  void initState() {
    super.initState();
    _loadRecord();
  }

  Future<void> _loadRecord() async {
    try {
      final rec = await VaultService.instance.getRecord(widget.uuid);
      if (mounted) setState(() { _record = rec; _loading = false; });
    } catch (e) {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _copyToClipboard(String label, String value) {
    final timeout = ClipboardService.instance.copyWithAutoClear(value);
    setState(() => _copyConfirmation = '$label copied. Clears in ${timeout.inSeconds}s.');
    Future.delayed(const Duration(seconds: 4),
        () { if (mounted) setState(() => _copyConfirmation = null); });
  }

  Future<void> _deleteRecord() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete record?'),
        content: Text('Delete "${_record?.title}"? This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await VaultService.instance.deleteRecord(widget.uuid);
      final records = await VaultService.instance.listRecords();
      if (mounted) {
        ref.read(recordsProvider.notifier).state = records;
        context.pop();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    if (_record == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('Record not found.')),
      );
    }
    final rec = _record!;
    return Scaffold(
      appBar: AppBar(
        title: Text(rec.title),
        actions: [
          IconButton(
            icon: const Icon(Icons.edit_outlined),
            tooltip: 'Edit',
            onPressed: () => context.push('/vault/record/${widget.uuid}/edit')
                .then((_) => _loadRecord()),
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: 'Delete',
            onPressed: _deleteRecord,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Column(
                children: [
                  VaultFavicon(
                    url: rec.url,
                    title: rec.title,
                    size: 64,
                    borderRadius: 16,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    rec.title,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                    textAlign: TextAlign.center,
                  ),
                  if (rec.url != null && rec.url!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        rec.url!,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: Theme.of(context).colorScheme.outline,
                            ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (_copyConfirmation != null)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.secondaryContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(_copyConfirmation!),
            ),
          if (rec.recordType == rust.RecordType.authenticator) ...[
            // An authenticator-only record: the code *is* the content, so it
            // leads, large, where a login would show its username.
            if ((rec.totpSecret ?? '').isNotEmpty)
              _TotpTile(
                stored: rec.totpSecret!,
                large: true,
                onCopied: (code) =>
                    _copyToClipboard('Authenticator code', code),
              ),
          ] else ...[
            _FieldTile(
              label: 'Username',
              value: rec.username,
              onCopy: () => _copyToClipboard('Username', rec.username),
            ),
            _PasswordTile(
              password: rec.password,
              visible: _passwordVisible,
              onToggleVisibility: () =>
                  setState(() => _passwordVisible = !_passwordVisible),
              onCopy: () => _copyToClipboard('Password', rec.password),
            ),
            if ((rec.totpSecret ?? '').isNotEmpty)
              _TotpTile(
                stored: rec.totpSecret!,
                onCopied: (code) =>
                    _copyToClipboard('Authenticator code', code),
              )
            else if (rec.recordType == rust.RecordType.login)
              // Not yet linked: offer 2FA on the entry the user already has
              // rather than making them create a separate authenticator.
              // Cards are excluded — the editor never gives a card a key.
              _AddTotpTile(
                onPressed: () => context
                    .push('/vault/record/${widget.uuid}/edit?focus=totp')
                    .then((_) => _loadRecord()),
              ),
            if (rec.url != null && rec.url!.isNotEmpty)
              _FieldTile(label: 'URL', value: rec.url!),
          ],
          if (rec.notes != null && rec.notes!.isNotEmpty)
            _FieldTile(label: 'Notes', value: rec.notes!),
          if (rec.tags.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Wrap(
                spacing: 8,
                children: rec.tags
                    .map((t) => Chip(label: Text(t)))
                    .toList(),
              ),
            ),
        ],
      ),
    );
  }
}

/// A record's live 2FA code: the countdown view inside a card, wired to the
/// screen's copy-confirmation banner like every other secret here.
class _TotpTile extends StatelessWidget {
  final String stored;
  final bool large;
  final ValueChanged<String> onCopied;
  const _TotpTile({
    required this.stored,
    required this.onCopied,
    this.large = false,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Authenticator code',
                style:
                    const TextStyle(fontSize: 12, color: Colors.grey)),
            const SizedBox(height: 4),
            TotpCodeView(
              stored: stored,
              large: large,
              onCopied: onCopied,
            ),
          ],
        ),
      ),
    );
  }
}

/// Call-to-action on a login with no 2FA yet: opens the editor with the
/// authenticator field focused, so linking a key is one scan away.
class _AddTotpTile extends StatelessWidget {
  final VoidCallback onPressed;
  const _AddTotpTile({required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: ListTile(
        leading: Icon(
          Icons.pin_outlined,
          color: Theme.of(context).colorScheme.primary,
        ),
        title: const Text('Add 2FA'),
        subtitle: const Text('Link an authenticator code to this entry'),
        trailing: const Icon(Icons.add_circle_outline),
        onTap: onPressed,
      ),
    );
  }
}

class _FieldTile extends StatelessWidget {
  final String label;
  final String value;
  final VoidCallback? onCopy;
  const _FieldTile({required this.label, required this.value, this.onCopy});

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: ListTile(
        title: Text(label, style: const TextStyle(fontSize: 12, color: Colors.grey)),
        subtitle: Text(value),
        trailing: onCopy != null
            ? IconButton(icon: const Icon(Icons.copy_outlined), onPressed: onCopy)
            : null,
      ),
    );
  }
}

class _PasswordTile extends StatelessWidget {
  final String password;
  final bool visible;
  final VoidCallback onToggleVisibility;
  final VoidCallback onCopy;
  const _PasswordTile({
    required this.password,
    required this.visible,
    required this.onToggleVisibility,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: ListTile(
        title: const Text('Password', style: TextStyle(fontSize: 12, color: Colors.grey)),
        subtitle: Text(visible ? password : '••••••••••••'),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: Icon(visible ? Icons.visibility_off : Icons.visibility),
              onPressed: onToggleVisibility,
            ),
            IconButton(icon: const Icon(Icons.copy_outlined), onPressed: onCopy),
          ],
        ),
      ),
    );
  }
}
