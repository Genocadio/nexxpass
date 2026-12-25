part of '../../screens/record_edit_screen.dart';

// Record editor: identity fields, e-mail and phone lists, linked card.

extension _RecordEditIdentityFields on _RecordEditScreenState {
  void _addEmailField([String initialText = '']) {
    final ctrl = TextEditingController(text: initialText)..addListener(_touch);
    _setState(() {
      _emailControllers.add(ctrl);
    });
  }

  void _removeEmailField(int index) {
    if (_emailControllers.length <= 1) {
      _emailControllers[0].clear();
      _setState(() {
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
    _setState(() {});
  }

  void _setDefaultEmail(int index) {
    _setState(() {
      _defaultEmailIndex = index;
    });
  }

  void _addPhoneField([String initialText = '']) {
    final ctrl = TextEditingController(text: initialText)..addListener(_touch);
    _setState(() {
      _phoneControllers.add(ctrl);
    });
  }

  void _removePhoneField(int index) {
    if (_phoneControllers.length <= 1) {
      _phoneControllers[0].clear();
      _setState(() {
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
    _setState(() {});
  }

  void _setDefaultPhone(int index) {
    _setState(() {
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
      _setState(() {
        _identityLinkedCard = picked;
        _hasInlineIdentityCard = false;
      });
    }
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
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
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
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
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
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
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
                      onPressed: () => _setState(() {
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
                              onPressed: () => _setState(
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
                      onPressed: () => _setState(() {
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
                          onPressed: () => _setState(() {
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
}
