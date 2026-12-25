import 'package:material_ui/material_ui.dart';

import '../../core/rust_api.dart' as rust;

/// One editable variable of an [EnvDraft].
class EnvRowDraft {
  EnvRowDraft({
    String key = '',
    String value = '',
    this.secret = true,
    this.disabled = false,
    this.note = '',
  }) : keyCtrl = TextEditingController(text: key),
       valueCtrl = TextEditingController(text: value);

  final TextEditingController keyCtrl;
  final TextEditingController valueCtrl;
  bool secret;
  bool disabled;

  /// Comment lines from a `.env` file; kept, not edited here.
  String note;

  /// Shows a secret value in clear while editing.
  bool revealed = false;

  String get key => keyCtrl.text.trim();

  rust.EnvVar toVar() => rust.EnvVar(
    key: key,
    value: valueCtrl.text,
    secret: secret,
    note: note,
    disabled: disabled,
  );

  void dispose() {
    keyCtrl.dispose();
    valueCtrl.dispose();
  }
}

/// The editable state of an Environment record: one project, one stage,
/// and its variables (`docs/cli-env.md`). Notifies on every change so the
/// record editor's unsaved-changes check follows it.
class EnvDraft extends ChangeNotifier {
  final projectCtrl = TextEditingController();
  final stageCtrl = TextEditingController(text: 'development');
  bool protected = false;
  final List<EnvRowDraft> rows = [];

  /// Whether the user changed `protected` themselves; until then it follows
  /// the stage name (`production` starts protected).
  bool _protectedTouched = false;

  EnvDraft() {
    projectCtrl.addListener(notifyListeners);
    stageCtrl.addListener(_stageChanged);
  }

  void _stageChanged() {
    if (!_protectedTouched) {
      protected = rust.envLooksLikeProduction(stage: stageCtrl.text.trim());
    }
    notifyListeners();
  }

  void load(rust.EnvironmentData data) {
    projectCtrl.text = data.project;
    stageCtrl.text = data.stage;
    protected = data.protected;
    _protectedTouched = true;
    _replaceRows([
      for (final e in data.entries)
        EnvRowDraft(
          key: e.key,
          value: e.value,
          secret: e.secret,
          disabled: e.disabled,
          note: e.note,
        ),
    ]);
  }

  void setProtected(bool value) {
    protected = value;
    _protectedTouched = true;
    notifyListeners();
  }

  void addRow({String key = '', String value = '', bool? secret}) {
    final row = EnvRowDraft(
      key: key,
      value: value,
      secret: secret ?? (key.isEmpty || rust.envGuessSecret(key: key)),
    );
    _listen(row);
    rows.add(row);
    notifyListeners();
  }

  void removeRow(EnvRowDraft row) {
    rows.remove(row);
    row.dispose();
    notifyListeners();
  }

  void toggleSecret(EnvRowDraft row) {
    row.secret = !row.secret;
    notifyListeners();
  }

  void toggleDisabled(EnvRowDraft row) {
    row.disabled = !row.disabled;
    notifyListeners();
  }

  void toggleRevealed(EnvRowDraft row) {
    row.revealed = !row.revealed;
    notifyListeners();
  }

  /// Merges a pasted `.env`: a variable already here takes the new value,
  /// a new one is appended. Returns the parser's warnings.
  List<String> mergeDotenv(String text) {
    final parsed = rust.envParseDotenv(text: text);
    for (final e in parsed.entries) {
      final existing = rows.where((r) => r.key == e.key).firstOrNull;
      if (existing != null) {
        existing.valueCtrl.text = e.value;
        existing.disabled = e.disabled;
        if (e.note.isNotEmpty) existing.note = e.note;
      } else {
        final row = EnvRowDraft(
          key: e.key,
          value: e.value,
          secret: e.secret,
          disabled: e.disabled,
          note: e.note,
        );
        _listen(row);
        rows.add(row);
      }
    }
    notifyListeners();
    return parsed.warnings;
  }

  /// The variables as `.env` text.
  String toDotenv() => rust.envFormatDotenv(entries: entries);

  List<rust.EnvVar> get entries => [
    for (final r in rows)
      if (r.key.isNotEmpty || r.valueCtrl.text.isNotEmpty) r.toVar(),
  ];

  /// What is wrong with the draft, or null when it can be saved.
  String? validate() {
    final project = projectCtrl.text.trim();
    final stage = stageCtrl.text.trim();
    if (!rust.envIsValidName(name: project)) {
      return 'A project name needs letters or digits, and may use - _ .';
    }
    if (!rust.envIsValidName(name: stage)) {
      return 'A stage name needs letters or digits, and may use - _ .';
    }
    final seen = <String>{};
    for (final e in entries) {
      if (!rust.envIsValidKey(key: e.key)) {
        return e.key.isEmpty
            ? 'Every value needs a variable name.'
            : '"${e.key}" is not a valid variable name: use letters, '
                  'digits and _, not starting with a digit.';
      }
      if (!seen.add(e.key)) return '${e.key} appears more than once.';
    }
    return null;
  }

  rust.EnvironmentData toData() => rust.EnvironmentData(
    project: projectCtrl.text.trim(),
    stage: stageCtrl.text.trim(),
    protected: protected,
    entries: entries,
  );

  /// A content fingerprint for the unsaved-changes check.
  String get signature => [
    projectCtrl.text,
    stageCtrl.text,
    protected ? '1' : '0',
    for (final r in rows)
      '${r.keyCtrl.text}\u0001${r.valueCtrl.text}\u0001'
          '${r.secret ? 1 : 0}${r.disabled ? 1 : 0}',
  ].join('\u0000');

  void _listen(EnvRowDraft row) {
    row.keyCtrl.addListener(notifyListeners);
    row.valueCtrl.addListener(notifyListeners);
  }

  void _replaceRows(List<EnvRowDraft> next) {
    for (final r in rows) {
      r.dispose();
    }
    rows
      ..clear()
      ..addAll(next);
    for (final r in rows) {
      _listen(r);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    projectCtrl.dispose();
    stageCtrl.dispose();
    for (final r in rows) {
      r.dispose();
    }
    super.dispose();
  }
}
