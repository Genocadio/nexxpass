import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/rust/api/core.dart' as rust;
import '../../services/vault_service.dart';
import '../biometric/biometric_unlock_service.dart';
import '../vault/providers/vault_provider.dart' show defaultFolderUuid;
import 'passkey_platform_service.dart';

/// Registers the Dart-side handler for `onPasskeyRequest`.
///
/// Called from `bootstrap` once the Rust bridge is up. The handler is
/// deliberately fire-and-forget: Kotlin retries the invoke until it answers,
/// and the ceremony then completes asynchronously through the
/// [PasskeyPlatformService] completions. Returning immediately stops Kotlin's
/// retry loop without blocking the platform thread.
void registerPasskeyChannelHandler() {
  kPasskeyChannel.setMethodCallHandler((call) async {
    if (call.method == 'onPasskeyRequest') {
      final raw = call.arguments;
      if (raw is! Map) return null;
      final args = Map<String, Object?>.from(raw);
      // Never let a ceremony error escape into the channel: an unhandled
      // exception here would make Kotlin retry forever. The controller
      // cancels the ceremony itself on failure.
      unawaited(
        PasskeyCeremonyController.instance.handleRequest(args).catchError((
          Object e,
        ) {
          debugPrint('[PasskeyCeremony] handler error: $e');
        }),
      );
      return null;
    }
    throw MissingPluginException('Unknown passkey method: ${call.method}');
  });
}

/// Lifecycle of one passkey ceremony.
enum PasskeyCeremonyStatus {
  /// No ceremony in flight; the overlay is hidden.
  idle,

  /// The vault is locked; the overlay shows the unlock form.
  needsUnlock,

  /// The create flow found existing logins for this site and the overlay is
  /// waiting for the user to pick where the new credential should live (or
  /// to keep it as a standalone entry).
  chooseTarget,

  /// A biometric prompt is on screen (user verification).
  verifying,

  /// The Rust core is running the ceremony (register / authenticate /
  /// discover). The overlay shows a progress card.
  working,

  /// The ceremony completed and the result was handed to Kotlin. The overlay
  /// briefly shows a success state, then returns to [idle].
  done,

  /// The ceremony failed or was cancelled. The overlay shows the error.
  error,
}

/// One existing login the create flow offers as the new passkey's home.
@immutable
class PasskeyAttachCandidate {
  const PasskeyAttachCandidate({
    required this.uuid,
    required this.title,
    required this.username,
  });

  final String uuid;
  final String title;
  final String username;
}

/// Everything the overlay needs to render one ceremony.
@immutable
class PasskeyCeremonyState {
  const PasskeyCeremonyState({
    this.status = PasskeyCeremonyStatus.idle,
    this.flow,
    this.requestJson,
    this.origin,
    this.rpId,
    this.credentialId,
    this.rpName,
    this.userName,
    this.userVerification,
    this.errorMessage,
    this.attachCandidates = const [],
    this.clientDataHash,
  });

  static const PasskeyCeremonyState idle = PasskeyCeremonyState();

  final PasskeyCeremonyStatus status;

  /// `"create"`, `"get_assertion"` or `"unlock_relay"`.
  final String? flow;
  final String? requestJson;
  final String? origin;
  final String? rpId;

  /// Present for `get_assertion` only.
  final String? credentialId;

  /// Parsed for display; falls back to [rpId].
  final String? rpName;
  final String? userName;

  /// `"required"`, `"preferred"` or `"discouraged"`, as parsed from the
  /// request options. Drives whether a biometric verification is prompted.
  final String? userVerification;

  final String? errorMessage;

  /// Existing logins for this site; only populated in
  /// [PasskeyCeremonyStatus.chooseTarget].
  final List<PasskeyAttachCandidate> attachCandidates;

  /// Pre-computed clientDataHash from the browser/framework.
  final Uint8List? clientDataHash;

  bool get isActive => status != PasskeyCeremonyStatus.idle;

  PasskeyCeremonyState copyWith({
    PasskeyCeremonyStatus? status,
    String? flow,
    String? requestJson,
    String? origin,
    String? rpId,
    String? credentialId,
    String? rpName,
    String? userName,
    String? userVerification,
    String? errorMessage,
    List<PasskeyAttachCandidate>? attachCandidates,
    Uint8List? clientDataHash,
    bool clearError = false,
  }) {
    return PasskeyCeremonyState(
      status: status ?? this.status,
      flow: flow ?? this.flow,
      requestJson: requestJson ?? this.requestJson,
      origin: origin ?? this.origin,
      rpId: rpId ?? this.rpId,
      credentialId: credentialId ?? this.credentialId,
      rpName: rpName ?? this.rpName,
      userName: userName ?? this.userName,
      userVerification: userVerification ?? this.userVerification,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      attachCandidates: attachCandidates ?? this.attachCandidates,
      clientDataHash: clientDataHash ?? this.clientDataHash,
    );
  }
}

/// Drives one passkey ceremony end to end.
///
/// Kotlin invokes `onPasskeyRequest` on the channel; the handler calls
/// [handleRequest], which parses the options, ensures the vault is unlocked
/// (prompting via the overlay when it is not), performs user verification
/// when the request asks for it, runs the ceremony through the Rust core,
/// and hands the result back to Kotlin via [PasskeyPlatformService].
///
/// The overlay ([PasskeyCeremonyOverlay]) watches [state] and renders the
/// unlock form / progress / error cards. A singleton so the channel handler,
/// the overlay, and tests all reach the same instance; tests replace it via
/// [instance] with injected fakes.
class PasskeyCeremonyController extends ChangeNotifier {
  PasskeyCeremonyController({
    PasskeyPlatformService? platform,
    BiometricUnlockService? biometric,
  }) : _platform = platform ?? const ChannelPasskeyPlatformService(),
       _biometric = biometric ?? const ChannelBiometricUnlockService();

  static PasskeyCeremonyController _instance = PasskeyCeremonyController();

  /// The app-wide ceremony controller.
  static PasskeyCeremonyController get instance => _instance;

  /// Replace the controller (tests only). Always reset in `tearDown`.
  @visibleForTesting
  static set instance(PasskeyCeremonyController controller) =>
      _instance = controller;

  final PasskeyPlatformService _platform;
  final BiometricUnlockService _biometric;

  /// The login the attach picker chose for the current create ceremony, or
  /// null for a standalone record (or when no picker was shown). Reset on
  /// every new request so a stale pick can never redirect a later ceremony.
  String? _attachToUuid;

  /// True when the user unlocked the vault (via biometric or master password)
  /// as part of this ceremony, which already satisfies user verification in a
  /// single step without prompting a second time.
  bool _verifiedDuringUnlock = false;

  PasskeyCeremonyState _state = PasskeyCeremonyState.idle;

  /// The current ceremony, for the overlay.
  PasskeyCeremonyState get state => _state;

  /// Called after the vault transitions from locked to unlocked during a
  /// ceremony, so the app shell can flip [isUnlockedProvider]. Set by
  /// `NexxPassApp` on startup.
  VoidCallback? onUnlocked;

  /// How long the success state stays visible before returning to idle.
  @visibleForTesting
  static const Duration successDisplayDuration = Duration(milliseconds: 900);

  // ── Entry point (channel handler) ────────────────────────────────────────

  /// Start (or restart) a ceremony from the Kotlin-invoked request map.
  ///
  /// Never throws: every failure path cancels the ceremony through
  /// [PasskeyPlatformService.cancel] so the waiting relying party sees a
  /// clean cancellation instead of hanging until its timeout.
  Future<void> handleRequest(Map<String, Object?> args) async {
    final flow = args['flow'] as String?;
    final requestJson = args['requestJson'] as String?;
    final origin = args['origin'] as String?;
    final rpId = args['rpId'] as String?;
    final credentialId = args['credentialId'] as String?;
    final clientDataHashRaw = args['clientDataHash'];
    final Uint8List? clientDataHash = clientDataHashRaw is Uint8List
        ? clientDataHashRaw
        : (clientDataHashRaw is List
              ? Uint8List.fromList(clientDataHashRaw.cast<int>())
              : null);

    if (flow == null || requestJson == null || origin == null || rpId == null) {
      debugPrint('[PasskeyCeremony] malformed request, cancelling');
      await _cancel();
      return;
    }
    if (flow != 'create' && flow != 'get_assertion' && flow != 'unlock_relay') {
      debugPrint('[PasskeyCeremony] unknown flow "$flow", cancelling');
      await _cancel();
      return;
    }
    if (flow == 'get_assertion' && credentialId == null) {
      debugPrint('[PasskeyCeremony] get_assertion without credentialId');
      await _cancel();
      return;
    }

    // A second request supersedes the first: the framework only ever has one
    // ceremony in flight, so cancelling the old one is correct.
    if (_state.isActive) {
      await _platform.cancel();
    }

    // Parse the options for display and the user-verification decision.
    // Parsing is pure and works while locked; a parse failure means the
    // request JSON is malformed and the ceremony cannot proceed.
    String? rpName;
    String? userName;
    String? userVerification;
    try {
      if (flow == 'create') {
        final opts = await VaultService.instance.parsePasskeyCreationOptions(
          requestJson,
        );
        rpName = opts.rpName ?? opts.rpId;
        userName = opts.userDisplayName ?? opts.userName;
        userVerification = opts.userVerification;
      } else {
        final opts = await VaultService.instance.parsePasskeyAssertionOptions(
          requestJson,
        );
        rpName = opts.rpId;
        userVerification = opts.userVerification;
      }
    } catch (e) {
      debugPrint('[PasskeyCeremony] option parse failed: $e');
      await _cancel();
      return;
    }

    _state = PasskeyCeremonyState(
      status: PasskeyCeremonyStatus.needsUnlock,
      flow: flow,
      requestJson: requestJson,
      origin: origin,
      rpId: rpId,
      credentialId: credentialId,
      rpName: rpName,
      userName: userName,
      userVerification: userVerification,
      clientDataHash: clientDataHash,
    );
    // A fresh request never carries the previous ceremony's attach target.
    _attachToUuid = null;
    _verifiedDuringUnlock = false;
    notifyListeners();

    final unlocked = await VaultService.instance.isUnlockedAsync();
    if (!unlocked) {
      // Stay in needsUnlock: the overlay shows the unlock form and the user
      // calls [submitPassword] or [submitBiometric].
      return;
    }

    await _runCeremony();
  }

  // ── Unlock form (overlay callbacks) ──────────────────────────────────────

  /// Advance the ceremony if the vault was unlocked externally while waiting
  /// in [PasskeyCeremonyStatus.needsUnlock].
  Future<void> onExternalVaultUnlocked() async {
    if (_state.status != PasskeyCeremonyStatus.needsUnlock) return;
    final unlocked = await VaultService.instance.isUnlockedAsync();
    if (!unlocked) return;
    _verifiedDuringUnlock = true;
    await _runCeremony();
  }

  /// Unlock or verify with the master password, then continue the ceremony.
  Future<void> submitPassword(String password) async {
    if (_state.status != PasskeyCeremonyStatus.needsUnlock) return;
    if (password.isEmpty) {
      _state = _state.copyWith(
        status: PasskeyCeremonyStatus.needsUnlock,
        errorMessage: 'Enter your master password',
      );
      notifyListeners();
      return;
    }
    _state = _state.copyWith(
      status: PasskeyCeremonyStatus.working,
      clearError: true,
    );
    notifyListeners();
    try {
      final encoded = encodeMasterPassword(password);
      if (await VaultService.instance.isUnlockedAsync()) {
        await VaultService.instance.verifyMasterPassword(encoded);
      } else {
        await VaultService.instance.unlockVault(encoded);
        onUnlocked?.call();
      }
      _verifiedDuringUnlock = true;
      await _runCeremony();
    } catch (_) {
      _state = _state.copyWith(
        status: PasskeyCeremonyStatus.needsUnlock,
        errorMessage: 'Incorrect master password',
      );
      notifyListeners();
    }
  }

  /// Unlock via the biometric channel, then continue the ceremony.
  Future<void> submitBiometric() async {
    if (_state.status != PasskeyCeremonyStatus.needsUnlock) return;
    _state = _state.copyWith(
      status: PasskeyCeremonyStatus.working,
      clearError: true,
    );
    notifyListeners();
    try {
      final meta = await VaultService.instance.loadBiometricMeta();
      if (meta == null) {
        throw StateError('Biometric unlock is not enrolled');
      }
      final secret = await _biometric.unlock(
        iv: meta.gcmIv,
        wrappedSecret: meta.wrappedSecret,
      );
      try {
        await VaultService.instance.unlockWithBiometricSecret(secret);
      } finally {
        // The decoded secret is immutable Dart-side; wipe the buffer the
        // channel handed us so a heap scan cannot recover it.
        secret.fillRange(0, secret.length, 0);
      }
      _verifiedDuringUnlock = true;
      onUnlocked?.call();
      await _runCeremony();
    } catch (e) {
      debugPrint('[PasskeyCeremony] biometric unlock failed: $e');
      _state = _state.copyWith(
        status: PasskeyCeremonyStatus.needsUnlock,
        errorMessage: 'Biometric unlock failed. Try your master password.',
      );
      notifyListeners();
    }
  }

  /// User dismissed the ceremony (barrier tap or Cancel button).
  Future<void> cancel() async {
    if (!_state.isActive) return;
    if (_state.status == PasskeyCeremonyStatus.done) {
      _state = PasskeyCeremonyState.idle;
      notifyListeners();
      return;
    }
    await _cancel();
  }

  /// Return to idle after the success state has been shown.
  void dismissSuccess() {
    if (_state.status == PasskeyCeremonyStatus.idle) return;
    _state = PasskeyCeremonyState.idle;
    notifyListeners();
  }

  /// Dismiss the error card back to idle (the ceremony is already cancelled).
  void dismissError() {
    if (_state.status != PasskeyCeremonyStatus.error) return;
    _state = PasskeyCeremonyState.idle;
    notifyListeners();
  }

  // ── Ceremony internals ───────────────────────────────────────────────────

  Future<void> _runCeremony() async {
    final s = _state;
    final flow = s.flow;
    final requestJson = s.requestJson;
    final origin = s.origin;
    final rpId = s.rpId;
    if (flow == null || requestJson == null || origin == null || rpId == null) {
      await _cancel();
      return;
    }

    // A create ceremony first asks where the credential should live when the
    // vault already holds logins for this site. The pause is deliberate:
    // filing a passkey on the wrong entry (or minting a duplicate record the
    // user meant to merge) is a mess to clean up, and the choice is one tap.
    if (flow == 'create') {
      final candidates = await _findAttachCandidates(rpId);
      if (candidates.isNotEmpty) {
        _state = s.copyWith(
          status: PasskeyCeremonyStatus.chooseTarget,
          attachCandidates: candidates,
          clearError: true,
        );
        notifyListeners();
        return;
      }
    }

    await _runCeremonySteps();
  }

  /// The attach picker's answer: [recordUuid] names the login to file the
  /// credential on, or null keeps it as a standalone passkey entry.
  Future<void> chooseTarget(String? recordUuid) async {
    if (_state.status != PasskeyCeremonyStatus.chooseTarget) return;
    _attachToUuid = recordUuid;
    await _runCeremonySteps();
  }

  /// Logins the vault already holds for this relying party — the attach
  /// picker's choices. A record that already carries a passkey is excluded:
  /// the Rust core refuses a second credential on one record, so offering it
  /// would only produce an error after the biometric prompt.
  ///
  /// Any failure (locked vault, matcher hiccup) degrades to "no candidates"
  /// rather than cancelling: a standalone entry is still a correct outcome.
  Future<List<PasskeyAttachCandidate>> _findAttachCandidates(
    String rpId,
  ) async {
    try {
      final matches = await VaultService.instance.fillRecordsForDomain(
        rpId,
        '',
        'login',
      );
      final out = <PasskeyAttachCandidate>[];
      final seen = <String>{};
      for (final m in matches) {
        if (m.recordType != 'login' || !seen.add(m.uuid)) continue;
        final rec = await VaultService.instance.getRecord(m.uuid);
        if (rec.recordType != rust.RecordType.login || rec.passkey != null) {
          continue;
        }
        out.add(
          PasskeyAttachCandidate(
            uuid: rec.uuid,
            title: rec.title,
            username: rec.username,
          ),
        );
      }
      return out;
    } catch (e) {
      debugPrint('[PasskeyCeremony] attach candidates unavailable: $e');
      return const [];
    }
  }

  Future<void> _runCeremonySteps() async {
    final s = _state;
    final flow = s.flow;
    final requestJson = s.requestJson;
    final origin = s.origin;
    final rpId = s.rpId;
    if (flow == null || requestJson == null || origin == null || rpId == null) {
      await _cancel();
      return;
    }

    // User verification. The Rust core sets the UV flag in the
    // authenticator data only when user verification was actually performed.
    // Prompt when the request asks for it and the device can; when the vault
    // was just unlocked (or verified) during this ceremony, that step already
    // verified the user. If the vault was already open and no system
    // authenticator is available:
    //  - `required` transitions to [PasskeyCeremonyStatus.needsUnlock] so the
    //    user must verify their master password before UV=true is asserted.
    //  - `preferred` proceeds with `userVerified = false` (UP=1, UV=0).
    var effectiveRequestJson = requestJson;
    bool userVerified = _verifiedDuringUnlock;
    if (flow != 'unlock_relay' && !_verifiedDuringUnlock) {
      final wantsVerification =
          s.userVerification == 'required' || s.userVerification == 'preferred';
      if (wantsVerification) {
        if (await _systemVerifierAvailable()) {
          _state = s.copyWith(
            status: PasskeyCeremonyStatus.verifying,
            clearError: true,
          );
          notifyListeners();
          final verified = await _biometric.verify();
          if (verified) {
            userVerified = true;
          } else {
            if (s.userVerification == 'required') {
              await _cancelWith('Verification was required but not completed.');
              return;
            }
            userVerified = false;
          }
        } else if (s.userVerification == 'required') {
          _state = s.copyWith(
            status: PasskeyCeremonyStatus.needsUnlock,
            clearError: true,
          );
          notifyListeners();
          return;
        } else {
          userVerified = false;
        }
      }
    }

    try {
      final decoded = jsonDecode(effectiveRequestJson);
      if (decoded is Map<String, dynamic>) {
        decoded['userVerified'] = userVerified;
        if (decoded['publicKey'] is Map<String, dynamic>) {
          (decoded['publicKey'] as Map<String, dynamic>)['userVerified'] =
              userVerified;
        }
        effectiveRequestJson = jsonEncode(decoded);
      }
    } catch (e) {
      debugPrint('[PasskeyCeremony] failed to inject userVerified: $e');
    }

    _state = _state.copyWith(
      status: PasskeyCeremonyStatus.working,
      clearError: true,
    );
    notifyListeners();

    try {
      switch (flow) {
        case 'create':
          await _runCreate(origin: origin, requestJson: effectiveRequestJson);
        case 'get_assertion':
          await _runAssertion(
            origin: origin,
            requestJson: effectiveRequestJson,
            credentialId: s.credentialId!,
            clientDataHash: s.clientDataHash,
          );
        case 'unlock_relay':
          await _runUnlockRelay(rpId: rpId);
        default:
          await _cancel();
          return;
      }
      _state = _state.copyWith(
        status: PasskeyCeremonyStatus.done,
        clearError: true,
      );
      notifyListeners();
      // The success state is cosmetic — Kotlin finishes the activity as soon
      // as the completion call lands — but a brief pause keeps the overlay
      // from flashing away before the user sees what happened.
      await Future<void>.delayed(successDisplayDuration);
      if (_state.status == PasskeyCeremonyStatus.done) {
        _state = PasskeyCeremonyState.idle;
        notifyListeners();
      }
    } catch (e) {
      debugPrint('[PasskeyCeremony] $flow failed: $e');
      await _cancelWith(_friendlyError(e));
    }
  }

  Future<void> _runCreate({
    required String origin,
    required String requestJson,
  }) async {
    // Every record lives in a folder (app-level rule). The vault creates a
    // "Personal" folder at creation, so this is never empty in practice; a
    // vault that somehow has no folder cannot accept a new passkey.
    final folders = await VaultService.instance.listFolders();
    final folderUuid = defaultFolderUuid(folders);
    if (folderUuid == null) {
      throw StateError('No folder available for the new passkey');
    }
    final result = await VaultService.instance.registerPasskey(
      origin: origin,
      creationOptionsJson: requestJson,
      // The attach picker's choice: a chosen login is filed in place, null
      // mints a standalone Passkey record.
      recordUuid: _attachToUuid,
      folderUuid: folderUuid,
    );
    await _platform.completeCreate(result.responseJson);
  }

  Future<void> _runAssertion({
    required String origin,
    required String requestJson,
    required String credentialId,
    Uint8List? clientDataHash,
  }) async {
    final result = await VaultService.instance.authenticatePasskey(
      origin: origin,
      assertionOptionsJson: requestJson,
      credentialId: credentialId,
      clientDataHash: clientDataHash,
    );
    await _platform.completeGetAssertion(result.responseJson);
  }

  Future<void> _runUnlockRelay({required String rpId}) async {
    // The framework is waiting on credential entries, not an assertion:
    // Kotlin rebuilds PublicKeyCredentialEntry objects from these
    // descriptors and answers the begin-get. The system then shows its own
    // picker, and the user's pick fires the per-entry assertion.
    final descriptors = await VaultService.instance.discoverPasskeys(rpId);
    final entries = <Map<String, Object?>>[
      for (final d in descriptors)
        {
          'credentialId': d.credentialId,
          'title': d.title,
          'username': d.userName ?? d.userDisplayName ?? d.title,
        },
    ];
    await _platform.completeGetEntries(entries);
  }

  Future<void> _cancel() async {
    _state = PasskeyCeremonyState.idle;
    _attachToUuid = null;
    _verifiedDuringUnlock = false;
    notifyListeners();
    await _platform.cancel();
  }

  Future<void> _cancelWith(String message) async {
    _state = _state.copyWith(
      status: PasskeyCeremonyStatus.error,
      errorMessage: message,
    );
    notifyListeners();
    await _platform.cancel();
  }

  /// Whether the device can show a system user-verification prompt (biometric
  /// or device credential). Unlike vault quick-unlock, bare user verification
  /// touches no Keystore secret and does not require prior quick-unlock
  /// enrollment in Settings.
  Future<bool> _systemVerifierAvailable() async {
    try {
      return await _biometric.isAvailable();
    } catch (_) {
      return false;
    }
  }

  static String _friendlyError(Object e) {
    final msg = e.toString().toLowerCase();
    if (msg.contains('vaultlocked') || msg.contains('vault is locked')) {
      return 'The vault locked before the ceremony finished.';
    }
    if (msg.contains('recordnotfound')) {
      return 'This passkey is no longer in your vault.';
    }
    if (msg.contains('invalidrecord') || msg.contains('malformed')) {
      return 'The request from the app was malformed.';
    }
    if (msg.contains('foldernotfound')) {
      return 'The destination folder no longer exists.';
    }
    return 'The passkey request could not be completed.';
  }
}
