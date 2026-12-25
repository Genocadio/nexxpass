part of '../../screens/record_detail_screen.dart';

// Record detail actions: move to folder, remove passkey, expiry badge,
// open attachment and delete.

extension _RecordDetailActions on _RecordDetailScreenState {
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
}

String _isoDate(DateTime date) {
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '${date.year}-$month-$day';
}
