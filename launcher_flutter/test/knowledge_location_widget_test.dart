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
import 'package:whale_launcher/ui/pages/settings_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/knowledge_panel.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

http.Response _json(Map<String, dynamic> body) => http.Response(
      jsonEncode(body),
      200,
      headers: const {'content-type': 'application/json; charset=utf-8'},
    );

void main() {
  testWidgets('persona memory section hosts the knowledge base panel',
      (tester) async {
    tester.view.physicalSize = const Size(1240, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = LauncherApi(client: MockClient((request) async {
      final key = '${request.method} ${request.url.path}';
      final result = switch (key) {
        'GET /api/persona' => {
            'ok': true,
            'persona': {'name': '测试人设'},
          },
        'GET /api/settings' => {'ok': true, 'userName': '主人'},
        'GET /api/config' => {'ok': true, 'config': <String, dynamic>{}},
        'GET /api/persona/presets' => {'ok': true, 'presets': <dynamic>[]},
        _ => throw StateError('Unexpected request: $key'),
      };
      return _json(result);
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

    await tester.ensureVisible(find.text('上下文与记忆'));
    await tester.tap(find.text('上下文与记忆'));
    await tester.pumpAndSettle();

    final memorySection = find.ancestor(
      of: find.text('上下文与记忆'),
      matching: find.byType(LauncherExpander),
    );
    expect(memorySection, findsOneWidget);
    expect(
      find.descendant(
          of: memorySection, matching: find.byType(KnowledgePanel)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: memorySection, matching: find.text('知识库')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: memorySection, matching: find.text('刷新知识库')),
      findsOneWidget,
    );
    expect(
      find.descendant(
          of: memorySection, matching: find.text('导入 TXT / Markdown')),
      findsOneWidget,
    );
    expect(find.text('清空指定对话记忆'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings runtime group no longer hosts the knowledge panel',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = LauncherApi(client: MockClient((request) async {
      final response = switch ('${request.method} ${request.url.path}') {
        'GET /api/config' => {
            'ok': true,
            'config': <String, dynamic>{},
            'secrets': <String, dynamic>{},
          },
        'GET /api/settings' => {
            'ok': true,
            'provider': 'deepseek',
            'baseUrl': 'https://api.deepseek.com',
            'model': 'deepseek-flash',
            'providers': <String, dynamic>{},
          },
        _ => throw StateError(
            'Unexpected request ${request.method} ${request.url.path}'),
      };
      return _json(response);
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
          home: Scaffold(body: SettingsPage(controller: controller))),
    ));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(find.byType(KnowledgePanel), findsNothing);

    final schema = jsonDecode(
      File('assets/config/windows-settings.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final title = '${(schema['groups'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((g) => g['id'] == 'advanced.runtime')['title']}';
    final chip = find.widgetWithText(LauncherChip, title);
    await tester.ensureVisible(chip);
    await tester.tap(chip);
    await tester.pumpAndSettle();

    expect(find.text('旧版记忆'), findsOneWidget);
    expect(find.text('重新检查并转换'), findsOneWidget);
    expect(find.byType(KnowledgePanel), findsNothing);
    expect(find.text('刷新知识库'), findsNothing);
    expect(find.text('导入 TXT / Markdown'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
