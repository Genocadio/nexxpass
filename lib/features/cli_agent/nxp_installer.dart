import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Where `~/.local/bin/nxp` stands (`MacOSNxpInstaller` in
/// `macos/Runner/MacOSCliAgent.swift`).
enum NxpLinkState {
  /// Links to this copy of NexxPass.
  installed,

  /// Links to another copy of NexxPass (an older or moved one).
  stale,

  /// A file or link NexxPass did not make: never replaced by the app.
  foreign,

  /// Free, and `~/.local/bin` exists.
  absent,

  /// `~/.local/bin` is missing: the sandbox may write only the one file.
  noFolder,

  /// This build has no nxp inside.
  unbundled,

  /// Not answered (not a Mac, or the channel failed).
  unknown,
}

@immutable
class NxpInstallStatus {
  const NxpInstallStatus({
    this.state = NxpLinkState.unknown,
    this.translocated = false,
    this.nxpPath = '',
    this.error = '',
  });

  factory NxpInstallStatus.fromMap(Map<Object?, Object?>? m) {
    final name = m?['state'] as String?;
    return NxpInstallStatus(
      state: NxpLinkState.values.firstWhere(
        (s) => s.name == name,
        orElse: () => NxpLinkState.unknown,
      ),
      translocated: (m?['translocated'] as bool?) ?? false,
      nxpPath: (m?['nxp'] as String?) ?? '',
      error: (m?['error'] as String?) ?? '',
    );
  }

  final NxpLinkState state;

  /// macOS runs the app from a temporary copy until it is moved to
  /// Applications; a link into it would break, so installing waits.
  final bool translocated;

  /// The nxp inside this app.
  final String nxpPath;

  /// Why the last install failed, if it did.
  final String error;
}

/// Installs `nxp` into the PATH from Settings › Developer (macOS).
class NxpInstaller {
  const NxpInstaller();

  static const MethodChannel _channel = MethodChannel(
    'com.nexxserve.nexxpass/nxp_install',
  );

  Future<NxpInstallStatus> status() => _call('status');

  /// Links `~/.local/bin/nxp` to this app when the slot is free or holds an
  /// older NexxPass link; anything else is left as it is.
  Future<NxpInstallStatus> install() => _call('install');

  /// Removes `~/.local/bin/nxp` when it is NexxPass's own link (to this
  /// copy or an older one); anything else is left as it is.
  Future<NxpInstallStatus> uninstall() => _call('uninstall');

  Future<NxpInstallStatus> _call(String method) async {
    try {
      final m = await _channel.invokeMethod<Map<Object?, Object?>>(method);
      return NxpInstallStatus.fromMap(m);
    } catch (e) {
      debugPrint('[nxp install] $method failed: $e');
      return const NxpInstallStatus();
    }
  }
}
