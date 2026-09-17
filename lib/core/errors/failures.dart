/// Base failure class for NexxPass operations.
abstract class Failure {
  final String message;
  const Failure(this.message);

  @override
  String toString() => message;
}

class CoreBridgeFailure extends Failure {
  const CoreBridgeFailure(super.message);
}

class VaultFailure extends Failure {
  const VaultFailure(super.message);
}

class BiometricFailure extends Failure {
  const BiometricFailure(super.message);
}
