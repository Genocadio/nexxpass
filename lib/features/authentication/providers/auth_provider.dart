import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Whether the vault is currently unlocked.
final isUnlockedProvider = StateProvider<bool>((ref) => false);

/// The last authentication error message, if any.
final unlockErrorProvider = StateProvider<String?>((ref) => null);

/// Whether an unlock/create operation is in progress.
final authLoadingProvider = StateProvider<bool>((ref) => false);
