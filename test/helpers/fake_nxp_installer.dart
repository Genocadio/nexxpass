import 'package:nexxpass/features/cli_agent/nxp_installer.dart';

/// Answers with a fixed link state; [install] reports it installed only
/// when the native side would (a free slot or an older NexxPass link).
class FakeNxpInstaller extends NxpInstaller {
  const FakeNxpInstaller(this.state, {this.translocated = false});

  final NxpLinkState state;
  final bool translocated;

  @override
  Future<NxpInstallStatus> status() async =>
      NxpInstallStatus(state: state, translocated: translocated);

  @override
  Future<NxpInstallStatus> install() async {
    final ok =
        !translocated &&
        (state == NxpLinkState.absent || state == NxpLinkState.stale);
    return NxpInstallStatus(
      state: ok ? NxpLinkState.installed : state,
      translocated: translocated,
    );
  }

  @override
  Future<NxpInstallStatus> uninstall() async {
    final ours = state == NxpLinkState.installed || state == NxpLinkState.stale;
    return NxpInstallStatus(
      state: ours ? NxpLinkState.absent : state,
      translocated: translocated,
    );
  }
}
