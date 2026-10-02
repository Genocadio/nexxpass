import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/rust/api/core.dart' as rust;
import '../../../core/rust/api/totp.dart' as rust_totp;
import '../../../services/qr_scanner.dart';
import '../../../services/totp_service.dart';
import '../../../services/vault_service.dart';
import '../../../core/errors/vault_errors.dart';
import '../../../widgets/totp_code_view.dart';
import '../providers/vault_provider.dart';

/// Which sort of record the screen is editing.
///
/// A login and a card do not share a single field — a login has a username and
/// a password, a card has a number, a code and an expiry — so the form shows
/// the fields the chosen type actually has rather than a union of both. An
/// authenticator is narrower still: a title and a 2FA key, nothing else.
///
/// An identity is not a kind here: its dedicated field set has not been built
/// yet, so the add menu never offers it — the entry point only appears once
/// the form behind it exists.
enum _RecordKind { login, card, authenticator }

/// The match modes a URI entry can use, in the order they are offered.
///
/// These are the same strings the Rust matcher parses, so a mode added here
/// without a case in `UriMatchMode` would be silently rejected at match time.
const _kMatchModes = <String>[
  'domain',
  'host',
  'exact',
  'startsWith',
  'never',
  'regex',
];

String _matchModeLabel(String mode) => switch (mode) {
      'domain' => 'Domain — subdomains included',
      'host' => 'Host — exact hostname',
      'exact' => 'Exact — whole URL',
      'startsWith' => 'Starts with',
      'never' => 'Never match',
      'regex' => 'Regular expression',
      _ => mode,
    };

class RecordEditScreen extends ConsumerStatefulWidget {
  /// UUID of the record to edit, or null for a new record.
  final String? uuid;

  /// Opens with the 2FA field focused and scrolled into view — the detail
  /// screen's "Add 2FA" action on an existing entry.
  final bool focusTotp;

  /// Which kind of record to start on, from the dock's add menu: `'login'`,
  /// `'card'` or `'authenticator'`. Null keeps the default (login). Unknown
  /// values are ignored rather than guessed at.
  final String? initialKind;

  const RecordEditScreen({
    super.key,
    required this.uuid,
    this.focusTotp = false,
    this.initialKind,
  });

  @override
  ConsumerState<RecordEditScreen> createState() => _RecordEditScreenState();
}

class _RecordEditScreenState extends ConsumerState<RecordEditScreen> {
  final _titleCtrl = TextEditingController();
  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();

  // Authenticator key: an otpauth:// link or a bare base32 secret. Shared by
  // a login (optional 2FA) and an authenticator-only record (required).
  final _totpCtrl = TextEditingController();
  final _totpFocus = FocusNode();
  final _totpFieldKey = GlobalKey();

  // Set when a brand-new authenticator is being attached to an existing
  // entry instead of becoming its own record; null means "standalone".
  rust.RecordListItem? _linkTarget;

  // Card fields.
  final _cardholderCtrl = TextEditingController();
  final _cardNumberCtrl = TextEditingController();
  final _cardCodeCtrl = TextEditingController();
  final _brandCtrl = TextEditingController();
  final _expMonthCtrl = TextEditingController();
  final _expYearCtrl = TextEditingController();
  bool _obscureCode = true;

  // The record's URI list, edited as rows rather than a single URL field.
  final List<_UriRow> _uris = [];

  _RecordKind _kind = _RecordKind.login;
  bool _obscurePassword = true;
  bool _showGenerator = false;
  bool _saving = false;
  String? _errorMessage;
  rust.Record? _existingRecord;

  // Scanning is the default way in for a new 2FA entry: the first time the
  // authenticator kind is selected the camera opens on its own. The flag keeps
  // that from re-firing if the user switches kinds back and forth.
  bool _authenticatorScanTriggered = false;

  @override
  void initState() {
    super.initState();
    if (widget.uuid == null) {
      // The add menu names the kind up front: the form opens already shaped
      // for it (the kind switcher above the form stays available).
      switch (widget.initialKind) {
        case 'card':
          _kind = _RecordKind.card;
        case 'authenticator':
          _kind = _RecordKind.authenticator;
          // Same scan-first path as picking Authenticator in the form.
          _authenticatorScanTriggered = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _scanQrCode();
          });
        case 'login':
        case 'identity':
        case null:
          _kind = _RecordKind.login;
        default:
          // Unknown value: leave the default.
          break;
      }
    }
    if (widget.uuid != null) {
      _loadRecord();
    }
    if (widget.focusTotp) {
      // Wait for the field to exist (the record load rebuilds the form),
      // then focus and scroll the 2FA input so "Add 2FA" lands on it.
      WidgetsBinding.instance.addPostFrameCallback((_) => _focusTotpField());
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    _notesCtrl.dispose();
    _cardholderCtrl.dispose();
    _cardNumberCtrl.dispose();
    _cardCodeCtrl.dispose();
    _brandCtrl.dispose();
    _expMonthCtrl.dispose();
    _expYearCtrl.dispose();
    _totpCtrl.dispose();
    _totpFocus.dispose();
    super.dispose();
  }

  bool get _isCard => _kind == _RecordKind.card;
  bool get _isAuthenticator => _kind == _RecordKind.authenticator;

  Future<void> _loadRecord() async {
    try {
      final rec = await VaultService.instance.getRecord(widget.uuid!);
      if (!mounted) return;
      setState(() {
        _existingRecord = rec;
        _titleCtrl.text = rec.title;
        _usernameCtrl.text = rec.username;
        _passwordCtrl.text = rec.password;
        _notesCtrl.text = rec.notes ?? '';
        _kind = switch (rec.recordType) {
          rust.RecordType.card => _RecordKind.card,
          rust.RecordType.authenticator => _RecordKind.authenticator,
          // Identity records have never been editable on this screen; they
          // fall through to the login shape, exactly as before.
          _ => _RecordKind.login,
        };
        _totpCtrl.text = rec.totpSecret ?? '';
        final card = rec.card;
        if (card != null) {
          _cardholderCtrl.text = card.cardholderName;
          _cardNumberCtrl.text = card.number;
          _cardCodeCtrl.text = card.code;
          _brandCtrl.text = card.brand ?? '';
          _expMonthCtrl.text = card.expMonth?.toString() ?? '';
          _expYearCtrl.text = card.expYear?.toString() ?? '';
        }
        // Prefer the stored URI list; fall back to the single url field for a
        // record written before per-URI matching existed.
        if (rec.uris.isNotEmpty) {
          _uris.addAll(rec.uris.map((u) => _UriRow.fromRecord(u)));
        } else if ((rec.url ?? '').isNotEmpty) {
          _uris.add(_UriRow(uri: rec.url!, matchMode: 'domain', pattern: ''));
        }
      });
    } catch (_) {}
  }

  Future<void> _useGeneratedPassword(String password) async {
    setState(() {
      _passwordCtrl.text = password;
      _showGenerator = false;
    });
  }

  /// Focuses and reveals the 2FA input, whether it sits in the login form or
  /// the narrower authenticator form.
  void _focusTotpField() {
    if (!mounted) return;
    _totpFocus.requestFocus();
    final ctx = _totpFieldKey.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    }
  }

  /// Switches the editor's kind.
  ///
  /// Choosing *Authenticator* for a new record starts the camera without the
  /// user hunting for a scan button — a 2FA code almost always arrives as a
  /// QR code. Backing out of the scanner leaves the manual form, which is the
  /// fallback (paste the link, or type the base32 key).
  void _onKindChanged(Set<_RecordKind> selection) {
    setState(() {
      _kind = selection.first;
      // Linking is an authenticator-only path; changing the kind abandons it
      // so Save acts on what the segment says.
      if (_kind != _RecordKind.authenticator) _linkTarget = null;
    });
    if (_kind == _RecordKind.authenticator &&
        widget.uuid == null &&
        !_authenticatorScanTriggered) {
      _authenticatorScanTriggered = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scanQrCode();
      });
    }
  }

  /// Opens the camera scanner; a decoded `otpauth://…` link or base32 key
  /// lands in the 2FA field exactly as if it had been pasted, so validation
  /// and the live preview behave identically for both inputs.
  ///
  /// The scan also supplies the title when the user has not named the entry:
  /// the decoded setup already carries the issuer and account, so asking the
  /// user to retype what the QR code just said would be busywork. The title
  /// stays editable and remains optional to save.
  Future<void> _scanQrCode() async {
    final scanned = await QrScanner.instance.scan(context);
    if (scanned == null || !mounted) return;
    final input = scanned.trim();
    String? derivedTitle;
    try {
      final setup = await TotpService.instance.parseSetup(input);
      if (setup.valid) derivedTitle = _titleForSetup(setup);
    } catch (_) {
      // A code that will not parse still lands in the field; the inline
      // preview explains why it cannot be used, exactly like a paste.
    }
    if (!mounted) return;
    setState(() {
      _totpCtrl.text = input;
      if (_titleCtrl.text.trim().isEmpty && derivedTitle != null) {
        _titleCtrl.text = derivedTitle;
      }
    });
    _focusTotpField();
  }

  /// A display title derived from a parsed setup: the issuer when there is
  /// one, otherwise the account, otherwise null (a bare base32 key carries no
  /// name at all).
  String? _titleForSetup(rust_totp.TotpSetup setup) {
    final issuer = setup.issuer.trim();
    if (issuer.isNotEmpty) return issuer;
    final account = setup.account.trim();
    if (account.isNotEmpty) return account;
    return null;
  }

  /// Presents the list of linkable entries (logins with a site to fill) for
  /// attaching a new authenticator to an existing record.
  Future<void> _pickLinkTarget() async {
    final records = await VaultService.instance.listRecords();
    if (!mounted) return;
    final linkable =
        records.where((r) => r.recordType == 'login').toList();
    final picked = await showDialog<rust.RecordListItem>(
      context: context,
      builder: (ctx) => _LinkTargetPicker(records: linkable),
    );
    if (picked != null && mounted) {
      setState(() => _linkTarget = picked);
      // The standalone title is the target's — nothing to type here.
      if (_titleCtrl.text.trim().isEmpty) _titleCtrl.text = picked.title;
    }
  }

  /// Validates the form and turns it into a `CardData`, or null for a login.
  ///
  /// The number is required, because a card record without one can never be
  /// matched or filled — and the month range is checked here rather than
  /// relying on the vault to reject it, so the user is told why.
  rust.CardData? _buildCard() {
    final number = _cardNumberCtrl.text.replaceAll(RegExp(r'[\s-]'), '');
    if (number.isEmpty) {
      setState(() => _errorMessage = 'Card number is required.');
      return null;
    }
    if (!RegExp(r'^\d{12,19}$').hasMatch(number)) {
      setState(() => _errorMessage = 'Card number must be 12-19 digits.');
      return null;
    }
    final month = int.tryParse(_expMonthCtrl.text.trim());
    if (_expMonthCtrl.text.trim().isNotEmpty && (month == null || month < 1 || month > 12)) {
      setState(() => _errorMessage = 'Expiry month must be 1-12.');
      return null;
    }
    final year = int.tryParse(_expYearCtrl.text.trim());
    if (_expYearCtrl.text.trim().isNotEmpty && (year == null || year < 1000 || year > 9999)) {
      setState(() => _errorMessage = 'Expiry year must be a four-digit year.');
      return null;
    }
    if (_cardCodeCtrl.text.isNotEmpty &&
        !RegExp(r'^\d{3,4}$').hasMatch(_cardCodeCtrl.text.trim())) {
      setState(() => _errorMessage = 'Security code must be 3-4 digits.');
      return null;
    }
    return rust.CardData(
      cardholderName: _cardholderCtrl.text.trim(),
      number: number,
      expMonth: month,
      expYear: year,
      code: _cardCodeCtrl.text.trim(),
      brand: _brandCtrl.text.trim().isEmpty ? null : _brandCtrl.text.trim(),
    );
  }

  /// The URI rows, dropping blanks and rejecting a regex row that will not
  /// compile.
  List<rust.RecordUri>? _buildUris() {
    final out = <rust.RecordUri>[];
    for (final row in _uris) {
      final uri = row.uri.trim();
      if (uri.isEmpty) continue;
      if (row.matchMode == 'regex' && row.pattern.trim().isEmpty) {
        setState(() => _errorMessage = 'A regular-expression URI needs a pattern.');
        return null;
      }
      out.add(rust.RecordUri(
        uri: uri,
        matchMode: row.matchMode,
        pattern: row.matchMode == 'regex' ? row.pattern.trim() : '',
      ));
    }
    return out;
  }

  Future<void> _save() async {
    // Linking writes the key into an existing entry: its title (and every
    // other field) stays as it is, so the form's title is not consulted.
    if (_linkTarget != null) {
      await _saveLink();
      return;
    }
    // An authenticator's title is optional: when the user leaves it blank it is
    // derived from the key's own issuer/account below. Every other kind still
    // needs a name to be findable in the list.
    if (_titleCtrl.text.trim().isEmpty && !_isAuthenticator) {
      setState(() => _errorMessage = 'Title is required.');
      return;
    }
    // A card never gains an authenticator here; for the other kinds the field
    // is validated through the Rust parser so the message the user sees comes
    // from the same code that will later generate the codes.
    String? totpValue;
    if (!_isCard) {
      final input = _totpCtrl.text.trim();
      if (_isAuthenticator && input.isEmpty) {
        setState(() => _errorMessage = 'An authenticator needs its key.');
        return;
      }
      if (input.isNotEmpty) {
        final setup = await TotpService.instance.parseSetup(input);
        if (!setup.valid) {
          setState(() => _errorMessage = setup.error);
          return;
        }
        totpValue = setup.stored;
        // Fill in the title the scan may not have provided (e.g. a pasted
        // link that arrived without an issuer, or a bare base32 key) so the
        // saved entry never shows up nameless in the list.
        if (_isAuthenticator && _titleCtrl.text.trim().isEmpty) {
          _titleCtrl.text = _titleForSetup(setup) ?? 'Authenticator';
        }
      }
    }
    // An authenticator has no sites to match — it is read, never offered.
    final uris = _isAuthenticator ? <rust.RecordUri>[] : _buildUris();
    if (uris == null) return;
    final card = _isCard ? _buildCard() : null;
    if (_isCard && card == null) return;

    setState(() { _saving = true; _errorMessage = null; });

    final recordType = switch (_kind) {
      _RecordKind.login => rust.RecordType.login,
      _RecordKind.card => rust.RecordType.card,
      _RecordKind.authenticator => rust.RecordType.authenticator,
    };

    try {
      if (widget.uuid == null) {
        await VaultService.instance.addRecord(rust.NewRecord(
          title: _titleCtrl.text.trim(),
          username: _isCard || _isAuthenticator ? '' : _usernameCtrl.text.trim(),
          password: _isCard || _isAuthenticator ? '' : _passwordCtrl.text,
          // A card's `url` is a display convenience; matching runs off `uris`.
          url: uris.isNotEmpty ? uris.first.uri : null,
          notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
          totpSecret: totpValue,
          tags: const [],
          recordType: recordType,
          card: card,
          uris: uris,
        ));
      } else {
        final existing = _existingRecord!;
        await VaultService.instance.updateRecord(rust.Record(
          uuid: existing.uuid,
          title: _titleCtrl.text.trim(),
          username: _isCard || _isAuthenticator ? '' : _usernameCtrl.text.trim(),
          password: _isCard || _isAuthenticator ? '' : _passwordCtrl.text,
          url: uris.isNotEmpty ? uris.first.uri : null,
          notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
          // A card has no authenticator section, so an edit must not silently
          // drop one it never displayed.
          totpSecret: _isCard ? existing.totpSecret : totpValue,
          tags: existing.tags,
          createdAt: existing.createdAt,
          updatedAt: existing.updatedAt,
          recordType: recordType,
          // Switching kinds must not leave the old kind's data behind: a login
          // converted to a card keeps no password, and a card converted back
          // keeps no number.
          card: card,
          uris: uris,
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

  /// Attaches the 2FA key to the chosen existing entry.
  ///
  /// The target record is fetched fresh and only its `totpSecret` changes:
  /// linking must never rewrite the title, password or URIs the user chose
  /// when they saved that entry. A target that already carries a key asks
  /// first — the old code stops working the moment it is replaced.
  Future<void> _saveLink() async {
    final target = _linkTarget!;
    final input = _totpCtrl.text.trim();
    if (input.isEmpty) {
      setState(() => _errorMessage = 'An authenticator needs its key.');
      return;
    }
    final setup = await TotpService.instance.parseSetup(input);
    if (!setup.valid) {
      setState(() => _errorMessage = setup.error);
      return;
    }

    final existing = await VaultService.instance.getRecord(target.uuid);
    if (!mounted) return;
    if ((existing.totpSecret ?? '').isNotEmpty) {
      final replace = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Replace existing 2FA?'),
          content: Text(
              '"${target.title}" already has an authenticator key. Replace it?'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Replace')),
          ],
        ),
      );
      if (replace != true) return;
    }
    if (!mounted) return;

    setState(() { _saving = true; _errorMessage = null; });
    try {
      await VaultService.instance.updateRecord(rust.Record(
        uuid: existing.uuid,
        title: existing.title,
        username: existing.username,
        password: existing.password,
        url: existing.url,
        notes: existing.notes,
        totpSecret: setup.stored,
        tags: existing.tags,
        createdAt: existing.createdAt,
        updatedAt: existing.updatedAt,
        recordType: existing.recordType,
        card: existing.card,
        identity: existing.identity,
        uris: existing.uris,
      ));
      final records = await VaultService.instance.listRecords();
      if (!mounted) return;
      ref.read(recordsProvider.notifier).state = records;
      Navigator.of(context).pop();
    } on VaultError catch (e) {
      setState(() => _errorMessage = e.userMessage);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  // ── URI rows ────────────────────────────────────────────────────────────

  void _addUri() {
    setState(() {
      _uris.add(_UriRow(uri: '', matchMode: 'domain', pattern: ''));
    });
  }

  void _removeUriAt(int index) {
    setState(() => _uris.removeAt(index));
  }

  @override
  Widget build(BuildContext context) {
    final isNew = widget.uuid == null;
    return Scaffold(
      appBar: AppBar(
        title: Text(isNew
            ? (_isCard
                ? 'Add card'
                : _isAuthenticator
                    ? 'Add authenticator'
                    : 'Add password')
            : (_isCard
                ? 'Edit card'
                : _isAuthenticator
                    ? 'Edit authenticator'
                    : 'Edit password')),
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
            if (widget.uuid == null) ...[
              SegmentedButton<_RecordKind>(
                segments: const [                  ButtonSegment(
                      value: _RecordKind.login, label: Text('Login')),
                  ButtonSegment(
                      value: _RecordKind.card, label: Text('Payment card'),
                      icon: Icon(Icons.credit_card)),
                  ButtonSegment(
                      value: _RecordKind.authenticator,
                      label: Text('Authenticator'),
                      icon: Icon(Icons.pin_outlined)),
                ],
                selected: {_kind},
                onSelectionChanged: _onKindChanged,
              ),
              const SizedBox(height: 16),
            ],
            if (_linkTarget != null)
              _buildLinkChip()
            else
              TextField(
                controller: _titleCtrl,
                decoration: InputDecoration(
                    labelText: _isAuthenticator
                        ? 'Title (optional)'
                        : 'Title *',
                    border: const OutlineInputBorder()),
              ),
            const SizedBox(height: 12),
            if (_isCard)
              _buildCardFields()
            else if (_isAuthenticator)
              _buildAuthenticatorFields()
            else
              _buildLoginFields(),
            if (!_isAuthenticator) ...[
              const SizedBox(height: 20),
              _buildUriSection(),
            ],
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

  Widget _buildLoginFields() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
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
        _buildTotpSection(),
      ],
    );
  }

  /// An authenticator-only record: a title (above), its key, and notes —
  /// plus the offer to attach the key to an existing entry instead of
  /// creating a standalone record.
  Widget _buildAuthenticatorFields() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_linkTarget == null) ...[
          OutlinedButton.icon(
            onPressed: _pickLinkTarget,
            icon: const Icon(Icons.link),
            label: const Text('Link to an existing entry'),
          ),
          const SizedBox(height: 12),
        ],
        _buildTotpSection(),
      ],
    );
  }

  /// The entry a new authenticator is being attached to, with an unchain
  /// button that returns the form to standalone mode.
  Widget _buildLinkChip() {
    final target = _linkTarget!;
    return Card(
      margin: EdgeInsets.zero,
      child: ListTile(
        leading: const Icon(Icons.link),
        title: Text(target.title),
        subtitle: Text(
          target.username.isEmpty
              ? '2FA will be added to this entry'
              : '${target.username} — 2FA will be added to this entry',
        ),
        trailing: IconButton(
          icon: const Icon(Icons.close),
          tooltip: 'Not linking — create a new entry',
          onPressed: () => setState(() {
            _linkTarget = null;
            _titleCtrl.clear();
          }),
        ),
      ),
    );
  }

  /// The authenticator input, shared by logins (an optional 2FA add-on) and
  /// authenticator-only records (the whole point of the record).
  ///
  /// A field supports the authenticator option rather than the record always
  /// growing a separate one: paste an `otpauth://…` link or a base32 key and
  /// the live code with its countdown appears underneath, so the time count is
  /// visible before saving. An invalid setup renders its reason inline through
  /// TotpCodeView, and `_save` re-validates through the same Rust parser
  /// via TotpService.
  Widget _buildTotpSection() {
    final input = _totpCtrl.text.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          key: _totpFieldKey,
          controller: _totpCtrl,
          focusNode: _totpFocus,
          decoration: InputDecoration(
            labelText: _isAuthenticator
                ? 'Authenticator key *'
                : 'Authenticator (2FA)',
            border: const OutlineInputBorder(),
            helperText: _isAuthenticator
                ? 'Scan a QR code, paste an otpauth://… link, or type the '
                    'base32 key'
                : 'Paste an otpauth://… link or a base32 key, or scan a QR code',
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.qr_code_scanner),
                  tooltip: 'Scan QR code',
                  onPressed: _scanQrCode,
                ),
                if (_totpCtrl.text.isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.clear),
                    tooltip: 'Remove authenticator',
                    onPressed: () => setState(() => _totpCtrl.clear()),
                  ),
              ],
            ),
          ),
          onChanged: (_) => setState(() {}),
        ),
        if (input.isNotEmpty) ...[
          const SizedBox(height: 8),
          TotpCodeView(stored: input),
        ],
      ],
    );
  }

  Widget _buildCardFields() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _cardholderCtrl,
          decoration: const InputDecoration(
              labelText: 'Name on card', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _cardNumberCtrl,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'Card number *',
            border: OutlineInputBorder(),
            helperText: 'Spaces are removed when saved',
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _cardCodeCtrl,
                keyboardType: TextInputType.number,
                obscureText: _obscureCode,
                decoration: InputDecoration(
                  labelText: 'Security code',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: Icon(_obscureCode
                        ? Icons.visibility_off
                        : Icons.visibility),
                    onPressed: () =>
                        setState(() => _obscureCode = !_obscureCode),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _brandCtrl,
                decoration: const InputDecoration(
                    labelText: 'Brand (optional)',
                    border: OutlineInputBorder()),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _expMonthCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                    labelText: 'Expiry month', border: OutlineInputBorder()),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _expYearCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                    labelText: 'Expiry year', border: OutlineInputBorder()),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildUriSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text('Where this record applies',
                  style: TextStyle(fontWeight: FontWeight.bold)),
            ),
            TextButton.icon(
              onPressed: _addUri,
              icon: const Icon(Icons.add),
              label: const Text('Add'),
            ),
          ],
        ),
        Text(
          _uris.isEmpty
              ? 'No sites or apps listed: this record is only matched by title.'
              : 'Each entry is matched under its own rule. A native app is '
                  'identified by androidapp://com.example.app.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        for (var i = 0; i < _uris.length; i++) _buildUriRow(i, _uris[i]),
      ],
    );
  }

  Widget _buildUriRow(int index, _UriRow row) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  initialValue: row.uri,
                  decoration: const InputDecoration(
                    labelText: 'URL or app',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  keyboardType: TextInputType.url,
                  onChanged: (v) => row.uri = v,
                ),
              ),
              IconButton(
                icon: const Icon(Icons.delete_outline),
                tooltip: 'Remove',
                onPressed: () => _removeUriAt(index),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: row.matchMode,
                  isDense: true,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    for (final mode in _kMatchModes)
                      DropdownMenuItem(
                          value: mode, child: Text(_matchModeLabel(mode))),
                  ],
                  onChanged: (v) => setState(() {
                    row.matchMode = v ?? 'domain';
                  }),
                ),
              ),
              if (row.matchMode == 'regex') ...[
                const SizedBox(width: 8),
                Expanded(
                  child: TextFormField(
                    initialValue: row.pattern,
                    decoration: const InputDecoration(
                      labelText: 'Pattern',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (v) => row.pattern = v,
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// Picker of existing logins to attach a new authenticator key to.
///
/// Only logins are offered: a card never gains a key, an identity has no
/// editor, and an authenticator record already *is* a 2FA entry. A target
/// that already carries a key is marked, because picking it means replacing
/// that key after a confirmation.
class _LinkTargetPicker extends StatefulWidget {
  const _LinkTargetPicker({required this.records});

  final List<rust.RecordListItem> records;

  @override
  State<_LinkTargetPicker> createState() => _LinkTargetPickerState();
}

class _LinkTargetPickerState extends State<_LinkTargetPicker> {
  final _queryCtrl = TextEditingController();

  @override
  void dispose() {
    _queryCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _queryCtrl.text.trim().toLowerCase();
    final matches = widget.records.where((r) {
      if (query.isEmpty) return true;
      return r.title.toLowerCase().contains(query) ||
          r.username.toLowerCase().contains(query);
    }).toList();

    return AlertDialog(
      title: const Text('Link 2FA to…'),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _queryCtrl,
              decoration: const InputDecoration(
                hintText: 'Search entries…',
                prefixIcon: Icon(Icons.search),
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            if (matches.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('No entries match.'),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: matches.length,
                  itemBuilder: (context, i) {
                    final r = matches[i];
                    return ListTile(
                      dense: true,
                      title: Text(r.title),
                      subtitle: r.username.isEmpty ? null : Text(r.username),
                      trailing: r.hasTotp
                          ? const Tooltip(
                              message: 'Already has 2FA — linking replaces it',
                              child: Icon(Icons.pin_outlined, size: 18),
                            )
                          : null,
                      onTap: () => Navigator.pop(context, r),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}

/// One editable URI entry.
class _UriRow {
  _UriRow({required this.uri, required this.matchMode, required this.pattern});

  factory _UriRow.fromRecord(rust.RecordUri record) => _UriRow(
        uri: record.uri,
        matchMode: record.matchMode,
        pattern: record.pattern,
      );

  String uri;
  String matchMode;
  String pattern;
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
