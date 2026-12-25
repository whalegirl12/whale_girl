import 'theme_storage.dart';

/// Reads and writes settings declared by one installed theme using the same
/// namespace exposed to its JavaScript SDK through `whale.storage`.
class ThemeDeclaredSettings {
  ThemeDeclaredSettings({required this.definitions, required this.storage});

  final List<Map<String, dynamic>> definitions;
  final ThemeStorage storage;

  Future<Map<String, Object?>> load() async {
    final values = <String, Object?>{};
    for (final setting in definitions) {
      final key = setting['key'] as String;
      final saved = await storage.get(key);
      final candidate = saved ?? setting['default'];
      if (setting['type'] == 'boolean') {
        values[key] = candidate is bool ? candidate : setting['default'];
      } else {
        final min = setting['min'] as num;
        final max = setting['max'] as num;
        values[key] = candidate is num && candidate.isFinite
            ? candidate.clamp(min, max)
            : setting['default'];
      }
    }
    return Map<String, Object?>.unmodifiable(values);
  }

  Future<bool> save(Map<String, Object?> values) async {
    final validated = <String, Object?>{};
    for (final setting in definitions) {
      final key = setting['key'] as String;
      final value = values[key];
      if (setting['type'] == 'boolean') {
        if (value is! bool) throw const FormatException('Expected boolean');
        validated[key] = value;
      } else {
        final min = setting['min'] as num;
        final max = setting['max'] as num;
        if (value is! num || !value.isFinite || value < min || value > max) {
          throw const FormatException('Number setting is out of range');
        }
        validated[key] = value;
      }
    }
    // Validate the full form before writing so one invalid field cannot leave
    // earlier settings partially committed.
    return storage.setAll(validated);
  }
}
