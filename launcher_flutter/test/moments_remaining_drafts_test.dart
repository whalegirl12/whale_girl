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

Widget page(LauncherAppController c) => LauncherTheme(
    colors: LauncherColors.dark(),
    config: const LauncherUiConfig(),
    child: MaterialApp(home: Scaffold(body: MomentsPage(controller: c))));
void main() {
  testWidgets(
      'assistant policy and manual input drafts survive recreation and isolate accounts',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var writes = 0;
    var account = 'test-account';
    final api = LauncherApi(client: MockClient((request) async {
      if (request.method == 'POST') {
        writes++;
        return http.Response('{"ok":true}', 200);
      }
      return http.Response(
          jsonEncode({
            'ok': true,
            'settings': <String, Object?>{},
            'status': <String, Object?>{},
            'snapshot': {'items': <Object?>[]},
            'account': account
          }),
          200,
          headers: {'content-type': 'application/json'});
    }));
    final c = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
    addTearDown(c.dispose);
    await tester.pumpWidget(page(c));
    await tester.pumpAndSettle();
    final drafts = c.themeSettingsDrafts;
    drafts.update('launcher/settings/moments/assistant/test-account',
        {'prompt': 'unfinished assistant'});
    drafts
        .update('launcher/settings/moments/policy', {'like': true, 'read': 12});
    drafts.update(
        'launcher/settings/moments/input', {'comment': 'unfinished comment'});
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(page(c));
    await tester.pumpAndSettle();
    expect(
        drafts
            .read('launcher/settings/moments/assistant/test-account')['prompt'],
        'unfinished assistant');
    expect(drafts.read('launcher/settings/moments/policy')['read'], 12);
    expect(drafts.read('launcher/settings/moments/input')['comment'],
        'unfinished comment');
    account = 'other-account';
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(page(c));
    await tester.pumpAndSettle();
    expect(
        drafts.read(
            'launcher/settings/moments/assistant/other-account')['prompt'],
        '');
    expect(
        drafts
            .read('launcher/settings/moments/assistant/test-account')['prompt'],
        'unfinished assistant');
    expect(writes, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
