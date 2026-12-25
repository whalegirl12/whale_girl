import '../api/launcher_api.dart';

class ThemeReminderRulesService {
  ThemeReminderRulesService(
      {required this.api, required this.hasPermission, required this.isActive});
  final LauncherApi api;
  final bool Function(String) hasPermission;
  final bool Function() isActive;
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

  Map<String, Object?> validatePatch(Map<String, Object?> patch) {
    if (patch.isEmpty) {
      throw const LauncherApiException('空修改', code: 'INVALID_PARAMS');
    }
    for (final entry in patch.entries) {
      final value = entry.value;
      if (entry.key == 'enabled'
          ? value is! bool
          : !const {'maxPerDay', 'quietAfterMinutes'}.contains(entry.key) ||
              value is! num ||
              !value.isFinite ||
              value % 1 != 0 ||
              value < 0 ||
              value > 100000) {
        throw const LauncherApiException('字段无效', code: 'INVALID_PARAMS');
      }
    }
    return Map<String, Object?>.unmodifiable(patch);
  }

  Future<Map<String, Object?>> get() async {
    _check('reminders.settings.read');
    try {
      final data = await api.config();
      _check('reminders.settings.read');
      final config = data['config'];
      final raw = config is Map ? config['reminder'] : null;
      final rules = raw is Map ? raw : const <String, Object?>{};
      int count(String key, int fallback) {
        final v = rules[key];
        return v is num && v.isFinite && v % 1 == 0 && v >= 0 && v <= 100000
            ? v.toInt()
            : fallback;
      }

      return Map<String, Object?>.unmodifiable({
        'enabled': rules['enabled'] == true,
        'maxPerDay': count('maxPerDay', 0),
        'quietAfterMinutes': count('quietAfterMinutes', 30)
      });
    } on LauncherApiException catch (error) {
      _check('reminders.settings.read');
      if (const {'THEME_INACTIVE', 'PERMISSION_DENIED'}.contains(error.code)) {
        rethrow;
      }
      throw const LauncherApiException('提醒规则读取失败',
          code: 'REMINDERS_OPERATION_FAILED');
    } catch (_) {
      _check('reminders.settings.read');
      throw const LauncherApiException('提醒规则读取失败',
          code: 'REMINDERS_OPERATION_FAILED');
    }
  }

  Future<void> update(Map<String, Object?> patch, {DateTime? deadline}) async {
    _check('reminders.settings.write', deadline);
    final values = validatePatch(patch);
    try {
      await api.patchConfig(
          {for (final e in values.entries) 'reminder.${e.key}': e.value});
      _check('reminders.settings.write', deadline);
    } on LauncherApiException catch (error) {
      if (const {'THEME_INACTIVE', 'PERMISSION_DENIED', 'THEME_TIMEOUT'}
          .contains(error.code)) {
        rethrow;
      }
      throw const LauncherApiException('提醒规则保存失败',
          code: 'REMINDERS_OPERATION_FAILED');
    } catch (_) {
      _check('reminders.settings.write', deadline);
      throw const LauncherApiException('提醒规则保存失败',
          code: 'REMINDERS_OPERATION_FAILED');
    }
  }
}
