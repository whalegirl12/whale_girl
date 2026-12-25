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
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';

void main() {
  testWidgets('business raw text and secret survive only in host memory',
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

    Widget page() => LauncherTheme(
          colors: LauncherColors.dark(),
          config: const LauncherUiConfig(),
          child: MaterialApp(
              home: Scaffold(body: SettingsPage(controller: controller))),
        );

    await tester.pumpWidget(page());
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)));
    await tester.pumpAndSettle();
    final editors = find.byType(TextField);
    final temperature = tester
        .widgetList<TextField>(editors)
        .firstWhere(
            (field) => field.controller?.text == 'https://api.deepseek.com')
        .controller!;
    temperature.text = 'unfinished';
    final secret = tester
        .widgetList<TextField>(editors)
        .firstWhere((field) => field.obscureText)
        .controller!;
    secret.text = 'synthetic-secret';
    final draft =
        controller.themeSettingsDrafts.read('launcher/settings/business/chat');
    expect(draft['baseUrl'], 'unfinished');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(page());
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)));
    await tester.pumpAndSettle();
    expect(
        tester
            .widgetList<TextField>(find.byType(TextField))
            .any((field) => field.controller?.text == 'unfinished'),
        true);
    expect(
        controller.themeSettingsDrafts
            .read('launcher/settings/business/chat')['baseUrl'],
        'unfinished');
    expect(tester.takeException(), isNull);
  });
}
