import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:nexxpass/core/rust/errors.dart';
import 'package:nexxpass/core/rust/frb_generated.dart';

void initializeRecoveryRustApiFake() {
  RustLib.initMock(api: _RecoveryRustApiFake());
}

class _RecoveryRustApiFake implements RustLibApi {
  @override
  Future<Uint8List> crateApiExportEncryptAccountRecoveryV3({
    required List<int> payload,
    required String masterPassword,
    required int memoryKib,
    required int iterations,
    required int parallelism,
  }) async {
    final random = Random.secure();
    final salt = Uint8List.fromList(
      List.generate(16, (_) => random.nextInt(256)),
    );
    final nonce = Uint8List.fromList(
      List.generate(12, (_) => random.nextInt(256)),
    );
    final key = await _deriveKey(
      masterPassword,
      salt,
      memoryKib,
      iterations,
      parallelism,
    );
    try {
      final secretBox = await AesGcm.with256bits().encrypt(
        payload,
        secretKey: key,
        nonce: nonce,
        aad: utf8.encode('NexxPass/AccountRecovery/v3'),
      );
      return Uint8List.fromList([
        ...utf8.encode('NXPREC01'),
        3,
        ...salt,
        ...nonce,
        ...secretBox.cipherText,
        ...secretBox.mac.bytes,
      ]);
    } finally {
      key.destroy();
    }
  }

  @override
  Future<Uint8List> crateApiExportDecryptAccountRecoveryV3({
    required List<int> payload,
    required String masterPassword,
    required int memoryKib,
    required int iterations,
    required int parallelism,
  }) async {
    final salt = payload.sublist(9, 25);
    final nonce = payload.sublist(25, 37);
    final encrypted = payload.sublist(37);
    final key = await _deriveKey(
      masterPassword,
      salt,
      memoryKib,
      iterations,
      parallelism,
    );
    try {
      final plaintext = await AesGcm.with256bits().decrypt(
        SecretBox(
          encrypted.sublist(0, encrypted.length - 16),
          nonce: nonce,
          mac: Mac(encrypted.sublist(encrypted.length - 16)),
        ),
        secretKey: key,
        aad: utf8.encode('NexxPass/AccountRecovery/v3'),
      );
      return Uint8List.fromList(plaintext);
    } on SecretBoxAuthenticationError {
      throw const NexxError.invalidMasterPassword();
    } finally {
      key.destroy();
    }
  }

  Future<SecretKey> _deriveKey(
    String password,
    List<int> salt,
    int memoryKib,
    int iterations,
    int parallelism,
  ) => Argon2id(
    memory: memoryKib,
    iterations: iterations,
    parallelism: parallelism,
    hashLength: 32,
  ).deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);

  @override
  Future<void> crateApiSyncSyncMetaSetWatermark({
    required int watermarkSeq,
  }) async {}

  @override
  Future<void> crateApiSyncSyncMetaSetSeedState({
    required String seedState,
  }) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
