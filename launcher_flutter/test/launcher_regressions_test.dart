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
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';
import 'package:whale_launcher/ui/widgets/launcher_markdown.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/pages/diagnostics_page.dart';
import 'package:whale_launcher/ui/pages/reminders_page.dart';
import 'package:whale_launcher/ui/pages/settings_page.dart';
import 'package:whale_launcher/ui/pages/bridge_page.dart';
import 'package:whale_launcher/data/api/launcher_update.dart';
import 'package:whale_launcher/ui/widgets/update_dialog.dart';
import 'package:whale_launcher/ui/pages/stickers_page.dart';
import 'package:whale_launcher/ui/pages/persona_page.dart';
import 'package:whale_launcher/ui/pages/plugins_page.dart';
import 'package:whale_launcher/ui/pages/status_page.dart';
import 'package:whale_launcher/ui/pages/voice_page.dart';
import 'package:whale_launcher/ui/pages/moments_page.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';

class _SwitchController extends LauncherAppController {
  _SwitchController({required super.platform, required super.api});

  @override
  bool get bridgeOwned => true;

  @override
  Future<void> restartBridge({bool strict = false}) async {}
}

Widget themed(Widget child) => LauncherTheme(
    colors: LauncherColors.dark(),
    config: const LauncherUiConfig(),
    child: MaterialApp(home: Scaffold(body: child)));

void main() {
  test(
      'connection refusal uses offline config but server validation never falls back',
      () async {
    var writes = 0;
    final api = LauncherApi(
        client: MockClient((_) async => throw http.ClientException('refused')),
        localRead: (path) async => {
              'ok': true,
              'config': {
                'persona': {'name': 'local'}
              }
            },
        localWrite: (path, body) async {
          writes++;
          return {'ok': true};
        });
    expect((await api.config())['config']['persona']['name'], 'local');
    await api.patchConfig({'persona.name': 'new'});
    expect(writes, 1);
    api.close();
    final invalid = LauncherApi(
        client: MockClient(
            (_) async => http.Response('{"ok":false,"error":"invalid"}', 400)),
        localWrite: (_, __) async {
          writes++;
          return {'ok': true};
        });
    await expectLater(invalid.patchConfig({'bad': true}),
        throwsA(isA<LauncherApiException>()));
    expect(writes, 1);
    invalid.close();
  });

  testWidgets(
      'account cards follow verified heartbeat, including automatic selection',
      (tester) async {
    tester.view.physicalSize = const Size(1100, 880);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var current = 'a';
    var verified = true;
    var bound = '';
    var running = false;
    final api = LauncherApi(client: MockClient((req) async {
      if (!running && req.url.path == '/api/wechat/accounts') {
        throw http.ClientException('refused');
      }
      final data = switch (req.url.path) {
        '/api/status' => {
            'gateways': [
              {
                'platform': 'wechat',
                'bridge': {
                  'online': true,
                  'accountOk': verified,
                  'account': current,
                  // 真实桥接心跳同时带目录 ID 与昵称；账号卡必须按目录 ID 匹配。
                  'accountNick': '鲸鲸 $current'
                }
              }
            ]
          },
        '/api/config' => {
            'config': {
              'wechat': {'account': bound}
            }
          },
        '/api/wechat/accounts' => {
            'accounts': [
              for (final id in ['a', 'b'])
                {'account': id, 'nick': 'User $id', 'active': bound == id}
            ]
          },
        _ => throw StateError('unexpected ${req.url.path}'),
      };
      // 心跳里的 accountNick 含中文；http.Response(String) 默认按 Latin1
      // 编码响应体，会直接抛 ArgumentError。真实接口是 UTF-8 JSON，这里同样用字节。
      return http.Response.bytes(
          utf8.encode(jsonEncode({'ok': true, ...data})), 200,
          headers: const {'content-type': 'application/json; charset=utf-8'});
    }));
    final c = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
    addTearDown(c.dispose);
    Future<void> poll() async {
      await c.refreshStatus();
      await tester.pumpAndSettle();
    }

    Finder card(String name, String state) => find.descendant(
        of: find.ancestor(
            of: find.text(name), matching: find.byType(LauncherCard)),
        matching: find.text(state));
    await tester.pumpWidget(themed(BridgePage(controller: c)));
    await tester.pumpAndSettle();
    expect(find.text('当前账号'), findsNothing);
    running = true;
    await poll();
    expect(card('User a', '当前账号'), findsOneWidget);
    bound = 'b';
    await tester
        .pumpWidget(themed(BridgePage(key: UniqueKey(), controller: c)));
    await tester.pumpAndSettle();
    expect(card('User a', '当前账号'), findsOneWidget);
    expect(card('User b', '已选，待确认'), findsOneWidget);
    verified = false;
    await poll();
    expect(find.text('当前账号'), findsNothing);
    current = 'b';
    verified = true;
    await poll();
    expect(card('User b', '当前账号'), findsOneWidget);
  });

  testWidgets('bridge filters group contacts and searches by remark',
      (tester) async {
    tester.view.physicalSize = const Size(1100, 880);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = LauncherApi(client: MockClient((req) async {
      final data = switch (req.url.path) {
        '/api/config' => {'config': <String, dynamic>{}},
        '/api/wechat/accounts' => {'accounts': <Map<String, dynamic>>[]},
        '/api/wechat/contacts' => {
            'items': [
              {'wxid': 'demo@chatroom', 'isGroup': true, 'name': 'Demo group'},
              {
                'wxid': 'friend',
                'isGroup': false,
                'name': 'Alice',
                'remark': 'Planner'
              },
            ]
          },
        _ => throw StateError('unexpected ${req.url.path}')
      };
      return http.Response(jsonEncode({'ok': true, ...data}), 200);
    }));
    final c = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
    addTearDown(c.dispose);
    await tester.pumpWidget(themed(BridgePage(controller: c)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('发言范围·黑白名单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('白名单'));
    await tester.pumpAndSettle();
    expect(find.textContaining('点名或 @ 回复不受'), findsNothing);
    await tester.tap(find.widgetWithText(LauncherChip, '群聊'));
    await tester.pumpAndSettle();
    expect(find.text('Demo group'), findsOneWidget);
    expect(find.text('Alice'), findsNothing);
    await tester.tap(find.widgetWithText(LauncherChip, '联系人'));
    await tester.pumpAndSettle();
    expect(find.text('Demo group'), findsNothing);
    await tester.enterText(
        find.descendant(
            of: find.byType(LauncherDialog),
            matching: find.byType(EditableText)),
        'Planner');
    await tester.pumpAndSettle();
    expect(find.textContaining('Alice'), findsOneWidget);
  });

  testWidgets('account identity and failure stay visible after a failed scan',
      (tester) async {
    const id = 'wxid_personal_long_name_123456';
    const folder = '${id}_acde';
    final api = LauncherApi(client: MockClient((req) async {
      final data = switch (req.url.path) {
        '/api/config' => {
            'config': {
              'wechat': {'account': folder}
            }
          },
        '/api/status' => {
            'bridge': {
              'online': true,
              'account': folder,
              'accountOk': false,
              'accountWhy': '窗口归属未确认'
            }
          },
        '/api/wechat/accounts' => {
            'accounts': [
              {
                'account': folder,
                'wxid': id,
                'nick': 'Personal',
                'active': true
              },
              {'account': 'second_folder', 'wxid': '', 'nick': ''}
            ]
          },
        '/api/wechat/accounts/refresh' => {
            'refreshed': false,
            'error': 'scan failed'
          },
        _ => throw StateError(req.url.path),
      };
      return http.Response.bytes(
          utf8.encode(jsonEncode({'ok': true, ...data})), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
    final c = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
    addTearDown(c.dispose);
    await c.refreshStatus();
    await tester.pumpWidget(themed(BridgePage(controller: c)));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.text(id)).maxLines, isNull);
    expect(find.text('second_folder'), findsOneWidget);
    expect(find.textContaining('窗口归属未确认'), findsOneWidget);
    await tester.tap(find.text('刷新').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('scan failed'), findsOneWidget);
    expect(find.text('Personal'), findsOneWidget);
    expect(find.text('当前账号'), findsNothing);
  });

  testWidgets('repeated clicks stay locked until the chosen account confirms',
      (tester) async {
    var bound = 'a';
    var live = 'a';
    final requests = <String>[];
    final api = LauncherApi(client: MockClient((req) async {
      if (req.url.path == '/api/wechat/account') {
        bound = jsonDecode(req.body)['account'] as String;
        requests.add(bound);
      }
      final result = {
        'ok': true,
        'bridge': {
          'online': true,
          'account': live,
          'accountOk': true,
          'accountNick': '鲸鲸 $live'
        },
        'config': {
          'wechat': {'account': bound}
        },
        'wanted': bound,
        'current': bound,
        'accounts': [
          for (final id in ['a', 'b'])
            {'account': id, 'nick': 'User $id', 'active': id == bound}
        ]
      };
      return http.Response.bytes(utf8.encode(jsonEncode(result)), 200,
          headers: const {'content-type': 'application/json; charset=utf-8'});
    }));
    final c = _SwitchController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
    addTearDown(c.dispose);
    await c.refreshStatus();
    await tester.pumpWidget(themed(BridgePage(controller: c)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('User b'));
    await tester.pumpAndSettle();
    await c.refreshStatus();
    await tester.pump();
    expect(find.text('当前账号'), findsNothing);
    expect(find.text('已选，待确认'), findsOneWidget);
    await tester.tap(find.text('User a'));
    await tester.pumpAndSettle();
    expect(requests, ['b']);
    live = 'b';
    await c.refreshStatus();
    await tester.pumpAndSettle();
    expect(find.text('当前账号'), findsOneWidget);
    await tester.tap(find.text('User a'));
    await tester.pumpAndSettle();
    expect(requests, ['b', 'a']);
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(find.textContaining('正在切换'), findsNothing);
    expect(find.textContaining('所选账号尚未连接'), findsOneWidget);
  });

  testWidgets('switching accounts survives a compatibility autosave',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 980);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var bound = 'a';
    final patches = <Map<String, dynamic>>[];
    final api = LauncherApi(client: MockClient((request) async {
      final result = <String, dynamic>{'ok': true};
      switch ('${request.method} ${request.url.path}') {
        case 'GET /api/config':
          result['config'] = {
            'wechat': {'account': bound},
            'pat': {'replyChance': 0.125, 'backChance': 0}
          };
        case 'GET /api/wechat/accounts':
          result['accounts'] = [
            for (final id in ['a', 'b'])
              {'account': id, 'nick': 'User $id', 'active': bound == id}
          ];
        case 'POST /api/wechat/account':
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          bound = body['account'] as String;
          result['wanted'] = bound;
        case 'POST /api/config':
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final patch = body['patch'] as Map<String, dynamic>;
          patches.add(patch);
          bound = patch['wechat.account'] as String? ?? bound;
        default:
          fail('Unexpected request: ${request.url}');
      }
      return http.Response(jsonEncode(result), 200);
    }));
    final c = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
    addTearDown(c.dispose);
    await tester.pumpWidget(themed(BridgePage(controller: c)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('User b'));
    await tester.pumpAndSettle();
    expect(bound, 'b');
    await tester.tap(find.text('账号与图片兼容'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('双开守卫'));
    await tester.tap(find.text('双开守卫'));
    await tester.pumpAndSettle();
    expect(patches.single['wechat.accountGuard'], true);
    expect(patches.single.containsKey('wechat.account'), false);
    expect(bound, 'b');
    expect(patches.single['pat.replyChance'], 0.125);
    expect(patches.single['pat.backChance'], 0);
    final reply = find.byWidgetPredicate(
        (widget) => widget is TextField && widget.controller?.text == '12.5');
    final controller = tester.widget<TextField>(reply).controller;
    final input = find.byWidgetPredicate(
        (widget) => widget is TextField && widget.controller == controller);
    for (final invalid in ['', '101', 'NaN']) {
      await tester.enterText(input, invalid);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(patches, hasLength(1));
      expect(find.textContaining('回话概率请填写'), findsOneWidget);
      expect(
          tester
              .widget<EditableText>(find.descendant(
                  of: input, matching: find.byType(EditableText)))
              .focusNode
              .hasFocus,
          isTrue);
    }
    await tester.enterText(input, '0');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(patches.last['pat.replyChance'], 0);

    await tester.ensureVisible(find.text('文字发送方式'));
    await tester.tap(find.text('自动：后台优先，失败回前台'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('仅前台：传统前台发送').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('保存兼容选项'));
    await tester.tap(find.text('保存兼容选项'));
    await tester.pumpAndSettle();
    expect(patches.last['wechat.bgSend.enabled'], false);
    expect(patches.last['wechat.backgroundSend'], false);
    expect(patches.last['wechat.bgSend.fallbackToForeground'], false);
  });

  testWidgets('update dialog hides the full notes until expanded',
      (tester) async {
    final c = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path),
        initialVersion: '4.4.0');
    addTearDown(c.dispose);
    await tester.pumpWidget(themed(UpdateDialog(
        controller: c,
        request: Future.value(const LauncherUpdate(
                '4.4.1', 1, '- 简短说明\n- 支持 **Markdown**', '### 修复\n\n- 完整说明')
            .evaluate('4.4.0', 0)))));
    await tester.pumpAndSettle();
    expect(find.text('简短说明'), findsOneWidget);
    expect(find.byType(LauncherMarkdown), findsOneWidget);
    expect(find.text('- 简短说明'), findsNothing);
    expect(find.text('### 修复'), findsNothing);
    expect(find.text('完整说明'), findsNothing);
    await tester.tap(find.text('详细更新'));
    await tester.pumpAndSettle();
    expect(find.text('修复'), findsOneWidget);
    expect(find.text('完整说明'), findsOneWidget);
    await tester.tap(find.text('收起详情'));
    await tester.pumpAndSettle();
    expect(find.text('完整说明'), findsNothing);
  });

  test('polling does not disable user operations', () async {
    final c = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path),
        api: LauncherApi(
            client:
                MockClient((_) async => http.Response('{"ok":false}', 200))));
    c.loadingStatus = true;
    expect(c.isBusy, false);
    c.starting = true;
    expect(c.isBusy, true);
    c.dispose();
  });

  testWidgets('header keeps actions beside title at portrait widths',
      (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(themed(PageHeader(title: '插件市场', actions: [
      LauncherButton('文档', onPressed: () {}),
      LauncherButton('安装', onPressed: () {}),
      LauncherButton('刷新', onPressed: () {}),
    ])));
    expect(tester.getTopLeft(find.text('刷新')).dy, lessThan(40));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'typing is debounced for 300ms; focus loss flushes; loading never saves',
      (tester) async {
    var saves = 0;
    final field = TextEditingController(text: 'loaded');
    await tester.pumpWidget(themed(AutoSaveForm(
        save: () async {
          saves++;
        },
        child: Column(children: [
          LauncherField(controller: field),
          const TextField(),
        ]))));
    await tester.pump(const Duration(seconds: 4));
    expect(saves, 0);
    await tester.enterText(find.byType(TextField).first, 'first');
    await tester.pump(const Duration(milliseconds: 200));
    await tester.enterText(find.byType(TextField).first, 'first edit');
    await tester.pump(const Duration(milliseconds: 299));
    expect(saves, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(saves, 1);
    await tester.enterText(find.byType(TextField).first, 'second');
    await tester.tap(find.byType(TextField).last);
    await tester.pump();
    expect(saves, 2);
    await tester.pumpWidget(const SizedBox());
    field.dispose();
  });

  testWidgets('flushAll waits for pending autosave before a close',
      (tester) async {
    var saves = 0;
    final key = GlobalKey<AutoSaveFormState>();
    await tester.pumpWidget(themed(AutoSaveForm(
      key: key,
      save: () async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        saves++;
      },
      child: Builder(
          builder: (context) => LauncherButton('修改', onPressed: () {
                AutoSaveForm.of(context)?.changed();
              })),
    )));
    await tester.tap(find.text('修改'));
    expect(key.currentState!.hasPendingChanges, isTrue);
    expect(await tester.runAsync(() => AutoSaveForm.flushAll()), isTrue);
    expect(saves, 1);
    expect(key.currentState!.hasPendingChanges, isFalse);
  });

  testWidgets('disposing a form flushes the last edit before navigation',
      (tester) async {
    var saves = 0;
    await tester.pumpWidget(themed(AutoSaveForm(
      save: () async {
        saves++;
      },
      child: Builder(
          builder: (context) => LauncherButton('编辑', onPressed: () {
                AutoSaveForm.of(context)?.changed();
              })),
    )));
    await tester.tap(find.text('编辑'));
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(saves, 1);
  });

  testWidgets(
      'plugin disclaimer blocks only page; outside tap cannot dismiss it',
      (tester) async {
    final dir = Directory.systemTemp.createTempSync('whale-disclaimer-');
    final market = PluginMarketService(
        rootDirectory: dir.path,
        client: MockClient((_) async => http.Response('[]', 200)));
    final c = LauncherAppController(
        platform: LauncherPlatform(dir.path), pluginMarket: market);
    var navigation = 0;
    await tester.pumpWidget(themed(Row(children: [
      SizedBox(
          width: 80,
          child: LauncherButton('侧栏', onPressed: () {
            navigation++;
          })),
      Expanded(child: PluginsPage(controller: c)),
    ])));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
    expect(find.text('阅读完整免责声明'), findsOneWidget);
    await tester.tap(find.text('侧栏'));
    await tester.pump();
    expect(navigation, 1);
    await tester.tapAt(const Offset(790, 20));
    await tester.pump();
    expect(find.text('阅读完整免责声明'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
    await tester.runAsync(() async {
      await dir.delete(recursive: true);
    });
  });

  for (final size in const <Size>[
    Size(1920, 1080),
    Size(1240, 800),
    Size(880, 800),
    Size(880, 508),
    Size(600, 800),
    Size(390, 800),
  ]) {
    for (final page in [
      'status',
      'persona',
      'stickers',
      'voice',
      'moments',
      'reminders',
      'bridge',
      'diagnostics',
      'plugins',
      'settings',
    ]) {
      testWidgets(
          '$page scrolls without layout exceptions at ${size.width}x${size.height}',
          (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final c = LauncherAppController(
            platform: LauncherPlatform(Directory.systemTemp.path),
            api: LauncherApi(
                client: MockClient((request) async => http.Response(
                    jsonEncode({
                      'ok': true,
                      'config': <String, dynamic>{},
                      'items': <dynamic>[],
                      'emotions': <dynamic>[],
                      'presets': <dynamic>[],
                      'persona': <String, dynamic>{},
                      'accounts': <dynamic>[],
                    }),
                    200))));
        final child = switch (page) {
          'status' => StatusPage(controller: c),
          'diagnostics' => DiagnosticsPage(controller: c),
          'reminders' => RemindersPage(controller: c),
          'settings' => SettingsPage(controller: c),
          'bridge' => BridgePage(controller: c),
          'stickers' => StickersPage(controller: c),
          'persona' => PersonaPage(controller: c),
          'voice' => VoicePage(controller: c),
          'moments' => MomentsPage(controller: c),
          'plugins' => PluginsPage(controller: c),
          _ => const SizedBox.shrink(),
        };
        final fitPage = size == const Size(1920, 1080) &&
            ['status', 'bridge', 'diagnostics', 'stickers'].contains(page);
        await tester.pumpWidget(
            themed(fitPage ? SizedBox(height: 992, child: child) : child));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 80)));
        await tester.pump(const Duration(seconds: 1));
        expect(tester.takeException(), isNull);
        if (fitPage) {
          final scrollable =
              tester.state<ScrollableState>(find.byType(Scrollable).first);
          expect(scrollable.position.maxScrollExtent, 0,
              reason: '$page should fit in the 1920×1080 app content area');
        }
        if (page == 'status') {
          await tester.tap(find.text('打开插件市场'));
          expect(c.page, LauncherPage.plugins);
        }
        await tester.drag(
          find.byType(SingleChildScrollView).first,
          const Offset(0, -1200),
          warnIfMissed: false,
        );
        await tester.pump(const Duration(seconds: 1));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        c.dispose();
      });
    }
  }
}
