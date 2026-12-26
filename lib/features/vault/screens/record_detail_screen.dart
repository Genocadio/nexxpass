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
import '../../../core/rust_api.dart' as rust;
import '../../../services/sync/sync_engine.dart';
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

part '../widgets/detail/detail_chrome.dart';
part '../widgets/detail/detail_actions.dart';
part '../widgets/detail/detail_type_sections.dart';
part '../widgets/detail/detail_macos_view.dart';
part '../widgets/detail/detail_attachments_card.dart';
part '../widgets/detail/detail_field_tiles.dart';
part '../widgets/detail/detail_card_tile.dart';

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

  /// Shows or hides the password; part-file extensions cannot call [setState].
  void _togglePasswordVisible() =>
      setState(() => _passwordVisible = !_passwordVisible);

  /// Why the load failed, when it did — "Record not found" for a locked
  /// vault sends the user hunting for a record that is right there.
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _loadRecord();
    // A sync that changed the vault re-reads the open record in place, so a
    // star, edit or move made on another device shows without reopening it.
    SyncEngine.instance.syncRevisionNotifier.addListener(_onVaultChanged);
  }

  @override
  void dispose() {
    SyncEngine.instance.syncRevisionNotifier.removeListener(_onVaultChanged);
    super.dispose();
  }

  /// Quiet: what is on screen stays until the new copy is read, and a star
  /// write still in flight is left to finish and re-read on its own.
  void _onVaultChanged() {
    if (!mounted || _favoriteSaving) return;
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
                                          .onSurfaceVariant,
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
                                                  .onSurfaceVariant,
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
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            _folderLabel() ?? 'No folder',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Icon(
                          Icons.chevron_right,
                          size: 16,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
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
              ] else if (rec.recordType == rust.RecordType.environment) ...[
                ..._environmentTiles(rec),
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
                  onToggleVisibility: _togglePasswordVisible,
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
