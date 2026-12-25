part of '../../screens/record_edit_screen.dart';

// Record editor: TOTP setup (QR scan, generated password) and linking
// an authenticator to another record.

extension _RecordEditTotpLink on _RecordEditScreenState {
  Future<void> _useGeneratedPassword(String password) async {
    _setState(() {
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
    _setState(() {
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
    final linkable = records.where((r) => r.recordType == 'login').toList();
    final picked = await showDialog<rust.RecordListItem>(
      context: context,
      builder: (ctx) => _LinkTargetPicker(records: linkable),
    );
    if (picked != null && mounted) {
      _setState(() => _linkTarget = picked);
      // The standalone title is the target's — nothing to type here.
      if (_titleCtrl.text.trim().isEmpty) _titleCtrl.text = picked.title;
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
    // Claim before the first await, same as `_save`: the key parser and the
    // record fetch below yield, and a second tap must not start a second
    // write. Every exit releases the claim; the write path keeps it until
    // the finally.
    _setState(() {
      _saving = true;
      _errorMessage = null;
    });
    if (input.isEmpty) {
      _setState(() {
        _saving = false;
        _errorMessage = 'An authenticator needs its key.';
      });
      return;
    }
    final setup = await TotpService.instance.parseSetup(input);
    if (!mounted) return;
    if (!setup.valid) {
      _setState(() {
        _saving = false;
        _errorMessage = setup.error;
      });
      return;
    }

    final existing = await VaultService.instance.getRecord(target.uuid);
    if (!mounted) return;
    if ((existing.totpSecret ?? '').isNotEmpty) {
      // The replace prompt is modal, so the Save button cannot be tapped
      // behind it — drop the claim while it is up (a held claim keeps the
      // app-bar spinner animating) and take it back only on acceptance.
      _setState(() => _saving = false);
      final replace = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Replace existing 2FA?'),
          content: Text(
            '"${target.title}" already has an authenticator key. Replace it?',
          ),
          actionsAlignment: MainAxisAlignment.center,
          actions: [
            TextButton.icon(
              onPressed: () => Navigator.pop(ctx, false),
              icon: const Icon(Icons.close_rounded, size: 18),
              label: const Text('Cancel', maxLines: 1, softWrap: false),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.swap_horiz_rounded, size: 18),
              label: const Text('Replace', maxLines: 1, softWrap: false),
            ),
          ],
        ),
      );
      if (replace != true) return;
      if (!mounted) return;
      _setState(() => _saving = true);
    }
    if (!mounted) return;

    try {
      await VaultService.instance.updateRecord(
        rust.Record(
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
          // Linking 2FA must not disturb where the record lives or what is
          // attached to it — and it must not strip a payload either: every
          // typed payload, the passkey credential and the flags are carried
          // over verbatim, so linking a code to a login that holds a
          // passkey leaves the credential intact.
          attachments: existing.attachments,
          folderUuid: existing.folderUuid,
          recordType: existing.recordType,
          login: existing.login,
          card: existing.card,
          identity: existing.identity,
          secureNote: existing.secureNote,
          sshKey: existing.sshKey,
          wifi: existing.wifi,
          database: existing.database,
          apiCredential: existing.apiCredential,
          environment: existing.environment,
          passkey: existing.passkey,
          customFields: existing.customFields,
          securityQuestions: existing.securityQuestions,
          passwordHistory: existing.passwordHistory,
          linkedRecords: existing.linkedRecords,
          favorite: existing.favorite,
          archived: existing.archived,
          uris: existing.uris,
        ),
      );
      final records = await VaultService.instance.listRecords();
      if (!mounted) return;
      ref.read(recordsProvider.notifier).state = records;
      _markClean();
      if (widget.onSaved != null) {
        widget.onSaved!(widget.uuid);
      } else {
        Navigator.of(context).pop();
      }
    } on VaultError catch (e) {
      if (mounted) _setState(() => _errorMessage = e.userMessage);
    } catch (_) {
      if (mounted) {
        _setState(() => _errorMessage = 'Could not save this record.');
      }
    } finally {
      if (mounted) _setState(() => _saving = false);
    }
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
          onPressed: () => _setState(() {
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
            prefixIcon: const Icon(Icons.keyboard_outlined),
            helperText: _isAuthenticator
                ? (qrScanSupported
                      ? 'Scan a QR code, paste an otpauth://… link, or type the '
                            'base32 key'
                      : 'Paste an otpauth://… link, or type the base32 key')
                : (qrScanSupported
                      ? 'Paste an otpauth://… link or a base32 key, or scan a '
                            'QR code'
                      : 'Paste an otpauth://… link or a base32 key'),
            suffixIcon: _isAuthenticator
                ? (_totpCtrl.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear),
                          tooltip: 'Remove authenticator',
                          onPressed: () => _setState(() => _totpCtrl.clear()),
                        )
                      : null)
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // macOS keeps the field manual — no camera scanning.
                      if (qrScanSupported)
                        IconButton(
                          icon: const Icon(Icons.qr_code_scanner),
                          tooltip: 'Scan QR code',
                          onPressed: _scanQrCode,
                        ),
                      if (_totpCtrl.text.isNotEmpty)
                        IconButton(
                          icon: const Icon(Icons.clear),
                          tooltip: 'Remove authenticator',
                          onPressed: () => _setState(() => _totpCtrl.clear()),
                        ),
                    ],
                  ),
          ),
          onChanged: (_) => _setState(() {}),
        ),
        if (input.isNotEmpty) ...[
          const SizedBox(height: 8),
          TotpCodeView(stored: input),
        ],
      ],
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
  const _LinkTargetPicker({
    required this.records,
    this.title = 'Link 2FA to…',
    this.hintText = 'Search entries…',
  });

  final List<rust.RecordListItem> records;
  final String title;
  final String hintText;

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
      title: Text(widget.title),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _queryCtrl,
              decoration: InputDecoration(
                hintText: widget.hintText,
                prefixIcon: const Icon(Icons.search),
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
      actionsAlignment: MainAxisAlignment.center,
      actions: [
        TextButton.icon(
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.close_rounded, size: 18),
          label: const Text('Cancel', maxLines: 1, softWrap: false),
        ),
      ],
    );
  }
}
