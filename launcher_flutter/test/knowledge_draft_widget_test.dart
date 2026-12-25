import 'dart:async';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/theme/theme_settings_drafts.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/ui/widgets/knowledge_panel.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

void main() {
  testWidgets(
      'knowledge editor survives recreation and saving preserves new input',
      (tester) async {
    final drafts = ThemeSettingsDrafts();
    final gate = Completer<http.Response>();
    final api = LauncherApi(
        client: MockClient((request) async => request.method == 'POST'
            ? gate.future
            : http.Response('{"ok":true,"entries":[]}', 200)));
    addTearDown(api.close);
    Widget page() => LauncherTheme(
        colors: LauncherColors.dark(),
        config: const LauncherUiConfig(),
        child: MaterialApp(
            home: Scaffold(
                body: SingleChildScrollView(
                    child: KnowledgePanel(api: api, drafts: drafts)))));
    await tester.pumpWidget(page());
    tester.widget<TextField>(find.byType(TextField)).controller!.text =
        'draft knowledge';
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(page());
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'draft knowledge');
    final button = tester.widget<LauncherButton>(find.byWidgetPredicate(
        (widget) => widget is LauncherButton && widget.label == '新增知识'));
    button.onPressed!();
    await tester.pump();
    tester.widget<TextField>(find.byType(TextField)).controller!.text =
        'newer knowledge';
    gate.complete(http.Response('{"ok":true}', 200));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'newer knowledge');
    expect(drafts.read('launcher/settings/knowledge/editor')['text'],
        'newer knowledge');
  });
}
