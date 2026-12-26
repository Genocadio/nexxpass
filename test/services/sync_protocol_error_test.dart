import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/services/sync/sync_protocol_error.dart';

void main() {
  group('canonicalSyncErrorCode', () {
    test('normalizes legacy wire codes to canonical codes', () {
      expect(
        canonicalSyncErrorCode('invalid_input'),
        SyncErrorCode.invalidInput,
      );
      expect(
        canonicalSyncErrorCode('resync_required'),
        SyncErrorCode.invalidCheckpoint,
      );
      expect(
        canonicalSyncErrorCode('base_version_conflict'),
        SyncErrorCode.versionConflict,
      );
      expect(canonicalSyncErrorCode('item_deleted'), SyncErrorCode.itemGone);
      expect(
        canonicalSyncErrorCode('delete_proof_required'),
        SyncErrorCode.deleteProofRequired,
      );
      expect(
        canonicalSyncErrorCode('device_revoked'),
        SyncErrorCode.deviceRevoked,
      );
    });

    test('accepts canonical codes and code:message prefixes', () {
      expect(
        canonicalSyncErrorCode('QUOTA_EXCEEDED'),
        SyncErrorCode.quotaExceeded,
      );
      expect(
        canonicalSyncErrorCode('invalid_input: Request values are invalid.'),
        SyncErrorCode.invalidInput,
      );
      expect(canonicalSyncErrorCode('  '), SyncErrorCode.httpError);
    });
  });

  group('SyncProtocolError.fromErrorBody', () {
    test('a rate limit carries how long to wait', () {
      final error = SyncProtocolError.fromErrorBody(
        body: {
          'code': 'rate_limited',
          'code_canonical': 'RATE_LIMITED',
          'message': 'Too many requests.',
          'retry_after_s': 42,
        },
        statusCode: 429,
      );
      expect(error.code, SyncErrorCode.rateLimited);
      expect(error.retryAfterSeconds, 42);
      expect(syncErrorCode(error), SyncErrorCode.rateLimited);
    });

    test('prefers canonical code and records the legacy code', () {
      final error = SyncProtocolError.fromErrorBody(
        body: <String, dynamic>{
          'code': 'resync_required',
          'code_canonical': 'INVALID_CHECKPOINT',
          'message': 'Checkpoint is below the retained history floor.',
        },
        statusCode: 410,
      );

      expect(error.code, SyncErrorCode.invalidCheckpoint);
      expect(error.legacyCode, 'resync_required');
      expect(error.statusCode, 410);
      expect(error.message, contains('retained history floor'));
    });

    test('falls back to the legacy code on older servers', () {
      final error = SyncProtocolError.fromErrorBody(
        body: <String, dynamic>{
          'code': 'quota_exceeded',
          'message': 'Account storage quota exceeded.',
        },
        statusCode: 429,
      );

      expect(error.code, SyncErrorCode.quotaExceeded);
      expect(error.legacyCode, isNull);
    });
  });

  test('syncErrorCode reads both typed and plain HttpExceptions', () {
    expect(
      syncErrorCode(
        SyncProtocolError(code: SyncErrorCode.itemGone, message: 'gone'),
      ),
      SyncErrorCode.itemGone,
    );
    expect(
      syncErrorCode(const HttpException('device_revoked: revoked')),
      SyncErrorCode.deviceRevoked,
    );
    expect(syncErrorCode(StateError('other')), isNull);
  });

  test('isPullCheckpointResetError covers legacy and canonical codes', () {
    expect(
      isPullCheckpointResetError(
        const HttpException('invalid_input: bad checkpoint'),
      ),
      isTrue,
    );
    expect(
      isPullCheckpointResetError(
        const HttpException('resync_required: below floor'),
      ),
      isTrue,
    );
    expect(
      isPullCheckpointResetError(
        SyncProtocolError(
          code: SyncErrorCode.invalidCheckpoint,
          message: 'stale checkpoint',
        ),
      ),
      isTrue,
    );
    expect(
      isPullCheckpointResetError(const HttpException('quota_exceeded: full')),
      isFalse,
    );
  });
}
