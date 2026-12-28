import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The one-switch setups in Settings › Developer (macOS). Each adds a
/// marked block to one file and removes exactly that block again
/// (`macos/Runner/MacOSDeveloperSetup.swift`).
enum SetupItem {
  /// `~/.ssh/config`: ssh, git and scp use NexxPass's agent.
  ssh,

  /// The login shell's startup file: `nxp` on the PATH, and
  /// `SSH_AUTH_SOCK` for `ssh-add` and Git signing.
  shell,

  /// `~/.gitconfig` includes NexxPass's signing settings.
  git,
}

enum SetupState {
  /// NexxPass's block is there.
  on,

  /// It is not, and the app can add it.
  off,

  /// The user set it up by hand: shown as on, left alone.
  manual,

  /// The file is a symbolic link (a dotfiles folder): left alone.
  linked,

  /// NexxPass's block was changed by hand: left alone.
  damaged,

  /// Not UTF-8, or could not be read.
  unreadable,

  /// The file's folder is missing; the app may not make it.
  noFolder,

  /// A login shell NexxPass does not set up (not zsh, bash or fish).
  unsupported,

  /// Not answered (not a Mac, or the channel failed).
  unknown,
}

@immutable
class SetupStatus {
  const SetupStatus({
    this.state = SetupState.unknown,
    this.file = '',
    this.lines = '',
    this.shell = '',
    this.key = '',
    this.otherAgent = false,
    this.ownSigning = false,
    this.error = '',
  });

  factory SetupStatus.fromMap(Map<Object?, Object?>? m) {
    final name = m?['state'] as String?;
    return SetupStatus(
      state: SetupState.values.firstWhere(
        (s) => s.name == name,
        orElse: () => SetupState.unknown,
      ),
      file: (m?['file'] as String?) ?? '',
      lines: (m?['lines'] as String?) ?? '',
      shell: (m?['shell'] as String?) ?? '',
      key: (m?['key'] as String?) ?? '',
      otherAgent: (m?['otherAgent'] as bool?) ?? false,
      ownSigning: (m?['ownSigning'] as bool?) ?? false,
      error: (m?['error'] as String?) ?? '',
    );
  }

  final SetupState state;

  /// The file it changes, as `~/…`.
  final String file;

  /// What the block adds, for the ⓘ.
  final String lines;

  /// The login shell's name (shell only).
  final String shell;

  /// The public key Git signs with (git only, while on).
  final String key;

  /// Another IdentityAgent in `~/.ssh/config` (ssh only).
  final bool otherAgent;

  /// The user's own signing settings in `~/.gitconfig` (git only).
  final bool ownSigning;

  /// Why the last change failed, if it did.
  final String error;

  bool get isOn => state == SetupState.on || state == SetupState.manual;

  /// The app can turn it on or off from here.
  bool get switchable => state == SetupState.on || state == SetupState.off;
}

class DeveloperSetup {
  const DeveloperSetup();

  /// Bumped after every change, so each pane showing a setup refreshes.
  static final changes = ValueNotifier<int>(0);

  static const MethodChannel _channel = MethodChannel(
    'com.nexxserve.nexxpass/dev_setup',
  );

  Future<SetupStatus> status(SetupItem item) => call('status', item);

  /// Adds the block when it is off (git: also to switch to [publicKey]).
  Future<SetupStatus> enable(SetupItem item, {String publicKey = ''}) =>
      _changed(call('enable', item, publicKey: publicKey));

  /// Removes NexxPass's block only; the user's own lines stay.
  Future<SetupStatus> disable(SetupItem item) =>
      _changed(call('disable', item));

  Future<SetupStatus> _changed(Future<SetupStatus> result) async {
    final status = await result;
    changes.value++;
    return status;
  }

  /// The native call; fakes override this one method.
  @protected
  Future<SetupStatus> call(
    String method,
    SetupItem item, {
    String publicKey = '',
  }) async {
    try {
      final m = await _channel.invokeMethod<Map<Object?, Object?>>(method, {
        'item': item.name,
        if (publicKey.isNotEmpty) 'publicKey': publicKey,
      });
      return SetupStatus.fromMap(m);
    } catch (e) {
      debugPrint('[dev setup] ${item.name} $method failed: $e');
      return const SetupStatus();
    }
  }
}

/// Why a setup cannot be switched from the app, for the row's subtitle, or
/// null when it can.
String? setupProblem(SetupStatus s) {
  final file = s.file.isEmpty ? 'the file' : s.file;
  switch (s.state) {
    case SetupState.on:
    case SetupState.off:
      return null;
    case SetupState.manual:
      return 'Already set up by hand in $file';
    case SetupState.linked:
      return '$file is a link (from a dotfiles folder?): add the lines by '
          'hand below';
    case SetupState.damaged:
      return 'NexxPass’s lines in $file were changed by hand: fix or remove '
          'them there';
    case SetupState.unreadable:
      return 'Could not read $file: add the lines by hand below';
    case SetupState.noFolder:
      final folder = file.contains('/')
          ? file.substring(0, file.lastIndexOf('/'))
          : file;
      return 'There is no $folder folder yet: make it, then come back';
    case SetupState.unsupported:
      return 'NexxPass sets up zsh, bash and fish; for ${s.shell} add the '
          'lines by hand below';
    case SetupState.unknown:
      return 'Add the lines by hand below';
  }
}
