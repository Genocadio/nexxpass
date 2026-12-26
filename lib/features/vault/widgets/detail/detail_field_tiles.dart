part of '../../screens/record_detail_screen.dart';

// Record detail: TOTP, field, URL, secret and password tiles.

/// A record's live 2FA code: the countdown view inside a card, wired to the
/// screen's copy-confirmation banner like every other secret here.
class _TotpTile extends StatelessWidget {
  final String stored;
  final bool large;
  final ValueChanged<String> onCopied;
  const _TotpTile({
    required this.stored,
    required this.onCopied,
    this.large = false,
  });

  @override
  Widget build(BuildContext context) {
    return _frostedCard(
      context: context,
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Authenticator code', style: AppText.caption(context)),
            const SizedBox(height: 4),
            TotpCodeView(stored: stored, large: large, onCopied: onCopied),
          ],
        ),
      ),
    );
  }
}

/// Call-to-action on a login with no 2FA yet: opens the editor with the
/// authenticator field focused, so linking a key is one scan away.
class _AddTotpTile extends StatelessWidget {
  final VoidCallback onPressed;
  const _AddTotpTile({required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return _frostedCard(
      context: context,
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: ListTile(
        leading: Icon(
          Icons.pin_outlined,
          color: Theme.of(context).colorScheme.primary,
        ),
        title: const Text('Add 2FA'),
        subtitle: const Text('Link an authenticator code to this entry'),
        trailing: const Icon(Icons.add_circle_outline),
        onTap: onPressed,
      ),
    );
  }
}

/// The non-email, non-phone identity fields worth showing in reading order.
List<(String, String)> _otherIdentityFields(rust.IdentityData? id) {
  if (id == null) return const [];
  final fields = <(String, String)>[
    ('Company', id.company),
    ('Address', id.fullAddress),
    ('Street address', id.streetAddress),
    ('Address (extra)', id.extendedAddress),
    ('City', id.locality),
    ('State / region', id.region),
    ('Postal code', id.postalCode),
    ('Country', id.country),
    ('SSN', id.ssn),
    ('Passport number', id.passportNumber),
    ('Driver license', id.licenseNumber),
  ];
  return [
    for (final f in fields)
      if (f.$2.trim().isNotEmpty) (f.$1, f.$2.trim()),
  ];
}

class _FieldTile extends StatelessWidget {
  final String label;
  final String value;
  final VoidCallback? onCopy;
  final bool showFavorite;

  const _FieldTile({
    required this.label,
    required this.value,
    this.onCopy,
    this.showFavorite = false,
  });

  @override
  Widget build(BuildContext context) {
    return _frostedCard(
      context: context,
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: ListTile(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                label,
                style: AppText.caption(context),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (showFavorite) ...[
              const SizedBox(width: 6),
              const Icon(
                Icons.star_rounded,
                size: 16,
                color: AppColors.favorite,
              ),
            ],
          ],
        ),
        subtitle: Text(value),
        trailing: onCopy != null
            ? IconButton(
                icon: const Icon(Icons.copy_outlined),
                tooltip: 'Copy',
                onPressed: onCopy,
              )
            : null,
      ),
    );
  }
}

/// Displays a friendly app name (for Android/iOS app links) or main domain
/// (for websites) by default, and reveals the raw link/identifier on
/// long-press (mobile) or double-click (desktop).
class _UrlTile extends StatefulWidget {
  final bool isPrimary;
  final String url;
  final VoidCallback? onCopy;
  final bool showFavorite;

  const _UrlTile({
    this.isPrimary = false,
    required this.url,
    this.onCopy,
    this.showFavorite = false,
  });

  @override
  State<_UrlTile> createState() => _UrlTileState();
}

class _UrlTileState extends State<_UrlTile> {
  bool _showFull = false;

  void _toggle(UriDisplayInfo info) {
    if (info.display == widget.url.trim()) return;
    setState(() => _showFull = !_showFull);
  }

  @override
  Widget build(BuildContext context) {
    final info = formatUriDisplay(widget.url);
    final hasMore = info.display != widget.url.trim();
    final labelText = widget.isPrimary ? '${info.label} (Primary)' : info.label;
    final scheme = Theme.of(context).colorScheme;

    return _frostedCard(
      context: context,
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: hasMore ? () => _toggle(info) : null,
        onDoubleTap: hasMore ? () => _toggle(info) : null,
        child: ListTile(
          leading: Icon(
            info.isAndroidApp
                ? Icons.android_rounded
                : (info.isIosApp
                      ? Icons.phone_iphone_rounded
                      : Icons.language_rounded),
            size: 20,
            color: scheme.onSurfaceVariant,
          ),
          title: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  labelText,
                  style: AppText.caption(context),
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
          subtitle: Row(
            children: [
              if (info.isInsecureHttp) ...[
                const Tooltip(
                  message: 'Insecure HTTP link',
                  child: Icon(
                    Icons.lock_open_rounded,
                    size: 15,
                    color: AppColors.warningStrong,
                  ),
                ),
                const SizedBox(width: 5),
              ],
              Expanded(
                child: Text(
                  _showFull ? widget.url : info.display,
                  maxLines: _showFull ? 6 : 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          trailing: widget.onCopy != null
              ? IconButton(
                  icon: const Icon(Icons.copy_outlined),
                  tooltip: info.isApp ? 'Copy App ID' : 'Copy URL',
                  onPressed: widget.onCopy,
                )
              : null,
        ),
      ),
    );
  }
}

/// A masked secret that owns its own reveal state.
///
/// [_PasswordTile] takes visibility from the screen because a login has a
/// single password, so one toggle is the right model there. A record like an
/// SSH key or an API credential carries several secrets, and revealing one
/// must not reveal the rest — so each tile remembers its own state.
class _SecretTile extends StatefulWidget {
  final String label;
  final String value;
  final VoidCallback onCopy;

  /// Private keys and connection strings need more than one clamped line.
  final bool multiline;

  const _SecretTile({
    required this.label,
    required this.value,
    required this.onCopy,
    this.multiline = false,
  });

  @override
  State<_SecretTile> createState() => _SecretTileState();
}

class _SecretTileState extends State<_SecretTile> {
  bool _visible = false;

  @override
  Widget build(BuildContext context) {
    return _frostedCard(
      context: context,
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: ListTile(
        title: Text(widget.label, style: AppText.caption(context)),
        subtitle: Text(
          _visible ? widget.value : '••••••••••••',
          maxLines: _visible && widget.multiline ? 12 : 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: Icon(_visible ? Icons.visibility_off : Icons.visibility),
              tooltip: _visible ? 'Hide' : 'Show',
              onPressed: () => setState(() => _visible = !_visible),
            ),
            IconButton(
              icon: const Icon(Icons.copy_outlined),
              tooltip: 'Copy',
              onPressed: widget.onCopy,
            ),
          ],
        ),
      ),
    );
  }
}

class _PasswordTile extends StatelessWidget {
  final String password;
  final bool visible;
  final VoidCallback onToggleVisibility;
  final VoidCallback onCopy;
  const _PasswordTile({
    required this.password,
    required this.visible,
    required this.onToggleVisibility,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    return _frostedCard(
      context: context,
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: ListTile(
        title: Text('Password', style: AppText.caption(context)),
        subtitle: AnimatedSwitcher(
          duration: const Duration(milliseconds: 180),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, animation) =>
              FadeTransition(opacity: animation, child: child),
          child: Text(
            visible ? password : '••••••••••••',
            key: ValueKey(visible),
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                transitionBuilder: (child, animation) =>
                    ScaleTransition(scale: animation, child: child),
                child: Icon(
                  visible ? Icons.visibility_off : Icons.visibility,
                  key: ValueKey(visible),
                ),
              ),
              tooltip: visible ? 'Hide' : 'Show',
              onPressed: onToggleVisibility,
            ),
            IconButton(
              icon: const Icon(Icons.copy_outlined),
              tooltip: 'Copy',
              onPressed: onCopy,
            ),
          ],
        ),
      ),
    );
  }
}
