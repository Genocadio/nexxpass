/// Service abstraction for biometric hardware interactions.
///
/// Hardware enrollment and prompt logic will be connected in future milestones.
abstract class BiometricService {
  Future<bool> isBiometricsAvailable();
  Future<bool> authenticate({required String reason});
}

class DefaultBiometricService implements BiometricService {
  const DefaultBiometricService();

  @override
  Future<bool> isBiometricsAvailable() async {
    // Placeholder until platform channels are integrated
    return false;
  }

  @override
  Future<bool> authenticate({required String reason}) async {
    // Placeholder until platform channels are integrated
    return false;
  }
}
