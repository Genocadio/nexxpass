import 'package:nexxpass/core/rust/api/env.dart';
import 'package:nexxpass/core/rust/api/types.dart';
import 'package:nexxpass/core/rust/frb_generated.dart';

/// Dart stand-ins for the synchronous env helpers in `rust/src/api/env.rs`,
/// so widget and service tests run without the native library. Simplified
/// on purpose: the real parser is tested in `rust/src/tests/env_tests.rs`.
void initializeEnvRustApiFake() {
  RustLib.initMock(api: _EnvRustApiFake());
}

final _key = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');
final _name = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$');

bool _secret(String key) =>
    RegExp('KEY|SECRET|TOKEN|PASSWORD|_URL').hasMatch(key.toUpperCase());

class _EnvRustApiFake implements RustLibApi {
  @override
  bool crateApiEnvEnvIsValidKey({required String key}) => _key.hasMatch(key);

  @override
  bool crateApiEnvEnvIsValidName({required String name}) =>
      _name.hasMatch(name);

  @override
  bool crateApiEnvEnvGuessSecret({required String key}) => _secret(key);

  @override
  bool crateApiEnvEnvLooksLikeProduction({required String stage}) =>
      const {'prod', 'production', 'live'}.contains(stage.toLowerCase());

  @override
  DotenvImport crateApiEnvEnvParseDotenv({required String text}) {
    final entries = <EnvVar>[];
    final warnings = <String>[];
    for (final raw in text.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final i = line.indexOf('=');
      if (i <= 0 || !_key.hasMatch(line.substring(0, i))) {
        warnings.add('skipped');
        continue;
      }
      final key = line.substring(0, i);
      entries.removeWhere((e) => e.key == key);
      entries.add(
        EnvVar(
          key: key,
          value: line.substring(i + 1),
          secret: _secret(key),
          note: '',
          disabled: false,
        ),
      );
    }
    return DotenvImport(entries: entries, warnings: warnings);
  }

  @override
  String crateApiEnvEnvFormatDotenv({required List<EnvVar> entries}) => entries
      .map((e) => '${e.disabled ? '# ' : ''}${e.key}=${e.value}\n')
      .join();

  @override
  EnvDiffResult crateApiEnvEnvDiff({
    required List<EnvVar> a,
    required List<EnvVar> b,
  }) {
    final am = {for (final e in a.where((e) => !e.disabled)) e.key: e.value};
    final bm = {for (final e in b.where((e) => !e.disabled)) e.key: e.value};
    return EnvDiffResult(
      onlyInA: [
        for (final k in am.keys)
          if (!bm.containsKey(k)) k,
      ],
      onlyInB: [
        for (final k in bm.keys)
          if (!am.containsKey(k)) k,
      ],
      different: [
        for (final k in am.keys)
          if (bm.containsKey(k) && bm[k] != am[k]) k,
      ],
      same: [
        for (final k in am.keys)
          if (bm[k] == am[k]) k,
      ],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
