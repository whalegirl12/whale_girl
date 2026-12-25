import '../api/launcher_api.dart';

/// Publish scheduling options are separate from posts, accounts and publication actions.
class ThemeMomentsService {
  ThemeMomentsService(
      {required this.api, required this.hasPermission, required this.isActive});
  final LauncherApi api;
  final bool Function(String) hasPermission;
  final bool Function() isActive;
  void _check(String p, [DateTime? deadline]) {
    if (!isActive()) {
      throw const LauncherApiException('主题已失效', code: 'THEME_INACTIVE');
    }
    if (!hasPermission(p)) {
      throw const LauncherApiException('主题未获授权', code: 'PERMISSION_DENIED');
    }
    if (deadline != null && !DateTime.now().isBefore(deadline)) {
      throw const LauncherApiException('操作超时', code: 'THEME_TIMEOUT');
    }
  }

  Never _failed() => throw const LauncherApiException('朋友圈设置不可用',
      code: 'MOMENTS_OPERATION_FAILED');
  Map<String, Object?> _project(Map<Object?, Object?> data) {
    final value = data['settings'] is Map ? data['settings'] as Map : data;
    num bounded(Object? v, num fallback, num min, num max) =>
        v is num && v.isFinite && v >= min && v <= max ? v : fallback;
    return Map.unmodifiable({
      'featureEnabled': value['featureEnabled'] == true,
      'enabled': value['enabled'] == true,
      'withImage': value['withImage'] != false,
      'interval': bounded(value['interval'], 6, .5, 168),
      'maxPerDay': bounded(value['maxPerDay'], 1, 0, 100).toInt()
    });
  }

  Future<Map<String, Object?>> getSettings() async {
    _check('moments.read');
    try {
      final r = await api.get('/api/moments/publish-settings');
      _check('moments.read');
      if (!r.ok) _failed();
      return _project(r.data);
    } on LauncherApiException catch (e) {
      if (e.code != null) rethrow;
      _failed();
    } catch (_) {
      _check('moments.read');
      _failed();
    }
  }

  Future<List<Map<String, Object?>>> list({int limit = 20}) async {
    _check('moments.content.read');
    if (limit < 1 || limit > 100) {
      throw const LauncherApiException('列表参数无效', code: 'INVALID_PARAMS');
    }
    LauncherApiResult response;
    try {
      response = await api.get('/api/moments/latest');
    } catch (_) {
      _check('moments.content.read');
      _failed();
    }
    _check('moments.content.read');
    final snapshot = response.data['snapshot'];
    final raw =
        snapshot is Map ? (snapshot['items'] ?? snapshot['posts']) : null;
    if (!response.ok || raw is! List) _failed();
    String text(Object? v, int max) =>
        v is String ? v.substring(0, v.length.clamp(0, max)) : '';
    return List.unmodifiable([
      for (final item in raw.take(limit))
        if (item is Map)
          Map<String, Object?>.unmodifiable({
            'id': text(item['id'], 256),
            'text': text(item['text'], 4000),
            // 内核只发 create_time（Unix 秒）；旧 time 字符串优先，统一转成本机可读时间。
            'time': text(formatMomentsTime(item), 120),
            'author': text(item['nickname'] ?? item['author'], 160)
          })
    ]);
  }

  void validatePatch(Map<Object?, Object?> patch) {
    if (patch.isEmpty) {
      throw const LauncherApiException('参数为空', code: 'INVALID_PARAMS');
    }
    for (final e in patch.entries) {
      final v = e.value;
      if ({'featureEnabled', 'enabled', 'withImage'}.contains(e.key) &&
          v is bool) {
        continue;
      }
      if (e.key == 'interval' &&
          v is num &&
          v.isFinite &&
          v >= .5 &&
          v <= 168) {
        continue;
      }
      if (e.key == 'maxPerDay' &&
          v is num &&
          v.isFinite &&
          v % 1 == 0 &&
          v >= 0 &&
          v <= 100) {
        continue;
      }
      throw const LauncherApiException('朋友圈参数无效', code: 'INVALID_PARAMS');
    }
    if (patch['enabled'] == true && patch['featureEnabled'] != true) {
      throw const LauncherApiException('启用定时发表需同时确认总开关',
          code: 'INVALID_PARAMS');
    }
  }

  Future<Map<String, Object?>> update(Map<Object?, Object?> patch,
      {DateTime? deadline}) async {
    _check('moments.write', deadline);
    validatePatch(patch);
    try {
      final r = await api.post(
          '/api/moments/publish-settings', Map<String, dynamic>.from(patch));
      // The host confirmation deadline covers the complete native request,
      // including a slow API response. Recheck it after the await so a late
      // write cannot be reported as a successful theme operation.
      _check('moments.write', deadline);
      if (!r.ok) _failed();
      return _project(r.data);
    } on LauncherApiException catch (e) {
      if (e.code != null) rethrow;
      _failed();
    } catch (_) {
      _check('moments.write');
      _failed();
    }
  }
}
