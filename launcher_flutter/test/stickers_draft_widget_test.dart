import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/stickers_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';

void main() {
  testWidgets('sticker settings retain host draft during recreation',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = LauncherApi(client: MockClient((_) async => http.Response('{"ok":true,"enabled":false,"mode":"smart","dir":"","emotions":[]}', 200, headers: {'content-type':'application/json'})));
    final controller = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
    addTearDown(controller.dispose);

    Widget page() => LauncherTheme(
          colors: LauncherColors.dark(),
          config: const LauncherUiConfig(),
          child: MaterialApp(
              home: Scaffold(body: StickersPage(controller: controller))),
        );

    await tester.pumpWidget(page());
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)));
    await tester.pumpAndSettle();
    controller.themeSettingsDrafts.update('launcher/settings/stickers',
        {'directory': 'unfinished-directory', 'mode': 'strict'});
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(
        controller.themeSettingsDrafts
            .read('launcher/settings/stickers')['directory'],
        'unfinished-directory');
    expect(controller.themeSettingsDrafts.isDirty('launcher/settings/stickers'),
        true);
    expect(tester.takeException(), isNull);
  });
}
