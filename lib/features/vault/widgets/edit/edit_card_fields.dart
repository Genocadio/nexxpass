part of '../../screens/record_edit_screen.dart';

// Record editor: payment card fields and billing identity.

extension _RecordEditCardFields on _RecordEditScreenState {
  /// Resolves a stored billing-identity UUID to a list row for the picker.
  Future<void> _resolveBillingIdentity(String uuid) async {
    try {
      final records = await VaultService.instance.listRecords();
      if (!mounted) return;
      final found = records.where((r) => r.uuid == uuid);
      if (found.isNotEmpty) {
        _setState(() => _billingIdentity = found.first);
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
    _setState(() => _billingIdentity = picked);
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
                        _setState(() => _obscureCode = !_obscureCode),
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
                    onPressed: () =>
                        _setState(() => _obscurePin = !_obscurePin),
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
                onChanged: (value) => _setState(() => _cardType = value ?? ''),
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
                onPressed: () => _setState(() => _billingIdentity = null),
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
}
