import 'package:nexxpass/features/developer_setup/developer_setup.dart';

/// Holds each setup's state in memory; enable and disable change it only
/// from off and on, as the native side does.
class FakeDeveloperSetup extends DeveloperSetup {
  FakeDeveloperSetup([Map<SetupItem, SetupState>? states])
    : states = {
        for (final item in SetupItem.values) item: SetupState.off,
        ...?states,
      };

  final Map<SetupItem, SetupState> states;
  String gitKey = '';

  SetupStatus _now(SetupItem item) => SetupStatus(
    state: states[item]!,
    shell: 'zsh',
    file: '~/.zshrc',
    key: item == SetupItem.git && states[item] == SetupState.on ? gitKey : '',
  );

  @override
  Future<SetupStatus> call(
    String method,
    SetupItem item, {
    String publicKey = '',
  }) async {
    final state = states[item]!;
    if (method == 'enable' &&
        (state == SetupState.off ||
            (item == SetupItem.git && state == SetupState.on))) {
      states[item] = SetupState.on;
      if (item == SetupItem.git) gitKey = publicKey;
    } else if (method == 'disable' && state == SetupState.on) {
      states[item] = SetupState.off;
    }
    return _now(item);
  }
}
