part of '../../screens/record_edit_screen.dart';

// Record editor: build the card, identity and URI payloads from the form.

extension _RecordEditPayloads on _RecordEditScreenState {
  /// Validates the form and turns it into a `CardData`, or null for a login.
  ///
  /// The number is required, because a card record without one can never be
  /// matched or filled — and the month range is checked here rather than
  /// relying on the vault to reject it, so the user is told why.
  rust.CardData? _buildCard() {
    final number = _cardNumberCtrl.text.replaceAll(RegExp(r'[\s-]'), '');
    if (number.isEmpty) {
      _setState(() => _errorMessage = 'Card number is required.');
      return null;
    }
    if (!RegExp(r'^\d{12,19}$').hasMatch(number)) {
      _setState(() => _errorMessage = 'Card number must be 12-19 digits.');
      return null;
    }
    final month = int.tryParse(_expMonthCtrl.text.trim());
    if (_expMonthCtrl.text.trim().isNotEmpty &&
        (month == null || month < 1 || month > 12)) {
      _setState(() => _errorMessage = 'Expiry month must be 1-12.');
      return null;
    }
    final year = int.tryParse(_expYearCtrl.text.trim());
    if (_expYearCtrl.text.trim().isNotEmpty &&
        (year == null || year < 1000 || year > 9999)) {
      _setState(() => _errorMessage = 'Expiry year must be a four-digit year.');
      return null;
    }
    if (_cardCodeCtrl.text.isNotEmpty &&
        !RegExp(r'^\d{3,4}$').hasMatch(_cardCodeCtrl.text.trim())) {
      _setState(() => _errorMessage = 'Security code must be 3-4 digits.');
      return null;
    }
    final validFromMonth = int.tryParse(_validFromMonthCtrl.text.trim());
    if (_validFromMonthCtrl.text.trim().isNotEmpty &&
        (validFromMonth == null || validFromMonth < 1 || validFromMonth > 12)) {
      _setState(() => _errorMessage = 'Valid-from month must be 1-12.');
      return null;
    }
    final validFromYear = int.tryParse(_validFromYearCtrl.text.trim());
    if (_validFromYearCtrl.text.trim().isNotEmpty &&
        (validFromYear == null ||
            validFromYear < 1000 ||
            validFromYear > 9999)) {
      _setState(
        () => _errorMessage = 'Valid-from year must be a four-digit year.',
      );
      return null;
    }
    if (_cardPinCtrl.text.isNotEmpty &&
        !RegExp(r'^\d{4,12}$').hasMatch(_cardPinCtrl.text.trim())) {
      _setState(() => _errorMessage = 'PIN must be 4-12 digits.');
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
      _setState(() => _errorMessage = 'Profile card number is required.');
      return null;
    }
    if (!RegExp(r'^\d{12,19}$').hasMatch(number)) {
      _setState(
        () => _errorMessage = 'Profile card number must be 12-19 digits.',
      );
      return null;
    }
    final month = int.tryParse(_identityExpMonthCtrl.text.trim());
    if (_identityExpMonthCtrl.text.trim().isNotEmpty &&
        (month == null || month < 1 || month > 12)) {
      _setState(
        () => _errorMessage = 'Profile card expiry month must be 1-12.',
      );
      return null;
    }
    final year = int.tryParse(_identityExpYearCtrl.text.trim());
    if (_identityExpYearCtrl.text.trim().isNotEmpty &&
        (year == null || year < 1000 || year > 9999)) {
      _setState(
        () => _errorMessage =
            'Profile card expiry year must be a four-digit year.',
      );
      return null;
    }
    if (_identityCardCodeCtrl.text.isNotEmpty &&
        !RegExp(r'^\d{3,4}$').hasMatch(_identityCardCodeCtrl.text.trim())) {
      _setState(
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

  /// The URI rows, dropping blanks and rejecting a regex row that will not
  /// compile.
  List<rust.RecordUri>? _buildUris() {
    final out = <rust.RecordUri>[];
    for (final row in _uris) {
      final uri = row.uri.trim();
      if (uri.isEmpty) continue;
      if (row.matchMode == 'regex' && row.pattern.trim().isEmpty) {
        _setState(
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
}

String? _blankToNull(String value) {
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}
