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
import 'package:whale_launcher/ui/pages/settings_page.dart';
import 'package:whale_launcher/ui/pages/stickers_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';

void main() {
  testWidgets('page disposal never stops kernel or bridge', (tester) async {
    var runtimeWrites = 0;
    final api = LauncherApi(client: MockClient((request) async {
      if (request.method == 'POST' &&
          (request.url.path.contains('runtime') || request.url.path.contains('bridge'))) {
        runtimeWrites++;
      }
      return http.Response('{"ok":true,"settings":{},"config":{},"status":{},"snapshot":{"items":[]}}', 200,
          headers: {'content-type': 'application/json'});
    }));
    final controller = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
    addTearDown(controller.dispose);
    Widget shell(Widget child) => LauncherTheme(
        colors: LauncherColors.dark(), config: const LauncherUiConfig(),
        child: MaterialApp(home: Scaffold(body: child)));
    for (final page in <Widget>[
      SettingsPage(controller: controller), StickersPage(controller: controller),
      MomentsPage(controller: controller),
    ]) {
      await tester.pumpWidget(shell(page));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
    expect(runtimeWrites, 0);
    expect(tester.takeException(), isNull);
  });
}
