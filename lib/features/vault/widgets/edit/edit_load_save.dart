part of '../../screens/record_edit_screen.dart';

// Record editor: load an existing record, build the typed payloads, save,
// and the unsaved-changes guard.

extension _RecordEditLoadSave on _RecordEditScreenState {
  Future<void> _loadRecord() async {
    try {
      final rec = await VaultService.instance.getRecord(widget.uuid!);
      if (!mounted) return;
      _setState(() {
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
          rust.RecordType.environment => _RecordKind.environment,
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
        final env = rec.environment;
        if (env != null) _env.load(env);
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
                      _setState(() {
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
      _setState(() {
        _loadFailed = true;
        _errorMessage = e is VaultError
            ? e.userMessage
            : 'Could not load this record.';
      });
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    if (widget.uuid != null && _existingRecord == null) {
      // Never reach `_existingRecord!` with no record: the load failed (or
      // has not finished), so tell the user instead of throwing.
      _setState(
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
    if (_kind == _RecordKind.environment && _titleCtrl.text.trim().isEmpty) {
      final project = _env.projectCtrl.text.trim();
      final stage = _env.stageCtrl.text.trim();
      if (project.isNotEmpty && stage.isNotEmpty) {
        _titleCtrl.text = '$project · $stage';
      }
    }
    if (_titleCtrl.text.trim().isEmpty && !_isAuthenticator) {
      _setState(() => _errorMessage = 'Title is required.');
      return;
    }
    // A card or identity never gains an authenticator here; for logins the field
    // is validated through the Rust parser so the message the user sees comes
    // from the same code that will later generate the codes.
    // Claim the save before the first await (the TOTP parser): a second tap
    // during that window must not start a second write. Every validation
    // exit below releases the claim; the write paths keep it until the
    // finally at the end.
    _setState(() {
      _saving = true;
      _errorMessage = null;
    });
    String? totpValue;
    if (!_isCard && !_isIdentity) {
      final input = _totpCtrl.text.trim();
      if (_isAuthenticator && input.isEmpty) {
        _setState(() {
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
          _setState(() {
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
      _setState(() => _saving = false);
      return;
    }
    final card = _isCard
        ? _buildCard()
        : (_isIdentity && _hasInlineIdentityCard
              ? _buildInlineIdentityCard()
              : null);
    if (_isCard && card == null) {
      _setState(() => _saving = false);
      return;
    }
    if (_isIdentity &&
        _hasInlineIdentityCard &&
        card == null &&
        _errorMessage != null) {
      _setState(() => _saving = false);
      return;
    }
    final identity = _isIdentity ? _buildIdentity() : null;
    if (_kind == _RecordKind.sshKey && _sshPrivateKeyCtrl.text.trim().isEmpty) {
      _setState(() {
        _saving = false;
        _errorMessage = 'A private key is required.';
      });
      return;
    }
    if (_kind == _RecordKind.environment) {
      final problem = _env.validate();
      if (problem != null) {
        _setState(() {
          _saving = false;
          _errorMessage = problem;
        });
        return;
      }
    }
    if (_kind == _RecordKind.wifi && _wifiSsidCtrl.text.trim().isEmpty) {
      _setState(() {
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
          _setState(() {
            _saving = false;
            _errorMessage =
                'Your vault has no folder to file this in. '
                'Create one and try again.';
          });
          return;
        }
        _setState(() => _folderUuid = resolved);
      }
    } catch (_) {
      if (!mounted) return;
      _setState(() {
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
      _RecordKind.environment => rust.RecordType.environment,
      _RecordKind.passkey => rust.RecordType.passkey,
    };
    final environment = _kind == _RecordKind.environment
        ? _env.toData()
        : null;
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
            environment: environment,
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
            environment: environment,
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
      if (mounted) _setState(() => _errorMessage = e.userMessage);
    } catch (_) {
      if (mounted) {
        _setState(() => _errorMessage = 'Could not save this record.');
      }
    } finally {
      // A `return` inside the try (disposed mid-save) still runs this, so the
      // mounted check is what keeps it from throwing after dispose.
      if (mounted) _setState(() => _saving = false);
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
}
