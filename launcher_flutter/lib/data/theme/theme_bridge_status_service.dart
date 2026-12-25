import 'dart:async';
import '../api/launcher_api.dart';

class ThemeBridgeStatusService {
  ThemeBridgeStatusService(
      {required this.readSnapshot,
      required this.hasPermission,
      required this.isActive});
  final FutureOr<LauncherRuntimeSnapshot> Function() readSnapshot;
  final bool Function(String) hasPermission;
  final bool Function() isActive;
  void _check() {
    if (!isActive()) {
      throw const LauncherApiException('主题失效', code: 'THEME_INACTIVE');
    }
    if (!hasPermission('bridge.read')) {
      throw const LauncherApiException('未授权', code: 'PERMISSION_DENIED');
    }
  }

  Future<Map<String, Object?>> getStatus() async {
    _check();
    try {
      final state = await readSnapshot();
      _check();
      return Map<String, Object?>.unmodifiable({
        'connected': state.bridgeOnline,
        'wechatConnected': state.wechatOnline,
        'uiaReady': state.bridgeUia,
        'listenerReady': state.bridgeListener,
        'lastSeenSeconds':
            state.bridgeLastSeenSeconds.clamp(-1, 9007199254740991),
        'accountIssue': state.wechatAccountIssue.isNotEmpty
      });
    } on LauncherApiException catch (error) {
      _check();
      if (const {'THEME_INACTIVE', 'PERMISSION_DENIED'}.contains(error.code)) {
        rethrow;
      }
      throw const LauncherApiException('桥接状态不可用',
          code: 'BRIDGE_OPERATION_FAILED');
    } catch (_) {
      _check();
      throw const LauncherApiException('桥接状态不可用',
          code: 'BRIDGE_OPERATION_FAILED');
    }
  }
}
