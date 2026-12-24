import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/errors/vault_errors.dart';
import '../../../app/tokens.dart';
import '../../../core/rust/api/core.dart' as rust;
import '../../../services/vault_service.dart';
import '../../../services/clipboard_service.dart';
import '../../../services/platform_service.dart';
import '../../../services/usage_service.dart';
import '../../../widgets/macos_ui_ref_kit.dart';
import '../../../widgets/totp_code_view.dart';
import '../../../widgets/totp_list_code.dart';
import '../../../widgets/vault_favicon.dart';
import '../providers/vault_provider.dart';
import '../../../core/utils/platform_ui.dart';
import '../../../widgets/app_toast.dart';

/// Frosted glass card wrapper preserving [Card] as the outer widget for test
/// finders and semantics, with high-contrast blurred background and crisp border.
Widget _frostedCard({
  required BuildContext context,
  required Widget child,
  EdgeInsetsGeometry margin = const EdgeInsets.symmetric(vertical: 6),
  BorderRadiusGeometry? borderRadius,
}) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final radius =
      (borderRadius as BorderRadius?) ?? BorderRadius.circular(AppRadius.md);
  return Card(
    margin: margin,
    elevation: 0,
    color: Colors.transparent,
    shape: RoundedRectangleBorder(borderRadius: radius),
    clipBehavior: Clip.antiAlias,
    child: Container(
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: 0.88)
            : Colors.white.withValues(alpha: 0.94),
        borderRadius: radius,
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.16)
              : Colors.black.withValues(alpha: 0.09),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.30 : 0.06),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(color: Colors.transparent, child: child),
    ),
  );
}

/// The attachments card on the detail screen: one row per file, tap to open
/// (images preview, everything else exports to Downloads).
class _AttachmentsCard extends StatelessWidget {
  final List<rust.AttachmentInfo> attachments;
  final Future<void> Function(rust.AttachmentInfo) onOpen;

  const _AttachmentsCard({required this.attachments, required this.onOpen});

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  IconData _iconForMime(String mime) {
    if (mime.startsWith('image/')) return Icons.image_outlined;
    if (mime == 'application/pdf') return Icons.picture_as_pdf_outlined;
    if (mime.startsWith('text/')) return Icons.description_outlined;
    return Icons.insert_drive_file_outlined;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return _frostedCard(
      context: context,
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.attach_file,
                  size: 18,
                  color: theme.colorScheme.outline,
                ),
                const SizedBox(width: 8),
                Text(
                  'Attachments (${attachments.length})',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            for (final info in attachments)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: Icon(_iconForMime(info.mime)),
                title: Text(
                  info.filename,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(_formatBytes(info.size.toInt())),
                trailing: const Icon(Icons.open_in_new, size: 18),
                onTap: () => onOpen(info),
              ),
          ],
        ),
      ),
    );
  }
}

class RecordDetailScreen extends ConsumerStatefulWidget {
  final String uuid;
  final bool embedded;
  final VoidCallback? onClose;
  final VoidCallback? onEdit;

  const RecordDetailScreen({
    super.key,
    required this.uuid,
    this.embedded = false,
    this.onClose,
    this.onEdit,
  });

  @override
  ConsumerState<RecordDetailScreen> createState() => _RecordDetailScreenState();
}

class _RecordDetailScreenState extends ConsumerState<RecordDetailScreen> {
  rust.Record? _record;
  bool _loading = true;
  bool _passwordVisible = false;
  String? _copyConfirmation;

  rust.Record? _linkedCardRecord;

  /// The record's attachments (metadata only) and the folder tree, so the
  /// detail view can show where a record is filed and what is attached to it.
  List<rust.AttachmentInfo> _attachments = [];
  List<rust.Folder> _folders = [];

  /// In-flight star write, so a double-tap cannot race the vault.
  bool _favoriteSaving = false;

  bool get _isFavorite => _record?.tags.contains(favoriteTag) ?? false;

  /// Why the load failed, when it did — "Record not found" for a locked
  /// vault sends the user hunting for a record that is right there.
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _loadRecord();
  }

  @override
  void didUpdateWidget(RecordDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uuid != widget.uuid) {
      setState(() {
        _passwordVisible = false;
        _loadError = null;
      });
      _loadRecord();
    }
  }

  Future<void> _loadRecord() async {
    final targetUuid = widget.uuid;
    final started = Stopwatch()..start();
    try {
      final rec = await VaultService.instance.getRecord(targetUuid);
      rust.Record? linkedCard;
      if (rec.identity?.linkedCardUuid != null &&
          rec.identity!.linkedCardUuid!.isNotEmpty) {
        try {
          linkedCard = await VaultService.instance.getRecord(
            rec.identity!.linkedCardUuid!,
          );
        } catch (_) {}
      }
      if (mounted && widget.uuid == targetUuid) {
        debugPrint(
          '[RecordDetail] $targetUuid visible in '
          '${started.elapsedMilliseconds}ms',
        );
        setState(() {
          _record = rec;
          _linkedCardRecord = linkedCard;
          _attachments = rec.attachments;
          _loading = false;
          _loadError = null;
        });
      }
      unawaited(_loadFolders());
    } catch (e) {
      if (mounted && widget.uuid == targetUuid) {
        setState(() {
          _loading = false;
          _loadError = e is VaultError
              ? e.userMessage
              : 'Could not load this record.';
        });
      }
    }
  }

  Future<void> _loadFolders() async {
    try {
      final folders = await VaultService.instance.listFolders();
      if (!mounted) return;
      setState(() => _folders = folders);
    } catch (_) {}
  }

  /// `Work / AWS` for the record's folder, or null when the folder tree has
  /// not loaded (or the folder vanished).
  String? _folderLabel() {
    final uuid = _record?.folderUuid;
    if (uuid == null) return null;
    final parts = <String>[];
    String? cursor = uuid;
    var hops = 0;
    while (cursor != null && hops++ < 32) {
      rust.Folder? found;
      for (final folder in _folders) {
        if (folder.uuid == cursor) {
          found = folder;
          break;
        }
      }
      if (found == null) break;
      parts.insert(0, found.name);
      cursor = found.parentUuid;
    }
    return parts.isEmpty ? null : parts.join(' / ');
  }

  /// Every record lives in a folder: tapping the folder label offers the
  /// others, and the choice is written straight back through
  /// `updateRecord`.
  Future<void> _showMoveSheet() async {
    final rec = _record;
    if (rec == null) return;
    // Re-read before asking: the list loaded at screen init may offer a
    // folder deleted in the meantime, which the write would reject.
    await _loadFolders();
    if (!mounted || _folders.isEmpty) return;
    final moved = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Move to folder'),
        content: SizedBox(
          width: double.maxFinite,
          child: RadioGroup<String>(
            groupValue: rec.folderUuid,
            onChanged: (v) {
              if (v != null) Navigator.pop(ctx, v);
            },
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final f in _folders)
                  RadioListTile<String>(value: f.uuid, title: Text(f.name)),
              ],
            ),
          ),
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.pop(ctx),
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('Cancel', maxLines: 1, softWrap: false),
          ),
        ],
      ),
    );
    if (moved == null || moved == rec.folderUuid) return;
    try {
      await VaultService.instance.updateRecord(withFolder(rec, moved));
      // The home list scopes by folder, so it has to see the move before the
      // user navigates back.
      final records = await VaultService.instance.listRecords();
      if (!mounted) return;
      ref.read(recordsProvider.notifier).state = records;
      await _loadRecord();
      if (!mounted) return;
      AppToast.snack(
        context,
        SnackBar(content: Text('Moved to ${_folderLabel() ?? "folder"}')),
      );
    } catch (e) {
      if (!mounted) return;
      AppToast.snack(
        context,
        SnackBar(
          content: Text(
            e is VaultError ? e.userMessage : 'Could not move this record.',
          ),
        ),
      );
    }
  }

  /// The credential facts every record that holds a passkey shows, plus the
  /// action that fits its shape: a login may shed its credential (the login
  /// itself stays), while a standalone passkey *is* its credential — there
  /// removing it would leave an empty shell, so the entry explains that
  /// deleting the record is the way to remove it.
  List<Widget> _passkeyTiles(rust.Record rec) {
    final pk = rec.passkey;
    if (pk == null) return const [];
    final rpLabel = (pk.rpName ?? '').isNotEmpty
        ? '${pk.rpName} (${pk.rpId})'
        : pk.rpId;
    final user = (pk.userName ?? '').isNotEmpty
        ? pk.userName!
        : (pk.userDisplayName ?? '');
    final standalone = rec.recordType == rust.RecordType.passkey;
    return [
      _FieldTile(
        label: 'Passkey for',
        value: rpLabel,
        onCopy: () => _copyToClipboard('Relying party', rpLabel),
      ),
      if (user.isNotEmpty)
        _FieldTile(
          label: 'Passkey user',
          value: user,
          onCopy: () => _copyToClipboard('Passkey user', user),
        ),
      _FieldTile(
        label: 'Credential ID',
        value: pk.credentialId,
        onCopy: () => _copyToClipboard('Credential ID', pk.credentialId),
      ),
      _frostedCard(
        context: context,
        margin: const EdgeInsets.symmetric(vertical: 6),
        child: standalone
            ? ListTile(
                leading: Icon(
                  Icons.key,
                  color: Theme.of(context).colorScheme.primary,
                ),
                title: const Text('This entry is a passkey'),
                subtitle: const Text(
                  'Deleting the entry removes the credential.',
                ),
              )
            : ListTile(
                leading: Icon(
                  Icons.remove_circle_outline,
                  color: Theme.of(context).colorScheme.error,
                ),
                title: const Text('Remove passkey'),
                subtitle: Text('Sign-in on ${pk.rpId} will stop working here.'),
                onTap: () => _removePasskey(rec),
              ),
      ),
    ];
  }

  // ── Read views for the non-login record kinds ─────────────────────────────
  //
  // These kinds used to fall through to the login layout, so a Wi-Fi PSK or an
  // SSH private key was editable but never *readable*: the screen showed an
  // empty Username and Password pair instead. Each builder below shows what the
  // record actually holds, masked where the value is a secret.

  /// Read view for a secure note.
  List<Widget> _secureNoteTiles(rust.Record rec) {
    final note = rec.secureNote;
    final body = note?.body ?? '';
    if (body.trim().isEmpty) return const [];
    return [
      _frostedCard(
        context: context,
        margin: const EdgeInsets.symmetric(vertical: 6),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Note', style: AppText.caption(context)),
              const SizedBox(height: 6),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: Text(body)),
                  IconButton(
                    icon: const Icon(Icons.copy_outlined),
                    tooltip: 'Copy note',
                    onPressed: () => _copyToClipboard('Note', body),
                  ),
                ],
              ),
              if ((note?.format ?? '') == 'markdown')
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    'Markdown source',
                    style: AppText.caption(context),
                  ),
                ),
            ],
          ),
        ),
      ),
    ];
  }

  /// Read view for a Wi-Fi credential.
  ///
  /// The three certificate slots are shown as a single "attached" line rather
  /// than by their stored id: nothing in the app resolves that id (the editor
  /// does not offer the fields either), so printing it would be noise.
  List<Widget> _wifiTiles(rust.Record rec) {
    final wifi = rec.wifi;
    if (wifi == null) return const [];
    final tiles = <Widget>[];
    void plain(String label, String? value) {
      final v = value?.trim() ?? '';
      if (v.isEmpty) return;
      tiles.add(
        _FieldTile(
          label: label,
          value: v,
          onCopy: () => _copyToClipboard(label, v),
        ),
      );
    }

    void secret(String label, String? value) {
      final v = value ?? '';
      if (v.isEmpty) return;
      tiles.add(
        _SecretTile(
          label: label,
          value: v,
          onCopy: () => _copyToClipboard(label, v),
        ),
      );
    }

    plain('Network name (SSID)', wifi.ssid);
    plain('Security', wifi.security);
    secret('Wi-Fi password', wifi.password);
    plain('Hidden network', wifi.hidden ? 'Yes' : 'No');
    plain('EAP method', wifi.eapMethod);
    plain('Phase-2 method', wifi.phase2Method);
    plain('Identity', wifi.identity);
    plain('Anonymous identity', wifi.anonymousIdentity);
    final hasCertificates = [
      wifi.caCertificateAttachmentUuid,
      wifi.clientCertificateAttachmentUuid,
      wifi.privateKeyAttachmentUuid,
    ].any((id) => (id ?? '').trim().isNotEmpty);
    if (hasCertificates) plain('Certificates', 'Attached');
    return tiles;
  }

  /// Read view for an SSH key.
  List<Widget> _sshKeyTiles(rust.Record rec) {
    final key = rec.sshKey;
    if (key == null) return const [];
    final tiles = <Widget>[];
    void plain(String label, String? value) {
      final v = value?.trim() ?? '';
      if (v.isEmpty) return;
      tiles.add(
        _FieldTile(
          label: label,
          value: v,
          onCopy: () => _copyToClipboard(label, v),
        ),
      );
    }

    void secret(String label, String? value) {
      final v = value ?? '';
      if (v.isEmpty) return;
      tiles.add(
        _SecretTile(
          label: label,
          value: v,
          multiline: true,
          onCopy: () => _copyToClipboard(label, v),
        ),
      );
    }

    secret('Private key', key.privateKey);
    plain('Key type', key.keyType);
    plain('Fingerprint', key.fingerprint);
    plain('Public key', key.publicKey);
    plain('Comment', key.comment);
    secret('Key passphrase', key.passphrase);
    return tiles;
  }

  /// Read view for a database credential.
  List<Widget> _databaseTiles(rust.Record rec) {
    final db = rec.database;
    if (db == null) return const [];
    final tiles = <Widget>[];
    void plain(String label, String? value) {
      final v = value?.trim() ?? '';
      if (v.isEmpty) return;
      tiles.add(
        _FieldTile(
          label: label,
          value: v,
          onCopy: () => _copyToClipboard(label, v),
        ),
      );
    }

    void secret(String label, String? value, {bool multiline = false}) {
      final v = value ?? '';
      if (v.isEmpty) return;
      tiles.add(
        _SecretTile(
          label: label,
          value: v,
          multiline: multiline,
          onCopy: () => _copyToClipboard(label, v),
        ),
      );
    }

    plain('Engine', db.engine);
    plain('Host', db.host);
    if (db.port != null && db.port! > 0) plain('Port', '${db.port}');
    plain('Database', db.database);
    plain('Username', db.username);
    secret('Password', db.password);
    plain('Socket path', db.socketPath);
    plain('SSL mode', db.sslMode);
    // A connection string usually embeds the password, so it is masked even
    // though the field itself is not labelled a secret.
    secret('Connection string', db.connectionString, multiline: true);
    for (final option in db.options) {
      final label = (option.section ?? '').trim().isEmpty
          ? (option.name.trim().isEmpty ? 'Option' : option.name)
          : '${option.section} · ${option.name}';
      if (option.fieldType == 'secret') {
        secret(label, option.value);
      } else {
        plain(label, option.value);
      }
    }
    return tiles;
  }

  /// Read view for an API credential.
  List<Widget> _apiCredentialTiles(rust.Record rec) {
    final api = rec.apiCredential;
    if (api == null) return const [];
    final tiles = <Widget>[];
    void plain(String label, String? value) {
      final v = value?.trim() ?? '';
      if (v.isEmpty) return;
      tiles.add(
        _FieldTile(
          label: label,
          value: v,
          onCopy: () => _copyToClipboard(label, v),
        ),
      );
    }

    void secret(String label, String? value) {
      final v = value ?? '';
      if (v.isEmpty) return;
      tiles.add(
        _SecretTile(
          label: label,
          value: v,
          onCopy: () => _copyToClipboard(label, v),
        ),
      );
    }

    plain('Auth type', api.authType);
    plain('Base URL', api.baseUrl);
    plain('Header name', api.headerName);
    plain('Scheme', api.scheme);
    plain('Key name', api.keyName);
    secret('Key value', api.keyValue);
    plain('Username', api.username);
    secret('Password', api.password);
    secret('Token', api.token);
    plain('Client ID', api.clientId);
    secret('Client secret', api.clientSecret);
    secret('Refresh token', api.refreshToken);
    if (api.scopes.isNotEmpty) plain('Scopes', api.scopes.join(', '));
    plain('Audience', api.audience);
    plain('Token URL', api.tokenUrl);
    final expires = api.expiresAt;
    if (expires != null && expires > 0) {
      plain('Expires', _formatDay(expires.toInt()));
    }
    return tiles;
  }

  /// Fields that ride on **every** record type rather than on the payload:
  /// custom fields, security questions and password history.
  ///
  /// They were stored, imported and carried through the editor without ever
  /// being shown anywhere, which made a secret custom field invisible and a
  /// password history unreadable.
  List<Widget> _extraFieldTiles(rust.Record rec) {
    final tiles = <Widget>[];
    for (final field in rec.customFields) {
      final name = field.name.trim().isEmpty ? 'Field' : field.name;
      final label = (field.section ?? '').trim().isEmpty
          ? name
          : '${field.section} · $name';
      if (field.value.isEmpty) continue;
      if (field.fieldType == 'secret') {
        tiles.add(
          _SecretTile(
            label: label,
            value: field.value,
            onCopy: () => _copyToClipboard(label, field.value),
          ),
        );
      } else {
        tiles.add(
          _FieldTile(
            label: label,
            value: field.value,
            onCopy: () => _copyToClipboard(label, field.value),
          ),
        );
      }
    }
    for (final question in rec.securityQuestions) {
      if (question.question.trim().isEmpty && question.answer.isEmpty) continue;
      // An answer is a credential in everything but name: it resets the
      // password it belongs to.
      tiles.add(
        _SecretTile(
          label: question.question.trim().isEmpty
              ? 'Security answer'
              : question.question,
          value: question.answer,
          onCopy: () => _copyToClipboard('Security answer', question.answer),
        ),
      );
    }
    for (final old in rec.passwordHistory) {
      if (old.password.isEmpty) continue;
      final label = 'Previous password · ${_formatDay(old.changedAt.toInt())}';
      tiles.add(
        _SecretTile(
          label: label,
          value: old.password,
          onCopy: () => _copyToClipboard('Previous password', old.password),
        ),
      );
    }
    return tiles;
  }

  /// `Jan 4, 2030` for a unix timestamp, matching the import dialog's wording.
  ///
  /// Hand-rolled for the same reason it is there: the app does not depend on
  /// `intl`.
  static String _formatDay(int unixSeconds) {
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final d = DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000).toLocal();
    return '${months[d.month - 1]} ${d.day}, ${d.year}';
  }

  /// Detaches the passkey from a login after an explicit confirmation. The
  /// write carries every other field over verbatim — only the credential
  /// goes.
  Future<void> _removePasskey(rust.Record rec) async {
    final pk = rec.passkey;
    if (pk == null || rec.recordType == rust.RecordType.passkey) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove passkey?'),
        content: Text(
          '"${rec.title}" keeps its username, password and links, but the '
          'saved passkey for ${pk.rpId} will be deleted. You would need to '
          'create a new passkey on the site to sign in this way again.',
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.pop(ctx, false),
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('Cancel', maxLines: 1, softWrap: false),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.delete_outline_rounded, size: 18),
            label: const Text('Remove', maxLines: 1, softWrap: false),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    try {
      await VaultService.instance.updateRecord(withoutPasskey(rec));
      // The list's username projection comes from the record, so refresh it
      // before the user navigates back.
      final records = await VaultService.instance.listRecords();
      if (!mounted) return;
      ref.read(recordsProvider.notifier).state = records;
      await _loadRecord();
      if (!mounted) return;
      AppToast.snack(context, const SnackBar(content: Text('Passkey removed')));
    } catch (e) {
      if (!mounted) return;
      AppToast.snack(
        context,
        SnackBar(
          content: Text(
            e is VaultError ? e.userMessage : 'Could not remove the passkey.',
          ),
        ),
      );
    }
  }

  /// A warning banner when a card or document expiry is within 30 days (or
  /// already past). Computed locally from the record's own fields.
  Widget? _expiryBadge() {
    final rec = _record;
    if (rec == null) return null;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    final expiries = <(String, DateTime)>[];
    final card = rec.card;
    if (card?.expMonth != null && card?.expYear != null) {
      final month = card!.expMonth!.toInt();
      final year = card.expYear!.toInt();
      if (month >= 1 && month <= 12) {
        // Valid through the last day of the expiry month.
        expiries.add(('Card', DateTime(year, month + 1, 0)));
      }
    }
    final passport = rec.identity?.passportExpiryDate ?? '';
    final licence = rec.identity?.licenseExpiryDate ?? '';
    for (final (label, raw) in [('Passport', passport), ('Licence', licence)]) {
      final parsed = DateTime.tryParse(raw);
      if (parsed != null) expiries.add((label, parsed));
    }

    for (final (label, date) in expiries) {
      final days = date.difference(today).inDays;
      if (days > 30) continue;
      final expired = days < 0;
      final scheme = Theme.of(context).colorScheme;
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: scheme.errorContainer,
          borderRadius: AppRadius.radiusMd,
        ),
        child: Row(
          children: [
            Icon(
              expired ? Icons.error_outline : Icons.event_busy_outlined,
              color: scheme.onErrorContainer,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                expired
                    ? '$label expired on ${_isoDate(date)}.'
                    : '$label expires in $days day${days == 1 ? '' : 's'} '
                          '(${_isoDate(date)}).',
                style: TextStyle(
                  color: scheme.onErrorContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      );
    }
    return null;
  }

  static String _isoDate(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }

  /// Opens an attachment: images preview, other files save to Downloads.
  Future<void> _openAttachment(rust.AttachmentInfo info) async {
    try {
      final bytes = await VaultService.instance.readAttachment(
        uuid: widget.uuid,
        aid: info.aid,
      );
      if (!mounted) return;
      if (info.mime.startsWith('image/')) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => Dialog(
            backgroundColor: Colors.transparent,
            elevation: 0,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              child: Stack(
                children: [
                  Container(
                    color: Colors.black.withValues(alpha: 0.85),
                    child: InteractiveViewer(
                      child: Image.memory(bytes, fit: BoxFit.contain),
                    ),
                  ),
                  Positioned(
                    top: 12,
                    right: 12,
                    child: IconButton.filled(
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.black.withValues(alpha: 0.55),
                        foregroundColor: Colors.white,
                      ),
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        return;
      }
      final saved = await PlatformService.exportAttachment(
        bytes: bytes,
        filename: info.filename,
        mime: info.mime,
      );
      if (!mounted) return;
      AppToast.snack(
        context,
        SnackBar(
          content: Text(
            saved == null
                ? 'Could not save "${info.filename}".'
                : 'Saved "${info.filename}" to Downloads.',
          ),
        ),
      );
    } on VaultError catch (e) {
      if (mounted) {
        AppToast.snack(context, SnackBar(content: Text(e.userMessage)));
      }
    }
  }

  void _copyToClipboard(String label, String value) {
    final timeout = ClipboardService.instance.copyWithAutoClear(value);
    // Copying from an item is using it (this device only; see UsageService).
    unawaited(UsageService.instance.recordUse(widget.uuid));
    setState(
      () =>
          _copyConfirmation = '$label copied. Clears in ${timeout.inSeconds}s.',
    );
    Future.delayed(const Duration(seconds: 4), () {
      if (mounted) setState(() => _copyConfirmation = null);
    });
  }

  /// Stars or unstars the record: adds/removes the reserved `fav` tag.
  ///
  /// The write goes through [VaultService.updateRecordTags], which sends only
  /// the uuid and the new tags — Rust reloads the stored record and replaces
  /// the tags in place. It deliberately does *not* rebuild the record and hand
  /// it to `updateRecord`: that write stores exactly what it is given, so a
  /// rebuild that forgot a field destroyed that field, which is how starring
  /// once deleted passkeys, custom fields and password history.
  ///
  /// Optimistic — the star flips immediately and reverts only if the write
  /// fails — because a failed star is recoverable (tap again), while a
  /// blocked UI on every keystroke of network-free local I/O would feel
  /// worse. The screen's record is then re-read from the vault so what is on
  /// screen can never be a stale rebuild, and the list provider is refreshed
  /// so the vault list re-orders around the new star.
  Future<void> _toggleFavorite() async {
    final rec = _record;
    if (rec == null || _favoriteSaving) return;
    final nowFavorite = !rec.tags.contains(favoriteTag);
    final newTags = [
      ...rec.tags.where((t) => t != favoriteTag),
      if (nowFavorite) favoriteTag,
    ];
    setState(() {
      _record = withTags(rec, newTags);
      _favoriteSaving = true;
    });
    try {
      await VaultService.instance.updateRecordTags(rec.uuid, newTags);
      // Re-read rather than trusting the optimistic copy: the vault's version
      // is the only one that matters, and this costs one envelope decrypt.
      final stored = await VaultService.instance.getRecord(rec.uuid);
      final records = await VaultService.instance.listRecords();
      if (mounted) {
        setState(() => _record = stored);
        ref.read(recordsProvider.notifier).state = records;
      }
    } catch (e) {
      // Roll the star back — silently keeping a star the vault never
      // recorded would lie about persistence.
      if (mounted) {
        setState(() => _record = rec);
        AppToast.snack(
          context,
          SnackBar(
            content: Text(
              e is VaultError ? e.userMessage : 'Could not update this record.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _favoriteSaving = false);
    }
  }

  /// Deletion is a soft delete: the record moves to Recently deleted and is
  /// purged 30 days later, so an accidental tap is recoverable.
  Future<void> _deleteRecord() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Move to trash?'),
        content: Text(
          '"${_record?.title}" will be moved to Recently deleted. It stays '
          'there for 30 days, then is removed for good.',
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
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            icon: const Icon(Icons.delete_outline_rounded, size: 18),
            label: const Text('Trash', maxLines: 1, softWrap: false),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      try {
        await VaultService.instance.trashRecord(widget.uuid);
        final records = await VaultService.instance.listRecords();
        if (mounted) {
          ref.read(recordsProvider.notifier).state = records;
          if (widget.embedded) {
            widget.onClose?.call();
          } else {
            context.pop();
          }
        }
      } catch (e) {
        // A locked vault or a storage failure must surface, not vanish into
        // an unhandled async exception with the dialog already dismissed.
        if (mounted) {
          AppToast.snack(
            context,
            SnackBar(
              content: Text(
                e is VaultError
                    ? e.userMessage
                    : 'Could not delete this record.',
              ),
            ),
          );
        }
      }
    }
  }

  Widget _buildFloatingGlassIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final btn = Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.94 : 0.82)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.90),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.16)
              : Colors.black.withValues(alpha: 0.10),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.08),
            blurRadius: 14,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: IconButton(
          icon: Icon(icon, size: 20),
          color: isDark ? Colors.white : AppColors.mainBlack,
          tooltip: tooltip,
          padding: EdgeInsets.zero,
          onPressed: onTap,
        ),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: skipBlur
          ? btn
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: btn,
            ),
    );
  }

  Widget _buildFloatingGlassActions({required List<Widget> children}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final bar = Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.94 : 0.82)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.90),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.16)
              : Colors.black.withValues(alpha: 0.10),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.08),
            blurRadius: skipBlur ? 4 : 14,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: Row(mainAxisSize: MainAxisSize.min, children: children),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: skipBlur
          ? bar
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: bar,
            ),
    );
  }

  Widget _buildDetailSkeleton(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bone = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.black.withValues(alpha: 0.06);

    Widget boneBox({
      double? width,
      required double height,
      double radius = 10,
    }) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: bone,
        borderRadius: BorderRadius.circular(radius),
      ),
    );

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 580),
        child: ListView(
          padding: EdgeInsets.fromLTRB(
            16,
            MediaQuery.paddingOf(context).top + 72,
            16,
            32,
          ),
          children: [
            Center(
              child: Column(
                children: [
                  boneBox(width: 56, height: 56, radius: 16),
                  const SizedBox(height: 14),
                  boneBox(width: 180, height: 22, radius: 8),
                  const SizedBox(height: 8),
                  boneBox(width: 120, height: 14, radius: 6),
                ],
              ),
            ),
            const SizedBox(height: 24),
            for (var i = 0; i < 3; i++)
              _frostedCard(
                context: context,
                margin: const EdgeInsets.symmetric(vertical: 6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      boneBox(width: 72, height: 11, radius: 5),
                      const SizedBox(height: 8),
                      boneBox(width: i == 1 ? 140 : 210, height: 16, radius: 6),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildLeadingActionButton(BuildContext context) {
    if (widget.embedded) {
      if (widget.onClose == null) return const SizedBox.shrink();
      return _buildFloatingGlassIconButton(
        icon: Icons.close_rounded,
        tooltip: 'Close',
        onTap: widget.onClose!,
      );
    }
    return _buildFloatingGlassIconButton(
      icon: Icons.arrow_back,
      tooltip: 'Back',
      onTap: () => Navigator.maybePop(context),
    );
  }

  int _passwordStrengthSegments(String password) {
    if (password.isEmpty) return 0;
    var score = 0;
    if (password.length >= 8) score++;
    if (password.length >= 14) score++;
    final hasLower = password.contains(RegExp(r'[a-z]'));
    final hasUpper = password.contains(RegExp(r'[A-Z]'));
    final hasDigit = password.contains(RegExp(r'[0-9]'));
    final hasSymbol = password.contains(RegExp(r'[^a-zA-Z0-9]'));
    final classes =
        (hasLower ? 1 : 0) +
        (hasUpper ? 1 : 0) +
        (hasDigit ? 1 : 0) +
        (hasSymbol ? 1 : 0);
    if (classes >= 2) score++;
    if (classes >= 3 && password.length >= 12) score++;
    return score.clamp(1, 4);
  }

  String _formatModifiedDate(int epochSecondsOrMillis) {
    if (epochSecondsOrMillis <= 0) return '';
    final millis = epochSecondsOrMillis > 1000000000000
        ? epochSecondsOrMillis
        : epochSecondsOrMillis * 1000;
    final dt = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return 'Modified ${months[dt.month - 1]} ${dt.day}, ${dt.year}';
  }

  Widget _macosCircleButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    required bool isDark,
    Color? iconColor,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          customBorder: const RoundedRectangleBorder(
            borderRadius: AppRadius.radiusSm,
          ),
          child: Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              borderRadius: AppRadius.radiusSm,
              color: MacosUiTokens.pillFill(isDark),
              border: Border.all(color: MacosUiTokens.paneBorder(isDark)),
            ),
            child: Icon(icon, size: 16, color: iconColor ?? scheme.onSurface),
          ),
        ),
      ),
    );
  }

  Widget _macosFieldRow({
    required String label,
    required Widget value,
    required bool isDark,
    List<Widget> actions = const [],
    bool showDivider = true,
    double labelWidth = 110,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        border: showDivider
            ? Border(bottom: BorderSide(color: MacosUiTokens.hairline(isDark)))
            : null,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: labelWidth,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(child: value),
          if (actions.isNotEmpty) ...[
            const SizedBox(width: 8),
            for (var i = 0; i < actions.length; i++) ...[
              if (i > 0) const SizedBox(width: 6),
              actions[i],
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildMacosUiRefDetail(
    BuildContext context,
    int cardCount,
    int profileCount,
  ) {
    final rec = _record;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final accent = MacosUiTokens.accent(isDark);

    if (_loading && rec == null) {
      return Material(
        color: Colors.transparent,
        child: _buildDetailSkeleton(context),
      );
    }
    if (rec == null) {
      return Material(
        color: Colors.transparent,
        child: Center(child: Text(_loadError ?? 'Record not found.')),
      );
    }

    final folderLabel = _folderLabel();
    final modifiedLabel = _formatModifiedDate(rec.updatedAt.toInt());
    final userTags = rec.tags.where((t) => t != favoriteTag).toList();

    return Material(
      color: Colors.transparent,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isTight = constraints.maxWidth < 460;
          final hPad = isTight ? 18.0 : 36.0;
          return ListView(
            key: ValueKey(rec.uuid),
            padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 28),
            children: [
              // Header: circular icon + title + folder pill tag + Edit pill button
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  ClipOval(
                    child: VaultFavicon(
                      url: rec.url,
                      title: rec.title,
                      size: isTight ? 46 : 60,
                      borderRadius: isTight ? 23 : 30,
                    ),
                  ),
                  SizedBox(width: isTight ? 12 : 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          formatRecordTitle(rec.title),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontSize: isTight ? 19 : 24,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                          ),
                        ),
                        if (folderLabel != null || _folders.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          InkWell(
                            onTap: _folders.isNotEmpty ? _showMoveSheet : null,
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: MacosUiTokens.selectedPillFill(isDark),
                                borderRadius: BorderRadius.circular(
                                  AppRadius.sm,
                                ),
                              ),
                              child: Text(
                                folderLabel ?? 'No folder',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: accent,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  _macosCircleButton(
                    icon: _isFavorite
                        ? CupertinoIcons.star_fill
                        : CupertinoIcons.star,
                    tooltip: _isFavorite
                        ? 'Remove from favorites'
                        : 'Add to favorites',
                    iconColor: _isFavorite ? AppColors.favorite : null,
                    isDark: isDark,
                    onTap: _toggleFavorite,
                  ),
                  const SizedBox(width: 6),
                  _macosCircleButton(
                    icon: CupertinoIcons.trash,
                    tooltip: 'Delete',
                    isDark: isDark,
                    onTap: _deleteRecord,
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () {
                      if (widget.onEdit != null) {
                        widget.onEdit!();
                      } else {
                        context
                            .push('/vault/record/${widget.uuid}/edit')
                            .then((_) => _loadRecord());
                      }
                    },
                    style: FilledButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: AppPalette.on(accent),
                      shape: const RoundedRectangleBorder(
                        borderRadius: AppRadius.radiusSm,
                      ),
                      padding: EdgeInsets.symmetric(
                        horizontal: isTight ? 14 : 20,
                        vertical: 10,
                      ),
                      minimumSize: const Size(0, 36),
                    ),
                    child: const Text(
                      'Edit',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),

              if (_copyConfirmation != null) ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: MacosUiTokens.selectedPillFill(isDark),
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                  child: Text(
                    _copyConfirmation!,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: accent,
                    ),
                  ),
                ),
              ],

              if (_expiryBadge() != null) ...[
                const SizedBox(height: 14),
                _expiryBadge()!,
              ],

              const SizedBox(height: 18),

              // Record type specific fields
              if (rec.recordType == rust.RecordType.login) ...[
                if (rec.username.isNotEmpty)
                  _macosFieldRow(
                    label: 'Username',
                    isDark: isDark,
                    value: SelectableText(
                      rec.username,
                      style: TextStyle(fontSize: 14, color: scheme.onSurface),
                    ),
                    actions: [
                      _macosCircleButton(
                        icon: CupertinoIcons.doc_on_doc,
                        tooltip: 'Copy username',
                        isDark: isDark,
                        onTap: () => _copyToClipboard('Username', rec.username),
                      ),
                    ],
                  ),
                _macosFieldRow(
                  label: 'Password',
                  isDark: isDark,
                  value: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SelectableText(
                        _passwordVisible
                            ? rec.password
                            : (rec.password.isEmpty ? '—' : '••••••••••••••'),
                        style: TextStyle(
                          fontSize: 14,
                          fontFamily: _passwordVisible ? 'monospace' : null,
                          color: scheme.onSurface,
                        ),
                      ),
                      if (rec.password.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        SizedBox(
                          width: 150,
                          child: MacosStrengthSegments(
                            score: _passwordStrengthSegments(rec.password),
                            compact: true,
                          ),
                        ),
                      ],
                    ],
                  ),
                  actions: [
                    if ((rec.totpSecret ?? '').isNotEmpty)
                      TotpListCode(
                        uuid: rec.uuid,
                        onCopied: (code) =>
                            _copyToClipboard('Authenticator code', code),
                      ),
                    _macosCircleButton(
                      icon: _passwordVisible
                          ? CupertinoIcons.eye_slash
                          : CupertinoIcons.eye,
                      tooltip: _passwordVisible
                          ? 'Hide password'
                          : 'Show password',
                      isDark: isDark,
                      onTap: () =>
                          setState(() => _passwordVisible = !_passwordVisible),
                    ),
                    _macosCircleButton(
                      icon: CupertinoIcons.doc_on_doc,
                      tooltip: 'Copy password',
                      isDark: isDark,
                      onTap: () => _copyToClipboard('Password', rec.password),
                    ),
                  ],
                ),
                if ((rec.totpSecret ?? '').isEmpty)
                  _macosFieldRow(
                    label: '2FA Code',
                    isDark: isDark,
                    value: InkWell(
                      onTap: () => context
                          .push('/vault/record/${widget.uuid}/edit?focus=totp')
                          .then((_) => _loadRecord()),
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          'Add two-factor authenticator…',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: accent,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (rec.uris.isNotEmpty)
                  for (var i = 0; i < rec.uris.length; i++)
                    _macosFieldRow(
                      label: i == 0 ? 'Website' : 'Website ${i + 1}',
                      isDark: isDark,
                      value: Text(
                        formatUriDisplay(rec.uris[i].uri).display,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          color: accent,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      actions: [
                        _macosCircleButton(
                          icon: CupertinoIcons.doc_on_doc,
                          tooltip: 'Copy URL',
                          isDark: isDark,
                          onTap: () => _copyToClipboard('URL', rec.uris[i].uri),
                        ),
                      ],
                    )
                else if (rec.url != null && rec.url!.isNotEmpty)
                  _macosFieldRow(
                    label: 'Website',
                    isDark: isDark,
                    value: Text(
                      formatUriDisplay(rec.url!).display,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        color: accent,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    actions: [
                      _macosCircleButton(
                        icon: CupertinoIcons.doc_on_doc,
                        tooltip: 'Copy URL',
                        isDark: isDark,
                        onTap: () => _copyToClipboard('URL', rec.url!),
                      ),
                    ],
                  ),
                if (rec.passkey != null) ..._passkeyTiles(rec),
              ] else if (rec.recordType == rust.RecordType.identity) ...[
                if (rec.identity?.fullName.isNotEmpty == true)
                  _macosFieldRow(
                    label: 'Full name',
                    isDark: isDark,
                    value: SelectableText(
                      rec.identity!.fullName,
                      style: TextStyle(fontSize: 14, color: scheme.onSurface),
                    ),
                    actions: [
                      _macosCircleButton(
                        icon: CupertinoIcons.doc_on_doc,
                        tooltip: 'Copy full name',
                        isDark: isDark,
                        onTap: () => _copyToClipboard(
                          'Full name',
                          rec.identity!.fullName,
                        ),
                      ),
                    ],
                  ),
                if (rec.identity != null) ...[
                  for (final email
                      in (rec.identity!.emails.isNotEmpty
                          ? rec.identity!.emails
                          : (rec.identity!.email.isNotEmpty
                                ? [rec.identity!.email]
                                : <String>[])))
                    _macosFieldRow(
                      label: 'Email',
                      isDark: isDark,
                      value: SelectableText(
                        email,
                        style: TextStyle(fontSize: 14, color: scheme.onSurface),
                      ),
                      actions: [
                        _macosCircleButton(
                          icon: CupertinoIcons.doc_on_doc,
                          tooltip: 'Copy email',
                          isDark: isDark,
                          onTap: () => _copyToClipboard('Email', email),
                        ),
                      ],
                    ),
                  for (final phone
                      in (rec.identity!.phones.isNotEmpty
                          ? rec.identity!.phones
                          : (rec.identity!.phone.isNotEmpty
                                ? [rec.identity!.phone]
                                : <String>[])))
                    _macosFieldRow(
                      label: 'Phone',
                      isDark: isDark,
                      value: SelectableText(
                        phone,
                        style: TextStyle(fontSize: 14, color: scheme.onSurface),
                      ),
                      actions: [
                        _macosCircleButton(
                          icon: CupertinoIcons.doc_on_doc,
                          tooltip: 'Copy phone',
                          isDark: isDark,
                          onTap: () => _copyToClipboard('Phone', phone),
                        ),
                      ],
                    ),
                  for (final (label, value) in _otherIdentityFields(
                    rec.identity,
                  ))
                    _macosFieldRow(
                      label: label,
                      isDark: isDark,
                      value: SelectableText(
                        value,
                        style: TextStyle(fontSize: 14, color: scheme.onSurface),
                      ),
                      actions: [
                        _macosCircleButton(
                          icon: CupertinoIcons.doc_on_doc,
                          tooltip: 'Copy $label',
                          isDark: isDark,
                          onTap: () => _copyToClipboard(label, value),
                        ),
                      ],
                    ),
                ],
                if (rec.card != null)
                  _CardDetailTile(
                    card: rec.card!,
                    title: cardCount > 1
                        ? 'Payment Card (Profile)'
                        : 'Payment Card',
                    showFavorite: cardCount > 1,
                    onCopy: _copyToClipboard,
                  )
                else if (_linkedCardRecord?.card != null)
                  _CardDetailTile(
                    card: _linkedCardRecord!.card!,
                    title: cardCount > 1
                        ? 'Payment Card (Linked: ${_linkedCardRecord!.title})'
                        : 'Payment Card',
                    showFavorite: cardCount > 1,
                    onCopy: _copyToClipboard,
                  ),
              ] else if (rec.recordType == rust.RecordType.card) ...[
                if (rec.card != null)
                  _CardDetailTile(
                    card: rec.card!,
                    title: 'Payment Card Details',
                    showFavorite: cardCount > 1 && _isFavorite,
                    onCopy: _copyToClipboard,
                  ),
                if (rec.url != null && rec.url!.isNotEmpty)
                  _macosFieldRow(
                    label: 'Website',
                    isDark: isDark,
                    value: Text(
                      formatUriDisplay(rec.url!).display,
                      style: TextStyle(fontSize: 14, color: accent),
                    ),
                    actions: [
                      _macosCircleButton(
                        icon: CupertinoIcons.doc_on_doc,
                        tooltip: 'Copy URL',
                        isDark: isDark,
                        onTap: () => _copyToClipboard('URL', rec.url!),
                      ),
                    ],
                  ),
              ] else if (rec.recordType == rust.RecordType.authenticator) ...[
                if ((rec.totpSecret ?? '').isNotEmpty)
                  _TotpTile(
                    stored: rec.totpSecret!,
                    large: true,
                    onCopied: (code) =>
                        _copyToClipboard('Authenticator code', code),
                  ),
              ] else if (rec.recordType == rust.RecordType.passkey) ...[
                ..._passkeyTiles(rec),
              ] else if (rec.recordType == rust.RecordType.secureNote) ...[
                ..._secureNoteTiles(rec),
              ] else if (rec.recordType == rust.RecordType.wifi) ...[
                ..._wifiTiles(rec),
              ] else if (rec.recordType == rust.RecordType.sshKey) ...[
                ..._sshKeyTiles(rec),
              ] else if (rec.recordType == rust.RecordType.database) ...[
                ..._databaseTiles(rec),
              ] else if (rec.recordType == rust.RecordType.apiCredential) ...[
                ..._apiCredentialTiles(rec),
              ],

              ..._extraFieldTiles(rec),

              if (_attachments.isNotEmpty) ...[
                const SizedBox(height: 12),
                _AttachmentsCard(
                  attachments: _attachments,
                  onOpen: _openAttachment,
                ),
              ],

              if (rec.notes != null && rec.notes!.isNotEmpty)
                _macosFieldRow(
                  label: 'Notes',
                  isDark: isDark,
                  showDivider: false,
                  value: SelectableText(
                    rec.notes!,
                    style: TextStyle(
                      fontSize: 13.5,
                      color: scheme.onSurfaceVariant,
                      height: 1.45,
                    ),
                  ),
                ),

              if (userTags.isNotEmpty) ...[
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final t in userTags)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: MacosUiTokens.pillFill(isDark),
                          borderRadius: BorderRadius.circular(AppRadius.sm),
                          border: Border.all(
                            color: MacosUiTokens.paneBorder(isDark),
                          ),
                        ),
                        child: Text(
                          t,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
              ],

              if (modifiedLabel.isNotEmpty) ...[
                const SizedBox(height: 18),
                Text(
                  modifiedLabel,
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rec = _record;
    final allRecords = ref.watch(recordsProvider);
    final cardCount = allRecords.where((r) => r.recordType == 'card').length;
    final profileCount = allRecords
        .where((r) => r.recordType == 'identity')
        .length;

    if (widget.embedded && isMacOSUi) {
      return _buildMacosUiRefDetail(context, cardCount, profileCount);
    }

    final Widget bodyContent;
    if (_loading && rec == null) {
      bodyContent = KeyedSubtree(
        key: const ValueKey('__detail_skeleton__'),
        child: _buildDetailSkeleton(context),
      );
    } else if (rec == null) {
      bodyContent = Center(
        key: const ValueKey('__detail_error__'),
        child: Text(_loadError ?? 'Record not found.'),
      );
    } else {
      bodyContent = Align(
        key: ValueKey(rec.uuid),
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 580),
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              16,
              MediaQuery.paddingOf(context).top + 60,
              16,
              32,
            ),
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
                        borderRadius: AppRadius.lg,
                      ),
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              formatRecordTitle(rec.title),
                              style: Theme.of(context).textTheme.headlineSmall
                                  ?.copyWith(fontWeight: FontWeight.bold),
                              textAlign: TextAlign.center,
                            ),
                          ),
                          if ((rec.recordType == rust.RecordType.identity &&
                                  profileCount > 1 &&
                                  _isFavorite) ||
                              (rec.recordType == rust.RecordType.card &&
                                  cardCount > 1 &&
                                  _isFavorite)) ...[
                            const SizedBox(width: 8),
                            const Icon(
                              Icons.star_rounded,
                              size: 22,
                              color: AppColors.favorite,
                            ),
                          ],
                        ],
                      ),
                      if ((rec.url != null && rec.url!.isNotEmpty) ||
                          isInsecureRecordUri(url: rec.url, title: rec.title))
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Builder(
                            builder: (context) {
                              final raw =
                                  (rec.url != null && rec.url!.isNotEmpty)
                                  ? rec.url!
                                  : rec.title;
                              final info = formatUriDisplay(raw);
                              final headerTitle = formatRecordTitle(rec.title);
                              final showLabelText =
                                  info.display.isNotEmpty &&
                                  info.display != headerTitle;
                              return Row(
                                mainAxisSize: MainAxisSize.min,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  if (info.isApp) ...[
                                    Icon(
                                      info.isAndroidApp
                                          ? Icons.android_rounded
                                          : Icons.phone_iphone_rounded,
                                      size: 14,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .outline,
                                    ),
                                    if (showLabelText) const SizedBox(width: 4),
                                  ] else if (info.isInsecureHttp) ...[
                                    const Tooltip(
                                      message: 'Insecure HTTP link',
                                      child: Icon(
                                        Icons.lock_open_rounded,
                                        size: 14,
                                        color: AppColors.warningStrong,
                                      ),
                                    ),
                                    if (showLabelText) const SizedBox(width: 4),
                                  ],
                                  if (showLabelText)
                                    Flexible(
                                      child: Text(
                                        info.display,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall
                                            ?.copyWith(
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .outline,
                                            ),
                                        textAlign: TextAlign.center,
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (_expiryBadge() != null) ...[
                _expiryBadge()!,
                const SizedBox(height: 12),
              ],
              if (_folders.isNotEmpty) ...[
                InkWell(
                  borderRadius: AppRadius.radiusSm,
                  onTap: _showMoveSheet,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.folder_outlined,
                          size: 16,
                          color: Theme.of(context).colorScheme.outline,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            _folderLabel() ?? 'No folder',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: Theme.of(context).colorScheme.outline,
                                ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Icon(
                          Icons.chevron_right,
                          size: 16,
                          color: Theme.of(context).colorScheme.outline,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (_attachments.isNotEmpty) ...[
                _AttachmentsCard(
                  attachments: _attachments,
                  onOpen: _openAttachment,
                ),
                const SizedBox(height: 12),
              ],
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, animation) {
                  return FadeTransition(
                    opacity: animation,
                    child: SizeTransition(
                      sizeFactor: animation,
                      alignment: Alignment.topCenter,
                      child: child,
                    ),
                  );
                },
                child: _copyConfirmation != null
                    ? Container(
                        key: ValueKey(_copyConfirmation),
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.all(12),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: Theme.of(context)
                              .colorScheme
                              .secondaryContainer,
                          borderRadius: AppRadius.radiusSm,
                        ),
                        child: Text(
                          _copyConfirmation!,
                          textAlign: TextAlign.center,
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
              if (rec.recordType == rust.RecordType.identity) ...[
                if (rec.identity?.fullName.isNotEmpty == true)
                  _FieldTile(
                    label: 'Full name',
                    value: rec.identity!.fullName,
                    onCopy: () =>
                        _copyToClipboard('Full name', rec.identity!.fullName),
                  ),
                // Emails with Profile Default indicator if > 1
                if (rec.identity != null) ...[
                  () {
                    final emails = rec.identity!.emails.isNotEmpty
                        ? rec.identity!.emails
                        : (rec.identity!.email.isNotEmpty
                              ? [rec.identity!.email]
                              : <String>[]);
                    final hasMultipleEmails = emails.length > 1;
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final email in emails)
                          _FieldTile(
                            label:
                                email == rec.identity!.email &&
                                    hasMultipleEmails
                                ? 'Email (Default)'
                                : 'Email',
                            value: email,
                            showFavorite:
                                hasMultipleEmails &&
                                email == rec.identity!.email,
                            onCopy: () => _copyToClipboard('Email', email),
                          ),
                      ],
                    );
                  }(),
                ],
                // Phones with Profile Default indicator if > 1
                if (rec.identity != null) ...[
                  () {
                    final phones = rec.identity!.phones.isNotEmpty
                        ? rec.identity!.phones
                        : (rec.identity!.phone.isNotEmpty
                              ? [rec.identity!.phone]
                              : <String>[]);
                    final hasMultiplePhones = phones.length > 1;
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final phone in phones)
                          _FieldTile(
                            label:
                                phone == rec.identity!.phone &&
                                    hasMultiplePhones
                                ? 'Phone (Default)'
                                : 'Phone',
                            value: phone,
                            showFavorite:
                                hasMultiplePhones &&
                                phone == rec.identity!.phone,
                            onCopy: () => _copyToClipboard('Phone', phone),
                          ),
                      ],
                    );
                  }(),
                ],
                // Attached / Linked Payment Card (Profile card)
                if (rec.card != null)
                  _CardDetailTile(
                    card: rec.card!,
                    title: cardCount > 1
                        ? 'Payment Card (Profile)'
                        : 'Payment Card',
                    showFavorite: cardCount > 1,
                    onCopy: _copyToClipboard,
                  )
                else if (_linkedCardRecord?.card != null)
                  _CardDetailTile(
                    card: _linkedCardRecord!.card!,
                    title: cardCount > 1
                        ? 'Payment Card (Linked: ${_linkedCardRecord!.title})'
                        : 'Payment Card',
                    showFavorite: cardCount > 1,
                    onCopy: _copyToClipboard,
                  ),
                // Address & other identity fields
                for (final (label, value) in _otherIdentityFields(rec.identity))
                  _FieldTile(
                    label: label,
                    value: value,
                    onCopy: () => _copyToClipboard(label, value),
                  ),
              ] else if (rec.recordType == rust.RecordType.card) ...[
                if (rec.card != null)
                  _CardDetailTile(
                    card: rec.card!,
                    title: 'Payment Card Details',
                    showFavorite: cardCount > 1 && _isFavorite,
                    onCopy: _copyToClipboard,
                  ),
                if (rec.url != null && rec.url!.isNotEmpty)
                  _UrlTile(
                    url: rec.url!,
                    onCopy: () => _copyToClipboard('URL', rec.url!),
                  ),
              ] else if (rec.recordType == rust.RecordType.authenticator) ...[
                // An authenticator-only record: the code *is* the content, so it
                // leads, large, where a login would show its username.
                if ((rec.totpSecret ?? '').isNotEmpty)
                  _TotpTile(
                    stored: rec.totpSecret!,
                    large: true,
                    onCopied: (code) =>
                        _copyToClipboard('Authenticator code', code),
                  ),
              ] else if (rec.recordType == rust.RecordType.passkey) ...[
                // A standalone passkey: the credential facts *are* the content —
                // there is no username or password to show.
                ..._passkeyTiles(rec),
              ] else if (rec.recordType == rust.RecordType.secureNote) ...[
                // The body *is* the content: there is no username or password to
                // show, and rendering the login layout would offer two empty
                // fields that look like lost data.
                ..._secureNoteTiles(rec),
              ] else if (rec.recordType == rust.RecordType.wifi) ...[
                ..._wifiTiles(rec),
              ] else if (rec.recordType == rust.RecordType.sshKey) ...[
                ..._sshKeyTiles(rec),
              ] else if (rec.recordType == rust.RecordType.database) ...[
                ..._databaseTiles(rec),
              ] else if (rec.recordType == rust.RecordType.apiCredential) ...[
                ..._apiCredentialTiles(rec),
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
                if (rec.uris.isNotEmpty) ...[
                  () {
                    final hasMultipleUris = rec.uris.length > 1;
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < rec.uris.length; i++) ...[
                          _UrlTile(
                            isPrimary:
                                hasMultipleUris &&
                                (i == 0 ||
                                    (rec.url != null &&
                                        rec.uris[i].uri == rec.url)),
                            url: rec.uris[i].uri,
                            showFavorite:
                                hasMultipleUris &&
                                (i == 0 ||
                                    (rec.url != null &&
                                        rec.uris[i].uri == rec.url)),
                            onCopy: () =>
                                _copyToClipboard('URL', rec.uris[i].uri),
                          ),
                        ],
                      ],
                    );
                  }(),
                ] else if (rec.url != null && rec.url!.isNotEmpty)
                  _UrlTile(
                    url: rec.url!,
                    onCopy: () => _copyToClipboard('URL', rec.url!),
                  ),
                // A login that also holds a passkey shows its credential facts
                // (and the detach action) right after the fillable fields.
                if (rec.passkey != null) ..._passkeyTiles(rec),
              ],
              ..._extraFieldTiles(rec),
              if (rec.notes != null && rec.notes!.isNotEmpty)
                _FieldTile(label: 'Notes', value: rec.notes!),
              if (rec.tags.where((t) => t != favoriteTag).isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Center(
                    child: Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 8,
                      // The star is an app concept, not a user tag — it has its
                      // own indicator in the app bar, so showing it here too
                      // would just look like a stray "fav" chip.
                      children: rec.tags
                          .where((t) => t != favoriteTag)
                          .map((t) => Chip(label: Text(t)))
                          .toList(),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              child: bodyContent,
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 580),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        _buildLeadingActionButton(context),
                        const Spacer(),
                        if (rec != null)
                          _buildFloatingGlassActions(
                            children: [
                              IconButton(
                                icon: Icon(
                                  _isFavorite
                                      ? Icons.star_rounded
                                      : Icons.star_outline_rounded,
                                  color: _isFavorite
                                      ? AppColors.favorite
                                      : null,
                                ),
                                tooltip: _isFavorite
                                    ? 'Remove from favorites'
                                    : 'Add to favorites',
                                onPressed: _toggleFavorite,
                              ),
                              IconButton(
                                icon: const Icon(Icons.edit_outlined),
                                tooltip: 'Edit',
                                onPressed: () => context
                                    .push('/vault/record/${widget.uuid}/edit')
                                    .then((_) => _loadRecord()),
                              ),
                              IconButton(
                                icon: const Icon(Icons.delete_outline),
                                tooltip: 'Delete',
                                onPressed: _deleteRecord,
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              ),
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
    return _frostedCard(
      context: context,
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Authenticator code', style: AppText.caption(context)),
            const SizedBox(height: 4),
            TotpCodeView(stored: stored, large: large, onCopied: onCopied),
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
    return _frostedCard(
      context: context,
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

/// The non-email, non-phone identity fields worth showing in reading order.
List<(String, String)> _otherIdentityFields(rust.IdentityData? id) {
  if (id == null) return const [];
  final fields = <(String, String)>[
    ('Company', id.company),
    ('Address', id.fullAddress),
    ('Street address', id.streetAddress),
    ('Address (extra)', id.extendedAddress),
    ('City', id.locality),
    ('State / region', id.region),
    ('Postal code', id.postalCode),
    ('Country', id.country),
    ('SSN', id.ssn),
    ('Passport number', id.passportNumber),
    ('Driver license', id.licenseNumber),
  ];
  return [
    for (final f in fields)
      if (f.$2.trim().isNotEmpty) (f.$1, f.$2.trim()),
  ];
}

class _CardDetailTile extends StatefulWidget {
  final rust.CardData card;
  final String title;
  final void Function(String label, String value) onCopy;
  final bool showFavorite;

  const _CardDetailTile({
    required this.card,
    required this.title,
    required this.onCopy,
    this.showFavorite = false,
  });

  @override
  State<_CardDetailTile> createState() => _CardDetailTileState();
}

class _CardDetailTileState extends State<_CardDetailTile> {
  bool _codeVisible = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.card;
    final exp = (c.expMonth != null && c.expYear != null)
        ? '${c.expMonth!.toString().padLeft(2, '0')}/${c.expYear}'
        : '';
    final brand = c.brand?.trim();

    return _frostedCard(
      context: context,
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.credit_card,
                  size: 20,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          widget.title,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (widget.showFavorite) ...[
                        const SizedBox(width: 6),
                        const Icon(
                          Icons.star_rounded,
                          size: 16,
                          color: AppColors.favorite,
                        ),
                      ],
                    ],
                  ),
                ),
                if (brand != null && brand.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primaryContainer
                          .withValues(alpha: 0.5),
                      borderRadius: AppRadius.radiusXs,
                    ),
                    child: Text(
                      brand,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            if (c.cardholderName.isNotEmpty) ...[
              _subRow(
                'Cardholder',
                c.cardholderName,
                () => widget.onCopy('Cardholder name', c.cardholderName),
              ),
              const SizedBox(height: 8),
            ],
            if (c.number.isNotEmpty) ...[
              _subRow(
                'Card number',
                _formatCardNumber(c.number),
                () => widget.onCopy('Card number', c.number),
              ),
              const SizedBox(height: 8),
            ],
            Row(
              children: [
                if (exp.isNotEmpty)
                  Expanded(
                    child: _subRow(
                      'Expires',
                      exp,
                      () => widget.onCopy('Expiry date', exp),
                    ),
                  ),
                if (c.code.isNotEmpty)
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Security code',
                          style: AppText.caption(context, size: 11),
                        ),
                        Row(
                          children: [
                            Text(
                              _codeVisible ? c.code : '•••',
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            IconButton(
                              icon: Icon(
                                _codeVisible
                                    ? Icons.visibility_off
                                    : Icons.visibility,
                                size: 18,
                              ),
                              onPressed: () =>
                                  setState(() => _codeVisible = !_codeVisible),
                              visualDensity: VisualDensity.compact,
                            ),
                            IconButton(
                              icon: const Icon(Icons.copy_outlined, size: 18),
                              onPressed: () =>
                                  widget.onCopy('Security code', c.code),
                              visualDensity: VisualDensity.compact,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _subRow(String label, String value, VoidCallback onCopy) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: AppText.caption(context, size: 11)),
        Row(
          children: [
            Expanded(
              child: Text(
                value,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.copy_outlined, size: 18),
              onPressed: onCopy,
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ],
    );
  }

  String _formatCardNumber(String num) {
    return num.replaceAllMapped(
      RegExp(r'.{1,4}'),
      (match) => '${match.group(0)} ',
    ).trim();
  }
}

class _FieldTile extends StatelessWidget {
  final String label;
  final String value;
  final VoidCallback? onCopy;
  final bool showFavorite;

  const _FieldTile({
    required this.label,
    required this.value,
    this.onCopy,
    this.showFavorite = false,
  });

  @override
  Widget build(BuildContext context) {
    return _frostedCard(
      context: context,
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: ListTile(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                label,
                style: AppText.caption(context),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (showFavorite) ...[
              const SizedBox(width: 6),
              const Icon(
                Icons.star_rounded,
                size: 16,
                color: AppColors.favorite,
              ),
            ],
          ],
        ),
        subtitle: Text(value),
        trailing: onCopy != null
            ? IconButton(
                icon: const Icon(Icons.copy_outlined),
                tooltip: 'Copy',
                onPressed: onCopy,
              )
            : null,
      ),
    );
  }
}

/// Displays a friendly app name (for Android/iOS app links) or main domain
/// (for websites) by default, and reveals the raw link/identifier on
/// long-press (mobile) or double-click (desktop).
class _UrlTile extends StatefulWidget {
  final bool isPrimary;
  final String url;
  final VoidCallback? onCopy;
  final bool showFavorite;

  const _UrlTile({
    this.isPrimary = false,
    required this.url,
    this.onCopy,
    this.showFavorite = false,
  });

  @override
  State<_UrlTile> createState() => _UrlTileState();
}

class _UrlTileState extends State<_UrlTile> {
  bool _showFull = false;

  void _toggle(UriDisplayInfo info) {
    if (info.display == widget.url.trim()) return;
    setState(() => _showFull = !_showFull);
  }

  @override
  Widget build(BuildContext context) {
    final info = formatUriDisplay(widget.url);
    final hasMore = info.display != widget.url.trim();
    final labelText = widget.isPrimary ? '${info.label} (Primary)' : info.label;
    final scheme = Theme.of(context).colorScheme;

    return _frostedCard(
      context: context,
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: hasMore ? () => _toggle(info) : null,
        onDoubleTap: hasMore ? () => _toggle(info) : null,
        child: ListTile(
          leading: Icon(
            info.isAndroidApp
                ? Icons.android_rounded
                : (info.isIosApp
                      ? Icons.phone_iphone_rounded
                      : Icons.language_rounded),
            size: 20,
            color: scheme.onSurfaceVariant,
          ),
          title: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  labelText,
                  style: AppText.caption(context),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (widget.showFavorite) ...[
                const SizedBox(width: 6),
                const Icon(
                  Icons.star_rounded,
                  size: 16,
                  color: AppColors.favorite,
                ),
              ],
            ],
          ),
          subtitle: Row(
            children: [
              if (info.isInsecureHttp) ...[
                const Tooltip(
                  message: 'Insecure HTTP link',
                  child: Icon(
                    Icons.lock_open_rounded,
                    size: 15,
                    color: AppColors.warningStrong,
                  ),
                ),
                const SizedBox(width: 5),
              ],
              Expanded(
                child: Text(
                  _showFull ? widget.url : info.display,
                  maxLines: _showFull ? 6 : 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          trailing: widget.onCopy != null
              ? IconButton(
                  icon: const Icon(Icons.copy_outlined),
                  tooltip: info.isApp ? 'Copy App ID' : 'Copy URL',
                  onPressed: widget.onCopy,
                )
              : null,
        ),
      ),
    );
  }
}

/// A masked secret that owns its own reveal state.
///
/// [_PasswordTile] takes visibility from the screen because a login has a
/// single password, so one toggle is the right model there. A record like an
/// SSH key or an API credential carries several secrets, and revealing one
/// must not reveal the rest — so each tile remembers its own state.
class _SecretTile extends StatefulWidget {
  final String label;
  final String value;
  final VoidCallback onCopy;

  /// Private keys and connection strings need more than one clamped line.
  final bool multiline;

  const _SecretTile({
    required this.label,
    required this.value,
    required this.onCopy,
    this.multiline = false,
  });

  @override
  State<_SecretTile> createState() => _SecretTileState();
}

class _SecretTileState extends State<_SecretTile> {
  bool _visible = false;

  @override
  Widget build(BuildContext context) {
    return _frostedCard(
      context: context,
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: ListTile(
        title: Text(widget.label, style: AppText.caption(context)),
        subtitle: Text(
          _visible ? widget.value : '••••••••••••',
          maxLines: _visible && widget.multiline ? 12 : 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: Icon(_visible ? Icons.visibility_off : Icons.visibility),
              tooltip: _visible ? 'Hide' : 'Show',
              onPressed: () => setState(() => _visible = !_visible),
            ),
            IconButton(
              icon: const Icon(Icons.copy_outlined),
              tooltip: 'Copy',
              onPressed: widget.onCopy,
            ),
          ],
        ),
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
    return _frostedCard(
      context: context,
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: ListTile(
        title: Text('Password', style: AppText.caption(context)),
        subtitle: AnimatedSwitcher(
          duration: const Duration(milliseconds: 180),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, animation) =>
              FadeTransition(opacity: animation, child: child),
          child: Text(
            visible ? password : '••••••••••••',
            key: ValueKey(visible),
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                transitionBuilder: (child, animation) =>
                    ScaleTransition(scale: animation, child: child),
                child: Icon(
                  visible ? Icons.visibility_off : Icons.visibility,
                  key: ValueKey(visible),
                ),
              ),
              tooltip: visible ? 'Hide' : 'Show',
              onPressed: onToggleVisibility,
            ),
            IconButton(
              icon: const Icon(Icons.copy_outlined),
              tooltip: 'Copy',
              onPressed: onCopy,
            ),
          ],
        ),
      ),
    );
  }
}
