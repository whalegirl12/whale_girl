import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/platform/voice_host.dart';
import 'package:whale_launcher/ui/pages/voice_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';

class _Fixture extends VoiceHost {
  _Fixture() : super(Directory.systemTemp.path);
  @override
  bool get supported => true;
  bool enabled = false, reject = false, network = false;
  int saved = 0, tests = 0;
  Map<String, dynamic>? last;
  final delayed = Completer<Map<String, dynamic>>();
  final trial = Completer<Map<String, dynamic>>();
  @override
  Future<Map<String, dynamic>> sendTest(
      void Function(String, String) progress) {
    tests++;
    progress('fixture', '正在合成语音（最长 30 秒） · 4 秒');
    return trial.future;
  }

  @override
  Future<Map<String, dynamic>> call(String action,
      [Map<String, dynamic> body = const {}]) async {
    switch (action) {
      case 'load':
        return <String, dynamic>{
          'settings': <String, dynamic>{
            'Enabled': enabled,
            'Provider': 'breezeblue',
            'Model': 'first',
            'Voice': 'v1',
            'Probability': 25,
            'SynthTimeoutSec': 85,
            'Instructions': '',
            'Device': 'cable',
            'Private': true,
            'Groups': true,
            'Profiles': <String, dynamic>{},
          },
          'devices': <Map<String, dynamic>>[
            {'id': 'cable', 'name': 'CABLE Input'}
          ],
          'providers': <Map<String, dynamic>>[
            {
              'Id': 'breezeblue',
              'Name': 'BreezeBlue',
              'hasKey': network,
              'defaults': {'Model': 'first', 'Voice': 'v1', 'Instructions': ''},
              'models': <Map<String, dynamic>>[
                {'Id': 'first', 'Name': '双语'},
                {'Id': 'second', 'Name': '多语言'}
              ],
              'voices': <Map<String, dynamic>>[
                {'Id': 'v1', 'Name': '大肥鱼（机灵版）'},
                {'Id': 'v2', 'Name': '另一音色'}
              ]
            },
            {
              'Id': 'deepseek',
              'Name': 'DeepSeek',
              'hasKey': false,
              'defaults': {
                'Model': 'tts',
                'Voice': 'stella',
                'Instructions': ''
              },
              'models': <Map<String, dynamic>>[
                {'Id': 'tts', 'Name': '语音模型'}
              ],
              'voices': <Map<String, dynamic>>[
                {'Id': 'stella', 'Name': '海星'}
              ]
            }
          ]
        };
      case 'models':
        throw StateError('offline');
      case 'voices':
        return delayed.future;
      case 'save':
        if (reject) throw StateError('所选声卡不可用');
        last = body['settings'] as Map<String, dynamic>;
        saved++;
        enabled = last!['Enabled'] == true;
        return {'settings': last!};
      case 'disable':
        enabled = false;
        return {
          'settings': {'Enabled': false}
        };
      case 'test':
        tests++;
      case 'cancel-test':
        expect(body['testId'], 'fixture');
        trial.complete({'message': '测试已取消。'});
    }
    return {'ok': true};
  }
}

Future<void> _showVoice(WidgetTester tester, _Fixture h) async {
  tester.view.physicalSize = const Size(1080, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final c = LauncherAppController(
      platform: LauncherPlatform(Directory.systemTemp.path));
  addTearDown(c.dispose);
  await tester.pumpWidget(LauncherTheme(
      colors: LauncherColors.dark(),
      config: const LauncherUiConfig(),
      child: MaterialApp(
          home: Scaffold(
              body: Material(child: VoicePage(controller: c, voiceHost: h))))));
  await tester.pumpAndSettle();
}

Future<void> tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

Finder combo(String id) =>
    find.byWidgetPredicate((w) => w is LauncherCombo && w.value == id);

void main() {
  const toggle = '启用语音发送（实验性）';
  testWidgets('发送测试显示进度，取消只影响本次试发', (t) async {
    final h = _Fixture()..enabled = true;
    await _showVoice(t, h);
    await tap(t, find.text('发送测试语音到文件传输助手'));
    await tap(t, find.text('发送测试').last);
    expect(h.tests, 1);
    expect(find.textContaining('正在合成语音（最长 30 秒）'), findsWidgets);
    await tap(t, find.text('取消本次测试').last);
    expect(find.text('测试已取消。'), findsWidgets);
    expect(find.text('取消本次测试'), findsNothing);
    expect(h.enabled, isTrue);
    expect(h.last!['SynthTimeoutSec'], 85);
    expect(h.tests, 1);
  });
  testWidgets('关闭收起，开启后离线显示默认音色，关闭会真正保存', (t) async {
    final h = _Fixture();
    await _showVoice(t, h);
    expect(find.text('模型与音色'), findsOneWidget);
    await tap(t, find.text(toggle));
    await tap(t, find.text('保存语音配置'));
    expect(h.enabled, isTrue);
    expect(combo('大肥鱼（机灵版）（v1）'), findsOneWidget);
    expect(find.textContaining('大肥鱼（机灵版）'), findsOneWidget);
    expect(h.last!['Instructions'], '');
    await tap(t, find.text(toggle));
    await tap(t, find.text('保存语音配置'));
    expect(h.enabled, isFalse);
    expect(find.text('模型与音色'), findsOneWidget);
    expect(h.tests, 0);
  });
  testWidgets('设备校验失败时不会误报启用，保留设置入口', (t) async {
    final h = _Fixture()..reject = true;
    await _showVoice(t, h);
    await tap(t, find.text(toggle));
    await tap(t, find.text('保存语音配置'));
    expect(find.textContaining('保存失败'), findsWidgets);
    expect(h.enabled, isFalse);
    h.reject = false;
    await tap(t, find.text('保存语音配置'));
    expect(h.enabled, isTrue);
    expect(h.tests, 0);
  });
  testWidgets('切换模型和厂商分别记住音色', (t) async {
    final h = _Fixture()..enabled = true;
    await _showVoice(t, h);
    await tap(t, combo('大肥鱼（机灵版）（v1）'));
    await tap(t, find.text('另一音色（v2）').last);
    await tap(t, combo('双语（first）'));
    await tap(t, find.text('多语言（second）').last);
    expect(t.widgetList<TextField>(find.byType(TextField)).any((field) => field.controller?.text == 'v1'), isTrue);
    await tap(t, combo('多语言（second）'));
    await tap(t, find.text('双语（first）').last);
    expect(t.widgetList<TextField>(find.byType(TextField)).any((field) => field.controller?.text == 'v2'), isTrue);
    await tap(t, combo('BreezeBlue'));
    await tap(t, find.text('DeepSeek').last);
    expect(combo('海星（stella）'), findsOneWidget);
    await tap(t, combo('DeepSeek'));
    await tap(t, find.text('BreezeBlue').last);
    expect(combo('另一音色（v2）'), findsOneWidget);
    expect(h.last!['Voice'], 'v2');
    expect(h.last!['Profiles']['breezeblue']['ModelVoices'],
        {'first': 'v2', 'second': 'v1'});
  });
  testWidgets('网络失败或上家回包晚于切换时保持内置选项', (t) async {
    final h = _Fixture()
      ..network = true
      ..enabled = true;
    await _showVoice(t, h);
    expect(combo('大肥鱼（机灵版）（v1）'), findsOneWidget);
    await t.tap(find.text('刷新音色'));
    await t.pump();
    await tap(t, combo('BreezeBlue'));
    await tap(t, find.text('DeepSeek').last);
    h.delayed.complete({
      'choices': <Map<String, dynamic>>[
        {'Id': 'bad', 'Name': '过期回复'}
      ]
    });
    await t.pumpAndSettle();
    expect(combo('海星（stella）'), findsOneWidget);
    expect(find.text('过期回复', skipOffstage: false), findsNothing);
  });
}
