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
import '../../../core/rust/api/core.dart' as rust;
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

  void _addEmailField([String initialText = '']) {
    final ctrl = TextEditingController(text: initialText)..addListener(_touch);
    setState(() {
      _emailControllers.add(ctrl);
    });
  }

  void _removeEmailField(int index) {
    if (_emailControllers.length <= 1) {
      _emailControllers[0].clear();
      setState(() {
        _defaultEmailIndex = 0;
      });
      return;
    }
    final ctrl = _emailControllers.removeAt(index);
    ctrl.removeListener(_touch);
    ctrl.dispose();
    if (_defaultEmailIndex >= _emailControllers.length) {
      _defaultEmailIndex = _emailControllers.length - 1;
    }
    setState(() {});
  }

  void _setDefaultEmail(int index) {
    setState(() {
      _defaultEmailIndex = index;
    });
  }

  void _addPhoneField([String initialText = '']) {
    final ctrl = TextEditingController(text: initialText)..addListener(_touch);
    setState(() {
      _phoneControllers.add(ctrl);
    });
  }

  void _removePhoneField(int index) {
    if (_phoneControllers.length <= 1) {
      _phoneControllers[0].clear();
      setState(() {
        _defaultPhoneIndex = 0;
      });
      return;
    }
    final ctrl = _phoneControllers.removeAt(index);
    ctrl.removeListener(_touch);
    ctrl.dispose();
    if (_defaultPhoneIndex >= _phoneControllers.length) {
      _defaultPhoneIndex = _phoneControllers.length - 1;
    }
    setState(() {});
  }

  void _setDefaultPhone(int index) {
    setState(() {
      _defaultPhoneIndex = index;
    });
  }

  Future<void> _pickIdentityLinkedCard() async {
    final records = await VaultService.instance.listRecords();
    if (!mounted) return;
    final cardRecords = records.where((r) => r.recordType == 'card').toList();
    final picked = await showDialog<rust.RecordListItem>(
      context: context,
      builder: (ctx) => _LinkTargetPicker(
        records: cardRecords,
        title: 'Link Payment Card…',
        hintText: 'Search cards…',
      ),
    );
    if (picked != null && mounted) {
      setState(() {
        _identityLinkedCard = picked;
        _hasInlineIdentityCard = false;
      });
    }
  }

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
      _kind == _RecordKind.apiCredential;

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
          rust.RecordType.identity => _RecordKind.identity,
          rust.RecordType.authenticator => _RecordKind.authenticator,
          rust.RecordType.secureNote => _RecordKind.secureNote,
          rust.RecordType.sshKey => _RecordKind.sshKey,
          rust.RecordType.wifi => _RecordKind.wifi,
          rust.RecordType.database => _RecordKind.database,
          rust.RecordType.apiCredential => _RecordKind.apiCredential,
          rust.RecordType.passkey => _RecordKind.passkey,
          _ => _RecordKind.login,
        };
        _totpCtrl.text = rec.totpSecret ?? '';
        final note = rec.secureNote;
        if (note != null) _secureNoteBodyCtrl.text = note.body;
        final ssh = rec.sshKey;
        if (ssh != null) {
          _sshPrivateKeyCtrl.text = ssh.privateKey;
          _sshPublicKeyCtrl.text = ssh.publicKey ?? '';
          _sshPassphraseCtrl.text = ssh.passphrase ?? '';
          _sshCommentCtrl.text = ssh.comment ?? '';
        }
        final wifi = rec.wifi;
        if (wifi != null) {
          _wifiSsidCtrl.text = wifi.ssid;
          _wifiSecurityCtrl.text = wifi.security;
          _wifiPasswordCtrl.text = wifi.password ?? '';
          _wifiIdentityCtrl.text = wifi.identity ?? '';
          _wifiEapCtrl.text = wifi.eapMethod ?? '';
          _wifiHidden = wifi.hidden;
        }
        final database = rec.database;
        if (database != null) {
          _databaseEngineCtrl.text = database.engine;
          _databaseHostCtrl.text = database.host ?? '';
          _databasePortCtrl.text = database.port?.toString() ?? '';
          _databaseNameCtrl.text = database.database ?? '';
          _databaseUserCtrl.text = database.username ?? '';
          _databasePasswordCtrl.text = database.password ?? '';
          _databaseConnectionCtrl.text = database.connectionString ?? '';
        }
        final api = rec.apiCredential;
        if (api != null) {
          _apiAuthTypeCtrl.text = api.authType;
          _apiBaseUrlCtrl.text = api.baseUrl ?? '';
          _apiKeyNameCtrl.text = api.keyName ?? '';
          _apiKeyValueCtrl.text = api.keyValue ?? '';
          _apiTokenCtrl.text = api.token ?? '';
          _apiUsernameCtrl.text = api.username ?? '';
          _apiPasswordCtrl.text = api.password ?? '';
        }
        final card = rec.card;
        if (card != null) {
          if (_kind == _RecordKind.card) {
            _cardholderCtrl.text = card.cardholderName;
            _cardNumberCtrl.text = card.number;
            _cardCodeCtrl.text = card.code;
            _brandCtrl.text = card.brand ?? '';
            _expMonthCtrl.text = card.expMonth?.toString() ?? '';
            _expYearCtrl.text = card.expYear?.toString() ?? '';
            _cardPinCtrl.text = card.pin ?? '';
            _validFromMonthCtrl.text = card.validFromMonth?.toString() ?? '';
            _validFromYearCtrl.text = card.validFromYear?.toString() ?? '';
            _cardType = card.cardType ?? '';
            _billingLine1Ctrl.text = card.billingAddressLine1 ?? '';
            _billingLine2Ctrl.text = card.billingAddressLine2 ?? '';
            _billingCityCtrl.text = card.billingCity ?? '';
            _billingRegionCtrl.text = card.billingRegion ?? '';
            _billingPostalCtrl.text = card.billingPostalCode ?? '';
            _billingCountryCtrl.text = card.billingCountry ?? '';
            final billingUuid = card.billingIdentityUuid;
            if (billingUuid != null && billingUuid.isNotEmpty) {
              _resolveBillingIdentity(billingUuid);
            }
          } else if (_kind == _RecordKind.identity) {
            _hasInlineIdentityCard = true;
            _identityCardholderCtrl.text = card.cardholderName;
            _identityCardNumberCtrl.text = card.number;
            _identityCardCodeCtrl.text = card.code;
            _identityCardBrandCtrl.text = card.brand ?? '';
            _identityExpMonthCtrl.text = card.expMonth?.toString() ?? '';
            _identityExpYearCtrl.text = card.expYear?.toString() ?? '';
          }
        }
        final identity = rec.identity;
        if (identity != null) {
          _fullNameCtrl.text = identity.fullName;
          _streetCtrl.text = identity.streetAddress;
          _cityCtrl.text = identity.locality;
          _regionCtrl.text = identity.region;
          _postalCodeCtrl.text = identity.postalCode;
          _countryCtrl.text = identity.country;
          _companyCtrl.text = identity.company;
          _ssnCtrl.text = identity.ssn;
          _passportCtrl.text = identity.passportNumber;
          _licenseCtrl.text = identity.licenseNumber;
          _dobCtrl.text = identity.dateOfBirth ?? '';
          _genderCtrl.text = identity.gender ?? '';
          _pronounsCtrl.text = identity.pronouns ?? '';
          _passportCountryCtrl.text = identity.passportIssuingCountry ?? '';
          _passportAuthorityCtrl.text = identity.passportIssuingAuthority ?? '';
          _passportIssueCtrl.text = identity.passportIssueDate ?? '';
          _passportExpiryCtrl.text = identity.passportExpiryDate ?? '';
          _licenceRegionCtrl.text = identity.licenseIssuingRegion ?? '';
          _licenceIssueCtrl.text = identity.licenseIssueDate ?? '';
          _licenceExpiryCtrl.text = identity.licenseExpiryDate ?? '';
          _taxIdCtrl.text = identity.taxId ?? '';
          _emergencyNameCtrl.text = identity.emergencyContactName ?? '';
          _emergencyRelationCtrl.text =
              identity.emergencyContactRelationship ?? '';
          _emergencyPhoneCtrl.text = identity.emergencyContactPhone ?? '';

          for (final c in _emailControllers) {
            c.removeListener(_touch);
            c.dispose();
          }
          _emailControllers.clear();
          final rawEmails = identity.emails.isNotEmpty
              ? identity.emails
              : (identity.email.isNotEmpty ? [identity.email] : ['']);
          for (final e in rawEmails) {
            _emailControllers.add(
              TextEditingController(text: e)..addListener(_touch),
            );
          }
          final defEmailIdx = rawEmails.indexOf(identity.email);
          _defaultEmailIndex = defEmailIdx >= 0 ? defEmailIdx : 0;

          for (final c in _phoneControllers) {
            c.removeListener(_touch);
            c.dispose();
          }
          _phoneControllers.clear();
          final rawPhones = identity.phones.isNotEmpty
              ? identity.phones
              : (identity.phone.isNotEmpty ? [identity.phone] : ['']);
          for (final p in rawPhones) {
            _phoneControllers.add(
              TextEditingController(text: p)..addListener(_touch),
            );
          }
          final defPhoneIdx = rawPhones.indexOf(identity.phone);
          _defaultPhoneIndex = defPhoneIdx >= 0 ? defPhoneIdx : 0;

          if (identity.linkedCardUuid != null &&
              identity.linkedCardUuid!.isNotEmpty) {
            VaultService.instance
                .listRecords()
                .then((records) {
                  if (mounted) {
                    final found = records
                        .where((r) => r.uuid == identity.linkedCardUuid)
                        .toList();
                    if (found.isNotEmpty) {
                      setState(() {
                        _identityLinkedCard = found.first;
                        _hasInlineIdentityCard = false;
                      });
                    }
                  }
                })
                // A relock between the record load and this lookup must not
                // surface as an unhandled zone error; the row simply stays
                // unlinked until the form is reopened.
                .catchError((_) {});
          }
        }
        // Prefer the stored URI list; fall back to the single url field for a
        // record written before per-URI matching existed.
        if (rec.uris.isNotEmpty) {
          _uris.addAll(rec.uris.map((u) => _UriRow.fromRecord(u)));
        } else if ((rec.url ?? '').isNotEmpty) {
          _uris.add(_UriRow(uri: rec.url!, matchMode: 'domain', pattern: ''));
        }
        // Every record lives in a folder; a root-less legacy record falls
        // back to the default once the folder tree has loaded.
        if (rec.folderUuid != null) _folderUuid = rec.folderUuid;
        // The record already carries its attachment metadata; the bytes are
        // fetched only when the user opens one.
        _attachments = rec.attachments;
        _markClean();
      });
    } catch (e) {
      if (!mounted) return;
      // A swallowed load failure used to leave a blank form whose Save button
      // then crashed on `_existingRecord!` — say what happened and disable
      // Save instead of failing later, silently.
      setState(() {
        _loadFailed = true;
        _errorMessage = e is VaultError
            ? e.userMessage
            : 'Could not load this record.';
      });
    }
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
    final linkable = records.where((r) => r.recordType == 'login').toList();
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
    if (_expMonthCtrl.text.trim().isNotEmpty &&
        (month == null || month < 1 || month > 12)) {
      setState(() => _errorMessage = 'Expiry month must be 1-12.');
      return null;
    }
    final year = int.tryParse(_expYearCtrl.text.trim());
    if (_expYearCtrl.text.trim().isNotEmpty &&
        (year == null || year < 1000 || year > 9999)) {
      setState(() => _errorMessage = 'Expiry year must be a four-digit year.');
      return null;
    }
    if (_cardCodeCtrl.text.isNotEmpty &&
        !RegExp(r'^\d{3,4}$').hasMatch(_cardCodeCtrl.text.trim())) {
      setState(() => _errorMessage = 'Security code must be 3-4 digits.');
      return null;
    }
    final validFromMonth = int.tryParse(_validFromMonthCtrl.text.trim());
    if (_validFromMonthCtrl.text.trim().isNotEmpty &&
        (validFromMonth == null || validFromMonth < 1 || validFromMonth > 12)) {
      setState(() => _errorMessage = 'Valid-from month must be 1-12.');
      return null;
    }
    final validFromYear = int.tryParse(_validFromYearCtrl.text.trim());
    if (_validFromYearCtrl.text.trim().isNotEmpty &&
        (validFromYear == null ||
            validFromYear < 1000 ||
            validFromYear > 9999)) {
      setState(
        () => _errorMessage = 'Valid-from year must be a four-digit year.',
      );
      return null;
    }
    if (_cardPinCtrl.text.isNotEmpty &&
        !RegExp(r'^\d{4,12}$').hasMatch(_cardPinCtrl.text.trim())) {
      setState(() => _errorMessage = 'PIN must be 4-12 digits.');
      return null;
    }
    return rust.CardData(
      cardholderName: _cardholderCtrl.text.trim(),
      number: number,
      expMonth: month,
      expYear: year,
      code: _cardCodeCtrl.text.trim(),
      brand: _brandCtrl.text.trim().isEmpty ? null : _brandCtrl.text.trim(),
      pin: _cardPinCtrl.text.trim().isEmpty ? null : _cardPinCtrl.text.trim(),
      validFromMonth: validFromMonth,
      validFromYear: validFromYear,
      cardType: _cardType.isEmpty ? null : _cardType,
      // A linked identity wins over inline fields: the user chose a record to
      // be the single source of truth for the address.
      billingIdentityUuid: _billingIdentity?.uuid,
      billingAddressLine1: _blankToNull(_billingLine1Ctrl.text),
      billingAddressLine2: _blankToNull(_billingLine2Ctrl.text),
      billingCity: _blankToNull(_billingCityCtrl.text),
      billingRegion: _blankToNull(_billingRegionCtrl.text),
      billingPostalCode: _blankToNull(_billingPostalCtrl.text),
      billingCountry: _blankToNull(_billingCountryCtrl.text),
    );
  }

  static String? _blankToNull(String value) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  rust.CardData? _buildInlineIdentityCard() {
    if (!_hasInlineIdentityCard) return null;
    final number = _identityCardNumberCtrl.text.replaceAll(
      RegExp(r'[\s-]'),
      '',
    );
    if (number.isEmpty &&
        _identityCardholderCtrl.text.isEmpty &&
        _identityCardCodeCtrl.text.isEmpty) {
      return null;
    }
    if (number.isEmpty) {
      setState(() => _errorMessage = 'Profile card number is required.');
      return null;
    }
    if (!RegExp(r'^\d{12,19}$').hasMatch(number)) {
      setState(
        () => _errorMessage = 'Profile card number must be 12-19 digits.',
      );
      return null;
    }
    final month = int.tryParse(_identityExpMonthCtrl.text.trim());
    if (_identityExpMonthCtrl.text.trim().isNotEmpty &&
        (month == null || month < 1 || month > 12)) {
      setState(() => _errorMessage = 'Profile card expiry month must be 1-12.');
      return null;
    }
    final year = int.tryParse(_identityExpYearCtrl.text.trim());
    if (_identityExpYearCtrl.text.trim().isNotEmpty &&
        (year == null || year < 1000 || year > 9999)) {
      setState(
        () => _errorMessage =
            'Profile card expiry year must be a four-digit year.',
      );
      return null;
    }
    if (_identityCardCodeCtrl.text.isNotEmpty &&
        !RegExp(r'^\d{3,4}$').hasMatch(_identityCardCodeCtrl.text.trim())) {
      setState(
        () => _errorMessage = 'Profile card security code must be 3-4 digits.',
      );
      return null;
    }
    return rust.CardData(
      cardholderName: _identityCardholderCtrl.text.trim(),
      number: number,
      expMonth: month,
      expYear: year,
      code: _identityCardCodeCtrl.text.trim(),
      brand: _identityCardBrandCtrl.text.trim().isEmpty
          ? null
          : _identityCardBrandCtrl.text.trim(),
    );
  }

  /// Validates and constructs an `IdentityData`.
  rust.IdentityData _buildIdentity() {
    final existing = _existingRecord?.identity;
    final emailList = _emailControllers
        .map((c) => c.text.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    String defaultEmail = '';
    if (emailList.isNotEmpty) {
      if (_defaultEmailIndex >= 0 &&
          _defaultEmailIndex < _emailControllers.length) {
        final chosen = _emailControllers[_defaultEmailIndex].text.trim();
        defaultEmail = chosen.isNotEmpty ? chosen : emailList.first;
      } else {
        defaultEmail = emailList.first;
      }
    }

    final phoneList = _phoneControllers
        .map((c) => c.text.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    String defaultPhone = '';
    if (phoneList.isNotEmpty) {
      if (_defaultPhoneIndex >= 0 &&
          _defaultPhoneIndex < _phoneControllers.length) {
        final chosen = _phoneControllers[_defaultPhoneIndex].text.trim();
        defaultPhone = chosen.isNotEmpty ? chosen : phoneList.first;
      } else {
        defaultPhone = phoneList.first;
      }
    }

    return rust.IdentityData(
      email: defaultEmail,
      emails: emailList,
      prefix: existing?.prefix ?? '',
      fullName: _fullNameCtrl.text.trim(),
      givenName: existing?.givenName ?? '',
      middleName: existing?.middleName ?? '',
      familyName: existing?.familyName ?? '',
      streetAddress: _streetCtrl.text.trim(),
      extendedAddress: existing?.extendedAddress ?? '',
      fullAddress: existing != null && existing.fullAddress.isNotEmpty
          ? existing.fullAddress
          : _streetCtrl.text.trim(),
      locality: _cityCtrl.text.trim(),
      region: _regionCtrl.text.trim(),
      country: _countryCtrl.text.trim(),
      postalCode: _postalCodeCtrl.text.trim(),
      phone: defaultPhone,
      phones: phoneList,
      company: _companyCtrl.text.trim(),
      ssn: _ssnCtrl.text.trim(),
      passportNumber: _passportCtrl.text.trim(),
      licenseNumber: _licenseCtrl.text.trim(),
      linkedCardUuid: _identityLinkedCard?.uuid,
      dateOfBirth: _blankToNull(_dobCtrl.text),
      gender: _blankToNull(_genderCtrl.text),
      pronouns: _blankToNull(_pronounsCtrl.text),
      passportIssuingCountry: _blankToNull(_passportCountryCtrl.text),
      passportIssuingAuthority: _blankToNull(_passportAuthorityCtrl.text),
      passportIssueDate: _blankToNull(_passportIssueCtrl.text),
      passportExpiryDate: _blankToNull(_passportExpiryCtrl.text),
      licenseIssuingRegion: _blankToNull(_licenceRegionCtrl.text),
      licenseIssueDate: _blankToNull(_licenceIssueCtrl.text),
      licenseExpiryDate: _blankToNull(_licenceExpiryCtrl.text),
      taxId: _blankToNull(_taxIdCtrl.text),
      emergencyContactName: _blankToNull(_emergencyNameCtrl.text),
      emergencyContactRelationship: _blankToNull(_emergencyRelationCtrl.text),
      emergencyContactPhone: _blankToNull(_emergencyPhoneCtrl.text),
    );
  }

  /// Loads the folder tree for the picker. Best-effort: a failure simply
  /// leaves the picker empty.
  ///
  /// Every record lives in a folder, so a null (or vanished) folder selection
  /// falls back to the default — the starred folder, else the oldest.
  Future<void> _loadFolders() async {
    try {
      final folders = await VaultService.instance.listFolders();
      if (!mounted) return;
      setState(() {
        _folders = folders;
        final valid =
            _folderUuid != null && folders.any((f) => f.uuid == _folderUuid);
        if (!valid) _folderUuid = defaultFolderUuid(folders);
      });
    } catch (_) {
      // A v1 vault (or a failed read) leaves the picker unusable, not the form.
    }
  }

  /// Resolves a stored billing-identity UUID to a list row for the picker.
  Future<void> _resolveBillingIdentity(String uuid) async {
    try {
      final records = await VaultService.instance.listRecords();
      if (!mounted) return;
      final found = records.where((r) => r.uuid == uuid);
      if (found.isNotEmpty) {
        setState(() => _billingIdentity = found.first);
      }
    } catch (_) {}
  }

  /// Picks an identity record whose address fields serve as this card's
  /// billing address.
  Future<void> _pickBillingIdentity() async {
    final records = await VaultService.instance.listRecords();
    if (!mounted) return;
    final identities = records
        .where((r) => r.recordType == 'identity')
        .toList();
    final picked = await showDialog<rust.RecordListItem>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Billing address from'),
        children: [
          if (identities.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('No identity records in this vault yet.'),
            ),
          for (final identity in identities)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(identity),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.person_outline),
                title: Text(identity.title),
                subtitle: identity.username.isEmpty
                    ? null
                    : Text(identity.username),
              ),
            ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _billingIdentity = picked);
  }

  /// Adds a file to the record's attachment list. The core enforces the size
  /// cap; this only keeps obviously wrong picks out of the way.
  Future<void> _addAttachment() async {
    if (widget.uuid == null) {
      setState(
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
          setState(() => _errorMessage = 'That file could not be found.');
          return;
        }
        final len = await ioFile.length();
        if (len > 10 * 1024 * 1024) {
          setState(() => _errorMessage = 'Attachment exceeds the 10 MB limit.');
          return;
        }
        if (len == 0) {
          setState(() => _errorMessage = 'Attachment cannot be empty.');
          return;
        }
        bytes = await ioFile.readAsBytes();
      } else if (file.bytes != null) {
        if (file.bytes!.length > 10 * 1024 * 1024) {
          setState(() => _errorMessage = 'Attachment exceeds the 10 MB limit.');
          return;
        }
        if (file.bytes!.isEmpty) {
          setState(() => _errorMessage = 'Attachment cannot be empty.');
          return;
        }
        bytes = file.bytes!;
      }
      if (bytes == null) {
        setState(() => _errorMessage = 'That file could not be read.');
        return;
      }
      setState(() => _attachmentBusy = true);
      final info = await VaultService.instance.addAttachment(
        uuid: widget.uuid!,
        filename: file.name,
        mime: _mimeForFile(file.name),
        data: bytes,
      );
      if (!mounted) return;
      setState(() => _attachments = [..._attachments, info]);
    } on VaultError catch (e) {
      if (mounted) setState(() => _errorMessage = e.userMessage);
    } catch (_) {
      if (mounted) {
        setState(() => _errorMessage = 'Could not attach that file.');
      }
    } finally {
      if (mounted) setState(() => _attachmentBusy = false);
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
      setState(
        () => _attachments = _attachments
            .where((a) => a.aid != info.aid)
            .toList(),
      );
    } on VaultError catch (e) {
      if (mounted) setState(() => _errorMessage = e.userMessage);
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
      if (mounted) setState(() => _errorMessage = e.userMessage);
    } catch (_) {
      if (mounted) {
        setState(() => _errorMessage = 'Could not open that attachment.');
      }
    }
  }

  /// A best-effort MIME type from the file name — the core stores whatever it
  /// is told, so the picker gets the common cases right and defaults to a
  /// generic binary type.
  static String _mimeForFile(String name) {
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

  /// The URI rows, dropping blanks and rejecting a regex row that will not
  /// compile.
  List<rust.RecordUri>? _buildUris() {
    final out = <rust.RecordUri>[];
    for (final row in _uris) {
      final uri = row.uri.trim();
      if (uri.isEmpty) continue;
      if (row.matchMode == 'regex' && row.pattern.trim().isEmpty) {
        setState(
          () => _errorMessage = 'A regular-expression URI needs a pattern.',
        );
        return null;
      }
      out.add(
        rust.RecordUri(
          uri: uri,
          matchMode: row.matchMode,
          pattern: row.matchMode == 'regex' ? row.pattern.trim() : '',
        ),
      );
    }
    return out;
  }

  Future<void> _save() async {
    if (_saving) return;
    if (widget.uuid != null && _existingRecord == null) {
      // Never reach `_existingRecord!` with no record: the load failed (or
      // has not finished), so tell the user instead of throwing.
      setState(
        () => _errorMessage = _loadFailed
            ? 'This record could not be loaded, so it cannot be saved.'
            : 'This record is still loading — try again in a moment.',
      );
      return;
    }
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
    // A card or identity never gains an authenticator here; for logins the field
    // is validated through the Rust parser so the message the user sees comes
    // from the same code that will later generate the codes.
    // Claim the save before the first await (the TOTP parser): a second tap
    // during that window must not start a second write. Every validation
    // exit below releases the claim; the write paths keep it until the
    // finally at the end.
    setState(() {
      _saving = true;
      _errorMessage = null;
    });
    String? totpValue;
    if (!_isCard && !_isIdentity) {
      final input = _totpCtrl.text.trim();
      if (_isAuthenticator && input.isEmpty) {
        setState(() {
          _saving = false;
          _errorMessage = 'An authenticator needs its key.';
        });
        return;
      }
      if (input.isNotEmpty) {
        final setup = await TotpService.instance.parseSetup(input);
        // Auto-lock or a back gesture can dispose the form mid-parse; the
        // validation exits below all touch state, so bail before them.
        if (!mounted) return;
        if (!setup.valid) {
          setState(() {
            _saving = false;
            _errorMessage = setup.error;
          });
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
    final uris = (_isAuthenticator || _isTypedNonLogin)
        ? <rust.RecordUri>[]
        : _buildUris();
    if (uris == null) {
      setState(() => _saving = false);
      return;
    }
    final card = _isCard
        ? _buildCard()
        : (_isIdentity && _hasInlineIdentityCard
              ? _buildInlineIdentityCard()
              : null);
    if (_isCard && card == null) {
      setState(() => _saving = false);
      return;
    }
    if (_isIdentity &&
        _hasInlineIdentityCard &&
        card == null &&
        _errorMessage != null) {
      setState(() => _saving = false);
      return;
    }
    final identity = _isIdentity ? _buildIdentity() : null;
    if (_kind == _RecordKind.sshKey && _sshPrivateKeyCtrl.text.trim().isEmpty) {
      setState(() {
        _saving = false;
        _errorMessage = 'A private key is required.';
      });
      return;
    }
    if (_kind == _RecordKind.wifi && _wifiSsidCtrl.text.trim().isEmpty) {
      setState(() {
        _saving = false;
        _errorMessage = 'A network name is required.';
      });
      return;
    }
    // Every record lives in a folder, and the Rust core refuses a folder it
    // does not hold. Re-check the selection at write time: a null means the
    // earlier read failed, and a folder deleted while this form was open
    // would be rejected as dangling — both fall back to the default, or
    // explain themselves rather than write a root record.
    try {
      final folders = await VaultService.instance.listFolders();
      if (!mounted) return;
      final stillValid =
          _folderUuid != null && folders.any((f) => f.uuid == _folderUuid);
      if (!stillValid) {
        final resolved = defaultFolderUuid(folders);
        if (resolved == null) {
          setState(() {
            _saving = false;
            _errorMessage =
                'Your vault has no folder to file this in. '
                'Create one and try again.';
          });
          return;
        }
        setState(() => _folderUuid = resolved);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _errorMessage =
            'Your folders could not be loaded, so this cannot be '
            'filed. Try again in a moment.';
      });
      return;
    }

    final recordType = switch (_kind) {
      _RecordKind.login => rust.RecordType.login,
      _RecordKind.card => rust.RecordType.card,
      _RecordKind.identity => rust.RecordType.identity,
      _RecordKind.authenticator => rust.RecordType.authenticator,
      _RecordKind.secureNote => rust.RecordType.secureNote,
      _RecordKind.sshKey => rust.RecordType.sshKey,
      _RecordKind.wifi => rust.RecordType.wifi,
      _RecordKind.database => rust.RecordType.database,
      _RecordKind.apiCredential => rust.RecordType.apiCredential,
      _RecordKind.passkey => rust.RecordType.passkey,
    };
    final secureNote = _kind == _RecordKind.secureNote
        ? rust.SecureNoteData(
            body: _secureNoteBodyCtrl.text,
            format: 'plaintext',
          )
        : null;
    final sshKey = _kind == _RecordKind.sshKey
        ? rust.SshKeyData(
            privateKey: _sshPrivateKeyCtrl.text,
            publicKey: _sshPublicKeyCtrl.text.trim().isEmpty
                ? null
                : _sshPublicKeyCtrl.text,
            comment: _sshCommentCtrl.text.trim().isEmpty
                ? null
                : _sshCommentCtrl.text,
            passphrase: _sshPassphraseCtrl.text.isEmpty
                ? null
                : _sshPassphraseCtrl.text,
          )
        : null;
    final wifi = _kind == _RecordKind.wifi
        ? rust.WifiData(
            ssid: _wifiSsidCtrl.text.trim(),
            security: _wifiSecurityCtrl.text.trim(),
            password: _wifiPasswordCtrl.text.isEmpty
                ? null
                : _wifiPasswordCtrl.text,
            hidden: _wifiHidden,
            identity: _wifiIdentityCtrl.text.trim().isEmpty
                ? null
                : _wifiIdentityCtrl.text,
            eapMethod: _wifiEapCtrl.text.trim().isEmpty
                ? null
                : _wifiEapCtrl.text,
          )
        : null;
    final database = _kind == _RecordKind.database
        ? rust.DatabaseData(
            engine: _databaseEngineCtrl.text.trim(),
            host: _databaseHostCtrl.text.trim().isEmpty
                ? null
                : _databaseHostCtrl.text.trim(),
            port: int.tryParse(_databasePortCtrl.text.trim()),
            database: _databaseNameCtrl.text.trim().isEmpty
                ? null
                : _databaseNameCtrl.text.trim(),
            username: _databaseUserCtrl.text.trim().isEmpty
                ? null
                : _databaseUserCtrl.text.trim(),
            password: _databasePasswordCtrl.text.isEmpty
                ? null
                : _databasePasswordCtrl.text,
            connectionString: _databaseConnectionCtrl.text.isEmpty
                ? null
                : _databaseConnectionCtrl.text,
            options: const [],
          )
        : null;
    final apiCredential = _kind == _RecordKind.apiCredential
        ? rust.ApiCredentialData(
            authType: _apiAuthTypeCtrl.text.trim(),
            baseUrl: _apiBaseUrlCtrl.text.trim().isEmpty
                ? null
                : _apiBaseUrlCtrl.text.trim(),
            keyName: _apiKeyNameCtrl.text.trim().isEmpty
                ? null
                : _apiKeyNameCtrl.text.trim(),
            keyValue: _apiKeyValueCtrl.text.isEmpty
                ? null
                : _apiKeyValueCtrl.text,
            token: _apiTokenCtrl.text.isEmpty ? null : _apiTokenCtrl.text,
            username: _apiUsernameCtrl.text.trim().isEmpty
                ? null
                : _apiUsernameCtrl.text.trim(),
            password: _apiPasswordCtrl.text.isEmpty
                ? null
                : _apiPasswordCtrl.text,
            scopes: const [],
          )
        : null;

    try {
      if (widget.uuid == null) {
        await VaultService.instance.addRecord(
          rust.NewRecord(
            title: _titleCtrl.text.trim(),
            username: _isCard || _isAuthenticator || _isIdentity
                ? ''
                : _usernameCtrl.text.trim(),
            password: _isCard || _isAuthenticator || _isIdentity
                ? ''
                : _passwordCtrl.text,
            // A card or identity's `url` is a display convenience; matching runs off `uris`.
            url: uris.isNotEmpty ? uris.first.uri : null,
            notes: _notesCtrl.text.trim().isEmpty
                ? null
                : _notesCtrl.text.trim(),
            totpSecret: totpValue,
            tags: const [],
            recordType: recordType,
            card: card,
            identity: identity,
            secureNote: secureNote,
            sshKey: sshKey,
            wifi: wifi,
            database: database,
            apiCredential: apiCredential,
            uris: uris,
            folderUuid: _folderUuid,
          ),
        );
      } else {
        final existing = _existingRecord!;
        await VaultService.instance.updateRecord(
          rust.Record(
            uuid: existing.uuid,
            title: _titleCtrl.text.trim(),
            username: _isCard || _isAuthenticator || _isIdentity
                ? ''
                : _usernameCtrl.text.trim(),
            password: _isCard || _isAuthenticator || _isIdentity
                ? ''
                : _passwordCtrl.text,
            url: uris.isNotEmpty ? uris.first.uri : null,
            notes: _notesCtrl.text.trim().isEmpty
                ? null
                : _notesCtrl.text.trim(),
            totpSecret: _isCard || _isIdentity
                ? existing.totpSecret
                : totpValue,
            tags: existing.tags,
            createdAt: existing.createdAt,
            updatedAt: existing.updatedAt,
            recordType: recordType,
            identity: identity,
            secureNote: secureNote,
            sshKey: sshKey,
            wifi: wifi,
            database: database,
            apiCredential: apiCredential,
            card: card,
            uris: uris,
            // The credential payload and every value the editor does not
            // model ride through unchanged. `update_record` writes exactly
            // what it is handed, so omitting `passkey` here would destroy a
            // credential's private key on save — and the same goes for the
            // login's second password, password history, custom fields and
            // the favourite/archived flags.
            login: existing.login,
            passkey: existing.passkey,
            customFields: existing.customFields,
            securityQuestions: existing.securityQuestions,
            passwordHistory: existing.passwordHistory,
            linkedRecords: existing.linkedRecords,
            favorite: existing.favorite,
            archived: existing.archived,
            // Attachment refs ride through the edit unchanged; the bytes are
            // owned by the attachment APIs.
            attachments: _attachments,
            folderUuid: _folderUuid,
          ),
        );
      }
      final records = await VaultService.instance.listRecords();
      if (!mounted) {
        // Disposed mid-save (auto-lock, back gesture): the write already
        // landed — never touch state on a dead widget.
        return;
      }
      ref.read(recordsProvider.notifier).state = records;
      _markClean();
      if (widget.onSaved != null) {
        widget.onSaved!(widget.uuid);
      } else {
        Navigator.of(context).pop();
      }
    } on VaultError catch (e) {
      if (mounted) setState(() => _errorMessage = e.userMessage);
    } catch (_) {
      if (mounted) {
        setState(() => _errorMessage = 'Could not save this record.');
      }
    } finally {
      // A `return` inside the try (disposed mid-save) still runs this, so the
      // mounted check is what keeps it from throwing after dispose.
      if (mounted) setState(() => _saving = false);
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
    setState(() {
      _saving = true;
      _errorMessage = null;
    });
    if (input.isEmpty) {
      setState(() {
        _saving = false;
        _errorMessage = 'An authenticator needs its key.';
      });
      return;
    }
    final setup = await TotpService.instance.parseSetup(input);
    if (!mounted) return;
    if (!setup.valid) {
      setState(() {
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
      setState(() => _saving = false);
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
      setState(() => _saving = true);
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
      if (mounted) setState(() => _errorMessage = e.userMessage);
    } catch (_) {
      if (mounted) {
        setState(() => _errorMessage = 'Could not save this record.');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Confirms before a back gesture throws away unsaved edits.
  Future<void> _onPopInvoked(bool didPop, Object? result) async {
    if (didPop || !mounted) return;
    final discard = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Discard changes?'),
        content: const Text('Your edits to this entry have not been saved.'),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.pop(ctx, false),
            icon: const Icon(Icons.edit_outlined, size: 18),
            label: const Text('Keep', maxLines: 1, softWrap: false),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.delete_outline_rounded, size: 18),
            label: const Text('Discard', maxLines: 1, softWrap: false),
          ),
        ],
      ),
    );
    if (discard == true && mounted) Navigator.of(context).pop();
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

  Widget _buildMacosUiRefEditor(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final accent = MacosUiTokens.accent(isDark);
    final isNew = widget.uuid == null;

    final String kindTitle = switch (_kind) {
      _RecordKind.login => 'Login',
      _RecordKind.card => 'Payment Card',
      _RecordKind.identity => 'Identity',
      _RecordKind.authenticator => 'Authenticator',
      _RecordKind.secureNote => 'Secure Note',
      _RecordKind.sshKey => 'SSH Key',
      _RecordKind.wifi => 'Wi-Fi',
      _RecordKind.database => 'Database',
      _RecordKind.apiCredential => 'API Key',
      _RecordKind.passkey => 'Passkey',
    };
    final heading = isNew ? 'New $kindTitle' : 'Edit $kindTitle';

    void handleCancel() {
      if (widget.onCancelled != null) {
        widget.onCancelled!();
      } else {
        Navigator.of(context).maybePop();
      }
    }

    Widget fieldInput({
      required TextEditingController controller,
      required String hint,
      bool obscure = false,
      bool mono = false,
      int maxLines = 1,
      TextInputType? keyboardType,
      Widget? trailing,
    }) {
      final isMulti = maxLines > 1;
      return Container(
        decoration: BoxDecoration(
          color: isDark
              ? Colors.white.withValues(alpha: 0.06)
              : Colors.white.withValues(alpha: 0.78),
          borderRadius: AppRadius.radiusSm,
          border: Border.all(
            color: isDark
                ? Colors.white.withValues(alpha: 0.14)
                : Colors.black.withValues(alpha: 0.11),
          ),
        ),
        padding: EdgeInsets.symmetric(
          horizontal: 14,
          vertical: isMulti ? 10 : 0,
        ),
        child: Row(
          crossAxisAlignment: isMulti
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                obscureText: obscure,
                maxLines: obscure ? 1 : maxLines,
                keyboardType: keyboardType,
                style: TextStyle(
                  fontSize: 13.5,
                  fontFamily: mono ? 'Menlo' : null,
                  color: scheme.onSurface,
                ),
                decoration: InputDecoration(
                  hintText: hint,
                  hintStyle: TextStyle(
                    fontSize: 13.5,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
                  ),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  disabledBorder: InputBorder.none,
                  errorBorder: InputBorder.none,
                  focusedErrorBorder: InputBorder.none,
                  filled: false,
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(
                    vertical: isMulti ? 2 : 10,
                  ),
                ),
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 6), trailing],
          ],
        ),
      );
    }

    Widget circleAction({
      required IconData icon,
      required String tooltip,
      required VoidCallback onTap,
    }) {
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
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                borderRadius: AppRadius.radiusSm,
                color: MacosUiTokens.pillFill(isDark),
                border: Border.all(color: MacosUiTokens.paneBorder(isDark)),
              ),
              child: Icon(icon, size: 15, color: scheme.onSurface),
            ),
          ),
        ),
      );
    }

    Widget flatRow({
      required String label,
      required Widget child,
      bool showDivider = true,
      bool topAlign = false,
    }) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final stack = constraints.maxWidth < 420;
          return Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: showDivider
                ? BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: MacosUiTokens.hairline(isDark)),
                    ),
                  )
                : null,
            child: stack
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 6),
                      child,
                    ],
                  )
                : Row(
                    crossAxisAlignment: topAlign
                        ? CrossAxisAlignment.start
                        : CrossAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 112,
                        child: Padding(
                          padding: EdgeInsets.only(top: topAlign ? 8 : 0),
                          child: Text(
                            label,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w400,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: child),
                    ],
                  ),
          );
        },
      );
    }

    Widget typeChip(_RecordKind k, IconData icon, String label) {
      final selected = _kind == k;
      return Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => setState(() => _kind = k),
          borderRadius: BorderRadius.circular(AppRadius.sm),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 130),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: selected
                  ? MacosUiTokens.selectedPillFill(isDark)
                  : MacosUiTokens.pillFill(isDark),
              borderRadius: BorderRadius.circular(AppRadius.sm),
              border: Border.all(
                color: selected ? accent : MacosUiTokens.paneBorder(isDark),
                width: selected ? 1.4 : 1.0,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 14,
                  color: selected ? accent : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected ? accent : scheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final folderName = _folders
        .where((f) => f.uuid == _folderUuid)
        .map((f) => f.name)
        .firstOrNull;

    // Ensure Login has at least 1 URI row for direct editing.
    if (_kind == _RecordKind.login && _uris.isEmpty) {
      _uris.add(_UriRow(uri: '', matchMode: 'domain', pattern: ''));
    }
    if (_kind == _RecordKind.identity && _emailControllers.isEmpty) {
      _emailControllers.add(TextEditingController());
    }
    if (_kind == _RecordKind.identity && _phoneControllers.isEmpty) {
      _phoneControllers.add(TextEditingController());
    }

    final editorBody = Material(
      color: Colors.transparent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header: New/Edit Title + Cancel glass pill + Save blue pill
          Padding(
            padding: const EdgeInsets.fromLTRB(26, 18, 26, 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    heading,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.3,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                MacosGlassPillButton(
                  label: 'Cancel',
                  onPressed: _saving ? null : handleCancel,
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: (_saving || _loadFailed) ? null : _save,
                  style: FilledButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: AppPalette.on(accent),
                    shape: const RoundedRectangleBorder(
                      borderRadius: AppRadius.radiusSm,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 10,
                    ),
                    minimumSize: const Size(0, 36),
                  ),
                  child: _saving
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: RoundedSpinner(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text(
                          'Save',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
              ],
            ),
          ),

          if (_errorMessage != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(26, 0, 26, 8),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: scheme.error.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(
                    color: scheme.error.withValues(alpha: 0.3),
                  ),
                ),
                child: Text(
                  _errorMessage!,
                  style: TextStyle(fontSize: 12.5, color: scheme.error),
                ),
              ),
            ),

          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(26, 4, 26, 28),
              children: [
                if (isNew) ...[
                  Wrap(
                    spacing: 7,
                    runSpacing: 7,
                    children: [
                      typeChip(_RecordKind.login, Icons.key_rounded, 'Login'),
                      typeChip(
                        _RecordKind.card,
                        CupertinoIcons.creditcard,
                        'Payment Card',
                      ),
                      typeChip(
                        _RecordKind.identity,
                        CupertinoIcons.person_crop_rectangle,
                        'Identity',
                      ),
                      typeChip(
                        _RecordKind.authenticator,
                        CupertinoIcons.timer,
                        'Authenticator',
                      ),
                      typeChip(_RecordKind.wifi, CupertinoIcons.wifi, 'Wi-Fi'),
                      typeChip(
                        _RecordKind.sshKey,
                        CupertinoIcons.chevron_left_slash_chevron_right,
                        'SSH Key',
                      ),
                      typeChip(
                        _RecordKind.apiCredential,
                        CupertinoIcons.slider_horizontal_3,
                        'API Key',
                      ),
                      typeChip(
                        _RecordKind.secureNote,
                        CupertinoIcons.doc_text,
                        'Secure Note',
                      ),
                      typeChip(
                        _RecordKind.database,
                        CupertinoIcons.cube_box,
                        'Database',
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                ],

                // Title
                flatRow(
                  label: 'Title',
                  child: fieldInput(
                    controller: _titleCtrl,
                    hint: 'e.g. GitHub, Production Server',
                  ),
                ),

                // Folder pill
                flatRow(
                  label: 'Folder',
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: PopupMenuButton<String?>(
                      tooltip: 'Choose folder',
                      onSelected: (val) => setState(() => _folderUuid = val),
                      itemBuilder: (ctx) => [
                        const PopupMenuItem<String?>(
                          value: null,
                          child: Text('No folder'),
                        ),
                        for (final f in _folders)
                          PopupMenuItem<String?>(
                            value: f.uuid,
                            child: Text(f.name),
                          ),
                      ],
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: MacosUiTokens.selectedPillFill(isDark),
                          borderRadius: BorderRadius.circular(AppRadius.sm),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              folderName ?? 'Personal',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: accent,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(
                              CupertinoIcons.chevron_down,
                              size: 11,
                              color: accent,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

                // Type-specific fields
                if (_kind == _RecordKind.login) ...[
                  flatRow(
                    label: 'Username',
                    child: fieldInput(
                      controller: _usernameCtrl,
                      hint: 'email@example.com or username',
                    ),
                  ),
                  flatRow(
                    label: 'Password',
                    child: Row(
                      children: [
                        Expanded(
                          child: fieldInput(
                            controller: _passwordCtrl,
                            hint: 'Enter password',
                            obscure: _obscurePassword,
                            mono: !_obscurePassword,
                          ),
                        ),
                        const SizedBox(width: 8),
                        circleAction(
                          icon: _obscurePassword
                              ? CupertinoIcons.eye
                              : CupertinoIcons.eye_slash,
                          tooltip: _obscurePassword
                              ? 'Show password'
                              : 'Hide password',
                          onTap: () => setState(
                            () => _obscurePassword = !_obscurePassword,
                          ),
                        ),
                        const SizedBox(width: 6),
                        circleAction(
                          icon: CupertinoIcons.sparkles,
                          tooltip: 'Generate strong password',
                          onTap: () async {
                            final generated = await VaultService.instance
                                .generatePassword(
                                  const rust.PasswordGeneratorOptions(
                                    length: 20,
                                    useUppercase: true,
                                    useLowercase: true,
                                    useDigits: true,
                                    useSymbols: true,
                                    excludeAmbiguous: false,
                                  ),
                                );
                            if (!mounted) return;
                            setState(() {
                              _passwordCtrl.text = generated;
                              _obscurePassword = false;
                            });
                          },
                        ),
                      ],
                    ),
                  ),
                  flatRow(
                    label: 'Website',
                    child: Container(
                      decoration: BoxDecoration(
                        color: isDark
                            ? Colors.white.withValues(alpha: 0.06)
                            : Colors.white.withValues(alpha: 0.78),
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        border: Border.all(
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.14)
                              : Colors.black.withValues(alpha: 0.11),
                        ),
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: TextFormField(
                        key: ValueKey('macos_uri_${widget.uuid ?? "new"}'),
                        initialValue: _uris.first.uri,
                        keyboardType: TextInputType.url,
                        onChanged: (v) => _uris.first.uri = v,
                        style: TextStyle(
                          fontSize: 13.5,
                          color: scheme.onSurface,
                        ),
                        decoration: InputDecoration(
                          hintText: 'https://github.com',
                          hintStyle: TextStyle(
                            fontSize: 13.5,
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.65,
                            ),
                          ),
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          filled: false,
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 10,
                          ),
                        ),
                      ),
                    ),
                  ),
                  flatRow(
                    label: '2FA Secret',
                    child: fieldInput(
                      controller: _totpCtrl,
                      hint: 'Base32 secret or otpauth:// URI (optional)',
                      mono: true,
                    ),
                  ),
                ] else if (_kind == _RecordKind.card) ...[
                  flatRow(
                    label: 'Cardholder',
                    child: fieldInput(
                      controller: _cardholderCtrl,
                      hint: 'Name on card',
                    ),
                  ),
                  flatRow(
                    label: 'Card number',
                    child: fieldInput(
                      controller: _cardNumberCtrl,
                      hint: '1234 5678 9012 3456',
                      mono: true,
                      keyboardType: TextInputType.number,
                    ),
                  ),
                  flatRow(
                    label: 'Brand',
                    child: fieldInput(
                      controller: _brandCtrl,
                      hint: 'Visa, Mastercard, Amex',
                    ),
                  ),
                  flatRow(
                    label: 'Expiry',
                    child: Row(
                      children: [
                        Expanded(
                          child: fieldInput(
                            controller: _expMonthCtrl,
                            hint: 'MM',
                            keyboardType: TextInputType.number,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: fieldInput(
                            controller: _expYearCtrl,
                            hint: 'YYYY',
                            keyboardType: TextInputType.number,
                          ),
                        ),
                      ],
                    ),
                  ),
                  flatRow(
                    label: 'CVV / PIN',
                    child: Row(
                      children: [
                        Expanded(
                          child: fieldInput(
                            controller: _cardCodeCtrl,
                            hint: 'CVV',
                            obscure: _obscureCode,
                            mono: true,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: fieldInput(
                            controller: _cardPinCtrl,
                            hint: 'PIN (optional)',
                            obscure: _obscurePin,
                            mono: true,
                          ),
                        ),
                        const SizedBox(width: 6),
                        circleAction(
                          icon: _obscureCode
                              ? CupertinoIcons.eye
                              : CupertinoIcons.eye_slash,
                          tooltip: 'Toggle CVV/PIN visibility',
                          onTap: () => setState(() {
                            _obscureCode = !_obscureCode;
                            _obscurePin = _obscureCode;
                          }),
                        ),
                      ],
                    ),
                  ),
                  flatRow(
                    label: 'Billing identity',
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: MacosGlassPillButton(
                        label: _billingIdentity?.title ?? 'Link Identity',
                        icon: CupertinoIcons.person_crop_rectangle,
                        onPressed: _pickBillingIdentity,
                      ),
                    ),
                  ),
                ] else if (_kind == _RecordKind.identity) ...[
                  flatRow(
                    label: 'Full name',
                    child: fieldInput(
                      controller: _fullNameCtrl,
                      hint: 'Jane Doe',
                    ),
                  ),
                  flatRow(
                    label: 'Email',
                    child: fieldInput(
                      controller: _emailControllers.first,
                      hint: 'jane@example.com',
                      keyboardType: TextInputType.emailAddress,
                    ),
                  ),
                  flatRow(
                    label: 'Phone',
                    child: fieldInput(
                      controller: _phoneControllers.first,
                      hint: '+1 555 0100',
                      keyboardType: TextInputType.phone,
                    ),
                  ),
                  flatRow(
                    label: 'Company',
                    child: fieldInput(
                      controller: _companyCtrl,
                      hint: 'Organization (optional)',
                    ),
                  ),
                  flatRow(
                    label: 'Street',
                    child: fieldInput(
                      controller: _streetCtrl,
                      hint: 'Street address',
                    ),
                  ),
                  flatRow(
                    label: 'City / Region',
                    child: Row(
                      children: [
                        Expanded(
                          child: fieldInput(
                            controller: _cityCtrl,
                            hint: 'City',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: fieldInput(
                            controller: _regionCtrl,
                            hint: 'State / Region',
                          ),
                        ),
                      ],
                    ),
                  ),
                  flatRow(
                    label: 'Postal / Country',
                    child: Row(
                      children: [
                        Expanded(
                          child: fieldInput(
                            controller: _postalCodeCtrl,
                            hint: 'Postal code',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: fieldInput(
                            controller: _countryCtrl,
                            hint: 'Country',
                          ),
                        ),
                      ],
                    ),
                  ),
                  flatRow(
                    label: 'Passport / ID',
                    child: Row(
                      children: [
                        Expanded(
                          child: fieldInput(
                            controller: _passportCtrl,
                            hint: 'Passport number',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: fieldInput(
                            controller: _licenseCtrl,
                            hint: 'Driver license',
                          ),
                        ),
                      ],
                    ),
                  ),
                ] else if (_kind == _RecordKind.authenticator) ...[
                  flatRow(
                    label: '2FA Secret',
                    child: fieldInput(
                      controller: _totpCtrl,
                      hint: 'Base32 secret or otpauth:// URI',
                      mono: true,
                    ),
                  ),
                ] else if (_kind == _RecordKind.sshKey) ...[
                  flatRow(
                    label: 'Private key',
                    topAlign: true,
                    child: fieldInput(
                      controller: _sshPrivateKeyCtrl,
                      hint: '-----BEGIN OPENSSH PRIVATE KEY-----',
                      mono: true,
                      maxLines: 5,
                    ),
                  ),
                  flatRow(
                    label: 'Public key',
                    child: fieldInput(
                      controller: _sshPublicKeyCtrl,
                      hint: 'ssh-ed25519 AAAAC3Nza…',
                      mono: true,
                    ),
                  ),
                  flatRow(
                    label: 'Comment',
                    child: fieldInput(
                      controller: _sshCommentCtrl,
                      hint: 'user@mac',
                    ),
                  ),
                  flatRow(
                    label: 'Passphrase',
                    child: Row(
                      children: [
                        Expanded(
                          child: fieldInput(
                            controller: _sshPassphraseCtrl,
                            hint: 'Optional passphrase',
                            obscure: _obscurePassword,
                            mono: !_obscurePassword,
                          ),
                        ),
                        const SizedBox(width: 8),
                        circleAction(
                          icon: _obscurePassword
                              ? CupertinoIcons.eye
                              : CupertinoIcons.eye_slash,
                          tooltip: 'Show/hide passphrase',
                          onTap: () => setState(
                            () => _obscurePassword = !_obscurePassword,
                          ),
                        ),
                      ],
                    ),
                  ),
                ] else if (_kind == _RecordKind.wifi) ...[
                  flatRow(
                    label: 'SSID',
                    child: fieldInput(
                      controller: _wifiSsidCtrl,
                      hint: 'Network name',
                    ),
                  ),
                  flatRow(
                    label: 'Security',
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final sec in const [
                          'WPA3',
                          'WPA2',
                          'WPA',
                          'WEP',
                          'Open',
                        ])
                          MacosChoiceChip(
                            label: sec,
                            selected:
                                _wifiSecurityCtrl.text.toUpperCase() ==
                                sec.toUpperCase(),
                            onTap: () =>
                                setState(() => _wifiSecurityCtrl.text = sec),
                          ),
                      ],
                    ),
                  ),
                  flatRow(
                    label: 'Password',
                    child: Row(
                      children: [
                        Expanded(
                          child: fieldInput(
                            controller: _wifiPasswordCtrl,
                            hint: 'Wi-Fi password',
                            obscure: _obscurePassword,
                            mono: !_obscurePassword,
                          ),
                        ),
                        const SizedBox(width: 8),
                        circleAction(
                          icon: _obscurePassword
                              ? CupertinoIcons.eye
                              : CupertinoIcons.eye_slash,
                          tooltip: 'Show/hide password',
                          onTap: () => setState(
                            () => _obscurePassword = !_obscurePassword,
                          ),
                        ),
                      ],
                    ),
                  ),
                  flatRow(
                    label: 'Hidden network',
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: AppSwitch(
                        value: _wifiHidden,
                        onChanged: (v) => setState(() => _wifiHidden = v),
                      ),
                    ),
                  ),
                ] else if (_kind == _RecordKind.database) ...[
                  flatRow(
                    label: 'Engine',
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final eng in const [
                          'PostgreSQL',
                          'MySQL',
                          'MongoDB',
                          'Redis',
                          'SQLite',
                        ])
                          MacosChoiceChip(
                            label: eng,
                            selected: _databaseEngineCtrl.text == eng,
                            onTap: () =>
                                setState(() => _databaseEngineCtrl.text = eng),
                          ),
                      ],
                    ),
                  ),
                  flatRow(
                    label: 'Host / Port',
                    child: Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: fieldInput(
                            controller: _databaseHostCtrl,
                            hint: 'db.internal',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: fieldInput(
                            controller: _databasePortCtrl,
                            hint: '5432',
                            keyboardType: TextInputType.number,
                          ),
                        ),
                      ],
                    ),
                  ),
                  flatRow(
                    label: 'Database',
                    child: fieldInput(
                      controller: _databaseNameCtrl,
                      hint: 'production',
                    ),
                  ),
                  flatRow(
                    label: 'Username',
                    child: fieldInput(
                      controller: _databaseUserCtrl,
                      hint: 'postgres',
                    ),
                  ),
                  flatRow(
                    label: 'Password',
                    child: Row(
                      children: [
                        Expanded(
                          child: fieldInput(
                            controller: _databasePasswordCtrl,
                            hint: 'Database password',
                            obscure: _obscurePassword,
                            mono: !_obscurePassword,
                          ),
                        ),
                        const SizedBox(width: 8),
                        circleAction(
                          icon: _obscurePassword
                              ? CupertinoIcons.eye
                              : CupertinoIcons.eye_slash,
                          tooltip: 'Show/hide password',
                          onTap: () => setState(
                            () => _obscurePassword = !_obscurePassword,
                          ),
                        ),
                      ],
                    ),
                  ),
                  flatRow(
                    label: 'Connection URI',
                    child: fieldInput(
                      controller: _databaseConnectionCtrl,
                      hint: 'postgres://user@host:5432/db',
                      mono: true,
                    ),
                  ),
                ] else if (_kind == _RecordKind.apiCredential) ...[
                  flatRow(
                    label: 'Auth type',
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final a in const ['bearer', 'api_key', 'basic'])
                          MacosChoiceChip(
                            label: a == 'api_key'
                                ? 'API Key'
                                : a == 'bearer'
                                ? 'Bearer'
                                : 'Basic',
                            selected: _apiAuthTypeCtrl.text == a,
                            onTap: () =>
                                setState(() => _apiAuthTypeCtrl.text = a),
                          ),
                      ],
                    ),
                  ),
                  flatRow(
                    label: 'Base URL',
                    child: fieldInput(
                      controller: _apiBaseUrlCtrl,
                      hint: 'https://api.example.com',
                      keyboardType: TextInputType.url,
                    ),
                  ),
                  flatRow(
                    label: 'Key / Token',
                    child: Row(
                      children: [
                        Expanded(
                          child: fieldInput(
                            controller: _apiAuthTypeCtrl.text == 'api_key'
                                ? _apiKeyValueCtrl
                                : _apiTokenCtrl,
                            hint: 'Secret token or API key',
                            obscure: _obscurePassword,
                            mono: !_obscurePassword,
                          ),
                        ),
                        const SizedBox(width: 8),
                        circleAction(
                          icon: _obscurePassword
                              ? CupertinoIcons.eye
                              : CupertinoIcons.eye_slash,
                          tooltip: 'Show/hide secret',
                          onTap: () => setState(
                            () => _obscurePassword = !_obscurePassword,
                          ),
                        ),
                      ],
                    ),
                  ),
                ] else if (_kind == _RecordKind.secureNote) ...[
                  flatRow(
                    label: 'Note',
                    topAlign: true,
                    child: fieldInput(
                      controller: _secureNoteBodyCtrl,
                      hint: 'Write your encrypted note…',
                      maxLines: 8,
                    ),
                  ),
                ],

                // Notes (for all types except SecureNote which already shows Note)
                if (_kind != _RecordKind.secureNote)
                  flatRow(
                    label: 'Notes',
                    topAlign: true,
                    showDivider: false,
                    child: fieldInput(
                      controller: _notesCtrl,
                      hint: 'Optional notes…',
                      maxLines: 3,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );

    if (widget.embedded) {
      return editorBody;
    }

    return Container(
      decoration: BoxDecoration(
        gradient: MacosUiTokens.windowBackdropGradient(isDark),
      ),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: MacosFloatingPane(child: editorBody),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEditor(BuildContext context) {
    final isMacos = isMacOSUi;
    if (isMacos) {
      return _buildMacosUiRefEditor(context);
    }

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primaryBlack = theme.colorScheme.primary;
    final onPrimaryBlack = theme.colorScheme.onPrimary;

    final isNew = widget.uuid == null;
    final String kindLabel = switch (_kind) {
      _RecordKind.card => 'card',
      _RecordKind.identity => 'identity',
      _RecordKind.authenticator => 'authenticator',
      _RecordKind.login => 'login',
      _RecordKind.secureNote => 'secure note',
      _RecordKind.sshKey => 'SSH key',
      _RecordKind.wifi => 'Wi-Fi',
      _RecordKind.database => 'database credential',
      _RecordKind.apiCredential => 'API credential',
      _RecordKind.passkey => 'passkey',
    };
    final screenTitle = isNew ? 'Add $kindLabel' : 'Edit $kindLabel';
    final hasTotpData =
        _totpCtrl.text.trim().isNotEmpty ||
        _titleCtrl.text.trim().isNotEmpty ||
        _linkTarget != null;

    final isMacStandalone = !widget.embedded && isMacOSUi;

    final scaffold = Scaffold(
      backgroundColor: (widget.embedded || isMacStandalone)
          ? Colors.transparent
          : null,
      extendBodyBehindAppBar: !widget.embedded,
      appBar: AppBar(
        centerTitle: true,
        toolbarHeight: widget.embedded ? 54 : kToolbarHeight,
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        leadingWidth: widget.embedded ? 48 : 68,
        leading: widget.embedded
            ? IconButton(
                icon: const Icon(Icons.close_rounded),
                tooltip: 'Close',
                onPressed: () => Navigator.of(context).maybePop(),
              )
            : Padding(
                padding: const EdgeInsets.only(left: 16),
                child: Center(
                  child: FloatingGlassIconButton(
                    icon: Icons.home_rounded,
                    tooltip: 'Home',
                    iconColor: primaryBlack,
                    onTap: () => Navigator.of(context).maybePop(),
                  ),
                ),
              ),
        title: widget.embedded
            ? Text(
                screenTitle,
                style: TextStyle(
                  color: primaryBlack,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              )
            : isNew
            ? Stack(
                alignment: Alignment.center,
                children: [
                  Opacity(
                    opacity: 0.0,
                    child: SizedBox(
                      width: 0,
                      height: 0,
                      child: Text(screenTitle),
                    ),
                  ),
                  _buildKindDropdown(context, isDark, primaryBlack),
                ],
              )
            : FloatingHeaderPill(title: screenTitle),
        actions: [
          if (_saving)
            const Padding(
              padding: EdgeInsets.all(16),
              child: SizedBox(
                width: 20,
                height: 20,
                child: RoundedSpinner(strokeWidth: 2),
              ),
            ),
        ],
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      floatingActionButton: widget.embedded
          ? null
          : _buildFloatingSaveButton(
              context,
              isDark,
              primaryBlack,
              onPrimaryBlack,
              hasTotpData,
            ),
      bottomNavigationBar: widget.embedded
          ? SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                child: Center(
                  child: _buildFloatingSaveButton(
                    context,
                    isDark,
                    primaryBlack,
                    onPrimaryBlack,
                    hasTotpData,
                  ),
                ),
              ),
            )
          : null,
      body: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          14,
          widget.embedded ? 8 : floatingHeaderTopOffset(context),
          14,
          widget.embedded ? 12 : 84,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 580),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildFrostedSectionCard(
                  context: context,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_linkTarget == null) ...[
                        TextField(
                          controller: _titleCtrl,
                          decoration: InputDecoration(
                            labelText: _isAuthenticator
                                ? 'Title (optional)'
                                : 'Title *',
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                        const SizedBox(height: 10),
                      ],
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 220),
                        switchInCurve: Curves.easeOutCubic,
                        switchOutCurve: Curves.easeInCubic,
                        transitionBuilder: (child, animation) {
                          return FadeTransition(
                            opacity: animation,
                            child: child,
                          );
                        },
                        child: KeyedSubtree(
                          key: ValueKey(_kind),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (_isCard)
                                _buildCardFields()
                              else if (_isIdentity)
                                _buildIdentityFields()
                              else if (_isAuthenticator) ...[
                                _buildAuthenticatorFields(),
                                const SizedBox(height: 10),
                                Center(
                                  child: _linkTarget != null
                                      ? _buildLinkChip()
                                      : OutlinedButton.icon(
                                          style: OutlinedButton.styleFrom(
                                            foregroundColor: primaryBlack,
                                            side: BorderSide(
                                              color: primaryBlack.withValues(
                                                alpha: 0.3,
                                              ),
                                            ),
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(
                                                    AppRadius.md,
                                                  ),
                                            ),
                                          ),
                                          onPressed: _pickLinkTarget,
                                          icon: const Icon(Icons.link),
                                          label: const Text(
                                            'Link to an existing entry',
                                          ),
                                        ),
                                ),
                              ] else if (_kind == _RecordKind.secureNote)
                                _buildSecureNoteFields()
                              else if (_kind == _RecordKind.sshKey)
                                _buildSshKeyFields()
                              else if (_kind == _RecordKind.wifi)
                                _buildWifiFields()
                              else if (_kind == _RecordKind.database)
                                _buildDatabaseFields()
                              else if (_kind == _RecordKind.apiCredential)
                                _buildApiCredentialFields()
                              else if (_isPasskey)
                                _buildPasskeyFields()
                              else
                                _buildLoginFields(),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (!_isAuthenticator && !_isTypedNonLogin) ...[
                  const SizedBox(height: 10),
                  _buildFrostedSectionCard(
                    context: context,
                    child: _buildUriSection(),
                  ),
                ],
                const SizedBox(height: 10),
                _buildFrostedSectionCard(
                  context: context,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                        controller: _notesCtrl,
                        maxLines: 3,
                        decoration: const InputDecoration(
                          labelText: 'Notes (optional)',
                          alignLabelWithHint: true,
                        ),
                      ),
                      const SizedBox(height: 12),
                      _buildFolderField(),
                    ],
                  ),
                ),
                if (widget.uuid != null) ...[
                  const SizedBox(height: 10),
                  _buildFrostedSectionCard(
                    context: context,
                    child: _buildAttachmentSection(),
                  ),
                ],
                if (_errorMessage != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.errorContainer
                          .withValues(alpha: 0.8),
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      border: Border.all(
                        color: Theme.of(context).colorScheme.error
                            .withValues(alpha: 0.3),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.error_outline_rounded,
                          color: Theme.of(context).colorScheme.error,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            _errorMessage!,
                            style: TextStyle(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onErrorContainer,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );

    if (!isMacStandalone) return scaffold;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: MacosUiTokens.windowBackdropGradient(isDark),
      ),
      child: scaffold,
    );
  }

  static const _kCreatableKinds = <(_RecordKind, IconData, String)>[
    (_RecordKind.login, Icons.key_rounded, 'Login'),
    (_RecordKind.card, Icons.credit_card_rounded, 'Card'),
    (_RecordKind.identity, Icons.badge_rounded, 'Identity'),
    (_RecordKind.authenticator, Icons.lock_clock_rounded, 'Authenticator'),
    (_RecordKind.secureNote, Icons.sticky_note_2_rounded, 'Secure Note'),
    (_RecordKind.sshKey, Icons.terminal_rounded, 'SSH Key'),
    (_RecordKind.wifi, Icons.wifi_rounded, 'Wi-Fi'),
    (_RecordKind.database, Icons.storage_rounded, 'Database'),
    (_RecordKind.apiCredential, Icons.api_rounded, 'API Credential'),
  ];

  Future<void> _showKindGridSelector(BuildContext context) async {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryBlack = isDark ? Colors.white : const Color(0xFF111114);

    final selected = await showGeneralDialog<_RecordKind>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Dismiss',
      barrierColor: Colors.black.withValues(alpha: 0.4),
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (ctx, _, _) {
        return Center(
          child: Material(
            color: Colors.transparent,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                      decoration: BoxDecoration(
                        color: isDark
                            ? AppPalette.surfaceDark.withValues(alpha: 0.94)
                            : Colors.white.withValues(alpha: 0.95),
                        borderRadius: BorderRadius.circular(AppRadius.lg),
                        border: Border.all(
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.12)
                              : Colors.black.withValues(alpha: 0.08),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: isDark ? 0.4 : 0.12,
                            ),
                            blurRadius: 24,
                            offset: const Offset(0, 8),
                          ),
                        ],
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.grid_view_rounded,
                                size: 18,
                                color: primaryBlack,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                'Item Type',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                  color: isDark
                                      ? Colors.white
                                      : const Color(0xFF111114),
                                ),
                              ),
                              const Spacer(),
                              IconButton(
                                icon: const Icon(Icons.close_rounded, size: 20),
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 32,
                                  minHeight: 32,
                                ),
                                onPressed: () => Navigator.of(ctx).pop(),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          GridView.count(
                            crossAxisCount: 3,
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            mainAxisSpacing: 8,
                            crossAxisSpacing: 8,
                            childAspectRatio: 0.96,
                            children: [
                              for (final entry in _kCreatableKinds)
                                _buildGridTile(
                                  ctx,
                                  entry.$1,
                                  entry.$2,
                                  entry.$3,
                                  isDark,
                                  primaryBlack,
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
          ),
        );
      },
      transitionBuilder: (ctx, anim, _, child) {
        return FadeTransition(
          opacity: anim,
          child: ScaleTransition(
            scale: CurvedAnimation(parent: anim, curve: Curves.easeOutBack),
            child: child,
          ),
        );
      },
    );

    if (selected != null && selected != _kind && mounted) {
      setState(() {
        _kind = selected;
        _touch();
      });
    }
  }

  Widget _buildGridTile(
    BuildContext ctx,
    _RecordKind kind,
    IconData icon,
    String label,
    bool isDark,
    Color primaryBlack,
  ) {
    final isSelected = _kind == kind;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.md),
        onTap: () => Navigator.of(ctx).pop(kind),
        child: Container(
          decoration: BoxDecoration(
            color: isSelected
                ? (isDark
                      ? Colors.white.withValues(alpha: 0.16)
                      : const Color(0xFF111114).withValues(alpha: 0.08))
                : (isDark
                      ? Colors.white.withValues(alpha: 0.04)
                      : Colors.black.withValues(alpha: 0.03)),
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(
              color: isSelected
                  ? primaryBlack.withValues(alpha: 0.6)
                  : (isDark
                        ? Colors.white.withValues(alpha: 0.08)
                        : Colors.black.withValues(alpha: 0.06)),
              width: isSelected ? 1.5 : 1.0,
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: isSelected
                      ? primaryBlack
                      : (isDark
                            ? Colors.white.withValues(alpha: 0.08)
                            : const Color(0xFF111114).withValues(alpha: 0.05)),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Icon(
                  icon,
                  size: 20,
                  color: isSelected
                      ? (isDark ? const Color(0xFF111114) : Colors.white)
                      : primaryBlack,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                  color: isDark ? Colors.white : const Color(0xFF111114),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildKindDropdown(
    BuildContext context,
    bool isDark,
    Color primaryBlack,
  ) {
    final currentKindName = switch (_kind) {
      _RecordKind.login => 'Login',
      _RecordKind.card => 'Card',
      _RecordKind.identity => 'Identity',
      _RecordKind.authenticator => 'Authenticator',
      _RecordKind.secureNote => 'Secure Note',
      _RecordKind.sshKey => 'SSH Key',
      _RecordKind.wifi => 'Wi-Fi',
      _RecordKind.database => 'Database',
      _RecordKind.apiCredential => 'API Credential',
      _RecordKind.passkey => 'Passkey',
    };
    final currentKindIcon = switch (_kind) {
      _RecordKind.login => Icons.key_rounded,
      _RecordKind.card => Icons.credit_card_rounded,
      _RecordKind.identity => Icons.badge_rounded,
      _RecordKind.authenticator => Icons.lock_clock_rounded,
      _RecordKind.secureNote => Icons.sticky_note_2_rounded,
      _RecordKind.sshKey => Icons.terminal_rounded,
      _RecordKind.wifi => Icons.wifi_rounded,
      _RecordKind.database => Icons.storage_rounded,
      _RecordKind.apiCredential => Icons.api_rounded,
      _RecordKind.passkey => Icons.fingerprint_rounded,
    };

    final skipBlur = !kIsWeb && Platform.isAndroid;
    final pill = Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 18),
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
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(currentKindIcon, size: 18, color: primaryBlack),
          const SizedBox(width: 8),
          Text(
            currentKindName,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 15,
              color: primaryBlack,
            ),
          ),
          const SizedBox(width: 6),
          Icon(
            Icons.keyboard_arrow_down_rounded,
            size: 18,
            color: primaryBlack.withValues(alpha: 0.7),
          ),
        ],
      ),
    );

    return Tooltip(
      message: 'Switch item type',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          onTap: () => _showKindGridSelector(context),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.lg),
            child: skipBlur
                ? pill
                : BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                    child: pill,
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildFloatingSaveButton(
    BuildContext context,
    bool isDark,
    Color primaryBlack,
    Color onPrimaryBlack,
    bool hasTotpData,
  ) {
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final button = Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.94 : 0.6)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.65),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.22)
              : Colors.black.withValues(alpha: 0.14),
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.12),
            blurRadius: 16,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      padding: const EdgeInsets.all(4),
      child: _isAuthenticator && !hasTotpData && qrScanSupported
          ? FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                backgroundColor: primaryBlack,
                foregroundColor: onPrimaryBlack,
                padding: EdgeInsets.symmetric(
                  horizontal: widget.embedded ? 16 : 24,
                  vertical: 12,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                ),
                elevation: 0,
              ),
              onPressed: _scanQrCode,
              icon: const Icon(Icons.qr_code_scanner, size: 20),
              label: const Text(
                'Scan QR code',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
              ),
            )
          : FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: primaryBlack,
                foregroundColor: onPrimaryBlack,
                padding: EdgeInsets.symmetric(
                  horizontal: widget.embedded ? 16 : 28,
                  vertical: 12,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                ),
                elevation: 0,
              ),
              onPressed: _loadFailed || _saving ? null : _save,
              icon: const Icon(Icons.check, size: 20),
              label: const Text(
                'Save',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
              ),
            ),
    );
    return RepaintBoundary(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: skipBlur
            ? button
            : BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                child: button,
              ),
      ),
    );
  }

  Widget _buildFrostedSectionCard({
    required BuildContext context,
    required Widget child,
    EdgeInsetsGeometry padding = const EdgeInsets.symmetric(
      horizontal: 14,
      vertical: 12,
    ),
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final card = Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.94 : 0.75)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.82),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.black.withValues(alpha: 0.06),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.04),
            blurRadius: skipBlur ? 4 : 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Material(color: Colors.transparent, child: child),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: skipBlur
          ? card
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
              child: card,
            ),
    );
  }

  Widget _buildIdentityFields() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _fullNameCtrl,
          decoration: const InputDecoration(
            labelText: 'Full name',
            prefixIcon: Icon(Icons.person_outline),
          ),
        ),
        const SizedBox(height: 16),

        // Emails Section
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Email Addresses',
              style: Theme.of(context).textTheme.titleSmall
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            Text(
              '★ = Default profile email',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: Theme.of(context).colorScheme.outline),
            ),
          ],
        ),
        const SizedBox(height: 8),
        for (int i = 0; i < _emailControllers.length; i++) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _emailControllers[i],
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(
                      labelText: i == _defaultEmailIndex
                          ? 'Email (Default)'
                          : 'Email ${i + 1}',
                      prefixIcon: const Icon(Icons.email_outlined),
                    ),
                  ),
                ),
                IconButton(
                  icon: Icon(
                    i == _defaultEmailIndex ? Icons.star : Icons.star_border,
                    color: i == _defaultEmailIndex ? AppColors.favorite : null,
                  ),
                  tooltip: i == _defaultEmailIndex
                      ? 'Profile default email'
                      : 'Set as profile default email',
                  onPressed: () => _setDefaultEmail(i),
                ),
                if (_emailControllers.length > 1)
                  IconButton(
                    icon: const Icon(Icons.delete_outline),
                    tooltip: 'Remove email',
                    onPressed: () => _removeEmailField(i),
                  ),
              ],
            ),
          ),
        ],
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            icon: const Icon(Icons.add),
            label: const Text('Add another email'),
            onPressed: () => _addEmailField(),
          ),
        ),
        const SizedBox(height: 16),

        // Phone Numbers Section
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Phone Numbers',
              style: Theme.of(context).textTheme.titleSmall
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            Text(
              '★ = Default profile phone',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: Theme.of(context).colorScheme.outline),
            ),
          ],
        ),
        const SizedBox(height: 8),
        for (int i = 0; i < _phoneControllers.length; i++) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _phoneControllers[i],
                    keyboardType: TextInputType.phone,
                    decoration: InputDecoration(
                      labelText: i == _defaultPhoneIndex
                          ? 'Phone (Default)'
                          : 'Phone ${i + 1}',
                      prefixIcon: const Icon(Icons.phone_outlined),
                    ),
                  ),
                ),
                IconButton(
                  icon: Icon(
                    i == _defaultPhoneIndex ? Icons.star : Icons.star_border,
                    color: i == _defaultPhoneIndex ? AppColors.favorite : null,
                  ),
                  tooltip: i == _defaultPhoneIndex
                      ? 'Profile default phone'
                      : 'Set as profile default phone',
                  onPressed: () => _setDefaultPhone(i),
                ),
                if (_phoneControllers.length > 1)
                  IconButton(
                    icon: const Icon(Icons.delete_outline),
                    tooltip: 'Remove phone',
                    onPressed: () => _removePhoneField(i),
                  ),
              ],
            ),
          ),
        ],
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            icon: const Icon(Icons.add),
            label: const Text('Add another phone'),
            onPressed: () => _addPhoneField(),
          ),
        ),
        const SizedBox(height: 16),

        // Payment Card Section (Profile default card)
        Card(
          margin: EdgeInsets.zero,
          elevation: 0,
          shape: RoundedRectangleBorder(
            side: BorderSide(
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
            borderRadius: AppRadius.radiusMd,
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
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
                    Text(
                      'Payment Card',
                      style: Theme.of(context).textTheme.titleSmall
                          ?.copyWith(fontWeight: FontWeight.bold),
                    ),
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.primaryContainer
                            .withValues(alpha: 0.5),
                        borderRadius: AppRadius.radiusSm,
                      ),
                      child: Text(
                        'Profile default',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Default payment card used when autofilling this profile.',
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: Theme.of(context).colorScheme.outline),
                ),
                const SizedBox(height: 12),
                if (_identityLinkedCard != null) ...[
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.link),
                    title: Text(_identityLinkedCard!.title),
                    subtitle: Text(
                      _identityLinkedCard!.cardBrand?.isNotEmpty == true
                          ? '${_identityLinkedCard!.cardBrand} (Linked from vault)'
                          : 'Linked card from vault',
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.close),
                      tooltip: 'Unlink card',
                      onPressed: () => setState(() {
                        _identityLinkedCard = null;
                      }),
                    ),
                  ),
                ] else if (_hasInlineIdentityCard) ...[
                  TextField(
                    controller: _identityCardholderCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Cardholder name',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _identityCardNumberCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Card number'),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _identityExpMonthCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Exp month (MM)',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _identityExpYearCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Exp year (YYYY)',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _identityCardCodeCtrl,
                          keyboardType: TextInputType.number,
                          obscureText: _identityObscureCode,
                          decoration: InputDecoration(
                            labelText: 'CVV / CVC',
                            suffixIcon: IconButton(
                              icon: Icon(
                                _identityObscureCode
                                    ? Icons.visibility_off
                                    : Icons.visibility,
                              ),
                              onPressed: () => setState(
                                () => _identityObscureCode =
                                    !_identityObscureCode,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _identityCardBrandCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Brand (Visa, Mastercard, etc.)',
                    ),
                  ),
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      icon: const Icon(Icons.delete_outline, size: 18),
                      label: const Text('Remove card details'),
                      onPressed: () => setState(() {
                        _hasInlineIdentityCard = false;
                        _identityCardholderCtrl.clear();
                        _identityCardNumberCtrl.clear();
                        _identityCardCodeCtrl.clear();
                        _identityCardBrandCtrl.clear();
                        _identityExpMonthCtrl.clear();
                        _identityExpYearCtrl.clear();
                      }),
                    ),
                  ),
                ] else ...[
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.link, size: 18),
                          label: const Text('Link existing card'),
                          onPressed: _pickIdentityLinkedCard,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.add_card, size: 18),
                          label: const Text('Add new card'),
                          onPressed: () => setState(() {
                            _hasInlineIdentityCard = true;
                          }),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),

        // Address & Organization Section
        Text(
          'Address & Organization',
          style: Theme.of(context).textTheme.titleSmall
              ?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _streetCtrl,
          decoration: const InputDecoration(
            labelText: 'Street address',
            prefixIcon: Icon(Icons.home_outlined),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _cityCtrl,
                decoration: const InputDecoration(labelText: 'City / Locality'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _regionCtrl,
                decoration: const InputDecoration(labelText: 'State / Region'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _postalCodeCtrl,
                decoration: const InputDecoration(labelText: 'Postal code'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _countryCtrl,
                decoration: const InputDecoration(labelText: 'Country'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _companyCtrl,
          decoration: const InputDecoration(
            labelText: 'Company / Organization',
            prefixIcon: Icon(Icons.business_outlined),
          ),
        ),
        const SizedBox(height: 16),

        // IDs & Documents Section
        Text(
          'Identification',
          style: Theme.of(context).textTheme.titleSmall
              ?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _ssnCtrl,
          decoration: const InputDecoration(
            labelText: 'Social Security Number (SSN)',
            prefixIcon: Icon(Icons.badge_outlined),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _passportCtrl,
                decoration: const InputDecoration(
                  labelText: 'Passport number',
                  prefixIcon: Icon(Icons.flight_outlined),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _licenseCtrl,
                decoration: const InputDecoration(
                  labelText: 'Driver license',
                  prefixIcon: Icon(Icons.directions_car_outlined),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),

        // Personal details
        _sectionTitle('Personal details'),
        _dateField(_dobCtrl, 'Date of birth'),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _genderCtrl,
                decoration: const InputDecoration(labelText: 'Gender'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _pronounsCtrl,
                decoration: const InputDecoration(labelText: 'Pronouns'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),

        // Passport
        _sectionTitle('Passport'),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _passportCountryCtrl,
                decoration: const InputDecoration(labelText: 'Issuing country'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _passportAuthorityCtrl,
                decoration: const InputDecoration(labelText: 'Authority'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(child: _dateField(_passportIssueCtrl, 'Issue date')),
            const SizedBox(width: 12),
            Expanded(child: _dateField(_passportExpiryCtrl, 'Expiry date')),
          ],
        ),
        const SizedBox(height: 16),

        // Driver's licence
        _sectionTitle("Driver's licence"),
        TextField(
          controller: _licenceRegionCtrl,
          decoration: const InputDecoration(
            labelText: 'Issuing state / province',
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(child: _dateField(_licenceIssueCtrl, 'Issue date')),
            const SizedBox(width: 12),
            Expanded(child: _dateField(_licenceExpiryCtrl, 'Expiry date')),
          ],
        ),
        const SizedBox(height: 16),

        // Tax ID
        _sectionTitle('Tax identification'),
        TextField(
          controller: _taxIdCtrl,
          decoration: const InputDecoration(
            labelText: 'Tax ID / NI / NIE / CPF / VAT',
            prefixIcon: Icon(Icons.receipt_long_outlined),
          ),
        ),
        const SizedBox(height: 16),

        // Emergency contact
        _sectionTitle('Emergency contact'),
        TextField(
          controller: _emergencyNameCtrl,
          decoration: const InputDecoration(labelText: 'Name'),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _emergencyRelationCtrl,
                decoration: const InputDecoration(labelText: 'Relationship'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _emergencyPhoneCtrl,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'Phone'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _sectionTitle(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: Theme.of(context).textTheme.titleSmall
          ?.copyWith(fontWeight: FontWeight.bold),
    ),
  );

  /// An ISO-8601 date field: the value stays a `YYYY-MM-DD` string the core
  /// can parse for expiry reminders, and the picker writes it in that shape.
  Widget _dateField(TextEditingController controller, String label) {
    return TextField(
      controller: controller,
      keyboardType: TextInputType.datetime,
      decoration: InputDecoration(
        labelText: label,
        hintText: 'YYYY-MM-DD',
        suffixIcon: IconButton(
          icon: const Icon(Icons.calendar_today_outlined, size: 18),
          tooltip: 'Pick a date',
          onPressed: () async {
            final now = DateTime.now();
            final parsed = DateTime.tryParse(controller.text.trim());
            final picked = await showDatePicker(
              context: context,
              initialDate: parsed ?? now,
              firstDate: DateTime(1900),
              lastDate: DateTime(2100),
            );
            if (picked == null || !mounted) return;
            final month = picked.month.toString().padLeft(2, '0');
            final day = picked.day.toString().padLeft(2, '0');
            controller.text = '${picked.year}-$month-$day';
          },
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
          decoration: const InputDecoration(labelText: 'Username / Email'),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _passwordCtrl,
          obscureText: _obscurePassword,
          decoration: InputDecoration(
            labelText: 'Password',
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: Icon(
                    _obscurePassword ? Icons.visibility_off : Icons.visibility,
                  ),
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

  /// An authenticator-only record: a title (above), its key, notes, and
  /// the link section below notes.
  Widget _buildAuthenticatorFields() {
    return _buildTotpSection();
  }

  Widget _recordField(
    String label,
    TextEditingController controller, {
    bool obscure = false,
    int maxLines = 1,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        controller: controller,
        obscureText: obscure,
        maxLines: obscure ? 1 : maxLines,
        decoration: InputDecoration(labelText: label),
      ),
    );
  }

  Widget _buildSecureNoteFields() =>
      _recordField('Secure note', _secureNoteBodyCtrl, maxLines: 12);

  /// Read-only credential facts for a standalone passkey.
  ///
  /// The relying party, user handle and private key are fixed when the
  /// credential is registered — rewriting them would break the credential
  /// against the site — so this section shows them as plain text. Everything
  /// safe to change (title, notes, URIs, folder, files) stays editable in
  /// the fields around this section.
  Widget _buildPasskeyFields() {
    final pk = _existingRecord?.passkey;
    if (pk == null) {
      return Text(
        'This passkey’s credential data could not be read.',
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      );
    }
    final rpLabel = (pk.rpName ?? '').isNotEmpty
        ? '${pk.rpName} (${pk.rpId})'
        : pk.rpId;
    final user = (pk.userName ?? '').isNotEmpty
        ? pk.userName!
        : (pk.userDisplayName ?? '');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _passkeyFact('Relying party', rpLabel),
        if (user.isNotEmpty) _passkeyFact('User', user),
        _passkeyFact('Credential ID', pk.credentialId),
        _passkeyFact(
          'Kind',
          pk.discoverable ? 'Discoverable passkey' : 'Non-discoverable passkey',
        ),
        Text(
          'A passkey’s site, user and key are fixed when it is created and '
          'cannot be edited here.',
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _passkeyFact(String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: Theme.of(context).textTheme.labelSmall
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 2),
        Text(value, style: Theme.of(context).textTheme.bodyMedium),
      ],
    ),
  );

  Widget _buildSshKeyFields() => Column(
    children: [
      _recordField('Private key *', _sshPrivateKeyCtrl, maxLines: 10),
      _recordField('Public key', _sshPublicKeyCtrl, maxLines: 4),
      _recordField('Passphrase', _sshPassphraseCtrl, obscure: true),
      _recordField('Comment', _sshCommentCtrl),
    ],
  );

  Widget _buildWifiFields() => Column(
    children: [
      Row(
        children: [
          Expanded(child: _recordField('Network name (SSID) *', _wifiSsidCtrl)),
          // macOS keeps the field manual — no camera scanning.
          if (qrScanSupported)
            IconButton(
              tooltip: 'Scan Wi-Fi QR code',
              icon: const Icon(Icons.qr_code_scanner),
              onPressed: _scanWifiQrCode,
            ),
        ],
      ),
      _recordField('Security (WPA, WEP, nopass)', _wifiSecurityCtrl),
      _recordField('Password', _wifiPasswordCtrl, obscure: true),
      _recordField('EAP identity', _wifiIdentityCtrl),
      _recordField('EAP method', _wifiEapCtrl),
      AppSwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Hidden network'),
        value: _wifiHidden,
        onChanged: (value) => setState(() => _wifiHidden = value),
      ),
    ],
  );

  Widget _buildDatabaseFields() => Column(
    children: [
      _recordField('Engine', _databaseEngineCtrl),
      _recordField('Host', _databaseHostCtrl),
      _recordField('Port', _databasePortCtrl),
      _recordField('Database name', _databaseNameCtrl),
      _recordField('Username', _databaseUserCtrl),
      _recordField('Password', _databasePasswordCtrl, obscure: true),
      _recordField('Connection string', _databaseConnectionCtrl, maxLines: 3),
    ],
  );

  Widget _buildApiCredentialFields() => Column(
    children: [
      _recordField('Authentication type', _apiAuthTypeCtrl),
      _recordField('Base URL', _apiBaseUrlCtrl),
      _recordField('Key/header name', _apiKeyNameCtrl),
      _recordField('Key value', _apiKeyValueCtrl, obscure: true),
      _recordField('Bearer/token value', _apiTokenCtrl, obscure: true),
      _recordField('Username', _apiUsernameCtrl),
      _recordField('Password', _apiPasswordCtrl, obscure: true),
    ],
  );

  Future<void> _scanWifiQrCode() async {
    final scanned = await QrScanner.instance.scan(context);
    if (scanned == null || !mounted) return;
    final input = scanned.trim();
    if (!input.toUpperCase().startsWith('WIFI:')) {
      setState(() => _errorMessage = 'This is not a Wi-Fi QR code.');
      return;
    }
    final fields = <String, String>{};
    for (final part in input.substring(5).split(';')) {
      final separator = part.indexOf(':');
      if (separator <= 0) continue;
      fields[part.substring(0, separator).toUpperCase()] = part
          .substring(separator + 1)
          .replaceAll(r'\;', ';')
          .replaceAll(r'\:', ':')
          .replaceAll(r'\\', r'\');
    }
    setState(() {
      _wifiSsidCtrl.text = fields['S'] ?? '';
      _wifiPasswordCtrl.text = fields['P'] ?? '';
      _wifiSecurityCtrl.text = (fields['T'] ?? 'nopass').toUpperCase();
      _wifiHidden = (fields['H'] ?? '').toLowerCase() == 'true';
      _errorMessage = null;
      if (_titleCtrl.text.trim().isEmpty && _wifiSsidCtrl.text.isNotEmpty) {
        _titleCtrl.text = _wifiSsidCtrl.text;
      }
    });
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
                          onPressed: () => setState(() => _totpCtrl.clear()),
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
            onChanged: (value) => setState(() => _folderUuid = value),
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
      setState(() => _folderUuid = uuid);
      await _loadFolders();
    } on VaultError catch (e) {
      if (mounted) setState(() => _errorMessage = e.userMessage);
    }
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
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
              ?.copyWith(color: Theme.of(context).colorScheme.outline),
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

  Widget _buildCardFields() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _cardholderCtrl,
          decoration: const InputDecoration(labelText: 'Name on card'),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _cardNumberCtrl,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'Card number *',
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
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscureCode ? Icons.visibility_off : Icons.visibility,
                    ),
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
                ),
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
                decoration: const InputDecoration(labelText: 'Expiry month'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _expYearCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Expiry year'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _validFromMonthCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Valid from month',
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _validFromYearCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Valid from year'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _cardPinCtrl,
                keyboardType: TextInputType.number,
                obscureText: _obscurePin,
                decoration: InputDecoration(
                  labelText: 'Card PIN',
                  helperText: 'Separate from the security code',
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscurePin ? Icons.visibility_off : Icons.visibility,
                    ),
                    onPressed: () => setState(() => _obscurePin = !_obscurePin),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: DropdownButtonFormField<String>(
                initialValue: _cardType,
                isExpanded: true,
                borderRadius: BorderRadius.circular(AppRadius.md),
                decoration: const InputDecoration(labelText: 'Card type'),
                items: const [
                  DropdownMenuItem(value: '', child: Text('Not set')),
                  DropdownMenuItem(value: 'physical', child: Text('Physical')),
                  DropdownMenuItem(value: 'virtual', child: Text('Virtual')),
                  DropdownMenuItem(
                    value: 'single_use',
                    child: Text('Single-use'),
                  ),
                ],
                onChanged: (value) => setState(() => _cardType = value ?? ''),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: Text(
                'Billing address',
                style: Theme.of(context).textTheme.titleSmall
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
            if (_billingIdentity != null)
              TextButton.icon(
                onPressed: () => setState(() => _billingIdentity = null),
                icon: const Icon(Icons.link_off, size: 18),
                label: const Text('Unlink'),
              )
            else
              TextButton.icon(
                onPressed: _pickBillingIdentity,
                icon: const Icon(Icons.person_outline, size: 18),
                label: const Text('Use an identity'),
              ),
          ],
        ),
        if (_billingIdentity != null)
          Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              dense: true,
              leading: const Icon(Icons.person_outline),
              title: Text(_billingIdentity!.title),
              subtitle: Text(
                _billingIdentity!.username.isEmpty
                    ? 'Address comes from this identity'
                    : _billingIdentity!.username,
              ),
            ),
          )
        else ...[
          TextField(
            controller: _billingLine1Ctrl,
            decoration: const InputDecoration(labelText: 'Address line 1'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _billingLine2Ctrl,
            decoration: const InputDecoration(labelText: 'Address line 2'),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _billingCityCtrl,
                  decoration: const InputDecoration(labelText: 'City'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _billingRegionCtrl,
                  decoration: const InputDecoration(
                    labelText: 'State / Province',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _billingPostalCtrl,
                  decoration: const InputDecoration(labelText: 'Postal code'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _billingCountryCtrl,
                  decoration: const InputDecoration(labelText: 'Country'),
                ),
              ),
            ],
          ),
        ],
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
  String? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _generate();
  }

  Future<void> _generate() async {
    setState(() {
      _loading = true;
      _error = null;
    });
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
      if (mounted) {
        setState(() {
          _generated = pw;
          _error = null;
          _loading = false;
        });
      }
    } catch (e) {
      // Never put an error message where the password goes: "Use this
      // password" must not be able to insert it into a record.
      final msg = e.toString().contains('character class')
          ? 'Enable at least one character class.'
          : 'Could not generate a password. Try again.';
      if (mounted) {
        setState(() {
          _generated = '';
          _error = msg;
          _loading = false;
        });
      }
    }
  }

  /// Applies a character-class chip tap. A password needs at least one
  /// class, so the last selected chip refuses to switch off instead of
  /// leaving the generator with nothing to draw from.
  void _setClass({bool? upper, bool? lower, bool? digits, bool? symbols}) {
    final nextUpper = upper ?? _upper;
    final nextLower = lower ?? _lower;
    final nextDigits = digits ?? _digits;
    final nextSymbols = symbols ?? _symbols;
    if (!nextUpper && !nextLower && !nextDigits && !nextSymbols) return;
    setState(() {
      _upper = nextUpper;
      _lower = nextLower;
      _digits = nextDigits;
      _symbols = nextSymbols;
    });
    _generate();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final primaryBlack = theme.colorScheme.primary;
    final onPrimaryBlack = theme.colorScheme.onPrimary;

    final panel = Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.95 : 0.8)
            : AppPalette.canvasLight.withValues(alpha: skipBlur ? 0.96 : 0.9),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.1)
              : Colors.black.withValues(alpha: 0.08),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: _error != null
                    ? Text(
                        _error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                          fontSize: 13,
                        ),
                      )
                    : Text(
                        _loading ? '…generating…' : _generated,
                        style: TextStyle(
                          fontFamily: AppFonts.macOsMono,
                          fontFamilyFallback: AppFonts.monoFallback,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 1.1,
                        ),
                      ),
              ),
              IconButton(
                icon: const Icon(Icons.refresh_rounded),
                tooltip: 'Regenerate',
                onPressed: _generate,
              ),
            ],
          ),
          Slider(
            value: _length.toDouble(),
            min: 8,
            // Same range the standalone generator and the Rust core offer
            // (8–128): this used to silently cap the inline one at 64.
            max: 128,
            divisions: 120,
            activeColor: primaryBlack,
            inactiveColor: isDark
                ? Colors.white.withValues(alpha: 0.2)
                : Colors.black.withValues(alpha: 0.15),
            label: '$_length',
            onChanged: (v) => setState(() => _length = v.round()),
            onChangeEnd: (_) => _generate(),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilterChip(
                label: const Text('A-Z'),
                selected: _upper,
                onSelected: (v) => _setClass(upper: v),
              ),
              FilterChip(
                label: const Text('a-z'),
                selected: _lower,
                onSelected: (v) => _setClass(lower: v),
              ),
              FilterChip(
                label: const Text('0-9'),
                selected: _digits,
                onSelected: (v) => _setClass(digits: v),
              ),
              FilterChip(
                label: const Text('#@!'),
                selected: _symbols,
                onSelected: (v) => _setClass(symbols: v),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: primaryBlack,
                foregroundColor: onPrimaryBlack,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
              onPressed: _generated.isNotEmpty && !_loading && _error == null
                  ? () => widget.onUse(_generated)
                  : null,
              child: const Text(
                'Use this password',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
    );

    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: skipBlur
          ? panel
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
              child: panel,
            ),
    );
  }
}
