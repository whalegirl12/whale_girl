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
import 'package:whale_launcher/ui/pages/reminders_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

const _scope = 'launcher/settings/reminders';

Finder _field(String label) => find.descendant(
    of: find.byWidgetPredicate(
        (widget) => widget is LauncherField && widget.label == label),
    matching: find.byType(TextField));

Widget _page(LauncherAppController controller) => LauncherTheme(
      colors: LauncherColors.dark(),
      config: const LauncherUiConfig(),
      child: MaterialApp(
          home: Scaffold(body: RemindersPage(controller: controller))),
    );

Future<void> _open(
    WidgetTester tester, LauncherAppController controller) async {
  await tester.pumpWidget(_page(controller));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('invalid input and switches survive reminder page recreation',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = LauncherApi(
        client: MockClient((request) async => http.Response(
            jsonEncode(request.url.path == '/api/config'
                ? {'ok': true, 'config': <String, Object?>{}}
                : {'ok': true, 'items': <Object?>[]}),
            200,
            headers: {'content-type': 'application/json'})));
    final controller = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
    addTearDown(controller.dispose);
    await _open(tester, controller);

    await tester.enterText(_field('每天最多提醒几次（0 = 不限）'), 'unfinished');
    await tester.tap(find.text('开启提醒'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(controller.themeSettingsDrafts.isDirty(_scope), isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await _open(tester, controller);
    expect(
        tester.widget<TextField>(_field('每天最多提醒几次（0 = 不限）')).controller!.text,
        'unfinished');
    expect(
        tester
            .widget<LauncherCheckbox>(find.byWidgetPredicate((widget) =>
                widget is LauncherCheckbox && widget.label == '开启提醒'))
            .value,
        isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('refresh retains edits and save keeps newer in-flight input',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final saveGate = Completer<http.Response>();
    final nextSaveGate = Completer<http.Response>();
    var saving = false;
    final api = LauncherApi(client: MockClient((request) async {
      if (request.method == 'POST') {
        if (saving) return nextSaveGate.future;
        saving = true;
        return saveGate.future;
      }
      return http.Response(
          jsonEncode(request.url.path == '/api/config'
              ? {
                  'ok': true,
                  'config': {
                    'diary': {'time': '23:00'}
                  }
                }
              : {'ok': true, 'items': <Object?>[]}),
          200,
          headers: {'content-type': 'application/json'});
    }));
    final controller = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
    addTearDown(controller.dispose);
    await _open(tester, controller);

    await tester.enterText(_field('生成时间'), '21:00');
    // Refresh is allowed to update the list without discarding this edit.
    final refresh = tester.widget<RefreshButton>(find.byType(RefreshButton));
    refresh.onPressed!();
    await tester.pump();
    expect(tester.widget<TextField>(_field('生成时间')).controller!.text, '21:00');
    await tester.pump(const Duration(milliseconds: 350));
    expect(saving, isTrue);
    await tester.enterText(_field('生成时间'), '22:00');
    saveGate.complete(http.Response('{"ok":true}', 200,
        headers: {'content-type': 'application/json'}));
    await tester.pump();
    expect(controller.themeSettingsDrafts.read(_scope)['diary.time'], '22:00');
    expect(controller.themeSettingsDrafts.isDirty(_scope), isTrue);
    // Dispose before the next autosave; the host draft must survive it.
    await tester.pumpWidget(const SizedBox.shrink());
    await _open(tester, controller);
    expect(tester.widget<TextField>(_field('生成时间')).controller!.text, '22:00');
    nextSaveGate.complete(http.Response('{"ok":true}', 200,
        headers: {'content-type': 'application/json'}));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
