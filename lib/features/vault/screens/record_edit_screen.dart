import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/rust/api/core.dart' as rust;
import '../../../services/vault_service.dart';
import '../../../core/errors/vault_errors.dart';
import '../providers/vault_provider.dart';

class RecordEditScreen extends ConsumerStatefulWidget {
  /// UUID of the record to edit, or null for a new record.
  final String? uuid;
  const RecordEditScreen({super.key, required this.uuid});

  @override
  ConsumerState<RecordEditScreen> createState() => _RecordEditScreenState();
}

class _RecordEditScreenState extends ConsumerState<RecordEditScreen> {
  final _titleCtrl = TextEditingController();
  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  bool _obscurePassword = true;
  bool _showGenerator = false;
  bool _saving = false;
  String? _errorMessage;
  rust.Record? _existingRecord;

  @override
  void initState() {
    super.initState();
    if (widget.uuid != null) _loadRecord();
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    _urlCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadRecord() async {
    try {
      final rec = await VaultService.instance.getRecord(widget.uuid!);
      if (!mounted) return;
      setState(() {
        _existingRecord = rec;
        _titleCtrl.text = rec.title;
        _usernameCtrl.text = rec.username;
        _passwordCtrl.text = rec.password;
        _urlCtrl.text = rec.url ?? '';
        _notesCtrl.text = rec.notes ?? '';
      });
    } catch (_) {}
  }

  Future<void> _useGeneratedPassword(String password) async {
    setState(() {
      _passwordCtrl.text = password;
      _showGenerator = false;
    });
  }

  Future<void> _save() async {
    if (_titleCtrl.text.trim().isEmpty) {
      setState(() => _errorMessage = 'Title is required.');
      return;
    }
    setState(() { _saving = true; _errorMessage = null; });

    try {
      if (widget.uuid == null) {
        await VaultService.instance.addRecord(rust.NewRecord(
          title: _titleCtrl.text.trim(),
          username: _usernameCtrl.text.trim(),
          password: _passwordCtrl.text,
          url: _urlCtrl.text.trim().isEmpty ? null : _urlCtrl.text.trim(),
          notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
          tags: [],
        ));
      } else {
        final existing = _existingRecord!;
        await VaultService.instance.updateRecord(rust.Record(
          uuid: existing.uuid,
          title: _titleCtrl.text.trim(),
          username: _usernameCtrl.text.trim(),
          password: _passwordCtrl.text,
          url: _urlCtrl.text.trim().isEmpty ? null : _urlCtrl.text.trim(),
          notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
          totpSecret: existing.totpSecret,
          tags: existing.tags,
          createdAt: existing.createdAt,
          updatedAt: existing.updatedAt,
        ));
      }
      final records = await VaultService.instance.listRecords();
      if (!mounted) return;
      ref.read(recordsProvider.notifier).state = records;
      Navigator.of(context).pop();
    } on VaultError catch (e) {
      setState(() => _errorMessage = e.userMessage);
    } finally {
      setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isNew = widget.uuid == null;
    return Scaffold(
      appBar: AppBar(
        title: Text(isNew ? 'Add password' : 'Edit password'),
        actions: [
          if (_saving)
            const Padding(
              padding: EdgeInsets.all(16),
              child: SizedBox(
                  width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else
            TextButton(onPressed: _save, child: const Text('Save')),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _titleCtrl,
              decoration: const InputDecoration(
                  labelText: 'Title *', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _usernameCtrl,
              decoration: const InputDecoration(
                  labelText: 'Username / Email', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _passwordCtrl,
              obscureText: _obscurePassword,
              decoration: InputDecoration(
                labelText: 'Password',
                border: const OutlineInputBorder(),
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: Icon(_obscurePassword
                          ? Icons.visibility_off
                          : Icons.visibility),
                      onPressed: () =>
                          setState(() => _obscurePassword = !_obscurePassword),
                    ),
                    IconButton(
                      icon: const Icon(Icons.auto_fix_high),
                      tooltip: 'Generate password',
                      onPressed: () =>
                          setState(() => _showGenerator = !_showGenerator),
                    ),
                  ],
                ),
              ),
            ),
            if (_showGenerator) ...[
              const SizedBox(height: 8),
              _InlinePasswordGenerator(onUse: _useGeneratedPassword),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _urlCtrl,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                  labelText: 'URL (optional)', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _notesCtrl,
              maxLines: 3,
              decoration: const InputDecoration(
                  labelText: 'Notes (optional)',
                  border: OutlineInputBorder(),
                  alignLabelWithHint: true),
            ),
            if (_errorMessage != null) ...[
              const SizedBox(height: 12),
              Text(_errorMessage!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
          ],
        ),
      ),
    );
  }
}

/// Inline password generator widget used inside RecordEditScreen.
class _InlinePasswordGenerator extends StatefulWidget {
  final void Function(String) onUse;
  const _InlinePasswordGenerator({required this.onUse});

  @override
  State<_InlinePasswordGenerator> createState() =>
      _InlinePasswordGeneratorState();
}

class _InlinePasswordGeneratorState extends State<_InlinePasswordGenerator> {
  int _length = 20;
  bool _upper = true, _lower = true, _digits = true, _symbols = true;
  String _generated = '';
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _generate();
  }

  Future<void> _generate() async {
    setState(() => _loading = true);
    try {
      final pw = await VaultService.instance.generatePassword(
        rust.PasswordGeneratorOptions(
          length: _length,
          useUppercase: _upper,
          useLowercase: _lower,
          useDigits: _digits,
          useSymbols: _symbols,
          excludeAmbiguous: false,
        ),
      );
      if (mounted) setState(() { _generated = pw; _loading = false; });
    } catch (e) {
      final msg = e.toString().contains('character class')
          ? 'Enable a class'
          : 'Error';
      if (mounted) setState(() { _generated = msg; _loading = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(_loading ? '…generating…' : _generated,
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 14)),
              ),
              IconButton(icon: const Icon(Icons.refresh), onPressed: _generate),
            ],
          ),
          Slider(
            value: _length.toDouble(),
            min: 8,
            max: 64,
            divisions: 56,
            label: '$_length',
            onChanged: (v) => setState(() => _length = v.round()),
            onChangeEnd: (_) => _generate(),
          ),
          Wrap(
            spacing: 8,
            children: [
              FilterChip(label: const Text('A-Z'), selected: _upper,
                  onSelected: (v) { setState(() => _upper = v); _generate(); }),
              FilterChip(label: const Text('a-z'), selected: _lower,
                  onSelected: (v) { setState(() => _lower = v); _generate(); }),
              FilterChip(label: const Text('0-9'), selected: _digits,
                  onSelected: (v) { setState(() => _digits = v); _generate(); }),
              FilterChip(label: const Text('#@!'), selected: _symbols,
                  onSelected: (v) { setState(() => _symbols = v); _generate(); }),
            ],
          ),
          const SizedBox(height: 8),
          FilledButton(
            onPressed: _generated.isNotEmpty && !_loading
                ? () => widget.onUse(_generated)
                : null,
            child: const Text('Use this password'),
          ),
        ],
      ),
    );
  }
}
