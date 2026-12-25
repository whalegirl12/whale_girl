import 'dart:convert';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/settings_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

void main() {
  testWidgets(
      'provider defaults, editable model candidates and invalid sampling use real settings contract',
      (tester) async {
    tester.view.physicalSize = const Size(1240, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final writes = <Map<String, dynamic>>[];
    var failGroup = false;
    final memoryCalls = <String>[];
    var failMemory = true;
    final api = LauncherApi(client: MockClient((request) async {
      final key = '${request.method} ${request.url.path}';
      Map<String, dynamic> result;
      switch (key) {
        case 'GET /api/memory/import/status':
          memoryCalls.add(key);
          result = {
            'ok': true,
            'pending': true,
            'plan': {'imported': 2, 'merged': 1, 'messages': 3, 'notes': 4}
          };
        case 'POST /api/memory/import':
          memoryCalls.add(key);
          expect(jsonDecode(request.body), <String, dynamic>{});
          if (failMemory) {
            return http.Response('{"ok":false,"error":"conversion busy"}', 409);
          }
          result = {
            'ok': true,
            'imported': 2,
            'merged': 1,
            'messages': 3,
            'notes': 4
          };
        case 'POST /api/memory/import/ack':
          memoryCalls.add(key);
          expect(jsonDecode(request.body), <String, dynamic>{});
          result = {'ok': true};
        case 'GET /api/config':
          result = {
            'ok': true,
            'config': {
              'deepseek': {
                'temperature': 0.95,
                'maxTokens': 700,
                'frequencyPenalty': 0,
                'presencePenalty': 0,
                'timeoutMs': 45000
              },
              'vision': {'timeoutMs': 30000},
              'group': {
                'requireAt': true,
                'freeChat': false,
                'freeChatChance': 0.1
              },
              'wechat': {
                'dbDir': '',
                'staleAfterSec': 300,
                'ignoreSenders': ['test-a', 'test-b'],
                'pipelineWorkers': 2,
                'pipelineQueueLimit': 16
              },
              'admin': {'minutes': 30}
            },
            'secrets': <String, dynamic>{}
          };
        case 'GET /api/settings':
          result = {
            'ok': true,
            'provider': 'visual',
            'baseUrl': 'https://visual.test/v1',
            'model': 'see',
            'vision': {
              'provider': '',
              'model': 'see',
              'baseUrl': 'https://visual.test/v1'
            },
            'providers': {
              'deepseek': {
                'label': 'DeepSeek 官方',
                'baseUrl': 'https://api.deepseek.com',
                'model': 'deepseek-flash',
                'models': ['deepseek-flash'],
                'visionModels': <String>[]
              },
              'tju': {
                'label': '天津大学',
                'baseUrl': 'https://ai.tju.edu.cn/api/v3',
                'model': 'tju-llm',
                'models': ['tju-llm'],
                'visionModels': <String>[]
              },
              'visual': {
                'label': 'Visual',
                'baseUrl': 'https://visual.test/v1',
                'model': 'see',
                'models': ['text', 'see'],
                'visionModels': ['see']
              },
              'text': {
                'label': 'Text',
                'baseUrl': 'https://text.test/v1',
                'model': 'chat',
                'models': ['chat', 'reason'],
                'visionModels': <String>[]
              },
            }
          };
        case 'POST /api/settings':
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(
              body.keys.toSet().difference({
                'provider',
                'baseUrl',
                'model',
                'thinking',
                'mock',
                'visionProvider',
                'visionModel',
                'visionBaseUrl'
              }),
              isEmpty);
          writes.add({'path': request.url.path, 'body': body});
          result = {'ok': true};
        case 'POST /api/config/reset':
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body, {
            'paths': [
              'deepseek.temperature',
              'deepseek.maxTokens',
              'deepseek.frequencyPenalty',
              'deepseek.presencePenalty',
              'deepseek.timeoutMs'
            ]
          });
          writes.add({'path': request.url.path, 'body': body});
          result = {'ok': true, 'unknown': <String>[]};
        case 'POST /api/config':
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body.keys, ['patch']);
          expect(
              (body['patch'] as Map).keys.every((key) =>
                  '$key'.startsWith('deepseek.') ||
                  key == 'vision.timeoutMs' ||
                  '$key'.startsWith('wechat.') ||
                  '$key'.startsWith('group.')),
              true);
          writes.add({'path': request.url.path, 'body': body});
          if (failGroup &&
              (body['patch'] as Map).containsKey('group.freeChat')) {
            return http.Response('{"ok":false,"error":"test rejection"}', 400);
          }
          result = {'ok': true};
        default:
          throw StateError('Unexpected request: $key');
      }
      return http.Response(jsonEncode(result), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
    final controller = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
    addTearDown(controller.dispose);
    await tester.pumpWidget(LauncherTheme(
        colors: LauncherColors.dark(),
        config: const LauncherUiConfig(),
        child: MaterialApp(
            home: Scaffold(body: SettingsPage(controller: controller)))));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(writes, isEmpty, reason: 'programmatic loading must not save');
    final provider = find.byType(LauncherCombo).first;
    final dropdown = tester.widget<LauncherCombo>(provider);
    expect(dropdown.items.first, 'deepseek');
    expect(dropdown.items, isNot(contains('tju')));
    expect(dropdown.itemLabels.values, contains('Text（text）'));
    await tester.tap(provider);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Text（text）').last);
    await tester.pumpAndSettle();
    expect(
        writes.where((item) => item['path'] == '/api/settings'), hasLength(1));
    final body = writes.first['body'] as Map<String, dynamic>;
    expect(body['provider'], 'text');
    expect(body['baseUrl'], 'https://text.test/v1');
    expect(body['model'], 'chat');
    expect(body['visionProvider'], 'visual');
    expect(body['visionModel'], 'see');
    expect(body.containsKey('apiKey'), false,
        reason: 'empty masked key must preserve existing secret');
    await tester.tap(find.byTooltip('选择模型').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('reason').last);
    await tester.pumpAndSettle();
    expect(
        (writes.where((e) => e['path'] == '/api/settings').last['body']
            as Map)['model'],
        'reason');
    final temperature = find.ancestor(
        of: find.text('温度'), matching: find.byType(LauncherField));
    await tester.enterText(
        find.descendant(of: temperature, matching: find.byType(TextField)),
        'not-number');
    final count = writes.length;
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(writes.length, count,
        reason: 'invalid draft must never reach server');
    expect(find.textContaining('尚未保存'), findsOneWidget);
    await tester.tap(find.text('看图'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('选择模型'), findsOneWidget,
        reason: 'failed save must retain chat tab and draft');
    await tester.enterText(
        find.descendant(of: temperature, matching: find.byType(TextField)),
        '0.8');
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    await tester.tap(find.text('看图'));
    await tester.pumpAndSettle();
    expect(find.text('从聊天复制'), findsOneWidget);
    await tester.tap(find.byType(LauncherCombo).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义（自己填接口地址和模型）').last);
    await tester.pumpAndSettle();
    final visionWrites = writes
        .where((item) =>
            item['path'] == '/api/settings' &&
            (item['body'] as Map)['visionProvider'] == 'custom')
        .toList();
    expect(visionWrites, hasLength(1),
        reason: 'one change must not trigger duplicate form saves');
    expect(visionWrites.single['body'], {
      'visionProvider': 'custom',
      'visionBaseUrl': 'https://visual.test/v1',
      'visionModel': 'see'
    });
    await tester.tap(find.text('聊天').first);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('采样恢复默认'));
    await tester.tap(find.text('采样恢复默认'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(LauncherButton, '恢复默认'));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(writes.where((item) => item['path'] == '/api/config/reset'),
        hasLength(1));
    expect(find.textContaining('采样参数」已恢复默认'), findsOneWidget);
    final schema = jsonDecode(
            File('assets/config/windows-settings.json').readAsStringSync())
        as Map<String, dynamic>;
    final group = (schema['groups'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((g) => g['id'] == 'advanced.wechat');
    final title = '${group['title']}';
    await tester.ensureVisible(find.text(title));
    await tester.tap(find.text(title));
    await tester.pumpAndSettle();
    final ignore = find.byType(TextField).evaluate().where((element) =>
        (element.widget as TextField).controller?.text == 'test-a\ntest-b');
    expect(ignore, hasLength(1),
        reason: 'stored array is displayed as one ID per line');
    final field = find.byWidget(ignore.single.widget);
    await tester.ensureVisible(field);
    await tester.enterText(field, 'test-c\n\n test-d  ');
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    final saved = writes
        .where((item) =>
            item['path'] == '/api/config' &&
            ((item['body'] as Map)['patch'] as Map)
                .containsKey('wechat.ignoreSenders'))
        .last;
    expect(((saved['body'] as Map)['patch'] as Map)['wechat.ignoreSenders'],
        ['test-c', 'test-d']);
    final groupTitle =
        '${(schema['groups'] as List).cast<Map<String, dynamic>>().firstWhere((g) => g['id'] == 'advanced.group')['title']}';
    await tester.ensureVisible(find.text(groupTitle));
    await tester.tap(find.text(groupTitle));
    await tester.pumpAndSettle();
    final mode = find.descendant(
        of: find.ancestor(
            of: find.text('群聊回复方式'), matching: find.byType(FieldRow)),
        matching: find.byType(LauncherCombo));
    await tester.ensureVisible(mode);
    expect(find.text('允许偶尔插话'), findsNothing);
    final previousWrites = writes.length;
    await tester.tap(mode);
    await tester.pumpAndSettle();
    await tester.tap(find.text('允许偶尔插话').last);
    await tester.pumpAndSettle();
    expect(writes.length, previousWrites + 1);
    expect(writes.last['body'], {
      'patch': {'group.requireAt': true, 'group.freeChat': true}
    });
    failGroup = true;
    await tester.tap(mode);
    await tester.pumpAndSettle();
    await tester.tap(find.text('被点名时回复').last);
    await tester.pumpAndSettle();
    expect(tester.widget<LauncherCombo>(mode).value, '允许偶尔插话',
        reason: 'failed selection must retain saved mode');
    expect(find.textContaining('群聊回复方式保存失败'), findsOneWidget);
    controller.snapshot =
        const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: true);
    final runtimeTitle =
        '${(schema['groups'] as List).cast<Map<String, dynamic>>().firstWhere((g) => g['id'] == 'advanced.runtime')['title']}';
    await tester.ensureVisible(find.text(runtimeTitle));
    await tester.tap(find.text(runtimeTitle));
    await tester.pumpAndSettle();
    final importButton = find.text('重新检查并转换');
    await tester.ensureVisible(importButton);
    await tester.tap(importButton);
    await tester.pumpAndSettle();
    expect(find.text('转换旧版记忆'), findsOneWidget);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(memoryCalls, ['GET /api/memory/import/status']);
    expect(find.text('已取消，什么都没改。'), findsOneWidget);
    await tester.ensureVisible(importButton);
    await tester.tap(importButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始转换'));
    await tester.pumpAndSettle();
    expect(memoryCalls.last, 'POST /api/memory/import');
    expect(memoryCalls.length, 3);
    expect(find.textContaining('旧版记忆操作失败'), findsOneWidget);
    expect(find.text('正在处理…'), findsNothing);
    failMemory = false;
    await tester.ensureVisible(importButton);
    await tester.tap(importButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始转换'));
    await tester.pumpAndSettle();
    expect(find.text('记忆已导入'), findsOneWidget);
    expect(memoryCalls.last, 'POST /api/memory/import',
        reason: 'do not acknowledge until result dialog is closed');
    await tester.tap(find.text('确定').last);
    await tester.pumpAndSettle();
    expect(memoryCalls.last, 'POST /api/memory/import/ack');
    expect(find.text('正在处理…'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
