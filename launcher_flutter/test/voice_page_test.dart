import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/platform/voice_host.dart';
import 'package:whale_launcher/ui/pages/voice_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';

class _FakeVoiceHost extends VoiceHost {
  _FakeVoiceHost() : super(Directory.systemTemp.path);

  @override
  bool get supported => true;

  Map<String, dynamic>? saved, preview;

  @override
  Future<Map<String, dynamic>> call(String action,
      [Map<String, dynamic> body = const {}]) async {
    if (action == 'load') {
      return <String, dynamic>{
        'settings': {
          'Enabled': false,
          'Provider': 'volcengine',
          'Model': 'standard',
          'Voice': 'BV001_streaming',
          'StandardVoice': 'BV001_streaming',
          'CloneVoice': 'S_custom_clone',
          'Speed': 1.25,
          'Profiles': <String, dynamic>{},
          'Probability': 25,
          'SynthTimeoutSec': 85,
        },
        'providers': <Map<String, dynamic>>[
          {
            'Id': 'volcengine',
            'Name': '火山引擎 · 豆包语音',
            'KeyUrl': 'https://console.volcengine.com/ark',
            'defaults': {'Model': 'standard', 'Voice': 'BV001_streaming'},
            'hasKey': true,
          }
        ],
        'devices': <dynamic>[],
      };
    }
    if (action == 'preview') preview = body;
    if (action == 'save') {
      saved = Map<String, dynamic>.from(body['settings'] as Map);
      return {'ok': true};
    }
    return {'ok': true, 'choices': <dynamic>[], 'message': '完成'};
  }
}

void main() {
  testWidgets('Volcengine voice mode keeps separate voice IDs and saves speed',
      (tester) async {
    final host = _FakeVoiceHost();
    final controller = LauncherAppController(
      platform: LauncherPlatform(Directory.systemTemp.path),
      api: LauncherApi(
        client: MockClient((_) async => http.Response(
            jsonEncode({'ok': true, 'config': <String, dynamic>{}}), 200)),
      ),
    );
    await tester.pumpWidget(LauncherTheme(
      colors: LauncherColors.dark(),
      config: const LauncherUiConfig(),
      child: MaterialApp(
        home: Scaffold(
          body: Material(
              child: VoicePage(controller: controller, voiceHost: host)),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('火山引擎 · 豆包语音'), findsOneWidget);
    expect(find.text('标准音色 ID'), findsOneWidget);
    expect(find.text('语速倍率（0.5～2.0）'), findsOneWidget);

    await tester.ensureVisible(find.text('本地试听'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('本地试听'));
    await tester.pumpAndSettle();
    expect(host.preview?['text'], '你好呀，我是鲸鲸。');
    final combo = find.byWidgetPredicate((widget) =>
        widget is LauncherCombo && widget.value == 'standard');
    await tester.ensureVisible(combo);
    await tester.pumpAndSettle();
    await tester.tap(combo);
    await tester.pumpAndSettle();
    await tester.tap(find.text('已有复刻音色 2.0').last);
    await tester.pumpAndSettle();
    expect(find.text('复刻音色 ID'), findsOneWidget);
    expect(find.text('S_custom_clone'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));

    expect(host.saved?['Provider'], 'volcengine');
    expect(host.saved?['Model'], 'clone');
    expect(host.saved?['StandardVoice'], 'BV001_streaming');
    expect(host.saved?['CloneVoice'], 'S_custom_clone');
    expect(host.saved?['Speed'], 1.25);
    controller.dispose();
  });
}
