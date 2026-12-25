import '../api/launcher_api.dart';

/// 预设正文和账号配置留在原生页面，主题只取得选择器所需字段。
class ThemePersonaService {
  ThemePersonaService({
    required this.api,
    required this.hasPermission,
    required this.isActive,
    this.runSelection,
  });

  final LauncherApi api;
  final bool Function(String permission) hasPermission;
  final bool Function() isActive;
  final Future<void> Function(Future<void> Function())? runSelection;

  void _check(String permission) {
    if (!isActive()) {
      throw const LauncherApiException('主题已失效', code: 'THEME_INACTIVE');
    }
    if (!hasPermission(permission)) {
      throw const LauncherApiException('主题未获授权', code: 'PERMISSION_DENIED');
    }
  }

  Future<List<Map<String, Object?>>> _presets() async {
    final data = await api.personPresets();
    final items = data['presets'];
    if (items is! List) {
      throw const LauncherApiException('人设列表不可用',
          code: 'PERSONA_OPERATION_FAILED');
    }
    return List<Map<String, Object?>>.unmodifiable([
      for (final item in items)
        if (item is Map && item['id'] is String && item['name'] is String)
          Map<String, Object?>.unmodifiable({
            'id': item['id'],
            'name': item['name'],
          }),
    ]);
  }

  Future<List<Map<String, Object?>>> list() async {
    _check('persona.read');
    final result = await _presets();
    _check('persona.read');
    return result;
  }

  Future<void> select(String id, {DateTime? deadline}) async {
    void checkSelection() {
      if (deadline != null && !DateTime.now().isBefore(deadline)) {
        throw const LauncherApiException('人设切换超时', code: 'THEME_TIMEOUT');
      }
      _check('persona.write');
    }

    checkSelection();
    if (id.isEmpty || id.length > 256 || id.contains(RegExp(r'[\x00-\x1f]'))) {
      throw const LauncherApiException('人设标识无效', code: 'INVALID_PARAMS');
    }
    final presets = await _presets();
    checkSelection();
    if (!presets.any((preset) => preset['id'] == id)) {
      throw const LauncherApiException('人设不存在', code: 'INVALID_PARAMS');
    }
    Future<void> write() async {
      checkSelection();
      final response = await api.post('/api/persona/preset', {'id': id});
      if (!response.ok) {
        throw const LauncherApiException('人设切换失败',
            code: 'PERSONA_OPERATION_FAILED');
      }
    }

    if (runSelection == null) {
      await write();
    } else {
      await runSelection!(write);
    }
    _check('persona.write');
  }
}
