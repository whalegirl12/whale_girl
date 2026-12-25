import 'dart:async';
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
import 'package:whale_launcher/ui/pages/persona_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

void main() {
  testWidgets('persona starts its core reads in parallel', (tester) async {
    final seen = <String>{};
    final release = Completer<void>();
    final api = LauncherApi(client: MockClient((request) async {
      final key = '${request.method} ${request.url.path}';
      if (key == 'GET /api/persona/presets') {
        return http.Response(
          '{"ok":true,"presets":[]}',
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      }
      if (key
          case 'GET /api/persona' || 'GET /api/settings' || 'GET /api/config') {
        seen.add(key);
        if (seen.length == 3 && !release.isCompleted) release.complete();
        await release.future;
        final body = key == 'GET /api/persona'
            ? '{"ok":true,"persona":{"name":"并发测试"}}'
            : key == 'GET /api/settings'
                ? '{"ok":true,"userName":"主人"}'
                : '{"ok":true,"config":{}}';
        return http.Response(
          body,
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      }
      throw StateError('Unexpected request: $key');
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
          home: Scaffold(body: PersonaPage(controller: controller))),
    ));
    await tester.runAsync(() async {
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (seen.length < 3 && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    expect(
        seen,
        containsAll(<String>[
          'GET /api/persona',
          'GET /api/settings',
          'GET /api/config',
        ]));
    if (!release.isCompleted) release.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('persona restores owner aliases history and resets memory',
      (tester) async {
    tester.view.physicalSize = const Size(1240, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final writes = <Map<String, dynamic>>[];
    final api = LauncherApi(client: MockClient((request) async {
      final key = '${request.method} ${request.url.path}';
      Map<String, dynamic> result;
      switch (key) {
        case 'GET /api/persona':
          result = {
            'ok': true,
            'persona': {
              'name': '测试人设',
              'age': 24,
              'job': '测试',
              'personality': '安静',
              'appearance': '黑发',
              'background': '背景经历',
              'customPrompt': '',
              'privateMaxChars': 120,
              'groupMaxChars': 60,
              'maxBubbles': 3,
              'historyTurns': 180,
              'groupHistoryTurns': 90,
              'emojiChance': 0.25,
            }
          };
        case 'GET /api/settings':
          result = {'ok': true, 'userName': '主人'};
        case 'GET /api/config':
          result = {
            'ok': true,
            'config': {
              'persona': {
                'aliases': ['鲸鲸', '小鲸'],
                'master': {
                  'names': ['主人'],
                  'wxids': ['wxid_owner', 'wxid_extra'],
                  'ownerContacts': {'entries': <dynamic>[]}
                }
              },
              'chat': {'emojiChance': 0.25}
            }
          };
        case 'GET /api/persona/presets':
          result = {'ok': true, 'presets': <dynamic>[]};
        case 'GET /api/memory/chats':
          result = {
            'ok': true,
            'chats': [
              {
                'key': 'chat-key',
                'label': '私聊 · 主人 · 3 条记录 · 1 人记忆',
              },
              {'key': 'second-chat', 'label': '私聊 · 主人 · 3 条记录 · 1 人记忆'}
            ]
          };
        case 'POST /api/persona':
          writes.add({
            'path': request.url.path,
            'body': jsonDecode(request.body) as Map<String, dynamic>,
          });
          result = {'ok': true, 'persona': <String, dynamic>{}};
        case 'POST /api/settings':
          writes.add({
            'path': request.url.path,
            'body': jsonDecode(request.body) as Map<String, dynamic>,
          });
          result = {'ok': true};
        case 'POST /api/config':
          writes.add({
            'path': request.url.path,
            'body': jsonDecode(request.body) as Map<String, dynamic>,
          });
          result = {'ok': true};
        case 'POST /api/memory/chats/reset':
          writes.add({
            'path': request.url.path,
            'body': jsonDecode(request.body) as Map<String, dynamic>,
          });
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
          home: Scaffold(body: PersonaPage(controller: controller))),
    ));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 80));
    }
    await tester.pumpAndSettle();
    expect(find.text('主人'), findsWidgets);
    expect(find.text('鲸鲸\n小鲸'), findsOneWidget);

    await tester.ensureVisible(find.text('上下文与记忆'));
    await tester.tap(find.text('上下文与记忆'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('刷新对话列表'));
    await tester.tap(find.text('刷新对话列表'));
    await tester.pumpAndSettle();
    expect(find.textContaining('私聊 · 主人'), findsWidgets);
    final memoryCombo = find.byWidgetPredicate(
        (w) => w is LauncherCombo && w.items.contains('second-chat'));
    expect(memoryCombo, findsOneWidget);
    await tester.ensureVisible(memoryCombo);
    await tester.tap(memoryCombo);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('second-chat').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('清空该对话记忆'));
    await tester.tap(find.text('清空该对话记忆'));
    await tester.pumpAndSettle();
    expect(find.text('清空该对话记忆'), findsWidgets);
    await tester.tap(find.text('清空').last);
    await tester.pumpAndSettle();
    final reset = writes.lastWhere(
      (item) => item['path'] == '/api/memory/chats/reset',
    );
    expect(reset['body'], {'key': 'second-chat', 'confirm': true});

    await tester.ensureVisible(find.text('保存人设'));
    await tester.tap(find.text('保存人设'));
    await tester.pumpAndSettle();
    final persona = writes.firstWhere((item) => item['path'] == '/api/persona');
    expect(persona['body'], containsPair('ownerName', '主人'));
    expect(persona['body'], containsPair('aliases', ['鲸鲸', '小鲸']));
    expect(persona['body'], containsPair('historyTurns', 180));
    expect(persona['body'], containsPair('groupHistoryTurns', 90));
    final settings = writes.firstWhere(
      (item) => item['path'] == '/api/settings',
    );
    expect(settings['body'], {'userName': '主人'});
    final master = writes.firstWhere(
      (item) => item['path'] == '/api/config',
    );
    final patch = (master['body'] as Map<String, dynamic>)['patch']
        as Map<String, dynamic>;
    expect(patch['persona.master.names'], ['主人']);
    expect(patch['persona.master.wxids'], ['wxid_owner', 'wxid_extra']);
    expect(
      (patch['persona.master.ownerContacts']
          as Map<String, dynamic>)['entries'],
      [
        {'name': '主人', 'wxid': 'wxid_owner', 'wechatId': ''},
        {'name': '', 'wxid': 'wxid_extra', 'wechatId': ''},
      ],
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('adding a master selects a contact and fills its internal ID', (
    tester,
  ) async {
    final api = LauncherApi(client: MockClient((request) async {
      final key = '${request.method} ${request.url.path}';
      final Map<String, dynamic> body = switch (key) {
        'GET /api/persona/presets' => {'ok': true, 'presets': <dynamic>[]},
        'GET /api/persona' => {
            'ok': true,
            'persona': {'name': '测试鲸鲸'}
          },
        'GET /api/settings' => {'ok': true, 'userName': '主人'},
        'GET /api/config' => {'ok': true, 'config': <String, dynamic>{}},
        'GET /api/wechat/contacts' => {
            'ok': true,
            'contacts': <Map<String, dynamic>>[
              {'wxid': 'wxid_fixture_master', 'name': '联系人主人', 'label': '我的备注'},
              {
                'wxid': 'fixture@chatroom',
                'name': '测试群聊（不应出现在主人选择）',
                'isGroup': true,
              },
            ],
          },
        _ => {'ok': true},
      };
      return http.Response(jsonEncode(body), 200,
          headers: const {'content-type': 'application/json; charset=utf-8'});
    }));
    final controller = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
    addTearDown(controller.dispose);
    await tester.pumpWidget(LauncherTheme(
      colors: LauncherColors.dark(),
      config: const LauncherUiConfig(),
      child: MaterialApp(
          home: Scaffold(body: PersonaPage(controller: controller))),
    ));
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 40));
    }
    await tester.ensureVisible(find.text('添加主人'));
    await tester.tap(find.text('添加主人'));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(find.text('选择主人联系人'), findsOneWidget);
    expect(find.text('测试群聊（不应出现在主人选择）'), findsNothing);
    await tester.tap(find.text('wxid_fixture_master'));
    await tester.pump();
    await tester.tap(find.text('选择'));
    await tester.pumpAndSettle();
    expect(find.text('联系人主人 · wxid_fixture_master'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
