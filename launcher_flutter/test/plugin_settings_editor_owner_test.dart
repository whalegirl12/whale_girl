import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/app/theme/theme_settings_drafts.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/plugins_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'support/market_fixtures.dart';

void main() {
  testWidgets(
      'owner editor preserves invalid raw, optional edits, and cancel baseline',
      (tester) async {
    final installed =
        installedEntry(marketEntry('owner-draft', version: '1.0.0'));
    final drafts = ThemeSettingsDrafts();
    final api = LauncherApi(
        client: MockClient((_) async => http.Response('{"ok":true}', 200)));
    final controller = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
    addTearDown(controller.dispose);
    final key = GlobalKey<PluginSettingsEditorState>();
    Widget page() => LauncherTheme(
        colors: LauncherColors.dark(),
        config: const LauncherUiConfig(),
        child: MaterialApp(
            home: Scaffold(
                body: PluginSettingsEditor(
                    key: key,
                    item: installed,
                    current: <String, dynamic>{},
                    drafts: drafts,
                    save: (_) async {},
                    onClose: () => key.currentState?.discardDraft(),
                    onSaved: () {}))));
    await tester.pumpWidget(page());
    await tester.tap(find.text('编辑原始 JSON'));
    await tester.pump();
    tester.widget<TextField>(find.byType(TextField).first).controller!.text =
        '{"enabled":true';
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(page());
    expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        '{"enabled":true');
    tester.widget<TextField>(find.byType(TextField).first).controller!.text =
        '{}';
    await tester.pump();
    tester.widget<TextField>(find.byType(TextField).first).controller!.text =
        '{"enabled":true}';
    await tester.pump();
    expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        contains('enabled'));
    await tester.tap(find.text('取消'));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(page());
    await tester.tap(find.text('编辑原始 JSON'));
    await tester.pump();
    expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        '{}');
  });
}
