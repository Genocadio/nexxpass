import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/authentication/providers/auth_provider.dart';
import '../features/vault/providers/vault_provider.dart';
import '../services/clipboard_service.dart';
import '../services/vault_service.dart';
import 'router.dart';

/// Closes the Rust session, swallowing any error — a lock must never crash
/// the app, whatever the bridge throws.
Future<void> closeVaultSession() async {
  try {
    await VaultService.instance.lockVault();
  } catch (_) {
    // Best-effort: the DEK is cleared by the Rust side even if the call
    // reports a storage problem, and a throwing lock must not take the UI
    // down with it.
  }
}

/// Everything a lock does *after* the session is closed: drop the decrypted
/// list and the transient UI state, then land on the unlock screen.
///
/// Shared by the manual **Lock vault** button and the auto-lock observer so
/// the two can never drift apart — a `recordTypeFilterProvider` reset on one
/// path but not the other makes the re-unlocked list look half-empty.
///
/// Takes the ref's `read` (`WidgetRef` and `Ref` tear off to the same shape)
/// so each caller keeps its own concerns: the observer must refuse to lock
/// during an autofill unlock session, the button must not.
void finishVaultLock(T Function<T>(ProviderListenable<T>) read) {
  // Locking is a hard stop for anything we put on the clipboard: a copied
  // password must not stay pasteable after the vault is closed. clearNow is a
  // best-effort (it only wipes a clip that still holds our value).
  unawaited(ClipboardService.instance.clearNow());
  read(isUnlockedProvider.notifier).state = false;
  read(recordsProvider.notifier).state = [];
  // Rows hold fetched authenticator secrets to draw their live code; a lock
  // drops them along with the record list, so no key outlives the session.
  clearPendingTotpBatch();
  read(totpSecretsProvider.notifier).state = {};
  read(searchQueryProvider.notifier).state = '';
  read(recordTypeFilterProvider.notifier).state = null;
  try {
    read(appRouterProvider).go('/unlock');
  } catch (_) {
    // Navigation may fail if the widget tree (or its router) is gone — a
    // test pumping a bare MaterialApp has no router at all.
  }
}
