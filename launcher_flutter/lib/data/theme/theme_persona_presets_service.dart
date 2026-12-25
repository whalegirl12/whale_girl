import '../api/launcher_api.dart';

class ThemePersonaPresetsService {
  ThemePersonaPresetsService(
      {required this.api,
      required this.hasPermission,
      required this.isActive,
      required this.runWrite,
      required this.runSelection});
  final LauncherApi api;
  final bool Function(String) hasPermission;
  final bool Function() isActive;
  final Future<void> Function(Future<void> Function()) runWrite, runSelection;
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

  static bool validId(Object? value) =>
      value is String &&
      value.isNotEmpty &&
      value.length <= 256 &&
      !value.contains(RegExp(r'[\x00-\x1f/\\]'));
  static bool validName(Object? value) =>
      value is String &&
      value.trim().isNotEmpty &&
      value.length <= 40 &&
      !value.contains(RegExp(r'[\x00-\x1f]'));
  void _validateId(String id) {
    if (!validId(id)) {
      throw const LauncherApiException('预设ID无效', code: 'INVALID_PARAMS');
    }
  }

  void _validateName(String name) {
    if (!validName(name)) {
      throw const LauncherApiException('预设名称无效', code: 'INVALID_PARAMS');
    }
  }

  Never _failed() => throw const LauncherApiException('预设操作失败',
      code: 'PERSONA_OPERATION_FAILED');
  Map<String, Object?> _project(Object? raw) {
    if (raw is! Map || !validId(raw['id']) || raw['name'] is! String) {
      _failed();
    }
    return Map<String, Object?>.unmodifiable({
      'id': raw['id'],
      'name': raw['name'],
      if (const ['user', 'builtin', 'market'].contains(raw['source']))
        'source': raw['source']
    });
  }

  Future<List<Map<String, Object?>>> list() async {
    _check('persona.presets.read');
    try {
      final data = await api.personPresets();
      _check('persona.presets.read');
      final items = data['presets'];
      if (items is! List) {
        _failed();
      }
      return List<Map<String, Object?>>.unmodifiable(
          [for (final item in items) _project(item)]);
    } on LauncherApiException catch (e) {
      if (const {'THEME_INACTIVE', 'PERMISSION_DENIED'}.contains(e.code)) {
        rethrow;
      }
      _failed();
    } catch (_) {
      _check('persona.presets.read');
      _failed();
    }
  }

  Future<Map<String, Object?>> create(String name,
      {required String expectedSourcePreset, DateTime? deadline}) async {
    _check('persona.presets.write', deadline);
    _validateName(name);
    if (expectedSourcePreset.isNotEmpty) {
      _validateId(expectedSourcePreset);
    }
    Object? saved;
    await _perform(() async {
      final current = await api.get('/api/persona');
      _check('persona.presets.write', deadline);
      final raw = current.data['persona'];
      if (!current.ok || raw is! Map) {
        _failed();
      }
      if ((raw['sourcePreset'] ?? '') != expectedSourcePreset) {
        throw const LauncherApiException('人设已切换', code: 'PERSONA_CONFLICT');
      }
      final result =
          await api.post('/api/persona/preset/save', {'name': name.trim()});
      if (!result.ok) {
        _failed();
      }
      saved = result.data['preset'];
    }, selection: true, deadline: deadline);
    return _project(saved);
  }

  Future<Map<String, Object?>> rename(String id, String name,
      {DateTime? deadline}) async {
    _check('persona.presets.write', deadline);
    _validateId(id);
    _validateName(name);
    Map<String, Object?>? saved;
    await _perform(() async {
      final result = await api
          .post('/api/persona/preset/rename', {'id': id, 'name': name.trim()});
      if (!result.ok) {
        _failed();
      }
      saved = _project(result.data['preset']);
    }, deadline: deadline);
    return saved!;
  }

  Future<void> delete(String id, {DateTime? deadline}) async {
    _check('persona.presets.write', deadline);
    _validateId(id);
    await _perform(() async {
      final result = await api.post('/api/persona/preset/delete', {'id': id});
      if (!result.ok) {
        _failed();
      }
    }, deadline: deadline);
  }

  Future<void> _perform(Future<void> Function() action,
      {bool selection = false, DateTime? deadline}) async {
    try {
      await (selection ? runSelection : runWrite)(() async {
        _check('persona.presets.write', deadline);
        await action();
      });
      _check('persona.presets.write', deadline);
    } on LauncherApiException catch (e) {
      if (const {
        'THEME_INACTIVE',
        'PERMISSION_DENIED',
        'THEME_TIMEOUT',
        'PERSONA_CONFLICT'
      }.contains(e.code)) {
        rethrow;
      }
      _failed();
    } catch (_) {
      _check('persona.presets.write', deadline);
      _failed();
    }
  }
}
