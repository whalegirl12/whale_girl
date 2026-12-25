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
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/reminders_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';

void main() {
  testWidgets('reminders restore group idle fields and save WPF paths',
      (tester) async {
    tester.view.physicalSize = const Size(1240, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Map<String, dynamic>? patch;
    final api = LauncherApi(client: MockClient((request) async {
      final key = '${request.method} ${request.url.path}';
      Map<String, dynamic> result;
      switch (key) {
        case 'GET /api/config':
          result = {
            'ok': true,
            'config': {
              'diary': {'enabled': true, 'sendToOwner': true, 'time': '23:00'},
              'reminder': {'enabled': true, 'maxPerDay': 3},
              'care': {
                'enabled': true,
                'onlyMaster': true,
                'allowGroups': true,
                'allowOthers': false,
                'everyMinutes': 90,
                'jitterMinutes': 25,
              },
              'groupIdle': {
                'enabled': true,
                'silenceMinutes': 65,
                'cooldownMinutes': 130,
                'maxPerDay': 2,
                'windows': ['09:00-12:00', '14:00-23:00'],
                'groups': ['group-a@chatroom', 'group-b@chatroom'],
              }
            }
          };
        case 'GET /api/reminders':
          result = {
            'ok': true,
            'items': [
              {
                'id': 'reminder-1',
                'wxid': 'friend@chatroom',
                'name': '测试群',
                'text': '提醒内容',
                'dueAt': 1766400000000,
                'status': 'failed',
                'error': '发送失败原因',
              }
            ]
          };
        case 'GET /api/wechat/contacts':
          result = {
            'ok': true,
            'contacts': [
              {'wxid': 'friend@chatroom', 'name': '测试群', 'isGroup': true},
              {'wxid': 'friend-id', 'name': '普通联系人', 'isGroup': false},
            ]
          };
        case 'POST /api/config':
          patch = (jsonDecode(request.body) as Map<String, dynamic>)['patch']
              as Map<String, dynamic>;
          result = {'ok': true};
        default:
          throw StateError('Unexpected request: $key');
      }
      return http.Response(
        jsonEncode(result),
        200,
        headers: const <String, String>{
          'content-type': 'application/json; charset=utf-8',
        },
      );
    }));
    final controller = LauncherAppController(
      platform: LauncherPlatform(Directory.systemTemp.path),
      api: api,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(LauncherTheme(
      colors: LauncherColors.dark(),
      config: const LauncherUiConfig(),
      child: MaterialApp(
          home: Scaffold(body: RemindersPage(controller: controller))),
    ));
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 80));
    }
    await tester.pumpAndSettle();
    expect(find.text('开启定时关心'), findsOneWidget);
    expect(find.text('只找主人'), findsOneWidget);
    expect(find.text('允许定时关心群聊'), findsOneWidget);
    expect(find.text('允许主动找别人'), findsOneWidget);
    await tester.ensureVisible(find.text('从联系人中选择群聊'));
    await tester.tap(find.text('从联系人中选择群聊'));
    await tester.pumpAndSettle();
    expect(find.text('测试群'), findsOneWidget);
    expect(find.text('普通联系人'), findsNothing);
    await tester.tap(find.text('测试群'));
    await tester.tap(find.text('选择'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('保存群聊开话题'));
    await tester.tap(find.text('保存群聊开话题'));
    await tester.pumpAndSettle();
    expect(patch, isNotNull);
    expect(patch!['groupIdle.enabled'], isTrue);
    expect(patch!['groupIdle.silenceMinutes'], 65);
    expect(patch!['groupIdle.cooldownMinutes'], 130);
    expect(patch!['groupIdle.maxPerDay'], 2);
    expect(patch!['groupIdle.windows'], [
      '09:00-12:00',
      '14:00-23:00',
    ]);
    expect(patch!['groupIdle.groups'], [
      'friend@chatroom',
      'group-a@chatroom',
      'group-b@chatroom',
    ]);
    await tester.ensureVisible(find.text('提醒列表'));
    expect(find.text('目标：测试群'), findsOneWidget);
    expect(find.text(formatLocalDateTime(1766400000000, milliseconds: true)),
        findsOneWidget);
    expect(find.textContaining('1766400000000'), findsNothing);
    expect(find.text('发送失败'), findsOneWidget);
    expect(find.text('错误：发送失败原因'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
