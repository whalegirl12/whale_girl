import 'dart:async';

import '../api/launcher_api.dart';
import '../plugins/plugin_market_service.dart';

/// Themes receive fixed business summaries rather than host records or logs.
class ThemeBusinessSummaryService {
  ThemeBusinessSummaryService({
    required this.readSnapshot,
    required this.loadInstalled,
    required this.hasPermission,
    required this.isActive,
  });

  final FutureOr<LauncherRuntimeSnapshot> Function() readSnapshot;
  final Future<List<InstalledPlugin>> Function() loadInstalled;
  final bool Function(String permission) hasPermission;
  final bool Function() isActive;

  void _check(String permission) {
    if (!isActive()) {
      throw const LauncherApiException('主题已失效', code: 'THEME_INACTIVE');
    }
    if (!hasPermission(permission)) {
      throw const LauncherApiException('主题未获授权', code: 'PERMISSION_DENIED');
    }
  }

  int _count(int value) => value.clamp(0, 9007199254740991);

  Future<Map<String, Object?>> diagnosticsSummary() async {
    _check('diagnostics.read');
    final LauncherRuntimeSnapshot snapshot;
    try {
      snapshot = await readSnapshot();
    } catch (_) {
      _check('diagnostics.read');
      throw const LauncherApiException('诊断摘要不可用',
          code: 'DIAGNOSTICS_OPERATION_FAILED');
    }
    _check('diagnostics.read');
    return Map<String, Object?>.unmodifiable({
      'running': snapshot.nodeUp,
      'ready': snapshot.nodeReady,
      'bridgeConnected': snapshot.bridgeOnline,
      'wechatConnected': snapshot.wechatOnline,
      'uptimeSeconds': _count(snapshot.uptimeSeconds),
      'hasError': snapshot.error.isNotEmpty,
      'counters': Map<String, Object?>.unmodifiable({
        for (final key in const ['received', 'replied', 'sent', 'failed'])
          key: _count(snapshot.gatewayStats[key] ?? 0),
      }),
      'bridge': Map<String, Object?>.unmodifiable({
        'uiaReady': snapshot.bridgeUia,
        'listenerReady': snapshot.bridgeListener,
        'lastSeenSeconds': snapshot.bridgeLastSeenSeconds < 0
            ? -1
            : _count(snapshot.bridgeLastSeenSeconds),
      }),
    });
  }

  Future<List<Map<String, Object?>>> listPlugins({int limit = 100}) async {
    _check('plugins.read');
    if (limit < 1 || limit > 100) {
      throw const LauncherApiException('插件列表数量必须在 1 到 100 之间',
          code: 'INVALID_PARAMS');
    }
    final List<InstalledPlugin> installed;
    try {
      installed = await loadInstalled();
    } catch (_) {
      _check('plugins.read');
      throw const LauncherApiException('插件列表不可用',
          code: 'PLUGINS_OPERATION_FAILED');
    }
    _check('plugins.read');
    final sorted = List<InstalledPlugin>.of(installed)
      ..sort((left, right) => left.id.compareTo(right.id));
    return List<Map<String, Object?>>.unmodifiable([
      for (final item in sorted.take(limit))
        Map<String, Object?>.unmodifiable({
          'id': item.id,
          'name': item.manifest.name,
          'version': item.manifest.version,
          'kind': item.manifest.isTheme ? 'theme' : 'plugin',
          'enabled': item.enabled,
        }),
    ]);
  }
}
