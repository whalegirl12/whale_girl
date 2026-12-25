import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/data/theme/theme_business_summary_service.dart';
import 'package:whale_launcher/platform/host_control.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/status_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';

const Map<String, String> _jsonHeaders = <String, String>{
  'content-type': 'application/json; charset=utf-8',
};

Map<String, dynamic> _statusPayload() => <String, dynamic>{
      'ok': true,
      'port': 8787,
      'pid': 4321,
      'uptimeSec': 12,
      'provider': 'deepseek',
      'model': 'deepseek-flash',
      'gateways': [
        {
          'platform': 'wechat',
          'online': true,
          'bridge': {
            'online': true,
            'accountOk': true,
            'account': 'wxid_abc_1234',
            'accountNick': '鲸鲸',
            'window': 'normal',
            'accountGuard': true,
            'uia': true,
            'listener': true,
            'lastSeenSec': 3,
            'wechatPid': 2468,
          },
          'stats': {'received': 8, 'replied': 6, 'sent': 7, 'failed': 1},
        }
      ],
    };

class _StatusHost extends HostControl {
  _StatusHost() : super('build/isolated');

  @override
  Future<Map<String, dynamic>> load() async =>
      const <String, dynamic>{'keepAwake': 'off'};
}

class _StatusPlatform extends LauncherPlatform {
  _StatusPlatform(super.root);
  final _StatusHost _host = _StatusHost();

  @override
  HostControl get hostControl => _host;
}

void main() {
  test('refreshStatus preserves gateway stats, bridge window/guard and identity',
      () async {
    final api = LauncherApi(client: MockClient((request) async {
      expect(request.url.path, '/api/status');
      return http.Response(jsonEncode(_statusPayload()), 200,
          headers: _jsonHeaders);
    }));
    final controller = LauncherAppController(
      platform: _StatusPlatform(Directory.systemTemp.path),
      api: api,
    );
    addTearDown(controller.dispose);
    addTearDown(api.close);

    await controller.refreshStatus();
    final snapshot = controller.snapshot;

    // L-01：fromJson 已解析的计数不能被控制器重建快照时丢掉。
    expect(snapshot.gatewayStats,
        {'received': 8, 'replied': 6, 'sent': 7, 'failed': 1});
    // L-02：bridge.window/accountGuard 同样必须继承自接口响应。
    expect(snapshot.wechatWindow, 'normal');
    expect(snapshot.wechatAccountGuard, isTrue);
    // L-03：目录 ID 用于比较，昵称单独保存用于展示。
    expect(snapshot.verifiedWechatAccount, 'wxid_abc_1234');
    expect(snapshot.verifiedWechatAccountNick, '鲸鲸');
    expect(snapshot.verifiedWechatAccountDisplay, '鲸鲸');
    expect(snapshot.bridgeWechatPid, 2468);
    expect(snapshot.bridgeLastSeenSeconds, 3);
    expect(snapshot.uptimeSeconds, 12);
    expect(snapshot.kernelPid, 4321);
    expect(snapshot.provider, 'deepseek');
    expect(snapshot.model, 'deepseek-flash');
    expect(snapshot.bridgeOnline, isTrue);
    expect(snapshot.wechatOnline, isTrue);
    expect(snapshot.nodeUp, isTrue);
    expect(snapshot.nodeReady, isTrue);
    // 控制器只覆盖进程归属字段。
    expect(snapshot.externalNode, isTrue);
    expect(snapshot.ownedNode, isFalse);
    expect(snapshot.bridgeOwned, isFalse);

    final summary = await ThemeBusinessSummaryService(
      readSnapshot: () => controller.snapshot,
      loadInstalled: () async => const <InstalledPlugin>[],
      hasPermission: (_) => true,
      isActive: () => true,
    ).diagnosticsSummary();
    expect(summary['counters'],
        {'received': 8, 'replied': 6, 'sent': 7, 'failed': 1});
    expect((summary['bridge'] as Map)['lastSeenSeconds'], 3);
  });

  testWidgets(
      'status page shows verified nickname, bridge guard and live counters',
      (tester) async {
    tester.view.physicalSize = const Size(1240, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = LauncherApi(client: MockClient((request) async {
      final data = switch (request.url.path) {
        '/api/status' => _statusPayload(),
        '/api/recent' => <String, dynamic>{'ok': true, 'items': <dynamic>[]},
        '/api/care/due' => <String, dynamic>{'ok': true, 'reason': 'disabled'},
        _ => <String, dynamic>{'ok': true},
      };
      return http.Response(jsonEncode(data), 200, headers: _jsonHeaders);
    }));
    final controller = LauncherAppController(
      platform: _StatusPlatform(Directory.systemTemp.path),
      api: api,
    );
    await controller.refreshStatus();
    await tester.pumpWidget(LauncherTheme(
      colors: LauncherColors.dark(),
      config: const LauncherUiConfig(),
      child: MaterialApp(
          home: Scaffold(body: StatusPage(controller: controller))),
    ));
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.textContaining('账号 鲸鲸 · 窗口 normal · 双开守卫 已开'),
        findsOneWidget);
    expect(
        find.textContaining('本次收发  收到 8 · 回复 6 · 发送 7 · 失败 1'),
        findsOneWidget);
    expect(find.textContaining('窗口 未知'), findsNothing);
    // StatusPage 带 5 秒周期定时器，先卸载再释放控制器，避免测试结束时残留 Timer。
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    api.close();
  });
}
