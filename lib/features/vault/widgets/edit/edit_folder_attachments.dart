part of '../../screens/record_edit_screen.dart';

// Record editor: folder picker and attachments.

extension _RecordEditFolderAttachments on _RecordEditScreenState {
  /// Loads the folder tree for the picker. Best-effort: a failure simply
  /// leaves the picker empty.
  ///
  /// Every record lives in a folder, so a null (or vanished) folder selection
  /// falls back to the default — the starred folder, else the oldest.
  Future<void> _loadFolders() async {
    try {
      final folders = await VaultService.instance.listFolders();
      if (!mounted) return;
      _setState(() {
        _folders = folders;
        final valid =
            _folderUuid != null && folders.any((f) => f.uuid == _folderUuid);
        if (!valid) _folderUuid = defaultFolderUuid(folders);
      });
    } catch (_) {
      // A v1 vault (or a failed read) leaves the picker unusable, not the form.
    }
  }

  /// Adds a file to the record's attachment list. The core enforces the size
  /// cap; this only keeps obviously wrong picks out of the way.
  Future<void> _addAttachment() async {
    if (widget.uuid == null) {
      _setState(
        () => _errorMessage =
            'Save this record first, then add attachments to it.',
      );
      return;
    }
    if (_attachmentBusy) return;
    try {
      final picked = await FilePicker.platform.pickFiles(withData: false);
      final file = picked?.files.single;
      if (file == null) return;
      Uint8List? bytes;
      if (file.path != null && file.path!.isNotEmpty) {
        final ioFile = File(file.path!);
        if (!await ioFile.exists()) {
          _setState(() => _errorMessage = 'That file could not be found.');
          return;
        }
        final len = await ioFile.length();
        if (len > 10 * 1024 * 1024) {
          _setState(
            () => _errorMessage = 'Attachment exceeds the 10 MB limit.',
          );
          return;
        }
        if (len == 0) {
          _setState(() => _errorMessage = 'Attachment cannot be empty.');
          return;
        }
        bytes = await ioFile.readAsBytes();
      } else if (file.bytes != null) {
        if (file.bytes!.length > 10 * 1024 * 1024) {
          _setState(
            () => _errorMessage = 'Attachment exceeds the 10 MB limit.',
          );
          return;
        }
        if (file.bytes!.isEmpty) {
          _setState(() => _errorMessage = 'Attachment cannot be empty.');
          return;
        }
        bytes = file.bytes!;
      }
      if (bytes == null) {
        _setState(() => _errorMessage = 'That file could not be read.');
        return;
      }
      _setState(() => _attachmentBusy = true);
      final info = await VaultService.instance.addAttachment(
        uuid: widget.uuid!,
        filename: file.name,
        mime: _mimeForFile(file.name),
        data: bytes,
      );
      if (!mounted) return;
      _setState(() => _attachments = [..._attachments, info]);
    } on VaultError catch (e) {
      if (mounted) _setState(() => _errorMessage = e.userMessage);
    } catch (_) {
      if (mounted) {
        _setState(() => _errorMessage = 'Could not attach that file.');
      }
    } finally {
      if (mounted) _setState(() => _attachmentBusy = false);
    }
  }

  Future<void> _deleteAttachment(rust.AttachmentInfo info) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove attachment?'),
        content: Text(
          '"${info.filename}" will be deleted from this record. This cannot '
          'be undone.',
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.of(ctx).pop(false),
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('Cancel', maxLines: 1, softWrap: false),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            icon: const Icon(Icons.delete_outline_rounded, size: 18),
            label: const Text('Remove', maxLines: 1, softWrap: false),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await VaultService.instance.deleteAttachment(
        uuid: widget.uuid!,
        aid: info.aid,
      );
      if (!mounted) return;
      _setState(
        () => _attachments = _attachments
            .where((a) => a.aid != info.aid)
            .toList(),
      );
    } on VaultError catch (e) {
      if (mounted) _setState(() => _errorMessage = e.userMessage);
    }
  }

  /// Opens an attachment: images preview in place, everything else is saved
  /// to the device through the platform channel.
  Future<void> _openAttachment(rust.AttachmentInfo info) async {
    try {
      final bytes = await VaultService.instance.readAttachment(
        uuid: widget.uuid!,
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
      if (mounted) _setState(() => _errorMessage = e.userMessage);
    } catch (_) {
      if (mounted) {
        _setState(() => _errorMessage = 'Could not open that attachment.');
      }
    }
  }

  /// The folder picker plus a shortcut to create a folder (nested under the
  /// currently selected one, so "Work / AWS" is two taps).
  Widget _buildFolderField() {
    final options = _folderOptions();
    // Ensure we always have a folder selected; default to first if none
    final currentFolderUuid =
        _folderUuid ?? (options.isNotEmpty ? options.first.$1 : null);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: DropdownButtonFormField<String>(
            initialValue: currentFolderUuid,
            isExpanded: true,
            borderRadius: BorderRadius.circular(AppRadius.md),
            decoration: const InputDecoration(
              labelText: 'Folder',
              prefixIcon: Icon(Icons.folder_outlined),
            ),
            items: [
              for (final (uuid, path) in options)
                DropdownMenuItem<String>(value: uuid, child: Text(path)),
            ],
            onChanged: (value) => _setState(() => _folderUuid = value),
          ),
        ),
        const SizedBox(width: 4),
        IconButton(
          onPressed: _createFolder,
          tooltip: 'New folder',
          icon: const Icon(Icons.create_new_folder_outlined),
        ),
      ],
    );
  }

  /// Every folder as `(uuid, "Parent / Child")`, sorted for the picker.
  List<(String, String)> _folderOptions() {
    String pathOf(rust.Folder folder) {
      final parts = <String>[folder.name];
      var parent = folder.parentUuid;
      var hops = 0;
      while (parent != null && hops++ < 32) {
        final matches = _folders.where((f) => f.uuid == parent);
        if (matches.isEmpty) break;
        parts.insert(0, matches.first.name);
        parent = matches.first.parentUuid;
      }
      return parts.join(' / ');
    }

    return _folders.map((f) => (f.uuid, pathOf(f))).toList()
      ..sort((a, b) => a.$2.compareTo(b.$2));
  }

  Future<void> _createFolder() async {
    var parentLabel = 'folder';
    if (_folderUuid != null) {
      for (final option in _folderOptions()) {
        if (option.$1 == _folderUuid) {
          parentLabel = option.$2;
          break;
        }
      }
    }
    final name = await promptNewFolderName(
      context,
      title: _folderUuid == null
          ? 'New folder'
          : 'New folder in "$parentLabel"',
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    try {
      final uuid = await VaultService.instance.addFolder(
        name: name,
        parentUuid: _folderUuid,
      );
      if (!mounted) return;
      ref.read(foldersRevisionProvider.notifier).state++;
      _setState(() => _folderUuid = uuid);
      await _loadFolders();
    } on VaultError catch (e) {
      if (mounted) _setState(() => _errorMessage = e.userMessage);
    }
  }

  IconData _iconForMime(String mime) {
    if (mime.startsWith('image/')) return Icons.image_outlined;
    if (mime == 'application/pdf') return Icons.picture_as_pdf_outlined;
    if (mime.startsWith('text/')) return Icons.description_outlined;
    return Icons.insert_drive_file_outlined;
  }

  /// The record's attachments: add, open (image preview or save-to-Downloads)
  /// and remove. Only offered once the record exists — an attachment needs a
  /// record to belong to.
  Widget _buildAttachmentSection() {
    if (widget.uuid == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Attachments',
                style: Theme.of(context).textTheme.titleSmall
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
            TextButton.icon(
              onPressed: _attachmentBusy ? null : _addAttachment,
              icon: _attachmentBusy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: RoundedSpinner(strokeWidth: 2),
                    )
                  : const Icon(Icons.attach_file, size: 18),
              label: const Text('Add file'),
            ),
          ],
        ),
        Text(
          'Photos, PDFs or recovery keys — encrypted with the vault key, up to '
          '10 MB each.',
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 4),
        if (_attachments.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'Nothing attached yet.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          )
        else
          for (final info in _attachments)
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
              onTap: () => _openAttachment(info),
              trailing: IconButton(
                icon: const Icon(Icons.delete_outline),
                tooltip: 'Remove attachment',
                onPressed: () => _deleteAttachment(info),
              ),
            ),
      ],
    );
  }
}

/// A best-effort MIME type from the file name — the core stores whatever it
/// is told, so the picker gets the common cases right and defaults to a
/// generic binary type.
String _mimeForFile(String name) {
  final lower = name.toLowerCase();
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
  if (lower.endsWith('.gif')) return 'image/gif';
  if (lower.endsWith('.webp')) return 'image/webp';
  if (lower.endsWith('.heic')) return 'image/heic';
  if (lower.endsWith('.pdf')) return 'application/pdf';
  if (lower.endsWith('.txt')) return 'text/plain';
  if (lower.endsWith('.key') || lower.endsWith('.pem')) {
    return 'application/x-pem-file';
  }
  if (lower.endsWith('.json')) return 'application/json';
  return 'application/octet-stream';
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}
