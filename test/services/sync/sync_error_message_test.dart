import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/errors.dart';
import 'package:nexxpass/services/sync/sync_engine.dart';

void main() {
  test('a busy database is retried quietly', () {
    expect(
      isBusyDatabaseError(const NexxError.storageError('database is locked')),
      isTrue,
    );
    expect(
      isBusyDatabaseError(const NexxError.storageError('disk I/O error')),
      isFalse,
    );
    expect(isBusyDatabaseError(StateError('database is locked')), isFalse);
  });

  test('sync notices never show internal type names', () {
    final messages = [
      syncUnexpectedErrorMessage(
        const NexxError.storageError('database is locked'),
      ),
      syncUnexpectedErrorMessage(const NexxError.cryptoError('bad tag')),
      syncUnexpectedErrorMessage(const NexxError.vaultLocked()),
      syncUnexpectedErrorMessage(StateError('boom')),
    ];
    for (final m in messages) {
      expect(m, isNot(contains('NexxError')));
      expect(m, isNot(contains('Impl')));
      expect(m, isNot(contains('database is locked')));
      expect(m, isNot(contains('boom')));
    }
  });
}
