part of '../../screens/record_detail_screen.dart';

// Record detail: the payment card tile.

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
