part of '../vault_service.dart';

// RustVaultService: passkey (FIDO2) ceremonies.

mixin _RustVaultPasskeys on VaultService {
  @override
  Future<rust.PasskeyCreationOptions> parsePasskeyCreationOptions(
    String requestJson,
  ) async {
    try {
      return await rust.parsePasskeyCreationOptions(requestJson: requestJson);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<rust.PasskeyAssertionOptions> parsePasskeyAssertionOptions(
    String requestJson,
  ) async {
    try {
      return await rust.parsePasskeyAssertionOptions(requestJson: requestJson);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<List<rust.PasskeyDescriptor>> discoverPasskeys(String rpId) async {
    try {
      return await rust.discoverPasskeys(rpId: rpId);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<rust.PasskeyRegistrationResult> registerPasskey({
    required String origin,
    required String creationOptionsJson,
    String? recordUuid,
    String? folderUuid,
  }) async {
    try {
      final result = await rust.registerPasskey(
        origin: origin,
        creationOptionsJson: creationOptionsJson,
        recordUuid: recordUuid,
        folderUuid: folderUuid,
      );
      unawaited(SyncEngine.instance.localWriteRecorded());
      return result;
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<rust.PasskeyAssertionResult> authenticatePasskey({
    required String origin,
    required String assertionOptionsJson,
    required String credentialId,
    Uint8List? clientDataHash,
  }) async {
    try {
      return await rust.authenticatePasskey(
        origin: origin,
        assertionOptionsJson: assertionOptionsJson,
        credentialId: credentialId,
        clientDataHash: clientDataHash,
      );
    } catch (e) {
      throw _mapError(e);
    }
  }

  // ── Vault Export & Decryption ──────────────────────────────────────────────
}
