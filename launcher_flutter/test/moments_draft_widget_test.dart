import 'dart:async';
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

Widget page(LauncherAppController c) => LauncherTheme(
    colors: LauncherColors.dark(),
    config: const LauncherUiConfig(),
    child: MaterialApp(home: Scaffold(body: MomentsPage(controller: c))));
void main() {
  testWidgets(
      'publish and automatic comment raw drafts survive page recreation and refresh',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var writes = 0;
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
            'account': 'test-account'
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
    drafts.update('launcher/settings/moments/publish',
        {'hours': 'unfinished', 'enabled': true});
    drafts.update('launcher/settings/moments/auto-comment',
        {'gap': 'not-yet-valid', 'enabled': true});
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(page(c));
    await tester.pumpAndSettle();
    expect(
        find.byWidgetPredicate(
            (w) => w is LauncherField && w.controller?.text == 'unfinished'),
        findsOneWidget);
    expect(drafts.read('launcher/settings/moments/auto-comment')['gap'],
        'not-yet-valid');
    final refresh =
        tester.widget<RefreshButton>(find.byType(RefreshButton).first);
    refresh.onPressed!();
    await tester.pumpAndSettle();
    expect(drafts.read('launcher/settings/moments/publish')['hours'],
        'unfinished');
    expect(drafts.isDirty('launcher/settings/moments/publish'), true);
    expect(writes, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('publish save keeps edits made while request is in flight',
      (tester) async {
    final gate = Completer<http.Response>();
    final api = LauncherApi(client: MockClient((request) async {
      if (request.method == 'POST') return gate.future;
      return http.Response(
          jsonEncode({
            'ok': true,
            'settings': <String, Object?>{},
            'status': <String, Object?>{},
            'snapshot': {'items': <Object?>[]},
            'account': 'test-account'
          }),
          200,
          headers: {'content-type': 'application/json'});
    }));
    final c = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
    addTearDown(c.dispose);
    await tester.pumpWidget(page(c));
    await tester.pumpAndSettle();
    final field = tester.widget<LauncherField>(find.byWidgetPredicate(
        (w) => w is LauncherField && w.controller?.text == '6.0'));
    field.controller!.text = '7';
    final save = tester.widget<LauncherButton>(find.byWidgetPredicate(
        (w) => w is LauncherButton && w.label == '保存自动发表设置'));
    save.onPressed!();
    await tester.pump();
    field.controller!.text = '8';
    gate.complete(http.Response('{"ok":true}', 200));
    await tester.pump();
    expect(
        c.themeSettingsDrafts
            .read('launcher/settings/moments/publish')['hours'],
        '8');
    expect(c.themeSettingsDrafts.isDirty('launcher/settings/moments/publish'),
        true);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
