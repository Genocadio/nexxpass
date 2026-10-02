import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../providers/vault_provider.dart';
import '../../../services/clipboard_service.dart';
import '../../../services/favicon_cache.dart';
import '../../../services/totp_service.dart';
import '../../../services/vault_service.dart';
import '../../../features/authentication/providers/auth_provider.dart';
import '../../../widgets/vault_favicon.dart';
import '../../autofill/autofill_bridge.dart';
import '../../autofill/autofill_platform_service.dart';
import '../../settings/providers/settings_provider.dart';

class VaultHomeScreen extends ConsumerStatefulWidget {
  const VaultHomeScreen({super.key});

  @override
  ConsumerState<VaultHomeScreen> createState() => _VaultHomeScreenState();
}

class _VaultHomeScreenState extends ConsumerState<VaultHomeScreen> {
  final _searchController = TextEditingController();

  /// Set by holding the dock's shield: the central filter pill slides away
  /// while the floating shield and add buttons stay put.
  bool _dockHidden = false;

  @override
  void initState() {
    super.initState();
    _loadRecords();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadRecords() async {
    try {
      final pending = await processPendingAutofillSaves();
      // A capture that collides with an already-saved record is never written
      // silently: ask the user whether to update it in place first.
      for (final conflict in pending.conflicts) {
        if (!mounted) {
          await _requeueConflict(conflict);
          continue;
        }
        await _confirmConflict(conflict);
      }
      final records = await VaultService.instance.listRecords();
      if (mounted) {
        ref.read(recordsProvider.notifier).state = records;
        // Warm the icon cache from here so every download happens in the
        // background, silently — rows render from disk once it lands, with
        // no refresh and no announcement.
        if (ref.read(websiteIconsEnabledProvider)) {
          FaviconCache.instance.warm(
            records
                .map((r) => extractDomain(null, title: r.title))
                .whereType<String>()
                .toSet(),
          );
        }
        if (pending.savedCount > 0) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Saved ${pending.savedCount} credential${pending.savedCount > 1 ? "s" : ""} captured from autofill.',
              ),
            ),
          );
        }
      }
    } catch (_) {
      // A silent empty list is unusable: say the load failed and that a
      // pull-to-refresh retries. Guarded by `mounted` — the failure often
      // means the vault locked (and the screen went away) mid-load.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text("Couldn't load your vault. Pull down to retry."),
          ),
        );
      }
    }
  }

  /// Offers Update / Save as new / Discard for a captured credential whose site
  /// already has a record, and only writes once the user has chosen.
  Future<void> _confirmConflict(AutofillSaveConflict conflict) async {
    final existingTitle = conflict.existing['title'] ?? '';
    final existingUsername = conflict.existing['username'] ?? '';
    final isCard = conflict.existing['recordType'] == 'card';
    // A card is identified by its number, which the collision check already
    // compared; there is no username to quote back to the user.
    final identified = isCard
        ? 'for "$existingTitle"'
        : 'for "$existingTitle" ($existingUsername)';
    final decision = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(isCard ? 'Update saved card?' : 'Update saved login?'),
        content: Text(
          'A ${isCard ? "card" : "login"} $identified is already saved. '
          'Update it with the newly captured details?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'discard'),
            child: const Text('Discard'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'new'),
            child: const Text('Save as new'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'update'),
            child: const Text('Update'),
          ),
        ],
      ),
    );
    if (decision == null || decision == 'discard') return;
    final result =
        await resolveAutofillSave(conflict.capture, action: decision);
    if (result['success'] != true) {
      // Write failed (vault locked again mid-drain, …): keep the capture so
      // it can be confirmed on a later visit instead of losing it.
      await _requeueConflict(conflict);
    }
  }

  Future<void> _requeueConflict(AutofillSaveConflict conflict) async {
    try {
      await AutofillPlatformService.instance
          .addPendingSave(jsonEncode(conflict.capture));
    } catch (_) {
      // Best-effort: re-queueing must never break the vault screen.
    }
  }

  Future<void> _lock() async {
    try {
      await VaultService.instance.lockVault();
    } catch (_) {
      // Lock must not crash even if Rust throws.
    }
    if (!mounted) return;
    ref.read(isUnlockedProvider.notifier).state = false;
    ref.read(recordsProvider.notifier).state = [];
    ref.read(searchQueryProvider.notifier).state = '';
    ref.read(recordTypeFilterProvider.notifier).state = null;
    try {
      context.go('/unlock');
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final records = ref.watch(filteredRecordsProvider);
    final activeType = ref.watch(recordTypeFilterProvider);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      // No AppBar: the header below carries the brand mark and search in one
      // row, which leaves the full height for the list instead of a bar that
      // only repeats the app name on every screen.
      body: Column(
        children: [
          SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              // Search only: the brand mark moved down into the dock, where
              // it doubles as the app menu.
              child: _buildSearchField(),
            ),
          ),
          Expanded(
            child: records.isEmpty
                ? _EmptyState(
                    isFiltered: _searchController.text.isNotEmpty ||
                        activeType != null,
                    onAdd: () => context.push('/vault/new'),
                  )
                : RefreshIndicator(
                    onRefresh: _loadRecords,
                    child: ListView.builder(
                      // Room for the floating dock plus its margin at the
                      // bottom of every page of the list; less once the
                      // central pill is hidden, but never none — the round
                      // shield and add buttons still float there.
                      padding: EdgeInsets.only(
                        top: 8,
                        bottom: _dockHidden ? 64 : 120,
                      ),
                      itemCount: records.length,
                      itemBuilder: (context, i) {
                        final rec = records[i];
                        final isCard = rec.recordType == 'card';
                        // An authenticator is a 2FA entry, not a credential:
                        // its own icon keeps it visually distinct from logins
                        // (its subtitle is the Rust-projected "Issuer
                        // (account)" label, so `username` needs no branch).
                        final isAuthenticator =
                            rec.recordType == 'authenticator';
                        return ListTile(
                          leading: isAuthenticator
                              ? CircleAvatar(
                                  backgroundColor:
                                      scheme.tertiaryContainer,
                                  child: Icon(
                                    Icons.pin_outlined,
                                    color: scheme.onTertiaryContainer,
                                  ),
                                )
                              : isCard
                              ? CircleAvatar(
                                  backgroundColor:
                                      scheme.secondaryContainer,
                                  child: Icon(
                                    Icons.credit_card,
                                    color: scheme.onSecondaryContainer,
                                  ),
                                )
                              : VaultFavicon(
                                  url: null,
                                  title: rec.title,
                                  size: 40,
                                ),
                          title: Text(rec.title),
                          // A card has no username, and its number is
                          // deliberately absent from the list summary, so the
                          // brand is the only useful subtitle available here.
                          subtitle: Text(
                              isCard ? (rec.cardBrand ?? 'Payment card') : rec.username),
                          // A row that carries a 2FA code never shows the
                          // code itself — it gets the clock ring, which
                          // counts the current step down and copies the live
                          // code when tapped. Rows without 2FA just page
                          // through to their detail screen.
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (hasTwoFactor(rec)) ...[
                                _TotpClockButton(uuid: rec.uuid),
                                const SizedBox(width: 4),
                              ],
                              const Icon(Icons.chevron_right),
                            ],
                          ),
                          onTap: () =>
                              context.push('/vault/record/${rec.uuid}'),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      floatingActionButton: _FilterDock(
        selected: activeType,
        hidden: _dockHidden,
        onToggleHidden: () => setState(() => _dockHidden = !_dockHidden),
        onToggle: (type) =>
            ref.read(recordTypeFilterProvider.notifier).state =
                ref.read(recordTypeFilterProvider) == type ? null : type,
        // The chosen kind rides the route, so the editor opens already shaped
        // for a login, card, identity or authenticator.
        onAdd: (kind) => context.push('/vault/new?type=$kind'),
        onSettings: () => context.push('/settings'),
        onLock: _lock,
      ),
    );
  }

  Widget _buildSearchField() {
    return TextField(
      controller: _searchController,
      onChanged: (q) => ref.read(searchQueryProvider.notifier).state = q,
      decoration: InputDecoration(
        hintText: 'Search your vault…',
        prefixIcon: const Icon(Icons.search),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(30)),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        suffixIcon: _searchController.text.isNotEmpty
            ? IconButton(
                icon: const Icon(Icons.clear),
                onPressed: () {
                  _searchController.clear();
                  ref.read(searchQueryProvider.notifier).state = '';
                },
              )
            : null,
      ),
    );
  }
}

/// The floating dock: the shield menu on the left, the type filters in the
/// middle, add on the right — no separator between them.
///
/// The three parts are **separate floating pieces**, not one slab: holding
/// the shield detaches the centre — only the filter pill slides away, while
/// the round shield and add buttons keep floating in place.
///
/// Single-select filters — tapping the active type clears it (back to
/// showing everything), so there is no separate "All" button to hunt for.
/// There is deliberately no 2FA filter: 2FA now lives *with* its records,
/// and every code-carrying row carries its own copy-clock button instead.
///
/// The shield is the brand mark, the app menu and the dock's hide control in
/// one:
///  - **Tap** → a menu with Settings and Lock vault, anchored on the shield
///    itself (it opens above the button, not above the dock).
///  - **Hold** → the central filter pill slides away; hold again to bring it
///    back.
class _FilterDock extends StatelessWidget {
  const _FilterDock({
    required this.selected,
    required this.onToggle,
    required this.onAdd,
    required this.onSettings,
    required this.onLock,
    required this.hidden,
    required this.onToggleHidden,
  });

  final String? selected;
  final ValueChanged<String> onToggle;
  final ValueChanged<String> onAdd;
  final VoidCallback onSettings;
  final VoidCallback onLock;

  /// Whether the central filter pill is detached (only it hides).
  final bool hidden;
  final VoidCallback onToggleHidden;

  /// The add menu: each entry opens the editor already shaped for that kind,
  /// instead of one generic form the user has to re-classify after the fact.
  static const List<(String, String, IconData)> _addItems = [
    ('login', 'Login', Icons.key_outlined),
    ('card', 'Card', Icons.credit_card_outlined),
    ('identity', 'Identity', Icons.badge_outlined),
    ('authenticator', 'Authenticator', Icons.pin_outlined),
  ];

  @override
  Widget build(BuildContext context) {
    // A toolbar, not a tight little pill: nearly the full width of the
    // screen (capped so it does not stretch absurdly wide on tablets), with
    // the shield and add buttons pinned to its ends.
    final width = (MediaQuery.sizeOf(context).width - 24).clamp(0.0, 560.0);
    return SizedBox(
      width: width,
      // Fixed height so nothing shifts vertically when the centre detaches.
      height: 60,
      child: Row(
        children: [
          _DockShieldButton(
            onSettings: onSettings,
            onLock: onLock,
            onToggleHidden: onToggleHidden,
          ),
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              transitionBuilder: (child, animation) => ScaleTransition(
                scale: animation,
                child: FadeTransition(opacity: animation, child: child),
              ),
              child: hidden
                  ? const SizedBox.shrink(
                      key: ValueKey('dock-filters-hidden'),
                    )
                  : _DockFiltersPill(
                      key: const ValueKey('dock-filters'),
                      selected: selected,
                      onToggle: onToggle,
                    ),
            ),
          ),
          _DockAddButton(onAdd: onAdd),
        ],
      ),
    );
  }
}

/// The detachable middle of the dock: the type filters in their own rounded
/// pill. This is the only part that hides — the round shield and add buttons
/// stay floating whatever happens to it.
class _DockFiltersPill extends StatelessWidget {
  const _DockFiltersPill({
    super.key,
    required this.selected,
    required this.onToggle,
  });

  final String? selected;
  final ValueChanged<String> onToggle;

  static const List<(String, String, IconData)> _filters = [
    ('login', 'Logins', Icons.key_outlined),
    ('card', 'Cards', Icons.credit_card_outlined),
    ('identity', 'Identities', Icons.badge_outlined),
  ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      elevation: 6,
      color: scheme.surfaceContainerHigh,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        // Never overflow: on a narrow screen the filters scale down slightly.
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (type, label, icon) in _filters)
                _DockButton(
                  label: label,
                  icon: icon,
                  selected: selected == type,
                  onTap: () => onToggle(type),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One dock filter button: icon over label, tinted while its type is active.
///
/// Deliberately generous (20px icon over an 11px label, ~48×45 touch
/// footprint) — the dock is the primary control surface of the screen, not a
/// toolbar afterthought.
class _DockButton extends StatelessWidget {
  const _DockButton({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final foreground =
        selected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant;
    return Tooltip(
      message: selected ? 'Show all items' : 'Show $label only',
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: selected ? scheme.primaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 22px, the same as the shield and add glyphs — no filter may
              // read as smaller or larger than its neighbours.
              Icon(icon, size: 22, color: foreground),
              const SizedBox(height: 3),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: foreground,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The dock's left control: the NexxPass shield, floating as its own circle.
///
/// Tap opens the app menu (Settings, Lock vault), anchored on the shield
/// itself so it opens *above the button* rather than above the dock. Holding
/// it detaches the central filter pill — the shield is the most forgiving
/// thing to press and hold, so it also carries the "get out of the way"
/// gesture.
class _DockShieldButton extends StatelessWidget {
  const _DockShieldButton({
    required this.onSettings,
    required this.onLock,
    required this.onToggleHidden,
  });

  final VoidCallback onSettings;
  final VoidCallback onLock;
  final VoidCallback onToggleHidden;

  /// Opens the app menu anchored **above the shield itself**.
  ///
  /// Deliberately not `showMenu`: the default popup has its own surface
  /// surface colour, its own shape and a drop shadow that reads as a foreign
  /// slab next to the dock. This is the same themed card the rest of the app
  /// uses — `surfaceContainerHigh`, 16px radius, tonal elevation — so the
  /// menu looks like it belongs to the shield it hangs off.
  Future<void> _openMenu(BuildContext context) async {
    final box = context.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (box == null || overlay == null) return;
    // Anchored above the button: the menu's bottom-left corner sits over the
    // shield's top-left corner, so it grows upward, never over the dock.
    final anchor = box.localToGlobal(box.size.topLeft(Offset.zero), ancestor: overlay);
    final choice = await _showDockPopup(
      context,
      anchor: anchor,
      items: const [
        (value: 'settings', label: 'Settings', icon: Icons.settings_outlined),
        (value: 'lock', label: 'Lock vault', icon: Icons.lock_outline),
      ],
    );
    if (choice == 'settings') {
      onSettings();
    } else if (choice == 'lock') {
      onLock();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.primaryContainer,
      elevation: 6,
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: Tooltip(
        // Manual: the long press belongs to hiding the dock, not the tooltip.
        triggerMode: TooltipTriggerMode.manual,
        message: 'NexxPass menu',
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: () => _openMenu(context),
          onLongPress: onToggleHidden,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Icon(
              Icons.shield_outlined,
              size: 22,
              color: scheme.onPrimaryContainer,
            ),
          ),
        ),
      ),
    );
  }
}

/// The dock's right control: the add button.
///
/// Tapping it offers the kinds of record that can be created — Login, Card,
/// Identity, Authenticator — and opens the editor already shaped for the
/// chosen one. The popup is the same themed card as the shield's menu and
/// hangs above the button.
class _DockAddButton extends StatelessWidget {
  const _DockAddButton({required this.onAdd});

  /// Called with the kind to create: `'login'`, `'card'`, `'identity'` or
  /// `'authenticator'`.
  final ValueChanged<String> onAdd;

  Future<void> _openMenu(BuildContext context) async {
    final box = context.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (box == null || overlay == null) return;
    // Right-aligned above the button, so the menu stays on screen on the
    // right-hand edge rather than running off it.
    final anchor =
        box.localToGlobal(box.size.topRight(Offset.zero), ancestor: overlay);
    final choice = await _showDockPopup(
      context,
      anchor: anchor,
      alignRight: true,
      items: _FilterDock._addItems
          .map((e) => (value: e.$1, label: e.$2, icon: e.$3))
          .toList(),
    );
    if (choice != null) onAdd(choice);
  }

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      // Manual: the tap belongs to the menu, not the tooltip.
      triggerMode: TooltipTriggerMode.manual,
      message: 'Add item',
      child: FloatingActionButton.small(
        heroTag: 'filter-dock-add',
        onPressed: () => _openMenu(context),
        child: const Icon(Icons.add),
      ),
    );
  }
}

/// One row of a dock popup.
typedef _DockMenuItem = ({String value, String label, IconData icon});

/// Shows a [_DockPopup] and resolves with the chosen value (null when the
/// user taps away).
///
/// A general dialog rather than `showDialog`: the stock dialog wraps its
/// content in a `SafeArea`, which would offset the absolute anchor math, and
/// the route's own scale/fade is what makes the card look like it grows out
/// of the button it belongs to.
Future<String?> _showDockPopup(
  BuildContext context, {
  required Offset anchor,
  required List<_DockMenuItem> items,
  bool alignRight = false,
}) {
  return showGeneralDialog<String>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.15),
    barrierDismissible: true,
    barrierLabel: 'Dismiss menu',
    transitionDuration: const Duration(milliseconds: 160),
    pageBuilder: (ctx, _, _) => _DockPopup(
      anchor: anchor,
      alignRight: alignRight,
      items: items,
    ),
    transitionBuilder: (ctx, animation, _, child) {
      final curved = CurvedAnimation(parent: animation, curve: Curves.easeOut);
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.92, end: 1).animate(curved),
          alignment:
              alignRight ? Alignment.bottomRight : Alignment.bottomLeft,
          child: child,
        ),
      );
    },
  );
}

/// The themed popup the dock's shield and add buttons open.
///
/// Rendered as a translucent barrier plus a positioned card, so it reads as
/// part of the app (surface container colour, rounded corners, tonal
/// elevation) rather than a stock menu; [anchor] is the top-left corner of
/// the button it belongs to, and the card sits directly above it.
class _DockPopup extends StatelessWidget {
  const _DockPopup({
    required this.anchor,
    required this.items,
    this.alignRight = false,
  });

  final Offset anchor;
  final List<_DockMenuItem> items;

  /// When true the card's right edge meets [anchor] instead of its left — the
  /// right-hand button's menu.
  final bool alignRight;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const gap = 8.0;
    const itemHeight = 44.0;
    return Stack(
      children: [
        Positioned(
          left: alignRight ? null : anchor.dx,
          right: alignRight
              ? MediaQuery.sizeOf(context).width - anchor.dx
              : null,
          bottom: MediaQuery.sizeOf(context).height - anchor.dy + gap,
          child: Material(
            color: scheme.surfaceContainerHigh,
            elevation: 6,
            clipBehavior: Clip.antiAlias,
            borderRadius: BorderRadius.circular(16),
            child: IntrinsicWidth(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final item in items)
                    InkWell(
                      onTap: () => Navigator.of(context).pop(item.value),
                      child: SizedBox(
                        height: itemHeight,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Row(
                            children: [
                              Icon(
                                item.icon,
                                size: 22,
                                color: scheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 12),
                              Text(
                                item.label,
                                style: Theme.of(context)
                                    .textTheme
                                    .bodyMedium
                                    ?.copyWith(
                                      color: scheme.onSurface,
                                      fontWeight: FontWeight.w500,
                                    ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The copy button for a row that carries a 2FA code.
///
/// The current code is deliberately **never** rendered in the list: the
/// button is a clock inside a ring that depletes over the code's step, and
/// tapping it fetches the record's key, generates the live code and hands it
/// to the auto-clearing clipboard. The clock morphs into a checkmark while
/// the copy is confirmed; a SnackBar reports it for screen readers.
class _TotpClockButton extends StatefulWidget {
  const _TotpClockButton({required this.uuid});

  final String uuid;

  @override
  State<_TotpClockButton> createState() => _TotpClockButtonState();
}

class _TotpClockButtonState extends State<_TotpClockButton> {
  /// Ring refresh cadence. Faster than the per-second text countdown so the
  /// ring reads as a sweeping hand, but slow enough that a list of them
  /// costs nothing.
  static const _ringTick = Duration(milliseconds: 250);

  Timer? _ringTimer;
  Timer? _confirmTimer;

  /// Seconds per code step for the ring (the real value replaces it after
  /// the first copy if the setup uses a non-default period).
  int _period = 30;

  /// Fraction of the current step still left, `0..1`, full at step start.
  double _progress = 1;

  bool _copied = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _progress = _progressNow();
    _ringTimer = Timer.periodic(_ringTick, (_) {
      if (!mounted) return;
      final p = _progressNow();
      if ((p - _progress).abs() > 0.0005) {
        setState(() => _progress = p);
      }
    });
  }

  @override
  void dispose() {
    _ringTimer?.cancel();
    _confirmTimer?.cancel();
    super.dispose();
  }

  /// Where the ring should be right now, computed off the wall clock so it
  /// stays phase-locked to the real TOTP step even across missed ticks.
  double _progressNow() {
    final periodMs = _period * 1000;
    final elapsedMs = DateTime.now().millisecondsSinceEpoch % periodMs;
    return 1 - elapsedMs / periodMs;
  }

  Future<void> _copy() async {
    if (_busy) return;
    _busy = true;
    try {
      // The list summary carries no secret by design, so the live code comes
      // from a single record read + generate at tap time.
      final rec = await VaultService.instance.getRecord(widget.uuid);
      final stored = rec.totpSecret;
      if (stored == null || stored.isEmpty) {
        _report('This entry has no 2FA key.');
        return;
      }
      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final res = await TotpService.instance.generate(stored, nowSec);
      if (!res.valid) {
        _report("Couldn't copy the 2FA code.");
        return;
      }
      ClipboardService.instance.copyWithAutoClear(res.code);
      if (!mounted) return;
      setState(() {
        _copied = true;
        if (res.period > 0) _period = res.period;
        _progress = _progressNow();
      });
      _confirmTimer?.cancel();
      _confirmTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _copied = false);
      });
      _report('2FA code copied.');
    } catch (_) {
      // A locked vault mid-tap, a bridge failure — never crash the list.
      _report("Couldn't copy the 2FA code.");
    } finally {
      _busy = false;
    }
  }

  void _report(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 2),
      ));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ringColor = _copied ? scheme.primary : scheme.tertiary;
    return Tooltip(
      message: 'Copy 2FA code',
      child: Semantics(
        button: true,
        label: _copied ? '2FA code copied' : 'Copy 2FA code',
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: _copy,
          child: SizedBox(
            width: 40,
            height: 40,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned.fill(
                  child: Padding(
                    padding: const EdgeInsets.all(5),
                    child: CircularProgressIndicator(
                      value: _progress,
                      strokeWidth: 2.5,
                      backgroundColor: scheme.surfaceContainerHighest,
                      valueColor: AlwaysStoppedAnimation<Color>(ringColor),
                    ),
                  ),
                ),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  transitionBuilder: (child, anim) => ScaleTransition(
                    scale: anim,
                    child: FadeTransition(opacity: anim, child: child),
                  ),
                  child: Icon(
                    _copied ? Icons.check : Icons.schedule,
                    key: ValueKey<bool>(_copied),
                    size: 18,
                    color: _copied ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final bool isFiltered;
  final VoidCallback onAdd;
  const _EmptyState({required this.isFiltered, required this.onAdd});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.lock_open_outlined, size: 72, color: Colors.grey),
          const SizedBox(height: 16),
          Text(
            isFiltered ? 'No results found.' : 'No items yet.',
            style: const TextStyle(fontSize: 18, color: Colors.grey),
          ),
          if (!isFiltered) ...[
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onAdd,
              icon: const Icon(Icons.add),
              label: const Text('Add your first login or card'),
            ),
          ],
        ],
      ),
    );
  }
}
