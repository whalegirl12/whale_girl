import 'dart:convert';

/// Host-owned in-memory drafts that survive destruction of individual pages.
///
/// A scope should identify one settings surface, such as `theme-id/settings`.
/// The caller owns persistence and should call [commit] only after its save
/// operation succeeds. [discard] restores the last committed snapshot.
class ThemeSettingsDrafts {
  final Map<String, _Draft> _drafts = <String, _Draft>{};

  /// Opens a draft scope. Existing dirty edits are retained when a page is
  /// recreated; a clean scope is refreshed from the latest persisted values.
  void open(String scope, Map<String, Object?> persisted) {
    _validateScope(scope);
    final baseline = _copyMap(persisted);
    final existing = _drafts[scope];
    if (existing == null) {
      _drafts[scope] = _Draft(baseline, _copyMap(baseline));
    } else if (!existing.dirty) {
      existing
        ..baseline = baseline
        ..values = _copyMap(baseline);
    }
  }

  /// Returns an isolated copy of the current draft values.
  Map<String, Object?> read(String scope) => _copyMap(_require(scope).values);

  /// Whether the values in [scope] differ from its last committed snapshot.
  bool isDirty(String scope) => _require(scope).dirty;

  /// Applies a partial edit. Keys must exist in the opened settings snapshot.
  void update(String scope, Map<String, Object?> patch) {
    final draft = _require(scope);
    if (patch.keys.any((key) => !draft.baseline.containsKey(key))) {
      throw const FormatException('Unknown setting in draft patch');
    }
    final next = _copyMap(draft.values)..addAll(_copyMap(patch));
    if (_same(next, draft.values)) return;
    draft.values = next;
  }

  /// Replaces the complete draft snapshot while retaining the opened schema.
  /// Optional fields may be removed by the editor; unknown fields are rejected.
  void replace(String scope, Map<String, Object?> values) {
    final draft = _require(scope);
    if (values.keys.any((key) => !draft.baseline.containsKey(key))) {
      throw const FormatException('Unknown setting in draft snapshot');
    }
    draft.values = _copyMap(values);
  }

  /// Marks the successfully persisted values as the new baseline.
  ///
  /// Pass the actual saved snapshot when the host normalizes values during
  /// persistence. Without it, the current draft becomes the baseline.
  void commit(String scope, [Map<String, Object?>? persisted]) {
    final draft = _require(scope);
    final baseline = _copyMap(persisted ?? draft.values);
    draft
      ..baseline = baseline
      ..values = _copyMap(baseline);
  }

  /// Drops unsaved edits and restores the last committed snapshot.
  void discard(String scope) {
    final draft = _require(scope);
    draft.values = _copyMap(draft.baseline);
  }

  /// Releases a scope after its owner no longer needs its draft.
  void close(String scope) => _drafts.remove(scope);

  _Draft _require(String scope) {
    _validateScope(scope);
    final draft = _drafts[scope];
    if (draft == null) throw StateError('Draft scope is not open');
    return draft;
  }

  static void _validateScope(String scope) {
    if (scope.isEmpty ||
        scope.length > 256 ||
        scope.contains(RegExp(r'[\x00-\x1f]'))) {
      throw const FormatException('Invalid draft scope');
    }
  }

  static Map<String, Object?> _copyMap(Map<String, Object?> value) {
    try {
      final decoded = jsonDecode(jsonEncode(value));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Draft values must be a JSON object');
      }
      return decoded.map((key, item) => MapEntry(key, item));
    } on JsonUnsupportedObjectError {
      throw const FormatException('Draft values must be JSON-compatible');
    } on UnsupportedError {
      throw const FormatException('Draft values must be JSON-compatible');
    }
  }

  static bool _same(Map<String, Object?> left, Map<String, Object?> right) =>
      jsonEncode(left) == jsonEncode(right);
}

class _Draft {
  _Draft(this.baseline, this.values);

  Map<String, Object?> baseline;
  Map<String, Object?> values;

  bool get dirty => !ThemeSettingsDrafts._same(values, baseline);
}
