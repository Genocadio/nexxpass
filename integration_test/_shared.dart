import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Deletes any existing vault database from the app's documents directory so
/// on-device integration tests start from a clean slate regardless of run
/// order or previous manual testing.
Future<void> deleteVaultAtAppDocuments() async {
  final dir = await getApplicationDocumentsDirectory();
  for (final suffix in ['', '-wal', '-shm']) {
    final f = File('${dir.path}/nexxpass.vault.db$suffix');
    if (await f.exists()) await f.delete();
  }
}