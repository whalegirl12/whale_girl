import 'dart:async';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/platform/voice_host.dart';
import 'package:whale_launcher/ui/pages/voice_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';

class _DraftHost extends VoiceHost {
  _DraftHost() : super(Directory.systemTemp.path);
  Completer<Map<String, dynamic>>? gate;
  Map<String, dynamic>? saved;
  @override
  bool get supported => true;
  @override
  Future<Map<String, dynamic>> call(String action,
      [Map<String, dynamic> body = const {}]) async {
    if (action == 'load') {
      return {
        'settings': {
          'Provider': 'one',
          'Model': 'model-one',
          'Voice': 'voice-one',
          'Probability': 25,
          'SynthTimeoutSec': 85
        },
        'providers': [
          {
            'Id': 'one',
            'Name': 'One',
            'defaults': {'Model': 'model-one', 'Voice': 'voice-one'}
          },
          {
            'Id': 'two',
            'Name': 'Two',
            'defaults': {'Model': 'model-two', 'Voice': 'voice-two'}
          }
        ],
        'devices': <dynamic>[]
      };
    }
    if (action == 'save') {
      saved = body;
      return gate == null ? {'ok': true} : await gate!.future;
    }
    return {'ok': true, 'choices': <dynamic>[]};
  }
}

Future<void> _open(WidgetTester tester, LauncherAppController controller,
    _DraftHost host) async {
  await tester.pumpWidget(LauncherTheme(
      colors: LauncherColors.dark(),
      config: const LauncherUiConfig(),
      child: MaterialApp(
          home: Scaffold(
              body: VoicePage(controller: controller, voiceHost: host)))));
  await tester.pumpAndSettle();
}

TextEditingController editor(WidgetTester tester, String value) => tester
    .widgetList<TextField>(find.byType(TextField))
    .map((w) => w.controller!)
    .firstWhere((c) => c.text == value);
void main() {
  testWidgets('voice raw input and provider profiles survive recreation',
      (tester) async {
    final host = _DraftHost();
    final controller = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path));
    addTearDown(controller.dispose);
    await _open(tester, controller, host);
    editor(tester, 'model-one').text = 'unfinished-model';
    editor(tester, '85').text = 'unfinished-timeout';
    await tester.pumpWidget(const SizedBox.shrink());
    await _open(tester, controller, host);
    expect(editor(tester, 'unfinished-model').text, 'unfinished-model');
    expect(editor(tester, 'unfinished-timeout').text, 'unfinished-timeout');
    final combo = tester
        .widgetList<LauncherCombo>(find.byType(LauncherCombo))
        .firstWhere((w) => w.value == 'One');
    combo.onChanged!('Two');
    await tester.pump();
    expect(editor(tester, 'model-two').text, 'model-two');
    await tester.pumpWidget(const SizedBox.shrink());
    await _open(tester, controller, host);
    expect(editor(tester, 'model-two').text, 'model-two');
    expect(
        tester
            .widgetList<LauncherCombo>(find.byType(LauncherCombo))
            .any((w) => w.value == 'Two'),
        true);
  });
  testWidgets('voice save keeps newer input as dirty host draft',
      (tester) async {
    final host = _DraftHost();
    final controller = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path));
    addTearDown(controller.dispose);
    await _open(tester, controller, host);
    host.gate = Completer<Map<String, dynamic>>();
    editor(tester, 'model-one').text = 'first';
    final form = tester.state<AutoSaveFormState>(find.byType(AutoSaveForm));
    form.changed(immediate: true);
    await tester.pump(const Duration(milliseconds: 350));
    editor(tester, 'first').text = 'newer';
    host.gate!.complete({'ok': true});
    await tester.pump();
    expect((host.saved!['settings'] as Map)['Model'], 'first');
    expect(
        controller.themeSettingsDrafts.read('launcher/settings/voice')['model'],
        'newer');
    expect(controller.themeSettingsDrafts.isDirty('launcher/settings/voice'),
        true);
    await tester.pumpWidget(const SizedBox.shrink());
    await _open(tester, controller, host);
    expect(editor(tester, 'newer').text, 'newer');
  });
}
