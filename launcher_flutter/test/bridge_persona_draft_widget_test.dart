import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/app/theme/theme_bridge.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/bridge_page.dart';
import 'package:whale_launcher/ui/pages/persona_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';
import 'package:whale_launcher/ui/widgets/persona_preset_picker.dart';

http.Response _response(Map<String, Object?> body) =>
    http.Response(jsonEncode(body), 200,
        headers: {'content-type': 'application/json'});

class _Fixture {
  _Fixture() {
    api = LauncherApi(client: MockClient((request) async {
      final route = '${request.method} ${request.url.path}';
      if (request.method == 'POST') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        writes.add((route, body));
        if (request.url.path == '/api/persona/preset') {
          source = body['id'] as String;
          job = '新预设职业';
        }
        if (post != null) return post!(route, body);
        return _response({'ok': true});
      }
      return _response(switch (request.url.path) {
        '/api/config' => {
            'ok': true,
            'config': {
              'wechat': {'account': account},
              'pat': {'replyChance': .8}
            }
          },
        '/api/wechat/accounts' => {'ok': true, 'accounts': <Object?>[]},
        '/api/persona' => {
            'ok': true,
            'persona': {'name': '测试', 'job': job, 'sourcePreset': source}
          },
        '/api/settings' => {'ok': true, 'userName': '主人'},
        '/api/persona/presets' => {
            'ok': true,
            'presets': [
              {'id': 'first', 'name': '原预设'},
              {'id': 'second', 'name': '新预设'}
            ]
          },
        _ => throw StateError('Unexpected route $route'),
      });
    }));
    controller = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
  }
  late final LauncherApi api;
  late final LauncherAppController controller;
  String source = 'first';
  String job = '原职业';
  String account = 'account-one';
  final writes = <(String, Map<String, dynamic>)>[];
  Future<http.Response> Function(String, Map<String, dynamic>)? post;
}

Finder _field(String label) => find.byWidgetPredicate(
    (widget) => widget is LauncherField && widget.label == label);
void _edit(WidgetTester tester, String label, String value) =>
    tester.widget<LauncherField>(_field(label)).controller!.text = value;
String _text(WidgetTester tester, String label) =>
    tester.widget<LauncherField>(_field(label)).controller!.text;

Future<void> _open(WidgetTester tester, _Fixture fixture,
    {bool bridge = false}) async {
  await tester.pumpWidget(LauncherTheme(
      colors: LauncherColors.dark(),
      config: const LauncherUiConfig(),
      child: MaterialApp(
          home: Scaffold(
              body: bridge
                  ? BridgePage(controller: fixture.controller)
                  : PersonaPage(controller: fixture.controller)))));
  await tester.pumpAndSettle();
}

Future<void> _compatibility(WidgetTester tester) async {
  await tester.ensureVisible(find.text('账号与图片兼容'));
  await tester.tap(find.text('账号与图片兼容'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
      'bridge drafts retain raw text switches and send mode, not account',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = _Fixture();
    addTearDown(fixture.controller.dispose);
    await _open(tester, fixture, bridge: true);
    await _compatibility(tester);
    _edit(tester, '回话概率（%）', 'unfinished');
    tester
        .widget<LauncherCheckbox>(find.byWidgetPredicate(
            (w) => w is LauncherCheckbox && w.label == '双开守卫'))
        .onChanged!(true);
    tester
        .widget<LauncherCombo>(find.byWidgetPredicate(
            (w) => w is LauncherCombo && w.value == '自动：后台优先，失败回前台'))
        .onChanged!('仅前台：传统前台发送');
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.account = 'account-two';
    await _open(tester, fixture, bridge: true);
    await _compatibility(tester);
    expect(_text(tester, '回话概率（%）'), 'unfinished');
    expect(find.text('account-two'), findsOneWidget);
    expect(find.text('account-one'), findsNothing);
    expect(
        tester
            .widget<LauncherCheckbox>(find.byWidgetPredicate(
                (w) => w is LauncherCheckbox && w.label == '双开守卫'))
            .value,
        isTrue);
    expect(
        find.byWidgetPredicate(
            (w) => w is LauncherCombo && w.value == '仅前台：传统前台发送'),
        findsOneWidget);
    expect(
        fixture.controller.themeSettingsDrafts
            .isDirty('launcher/settings/bridge'),
        isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('bridge save commits its snapshot and retains newer input',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = _Fixture();
    addTearDown(fixture.controller.dispose);
    final gate = Completer<http.Response>();
    fixture.post = (_, __) => gate.future;
    await _open(tester, fixture, bridge: true);
    await _compatibility(tester);
    _edit(tester, '回话概率（%）', '40');
    await tester.ensureVisible(find.text('保存兼容选项'));
    await tester.tap(find.text('保存兼容选项'));
    await tester.pump();
    _edit(tester, '回话概率（%）', '55');
    gate.complete(_response({'ok': true}));
    await tester.pumpAndSettle();
    expect(fixture.writes.single.$2['patch']['pat.replyChance'], .4);
    expect(
        fixture.controller.themeSettingsDrafts
            .read('launcher/settings/bridge')['replyChance'],
        '55');
    expect(
        fixture.controller.themeSettingsDrafts
            .isDirty('launcher/settings/bridge'),
        isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'persona draft survives refresh and recreation, new source replaces it',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = _Fixture();
    addTearDown(fixture.controller.dispose);
    await _open(tester, fixture);
    _edit(tester, '职业', '未保存职业');
    tester.widget<RefreshButton>(find.byType(RefreshButton)).onPressed!();
    await tester.pumpAndSettle();
    expect(_text(tester, '职业'), '未保存职业');
    await tester.pumpWidget(const SizedBox.shrink());
    await _open(tester, fixture);
    expect(_text(tester, '职业'), '未保存职业');
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.source = 'second';
    fixture.job = '已应用新职业';
    await _open(tester, fixture);
    expect(_text(tester, '职业'), '已应用新职业');
    expect(
        fixture.controller.themeSettingsDrafts
            .isDirty('launcher/settings/persona'),
        isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('persona save snapshots all writes and keeps newer edits dirty',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = _Fixture();
    addTearDown(fixture.controller.dispose);
    final gate = Completer<http.Response>();
    fixture.post = (route, _) async =>
        route == 'POST /api/persona' ? gate.future : _response({'ok': true});
    await _open(tester, fixture);
    _edit(tester, '职业', '先保存');
    _edit(tester, '她怎么叫你', '请求时称呼');
    await tester.ensureVisible(find.text('保存人设'));
    await tester.tap(find.text('保存人设'));
    await tester.pump();
    _edit(tester, '职业', '后来编辑');
    _edit(tester, '她怎么叫你', '后来称呼');
    gate.complete(_response({'ok': true}));
    await tester.pumpAndSettle();
    expect(fixture.writes[0].$2['job'], '先保存');
    expect(fixture.writes[1].$2['userName'], '请求时称呼');
    final drafts = fixture.controller.themeSettingsDrafts;
    expect(drafts.read('launcher/settings/persona')['job'], '后来编辑');
    expect(drafts.isDirty('launcher/settings/persona'), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await _open(tester, fixture);
    expect(_text(tester, '职业'), '后来编辑');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'external preset change blocks an old page from writing stale fields',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = _Fixture();
    addTearDown(fixture.controller.dispose);
    await _open(tester, fixture);
    _edit(tester, '职业', '旧页面草稿');
    fixture.source = 'second';
    fixture.job = '外部已应用';
    await tester.ensureVisible(find.text('保存人设'));
    await tester.tap(find.text('保存人设'));
    await tester.pumpAndSettle();
    expect(fixture.writes, isEmpty);
    expect(_text(tester, '职业'), '外部已应用');
    expect(tester.takeException(), isNull);
  });

  testWidgets('preset apply waits for the old save then discards its old draft',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = _Fixture();
    addTearDown(fixture.controller.dispose);
    final gate = Completer<http.Response>();
    fixture.post = (route, _) async =>
        route == 'POST /api/persona' ? gate.future : _response({'ok': true});
    await _open(tester, fixture);
    _edit(tester, '职业', '保存中的职业');
    _edit(tester, '她怎么叫你', '旧称呼');
    await tester.ensureVisible(find.text('保存人设'));
    await tester.tap(find.text('保存人设'));
    await tester.pump();
    _edit(tester, '职业', '尚未保存的新输入');
    _edit(tester, '她怎么叫你', '新称呼');
    tester
        .widget<PersonaPresetPicker>(find.byType(PersonaPresetPicker))
        .onChanged('新预设');
    await tester.pump();
    await tester.ensureVisible(find.text('应用选中预设'));
    await tester.tap(find.text('应用选中预设'));
    await tester.pumpAndSettle();
    expect(find.text('替换并应用'), findsOneWidget);
    await tester.tap(find.text('替换并应用'));
    await tester.pump();
    expect(
        fixture.writes.where((entry) => entry.$1 == 'POST /api/persona/preset'),
        isEmpty);
    gate.complete(_response({'ok': true}));
    await tester.pumpAndSettle();
    expect(fixture.writes.map((entry) => entry.$1), [
      'POST /api/persona',
      'POST /api/settings',
      'POST /api/config',
      'POST /api/persona/preset'
    ]);
    expect(fixture.writes[1].$2['userName'], '旧称呼');
    expect(_text(tester, '职业'), '新预设职业');
    expect(
        fixture.controller.themeSettingsDrafts
            .isDirty('launcher/settings/persona'),
        isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'SDK selection waits for native save and cancels a queued stale save',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = _Fixture();
    addTearDown(fixture.controller.dispose);
    final gate = Completer<http.Response>();
    fixture.post = (route, _) async =>
        route == 'POST /api/persona' ? gate.future : _response({'ok': true});
    final package = LauncherThemePackage.parse(
        utf8.encode(jsonEncode({
          'schema': 1,
          'id': 'persona-coordination',
          'name': 'Persona Coordination',
          'permissions': ['persona.write'],
          'ui': {
            'layout': 'full',
            'engine': 'html',
            'entry': 'index.html',
            'fallback': 'native'
          }
        })),
        allowExecutable: true);
    final bridge = ThemeBridge(fixture.controller,
        isActive: () => true,
        openNative: (_) {},
        initializationPackage: package,
        confirmPersonaSelect: (_) async => true);
    addTearDown(bridge.dispose);
    await _open(tester, fixture);
    _edit(tester, '职业', '飞行中保存');
    final form = tester.widget<AutoSaveForm>(find.byType(AutoSaveForm));
    final nativeSave = form.save();
    await tester.pump();
    expect(fixture.writes, hasLength(1));
    final selection = bridge.callAsync({
      'method': 'persona.select',
      'params': {'id': 'second'}
    });
    await tester.pump();
    _edit(tester, '职业', '旧预设排队草稿');
    final staleSave = form.save();
    await tester.pump();
    expect(fixture.writes, hasLength(1));
    gate.complete(_response({'ok': true}));
    await nativeSave;
    expect((await selection)['ok'], true);
    await staleSave;
    await tester.pumpAndSettle();
    expect(fixture.writes.map((entry) => entry.$1), [
      'POST /api/persona',
      'POST /api/settings',
      'POST /api/config',
      'POST /api/persona/preset'
    ]);
    tester.widget<RefreshButton>(find.byType(RefreshButton)).onPressed!();
    await tester.pumpAndSettle();
    expect(_text(tester, '职业'), '新预设职业');
    expect(
        fixture.controller.themeSettingsDrafts
            .isDirty('launcher/settings/persona'),
        isFalse);
    expect(tester.takeException(), isNull);
  });
}
