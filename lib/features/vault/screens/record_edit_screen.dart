import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/auto_lock_guard.dart';
import '../../../app/tokens.dart';
import '../../../core/rust_api.dart' as rust;
import '../../../core/rust/api/totp.dart' as rust_totp;
import '../../../services/platform_service.dart';
import '../../../services/qr_scanner.dart';
import '../../../services/totp_service.dart';
import '../../../services/vault_service.dart';
import '../../../core/errors/vault_errors.dart';
import '../../../widgets/floating_pill_header.dart';
import '../../../widgets/macos_ui_ref_kit.dart';
import '../../../widgets/new_folder_dialog.dart';
import '../../../widgets/totp_code_view.dart';
import '../providers/vault_provider.dart';
import '../../../core/utils/platform_ui.dart';
import '../../../widgets/app_toast.dart';
import '../../../widgets/rounded_spinner.dart';
import '../../../widgets/app_switch.dart';
import '../../env/env_draft.dart';
import '../../env/widgets/environment_fields.dart';

part '../widgets/edit/edit_load_save.dart';
part '../widgets/edit/edit_identity_fields.dart';
part '../widgets/edit/edit_card_fields.dart';
part '../widgets/edit/edit_type_fields.dart';
part '../widgets/edit/edit_totp_link.dart';
part '../widgets/edit/edit_folder_attachments.dart';
part '../widgets/edit/edit_kind_selector.dart';
part '../widgets/edit/edit_editor_view.dart';
part '../widgets/edit/edit_macos_view.dart';
part '../widgets/edit/edit_macos_kit.dart';
part '../widgets/edit/edit_macos_type_fields.dart';
part '../widgets/edit/edit_password_generator.dart';
part '../widgets/edit/edit_payloads.dart';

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
enum _RecordKind {
  login,
  card,
  identity,
  authenticator,
  secureNote,
  sshKey,
  wifi,
  database,
  apiCredential,

  /// Environment variables for one project and stage (`docs/cli-env.md`).
  environment,

  /// A standalone WebAuthn credential. Its private key lives in the record's
  /// `passkey` payload, which the editor never rewrites — the form offers
  /// only what is safe to change (title, notes, folder, URIs, files).
  passkey,
}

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
  /// `'card'`, `'identity'` or `'authenticator'`. Null keeps the default (login).
  final String? initialKind;

  /// Initial folder UUID to pre-select for new records.
  final String? initialFolderUuid;

  /// Renders the editor inside the macOS right pane instead of a full page.
  final bool embedded;

  /// Optional callbacks when embedded inline inside VaultHomeScreen's right pane.
  final void Function(String? savedUuid)? onSaved;
  final VoidCallback? onCancelled;

  const RecordEditScreen({
    super.key,
    required this.uuid,
    this.focusTotp = false,
    this.initialKind,
    this.initialFolderUuid,
    this.embedded = false,
    this.onSaved,
    this.onCancelled,
  });

  @override
  ConsumerState<RecordEditScreen> createState() => _RecordEditScreenState();
}

class _RecordEditScreenState extends ConsumerState<RecordEditScreen> {
  final _titleCtrl = TextEditingController();
  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  final _secureNoteBodyCtrl = TextEditingController();
  final _sshPrivateKeyCtrl = TextEditingController();
  final _sshPublicKeyCtrl = TextEditingController();
  final _sshPassphraseCtrl = TextEditingController();
  final _sshCommentCtrl = TextEditingController();
  final _wifiSsidCtrl = TextEditingController();
  final _wifiPasswordCtrl = TextEditingController();
  final _wifiSecurityCtrl = TextEditingController(text: 'WPA');
  final _wifiIdentityCtrl = TextEditingController();
  final _wifiEapCtrl = TextEditingController();
  final _databaseEngineCtrl = TextEditingController(text: 'PostgreSQL');
  final _databaseHostCtrl = TextEditingController();
  final _databasePortCtrl = TextEditingController();
  final _databaseNameCtrl = TextEditingController();
  final _databaseUserCtrl = TextEditingController();
  final _databasePasswordCtrl = TextEditingController();
  final _databaseConnectionCtrl = TextEditingController();
  final _apiAuthTypeCtrl = TextEditingController(text: 'bearer');
  final _apiBaseUrlCtrl = TextEditingController();
  final _apiKeyNameCtrl = TextEditingController();
  final _apiKeyValueCtrl = TextEditingController();
  final _apiTokenCtrl = TextEditingController();
  final _apiUsernameCtrl = TextEditingController();
  final _apiPasswordCtrl = TextEditingController();
  bool _wifiHidden = false;

  /// Project, stage and variables of an Environment record.
  final _env = EnvDraft();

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

  // Identity fields.
  final _fullNameCtrl = TextEditingController();
  final List<TextEditingController> _emailControllers = [];
  int _defaultEmailIndex = 0;
  final List<TextEditingController> _phoneControllers = [];
  int _defaultPhoneIndex = 0;
  final _streetCtrl = TextEditingController();
  final _cityCtrl = TextEditingController();
  final _regionCtrl = TextEditingController();
  final _postalCodeCtrl = TextEditingController();
  final _countryCtrl = TextEditingController();
  final _companyCtrl = TextEditingController();
  final _ssnCtrl = TextEditingController();
  final _passportCtrl = TextEditingController();
  final _licenseCtrl = TextEditingController();

  // Identity Profile Card
  rust.RecordListItem? _identityLinkedCard;
  bool _hasInlineIdentityCard = false;
  final _identityCardholderCtrl = TextEditingController();
  final _identityCardNumberCtrl = TextEditingController();
  final _identityCardCodeCtrl = TextEditingController();
  final _identityCardBrandCtrl = TextEditingController();
  final _identityExpMonthCtrl = TextEditingController();
  final _identityExpYearCtrl = TextEditingController();
  bool _identityObscureCode = true;

  // Card extras: PIN, valid-from date, card type, and the billing address
  // (either linked to an identity record or entered inline).
  final _cardPinCtrl = TextEditingController();
  final _validFromMonthCtrl = TextEditingController();
  final _validFromYearCtrl = TextEditingController();
  String _cardType = '';
  rust.RecordListItem? _billingIdentity;
  final _billingLine1Ctrl = TextEditingController();
  final _billingLine2Ctrl = TextEditingController();
  final _billingCityCtrl = TextEditingController();
  final _billingRegionCtrl = TextEditingController();
  final _billingPostalCtrl = TextEditingController();
  final _billingCountryCtrl = TextEditingController();
  bool _obscurePin = true;

  // Identity extras: personal details, passport, licence, tax ID, and the
  // emergency contact. Dates are ISO `YYYY-MM-DD` strings chosen with a
  // date picker rather than typed freehand.
  final _dobCtrl = TextEditingController();
  final _genderCtrl = TextEditingController();
  final _pronounsCtrl = TextEditingController();
  final _passportCountryCtrl = TextEditingController();
  final _passportAuthorityCtrl = TextEditingController();
  final _passportIssueCtrl = TextEditingController();
  final _passportExpiryCtrl = TextEditingController();
  final _licenceRegionCtrl = TextEditingController();
  final _licenceIssueCtrl = TextEditingController();
  final _licenceExpiryCtrl = TextEditingController();
  final _taxIdCtrl = TextEditingController();
  final _emergencyNameCtrl = TextEditingController();
  final _emergencyRelationCtrl = TextEditingController();
  final _emergencyPhoneCtrl = TextEditingController();

  // Organization: the folder this record lives in (null = root), the folder
  // list behind the picker, and the record's attachment metadata. Attachment
  // bytes are only fetched when the user opens one.
  String? _folderUuid;
  List<rust.Folder> _folders = [];
  List<rust.AttachmentInfo> _attachments = [];
  bool _attachmentBusy = false;

  // The record's URI list, edited as rows rather than a single URL field.
  final List<_UriRow> _uris = [];

  _RecordKind _kind = _RecordKind.login;
  bool _obscurePassword = true;
  bool _showGenerator = false;
  bool _saving = false;
  String? _errorMessage;
  rust.Record? _existingRecord;

  /// True when loading an existing record failed: the form is unusable and
  /// Save must stay disabled (saving would otherwise hit a null `_existingRecord`).
  bool _loadFailed = false;

  /// Signature of the form right after it was populated, and the last value
  /// the dirty flag was reported at. A system back on an edited form asks
  /// before throwing the edits away.
  String _initialSignature = '';
  bool _wasDirty = false;

  /// The live "this form is dirty" query this screen publishes to
  /// [unsavedEditsQuery] for as long as it is mounted.
  ///
  /// A live query rather than a flag: [build] already answers "has anything
  /// changed?" for the discard guard, so the auto-lock observer gets that same
  /// answer for free — including the edits that never route through a
  /// keystroke listener, such as picking a folder or adding a URI row. Held as
  /// a field so `dispose` can hand the slot back only to its own query and
  /// never to a successor's.
  bool Function()? _unsavedEditsQuery;

  /// Every controller the dirty check compares.
  Iterable<TextEditingController> get _allControllers => [
    _titleCtrl,
    _usernameCtrl,
    _passwordCtrl,
    _notesCtrl,
    _secureNoteBodyCtrl,
    _sshPrivateKeyCtrl,
    _sshPublicKeyCtrl,
    _sshPassphraseCtrl,
    _sshCommentCtrl,
    _wifiSsidCtrl,
    _wifiPasswordCtrl,
    _wifiSecurityCtrl,
    _wifiIdentityCtrl,
    _wifiEapCtrl,
    _databaseEngineCtrl,
    _databaseHostCtrl,
    _databasePortCtrl,
    _databaseNameCtrl,
    _databaseUserCtrl,
    _databasePasswordCtrl,
    _databaseConnectionCtrl,
    _apiAuthTypeCtrl,
    _apiBaseUrlCtrl,
    _apiKeyNameCtrl,
    _apiKeyValueCtrl,
    _apiTokenCtrl,
    _apiUsernameCtrl,
    _apiPasswordCtrl,
    _totpCtrl,
    _cardholderCtrl,
    _cardNumberCtrl,
    _cardCodeCtrl,
    _brandCtrl,
    _expMonthCtrl,
    _expYearCtrl,
    _fullNameCtrl,
    ..._emailControllers,
    ..._phoneControllers,
    _streetCtrl,
    _cityCtrl,
    _regionCtrl,
    _postalCodeCtrl,
    _countryCtrl,
    _companyCtrl,
    _ssnCtrl,
    _passportCtrl,
    _licenseCtrl,
    _identityCardholderCtrl,
    _identityCardNumberCtrl,
    _identityCardCodeCtrl,
    _identityCardBrandCtrl,
    _identityExpMonthCtrl,
    _identityExpYearCtrl,
    _cardPinCtrl,
    _validFromMonthCtrl,
    _validFromYearCtrl,
    _billingLine1Ctrl,
    _billingLine2Ctrl,
    _billingCityCtrl,
    _billingRegionCtrl,
    _billingPostalCtrl,
    _billingCountryCtrl,
    _dobCtrl,
    _genderCtrl,
    _pronounsCtrl,
    _passportCountryCtrl,
    _passportAuthorityCtrl,
    _passportIssueCtrl,
    _passportExpiryCtrl,
    _licenceRegionCtrl,
    _licenceIssueCtrl,
    _licenceExpiryCtrl,
    _taxIdCtrl,
    _emergencyNameCtrl,
    _emergencyRelationCtrl,
    _emergencyPhoneCtrl,
  ];

  /// A content-only fingerprint of the form — view state (obscure toggles,
  /// the generator panel) is deliberately left out.
  String _formSignature() => [
    _kind.name,
    _linkTarget?.uuid ?? '',
    _identityLinkedCard?.uuid ?? '',
    _billingIdentity?.uuid ?? '',
    _cardType,
    _folderUuid ?? '',
    _defaultEmailIndex,
    _defaultPhoneIndex,
    _hasInlineIdentityCard ? '1' : '0',
    for (final c in _allControllers) c.text,
    if (_kind == _RecordKind.environment) _env.signature,
    for (final row in _uris)
      '${row.uri}\u0001${row.matchMode}\u0001${row.pattern}',
  ].join('\u0000');

  bool get _isDirty => _formSignature() != _initialSignature;

  /// Records the current form as the pristine baseline (after a load, or at
  /// startup for a new record).
  void _markClean() {
    _initialSignature = _formSignature();
    _wasDirty = false;
  }

  /// Rebuilds only when the dirty flag actually flips, so typing does not
  /// rebuild the whole form on every keystroke.
  void _touch() {
    // Every keystroke counts as activity even when the flag does not move:
    // the soft keyboard is a separate window, so nothing else in this
    // process ever sees the user is mid-word.
    noteUserInteraction?.call();
    final dirty = _isDirty;
    if (dirty == _wasDirty) return;
    _wasDirty = dirty;
    if (mounted) setState(() {});
  }

  /// Part-file extensions cannot call the protected [setState]; they call
  /// this instead.
  void _setState(VoidCallback fn) => setState(fn);

  @override
  void initState() {
    super.initState();
    // Published before `_markClean` baselines the form; a plain assignment,
    // because writing a provider from `initState` marks the ProviderScope
    // dirty while it is still building the app.
    _unsavedEditsQuery = () => _isDirty;
    unsavedEditsQuery = _unsavedEditsQuery;
    if (_emailControllers.isEmpty) {
      _emailControllers.add(TextEditingController()..addListener(_touch));
    }
    if (_phoneControllers.isEmpty) {
      _phoneControllers.add(TextEditingController()..addListener(_touch));
    }
    _env.addListener(_touch);
    for (final controller in _allControllers) {
      controller.addListener(_touch);
    }
    if (widget.uuid == null) {
      // The add menu names the kind up front: the form opens already shaped for it.
      switch (widget.initialKind) {
        case 'card':
          _kind = _RecordKind.card;
        case 'identity':
          _kind = _RecordKind.identity;
        case 'authenticator':
          _kind = _RecordKind.authenticator;
          // macOS shows a setup QR code instead of opening the camera.
          if (qrScanSupported) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _scanQrCode();
            });
          }
        case 'secureNote':
          _kind = _RecordKind.secureNote;
        case 'sshKey':
          _kind = _RecordKind.sshKey;
        case 'wifi':
          _kind = _RecordKind.wifi;
        case 'database':
          _kind = _RecordKind.database;
        case 'apiCredential':
          _kind = _RecordKind.apiCredential;
        case 'environment':
          _kind = _RecordKind.environment;
        case 'login':
        case null:
        default:
          _kind = _RecordKind.login;
          break;
      }
      // Pre-select folder for new records
      _folderUuid = widget.initialFolderUuid;
    } else {
      _folderUuid = widget.initialFolderUuid;
    }
    if (widget.uuid != null) {
      _loadRecord();
    }
    // The folder picker needs the tree whether or not there is a record yet.
    unawaited(_loadFolders());
    if (widget.focusTotp) {
      // Wait for the field to exist (the record load rebuilds the form),
      // then focus and scroll the 2FA input so "Add 2FA" lands on it.
      WidgetsBinding.instance.addPostFrameCallback((_) => _focusTotpField());
    }
    // Baseline for a new record; an existing record re-baselines once its
    // fields have been populated by `_loadRecord`.
    _markClean();
  }

  @override
  void dispose() {
    // Hand the slot back before anything else: a query that outlived its
    // screen would keep reporting edits nobody can save and suspend
    // foreground auto-lock for the rest of the session. `identical` so a
    // successor editor mounted during this one's exit is never clobbered.
    final query = _unsavedEditsQuery;
    if (query != null && identical(unsavedEditsQuery, query)) {
      unsavedEditsQuery = null;
    }
    _unsavedEditsQuery = null;
    for (final controller in _allControllers) {
      controller.removeListener(_touch);
    }
    _env
      ..removeListener(_touch)
      ..dispose();
    _titleCtrl.dispose();
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    _notesCtrl.dispose();
    for (final c in [
      _secureNoteBodyCtrl,
      _sshPrivateKeyCtrl,
      _sshPublicKeyCtrl,
      _sshPassphraseCtrl,
      _sshCommentCtrl,
      _wifiSsidCtrl,
      _wifiPasswordCtrl,
      _wifiSecurityCtrl,
      _wifiIdentityCtrl,
      _wifiEapCtrl,
      _databaseEngineCtrl,
      _databaseHostCtrl,
      _databasePortCtrl,
      _databaseNameCtrl,
      _databaseUserCtrl,
      _databasePasswordCtrl,
      _databaseConnectionCtrl,
      _apiAuthTypeCtrl,
      _apiBaseUrlCtrl,
      _apiKeyNameCtrl,
      _apiKeyValueCtrl,
      _apiTokenCtrl,
      _apiUsernameCtrl,
      _apiPasswordCtrl,
    ]) {
      c.dispose();
    }
    _cardholderCtrl.dispose();
    _cardNumberCtrl.dispose();
    _cardCodeCtrl.dispose();
    _brandCtrl.dispose();
    _expMonthCtrl.dispose();
    _expYearCtrl.dispose();
    _fullNameCtrl.dispose();
    for (final c in _emailControllers) {
      c.dispose();
    }
    for (final c in _phoneControllers) {
      c.dispose();
    }
    _streetCtrl.dispose();
    _cityCtrl.dispose();
    _regionCtrl.dispose();
    _postalCodeCtrl.dispose();
    _countryCtrl.dispose();
    _companyCtrl.dispose();
    _ssnCtrl.dispose();
    _passportCtrl.dispose();
    _licenseCtrl.dispose();
    _identityCardholderCtrl.dispose();
    _identityCardNumberCtrl.dispose();
    _identityCardCodeCtrl.dispose();
    _identityCardBrandCtrl.dispose();
    _identityExpMonthCtrl.dispose();
    _identityExpYearCtrl.dispose();
    _totpCtrl.dispose();
    _totpFocus.dispose();
    super.dispose();
  }

  bool get _isCard => _kind == _RecordKind.card;
  bool get _isIdentity => _kind == _RecordKind.identity;
  bool get _isAuthenticator => _kind == _RecordKind.authenticator;
  bool get _isPasskey => _kind == _RecordKind.passkey;
  bool get _isTypedNonLogin =>
      _kind == _RecordKind.secureNote ||
      _kind == _RecordKind.sshKey ||
      _kind == _RecordKind.wifi ||
      _kind == _RecordKind.database ||
      _kind == _RecordKind.apiCredential ||
      _kind == _RecordKind.environment;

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
    // The unsaved-changes guard sits above the whole editor: a system back,
    // the AppBar back button and a route replacement all pass through it.
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyS, meta: true): () {
          if (!_saving && !_loadFailed) _save();
        },
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () {
          if (!_saving && !_loadFailed) _save();
        },
        const SingleActivator(LogicalKeyboardKey.escape): () {
          Navigator.of(context).maybePop();
        },
        const SingleActivator(LogicalKeyboardKey.keyW, meta: true): () {
          Navigator.of(context).maybePop();
        },
        const SingleActivator(LogicalKeyboardKey.keyW, control: true): () {
          Navigator.of(context).maybePop();
        },
      },
      child: Focus(
        autofocus: true,
        child: PopScope(
          canPop: !_isDirty,
          onPopInvokedWithResult: _onPopInvoked,
          child: _buildEditor(context),
        ),
      ),
    );
  }

  Widget _buildUriSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Where this record applies',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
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
                  // Keyed by row identity: without it, deleting a row makes
                  // every row below it shift up into a *reused* field state,
                  // so the screen kept showing the deleted row's text while
                  // the model held the next one.
                  key: ValueKey(row),
                  initialValue: row.uri,
                  decoration: const InputDecoration(
                    labelText: 'URL or app',
                    isDense: true,
                  ),
                  keyboardType: TextInputType.url,
                  onChanged: (v) {
                    row.uri = v;
                    // Row edits never rebuild on their own; the unsaved-
                    // changes guard needs to hear about them.
                    _touch();
                  },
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
                  key: ValueKey(row),
                  initialValue: row.matchMode,
                  isDense: true,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  decoration: const InputDecoration(isDense: true),
                  items: [
                    for (final mode in _kMatchModes)
                      DropdownMenuItem(
                        value: mode,
                        child: Text(_matchModeLabel(mode)),
                      ),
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
                    key: ValueKey(row),
                    initialValue: row.pattern,
                    decoration: const InputDecoration(
                      labelText: 'Pattern',
                      isDense: true,
                    ),
                    onChanged: (v) {
                      row.pattern = v;
                      _touch();
                    },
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
