import '../api/launcher_api.dart';

class ThemeBridgeControlService {
  ThemeBridgeControlService(
      {required this.hasPermission,
      required this.isActive,
      required this.restartOperation});
  final bool Function(String) hasPermission;
  final bool Function() isActive;
  final Future<void> Function() restartOperation;
  void _check([DateTime? deadline]) {
    if (!isActive()) {
      throw const LauncherApiException('主题失效', code: 'THEME_INACTIVE');
    }
    if (!hasPermission('bridge.control')) {
      throw const LauncherApiException('未授权', code: 'PERMISSION_DENIED');
    }
    if (deadline != null && !DateTime.now().isBefore(deadline)) {
      throw const LauncherApiException('操作超时', code: 'THEME_TIMEOUT');
    }
  }

  Future<void> restart({DateTime? deadline}) async {
    _check(deadline);
    try {
      await restartOperation();
      _check(deadline);
    } on LauncherApiException catch (e) {
      if (const {'THEME_INACTIVE', 'PERMISSION_DENIED', 'THEME_TIMEOUT'}
          .contains(e.code)) {
        rethrow;
      }
      throw const LauncherApiException('桥接重启失败',
          code: 'BRIDGE_OPERATION_FAILED');
    } catch (_) {
      _check(deadline);
      throw const LauncherApiException('桥接重启失败',
          code: 'BRIDGE_OPERATION_FAILED');
    }
  }
}
