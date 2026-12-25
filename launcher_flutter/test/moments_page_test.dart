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
import 'package:whale_launcher/ui/pages/moments_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

void main() {
  testWidgets(
      'comment assistant submits settings with revision and polls async jobs',
      (tester) async {
    tester.view.physicalSize = const Size(1240, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final writes = <Map<String, dynamic>>[];
    var snapshots = 0;
    final api = LauncherApi(client: MockClient((request) async {
      final key = '${request.method} ${request.url.path}';
      Map<String, dynamic> result;
      switch (key) {
        case 'GET /api/moments/publish-settings':
          result = {'ok': true, 'settings': <String, dynamic>{}};
        case 'GET /api/moments/settings':
          result = {'ok': true, 'settings': <String, dynamic>{}};
        case 'GET /api/moments/auto-comment':
          result = {
            'ok': true,
            'settings': {
              'enabled': false,
              'maxPerDay': 3,
              'minGapMinutes': 120,
              'maxChars': 20,
              'window': '09:00-23:00',
              'useImage': true,
              'targets': <dynamic>[],
            },
            'status': {
              'enabled': false,
              'maxPerDay': 3,
              'count': 0,
              'inWindow': true,
              'accountReady': true,
              'busy': false,
            },
          };
        case 'GET /api/moments/latest':
          result = {
            'ok': true,
            'snapshot': {'items': <dynamic>[]}
          };
        case 'GET /api/wechat/contacts':
          result = {
            'ok': true,
            'contacts': [
              {'wxid': 'wxid-alice', 'nickname': 'Alice', 'remark': '小艾'},
              {'wxid': 'wxid-bob', 'nickname': 'Bob'},
              {'wxid': 'group@chatroom', 'nickname': '测试群'},
            ],
          };
        case 'POST /api/moments/publish-settings':
          result = {'ok': true};
        case 'GET /api/moments/comments/snapshot':
          snapshots++;
          result = {
            'ok': true,
            'account': 'wxid-current-account',
            'settings': {
              'enabled': false,
              'auto': true,
              'interval': 15,
              'limit': 10,
              'start': '08:00',
              'end': '23:00',
              'daily': 20,
              'whitelist': <dynamic>[],
              'prompt': '',
            },
            'pending': <dynamic>[],
            'history': <dynamic>[],
            'today': 2,
            'ignored': 1,
            'lastCheck': 0,
            'initialized': true,
            'busy': snapshots == 2,
            'revision': 7,
            if (snapshots > 2) 'error': '后台检查超时',
          };
        case 'POST /api/moments/comments/check':
        case 'POST /api/moments/comments/settings':
          writes.add({
            'path': request.url.path,
            'body': jsonDecode(request.body) as Map<String, dynamic>,
          });
          result = {'ok': true};
        default:
          throw StateError('Unexpected request: $key');
      }
      return http.Response(jsonEncode(result), 200,
          headers: const {'content-type': 'application/json; charset=utf-8'});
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
          home: Scaffold(body: MomentsPage(controller: controller))),
    ));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(find.text('朋友圈评论助手'), findsOneWidget);
    expect(find.text('今日已回复 2'), findsOneWidget);
    await tester.ensureVisible(find.text('立即检查新评论'));
    await tester.tap(find.text('立即检查新评论'));
    await tester.pump();
    expect(
        writes.any((entry) =>
            entry['path'] == '/api/moments/comments/check' &&
            (entry['body'] as Map)['account'] == 'wxid-current-account'),
        isTrue);
    expect(snapshots, greaterThanOrEqualTo(2));

    await tester.ensureVisible(find.text('白名单自动回复'));
    await tester.tap(find.text('白名单自动回复'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();
    expect(snapshots, greaterThanOrEqualTo(3));
    expect(find.textContaining('后台检查超时'), findsOneWidget);
    final settingsWrite = writes.lastWhere(
        (entry) => entry['path'] == '/api/moments/comments/settings');
    expect(settingsWrite['body']['revision'], 7);
    expect(settingsWrite['body']['settings']['auto'], isFalse);
    expect(settingsWrite['body']['account'], 'wxid-current-account');

    await tester.tap(find.text('自动回复设置与白名单'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('搜索并选择联系人'));
    final pickerButton = find.ancestor(
      of: find.text('搜索并选择联系人'),
      matching: find.byType(LauncherButton),
    );
    await tester.ensureVisible(pickerButton);
    await tester.tap(pickerButton);
    await tester.pumpAndSettle();
    expect(find.text('选择白名单联系人'), findsOneWidget);
    expect(find.text('测试群'), findsNothing);
    await tester.enterText(find.byType(LauncherField).last, '小艾');
    await tester.pumpAndSettle();
    expect(find.text('小艾'), findsNWidgets(2));
    expect(find.text('Bob'), findsNothing);
    await tester.tap(find.byType(CheckboxListTile).first);
    await tester.tap(find.text('添加所选'));
    await tester.pumpAndSettle();
    final contactWrite = writes.lastWhere(
        (entry) => entry['path'] == '/api/moments/comments/settings');
    expect(contactWrite['body']['account'], 'wxid-current-account');
    expect(contactWrite['body']['settings']['whitelist'], [
      {'id': 'wxid-alice', 'name': '小艾'},
    ]);
  });

  testWidgets('moments restores auto policy and executes selected interaction',
      (tester) async {
    tester.view.physicalSize = const Size(1240, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final writes = <Map<String, dynamic>>[];
    final api = LauncherApi(client: MockClient((request) async {
      final key = '${request.method} ${request.url.path}';
      Map<String, dynamic> result;
      switch (key) {
        case 'GET /api/moments/publish-settings':
          result = {
            'ok': true,
            'settings': {
              'featureEnabled': false,
              'enabled': false,
              'withImage': true,
              'interval': 6,
              'maxPerDay': 1,
            }
          };
        case 'GET /api/moments/settings':
          result = {
            'ok': true,
            'autoLike': false,
            'autoReadEveryHours': 4,
            'autoLikeMaxPerDay': 3,
          };
        case 'GET /api/moments/auto-comment':
          result = {
            'ok': true,
            'settings': {
              'enabled': false,
              'maxPerDay': 3,
              'minGapMinutes': 120,
              'maxChars': 20,
              'window': '09:00-23:00',
              'useImage': true,
              'targets': <dynamic>[],
            },
            'status': {
              'enabled': false,
              'maxPerDay': 3,
              'count': 0,
              'inWindow': true,
              'accountReady': true,
              'busy': false,
            },
          };
        case 'GET /api/moments/latest':
          result = {
            'ok': true,
            'snapshot': {
              'items': [
                {'nickname': '缓存动态', 'text': '最近快照', 'time': '刚刚'},
                {
                  'nickname': '内核动态',
                  'text': '真实字段',
                  'create_time': 1766400000
                }
              ]
            }
          };
        case 'POST /api/moments/settings':
          writes.add({
            'path': request.url.path,
            'body': jsonDecode(request.body) as Map<String, dynamic>,
          });
          result = {'ok': true};
        case 'POST /api/moments/action':
          writes.add({
            'path': request.url.path,
            'body': jsonDecode(request.body) as Map<String, dynamic>,
          });
          result = {'ok': true, 'id': 'action-1'};
        case 'GET /api/moments/result':
          expect(request.url.queryParameters['id'], 'action-1');
          result = {'ok': true, 'status': 'done'};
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
          home: Scaffold(body: MomentsPage(controller: controller))),
    ));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 80));
    }
    await tester.pumpAndSettle();
    expect(find.text('缓存动态 · 刚刚'), findsOneWidget);
    expect(find.text('内核动态 · ${formatLocalDateTime(1766400000)}'),
        findsOneWidget);
    final autoLike = find.ancestor(
      of: find.text('自动点赞（模型判断）'),
      matching: find.byType(LauncherCheckbox),
    );
    await tester.ensureVisible(autoLike);
    await tester.tap(autoLike);
    await tester.pumpAndSettle();
    expect(writes.last['body'], {
      'moments.autoLike': true,
      'moments.autoReadEveryHours': 4,
    });

    await tester.ensureVisible(find.text('手动互动'));
    await tester.tap(find.text('手动互动'));
    await tester.pumpAndSettle();
    final fields = find.byType(LauncherField);
    final manualPublisher = fields
        .evaluate()
        .map((element) => element.widget)
        .whereType<LauncherField>()
        .firstWhere((field) => field.label == '发布者准确昵称');
    final comment = fields
        .evaluate()
        .map((element) => element.widget)
        .whereType<LauncherField>()
        .firstWhere((field) => field.label == '评论内容 / 发布文案草稿');
    await tester.enterText(find.byWidget(manualPublisher), '主人');
    await tester.enterText(find.byWidget(comment), '测试互动');
    final keyword = find
        .byType(LauncherField)
        .evaluate()
        .map((e) => e.widget)
        .whereType<LauncherField>()
        .firstWhere((field) => field.label == '正文关键词（可留空）');
    await tester.enterText(find.byWidget(keyword), '关键词');
    await tester.drag(
      find.byType(SingleChildScrollView).first,
      const Offset(0, -500),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('执行所选互动'));
    await tester.tap(find.text('执行所选互动'));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    final action = writes.lastWhere(
      (item) => item['path'] == '/api/moments/action',
    );
    expect(action['body'], {
      'action': 'like',
      'publisher': '主人',
      'keyword': '关键词',
      'content': '测试互动',
      'replyTo': '',
    });
    expect(find.textContaining('互动已执行'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('auto comment loads settings, saves dotted keys, and previews',
      (tester) async {
    tester.view.physicalSize = const Size(1240, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final writes = <Map<String, dynamic>>[];
    final api = LauncherApi(client: MockClient((request) async {
      final key = '${request.method} ${request.url.path}';
      Map<String, dynamic> result;
      switch (key) {
        case 'GET /api/moments/publish-settings':
          result = {'ok': true, 'settings': <String, dynamic>{}};
        case 'GET /api/moments/settings':
          result = {'ok': true, 'settings': <String, dynamic>{}};
        case 'GET /api/moments/latest':
          result = {
            'ok': true,
            'snapshot': {'items': <dynamic>[]}
          };
        case 'GET /api/moments/comments/snapshot':
          result = {
            'ok': true,
            'account': 'wxid-current-account',
            'settings': {
              'enabled': false,
              'auto': false,
              'interval': 15,
              'limit': 10,
              'start': '08:00',
              'end': '23:00',
              'daily': 20,
              'whitelist': <dynamic>[],
              'prompt': '',
            },
            'pending': <dynamic>[],
            'history': <dynamic>[],
            'busy': false,
            'revision': 1,
          };
        case 'GET /api/moments/auto-comment':
          result = {
            'ok': true,
            'settings': {
              'enabled': false,
              'maxPerDay': 5,
              'minGapMinutes': 60,
              'maxChars': 20,
              'window': '09:00-23:00',
              'useImage': true,
              'targets': ['wxid-alice'],
            },
            'status': {
              'enabled': false,
              'maxPerDay': 5,
              'count': 1,
              'inWindow': true,
              'accountReady': true,
              'busy': false,
            },
          };
        case 'POST /api/moments/settings':
          writes.add({
            'path': request.url.path,
            'body': jsonDecode(request.body) as Map<String, dynamic>,
          });
          result = {'ok': true};
        case 'POST /api/moments/auto-comment/preview':
          result = {
            'ok': true,
            'item': {'nickname': '阿鱼', 'text': '面馆新开张'},
            'comment': '看起来好好吃，下次带我去',
          };
        default:
          throw StateError('Unexpected request: $key');
      }
      return http.Response(jsonEncode(result), 200,
          headers: const {'content-type': 'application/json; charset=utf-8'});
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
          home: Scaffold(body: MomentsPage(controller: controller))),
    ));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(find.text('朋友圈主动评论'), findsOneWidget);
    expect(find.textContaining('今日已评论 1 / 5'), findsOneWidget);
    await tester.ensureVisible(find.text('启用主动评论'));
    await tester.tap(find.text('启用主动评论'));
    await tester.pumpAndSettle();
    expect(writes, isNotEmpty);
    final saved = writes.last['body'] as Map<String, dynamic>;
    expect(saved['moments.autoComment'], isTrue);
    expect(saved['moments.autoCommentUseImage'], isTrue);
    expect(saved['moments.autoCommentMaxPerDay'], 5);
    expect(saved['moments.autoCommentMinGapMinutes'], 60);
    expect(saved['moments.autoCommentMaxChars'], 20);
    expect(saved['moments.autoCommentWindow'], '09:00-23:00');
    expect(saved['moments.autoCommentTargets'], 'wxid-alice');

    await tester.ensureVisible(find.text('主动评论设置与目标好友'));
    await tester.tap(find.text('主动评论设置与目标好友'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('试写一条（不发送）'));
    await tester.tap(find.text('试写一条（不发送）'));
    await tester.pumpAndSettle();
    expect(find.textContaining('看起来好好吃，下次带我去'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
