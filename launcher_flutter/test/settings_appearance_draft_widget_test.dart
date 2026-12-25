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
import 'package:whale_launcher/ui/pages/settings_page.dart';
import 'package:whale_launcher/ui/pages/themes_page.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/main.dart' as app;
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';

void main() {
  testWidgets('package replaces built-in appearance and preserves saved values',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const saved = LauncherUiConfig(
        theme: 'light',
        backdrop: 'custom.png',
        surfaceOpacity: 0.1,
        textHalo: true,
        accentColor: '#123456');
    final c = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path),
        initialConfig: saved);
    addTearDown(c.dispose);
    c.activeTheme = LauncherThemePackage.parse(
        utf8.encode(
            '{"schema":1,"id":"dark-test","name":"Dark","colors":{"background":"#101010","text":"#eeeeee"}}'),
        allowExecutable: true);
    c.activeThemePluginId = 'dark-test';
    c.selectPage(LauncherPage.themes);
    await tester.pumpWidget(app.LauncherApp(controller: c));
    final appearance = tester.widget<LauncherTheme>(find.byType(LauncherTheme));
    expect(appearance.config.backdrop, isEmpty);
    expect(appearance.config.isDark, isTrue);
    expect(appearance.config.textHalo, isFalse);
    expect(appearance.colors.cardBg.a, 1);
    expect(appearance.colors.accent, LauncherColors.dark().accent);
    expect(c.config, same(saved));
    expect(find.text('自定义内置外观'), findsNothing);
    expect(find.byTooltip('切换深色'), findsNothing);
    expect(find.byTooltip('外观与主题'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    c.activeTheme = null;
    c.activeThemePluginId = '';
    await tester.pumpWidget(app.LauncherApp(controller: c));
    expect(tester.widget<LauncherTheme>(find.byType(LauncherTheme)).config,
        same(saved));
  });

  testWidgets(
      'settings has no appearance link and the themes page preserves drafts',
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
            'providers': {
              'deepseek': {
                'label': 'DeepSeek 官方',
                'baseUrl': 'https://api.deepseek.com',
                'model': 'deepseek-flash',
                'models': ['deepseek-flash'],
                'visionModels': <String>[],
              },
            },
          },
        _ => throw StateError('Unexpected request ${request.url.path}'),
      };
      return http.Response(jsonEncode(response), 200,
          headers: {'content-type': 'application/json'});
    }));
    final controller = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
    addTearDown(controller.dispose);

    Widget page({bool settings = false}) => LauncherTheme(
          colors: LauncherColors.dark(),
          config: const LauncherUiConfig(),
          child: MaterialApp(
              home: Scaffold(
                  body: settings
                      ? SettingsPage(controller: controller)
                      : ThemesPage(
                          controller: controller,
                          loadInstalledThemes: () async => []))),
        );

    await tester.pumpWidget(page(settings: true));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('主题色'), findsNothing);
    expect(find.text('管理外观与主题'), findsNothing);
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义内置外观'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 300));
    final accent = find.byWidgetPredicate((widget) =>
        widget is TextField && widget.decoration?.hintText == '#RRGGBB');
    expect(accent, findsNWidgets(3));
    await tester.ensureVisible(accent.first);
    await tester.enterText(accent.first, '#123456');
    await tester.pump();

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义内置外观'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 300));

    final reopened = find.byWidgetPredicate((widget) =>
        widget is TextField && widget.decoration?.hintText == '#RRGGBB');
    expect(
        tester.widget<TextField>(reopened.first).controller?.text, '#123456');
    expect(
        controller.themeSettingsDrafts.isDirty('launcher/settings/appearance'),
        isTrue);
    expect(tester.takeException(), isNull);
  });
}
