import '../api/launcher_api.dart';

class ThemePersonaEditorService {
  ThemePersonaEditorService(
      {required this.api,
      required this.hasPermission,
      required this.isActive,
      required this.runWrite});
  final LauncherApi api;
  final bool Function(String) hasPermission;
  final bool Function() isActive;
  final Future<void> Function(Future<void> Function()) runWrite;
  static const textLimits = {
    'name': 80,
    'job': 200,
    'personality': 4000,
    'appearance': 4000,
    'background': 12000,
    'customPrompt': 24000
  };
  static const numberRanges = {
    'age': [0, 150],
    'privateMaxChars': [40, 800],
    'groupMaxChars': [20, 300],
    'maxBubbles': [1, 8],
    'historyTurns': [4, 400],
    'groupHistoryTurns': [2, 300],
    'emojiChance': [0, 1]
  };
  void _check(String permission, [DateTime? deadline]) {
    if (!isActive()) {
      throw const LauncherApiException('主题失效', code: 'THEME_INACTIVE');
    }
    if (!hasPermission(permission)) {
      throw const LauncherApiException('未授权', code: 'PERMISSION_DENIED');
    }
    if (deadline != null && !DateTime.now().isBefore(deadline)) {
      throw const LauncherApiException('操作超时', code: 'THEME_TIMEOUT');
    }
  }

  Never _failed() => throw const LauncherApiException('人设编辑失败',
      code: 'PERSONA_OPERATION_FAILED');
  Map<String, Object?> validatePatch(Map<String, Object?> patch) {
    if (patch.isEmpty) {
      throw const LauncherApiException('空修改', code: 'INVALID_PARAMS');
    }
    for (final entry in patch.entries) {
      final value = entry.value;
      if (textLimits.containsKey(entry.key)) {
        if (value is! String || value.length > textLimits[entry.key]!) {
          throw const LauncherApiException('文本无效', code: 'INVALID_PARAMS');
        }
      } else if (numberRanges.containsKey(entry.key)) {
        final range = numberRanges[entry.key]!;
        if (value is! num ||
            !value.isFinite ||
            value < range[0] ||
            value > range[1] ||
            (entry.key != 'emojiChance' && value % 1 != 0)) {
          throw const LauncherApiException('数字无效', code: 'INVALID_PARAMS');
        }
      } else {
        throw const LauncherApiException('未知字段', code: 'INVALID_PARAMS');
      }
    }
    return Map<String, Object?>.unmodifiable(patch);
  }

  Future<Map<Object?, Object?>> _read() async {
    final result = await api.get('/api/persona');
    if (!result.ok) _failed();
    final raw = result.data['persona'];
    if (raw is! Map) _failed();
    return raw;
  }

  Future<Map<String, Object?>> get() async {
    _check('persona.content.read');
    try {
      final raw = await _read();
      _check('persona.content.read');
      return Map<String, Object?>.unmodifiable({
        'sourcePreset':
            raw['sourcePreset'] is String ? raw['sourcePreset'] : '',
        for (final key in textLimits.keys)
          if (raw[key] is String &&
              (raw[key] as String).length <= textLimits[key]!)
            key: raw[key],
        for (final key in numberRanges.keys)
          if (raw[key] is num &&
              (raw[key] as num).isFinite &&
              (raw[key] as num) >= numberRanges[key]![0] &&
              (raw[key] as num) <= numberRanges[key]![1])
            key: raw[key],
      });
    } on LauncherApiException catch (error) {
      _check('persona.content.read');
      if (error.code == 'THEME_INACTIVE' || error.code == 'PERMISSION_DENIED') {
        rethrow;
      }
      _failed();
    } catch (_) {
      _check('persona.content.read');
      _failed();
    }
  }

  Future<void> update(Map<String, Object?> patch,
      {required String expectedSourcePreset, DateTime? deadline}) async {
    _check('persona.content.write', deadline);
    final values = validatePatch(patch);
    if (expectedSourcePreset.length > 256 ||
        expectedSourcePreset.contains(RegExp(r'[\x00-\x1f]'))) {
      throw const LauncherApiException('来源无效', code: 'INVALID_PARAMS');
    }
    try {
      await runWrite(() async {
        _check('persona.content.write', deadline);
        final current = await _read();
        _check('persona.content.write', deadline);
        if ((current['sourcePreset'] ?? '') != expectedSourcePreset) {
          throw const LauncherApiException('人设已切换', code: 'PERSONA_CONFLICT');
        }
        final result =
            await api.post('/api/persona', Map<String, dynamic>.from(values));
        if (!result.ok) _failed();
      });
      _check('persona.content.write', deadline);
    } on LauncherApiException catch (error) {
      if (const {
        'INVALID_PARAMS',
        'PERSONA_CONFLICT',
        'THEME_INACTIVE',
        'PERMISSION_DENIED',
        'THEME_TIMEOUT'
      }.contains(error.code)) {
        rethrow;
      }
      _failed();
    } catch (_) {
      _check('persona.content.write', deadline);
      _failed();
    }
  }
}
