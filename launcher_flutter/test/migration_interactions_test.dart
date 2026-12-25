import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/platform/voice_host.dart';
import 'package:whale_launcher/ui/pages/voice_page.dart';
import 'package:whale_launcher/ui/pages/bridge_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

class _Voice extends VoiceHost {
  _Voice() : super(Directory.systemTemp.path);
  int queries = 0;
  @override
  bool get supported => true;
  @override
  Future<Map<String, dynamic>> call(String action,
      [Map<String, dynamic> body = const {}]) async {
    if (action == 'load') {
      return {
        'settings': {
          'Provider': 'one',
          'Model': 'model',
          'Voice': 'current',
          'Probability': 25,
          'SynthTimeoutSec': 85
        },
        'providers': [
          {
            'Id': 'one',
            'Name': 'One',
            'defaults': {'Model': 'model', 'Voice': 'current'}
          }
        ],
        'devices': <dynamic>[]
      };
    }
    if (action == 'voices') {
      queries++;
      return {
        'choices': [
          {'Id': 'current', 'Name': '当前'},
          {'Id': 'alpha', 'Name': '甲音色'},
          {'Id': 'beta', 'Name': '乙音色'}
        ]
      };
    }
    return {'ok': true};
  }
}

Future<void> _open(WidgetTester tester, Widget page) async {
  tester.view.physicalSize = const Size(1400, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
      builder: (context, child) => LauncherTheme(
          colors: LauncherColors.light(), config: null, child: child!),
      home: Scaffold(body: page)));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('音色按名称和 ID 本地即时筛选并保留当前选择', (tester) async {
    final controller = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path));
    final host = _Voice();
    await _open(tester, VoicePage(controller: controller, voiceHost: host));
    await tester.ensureVisible(find.text('刷新音色'));
    await tester.tap(find.text('刷新音色'));
    await tester.pumpAndSettle();
    final search = find.descendant(
        of: find
            .byWidgetPredicate((w) => w is LauncherField && w.label == '音色搜索'),
        matching: find.byType(EditableText));
    for (final query in ['甲音色', 'ALPHA']) {
      await tester.ensureVisible(search);
      await tester.enterText(search, query);
      await tester.pumpAndSettle();
      final combo = tester
          .widgetList<LauncherCombo>(find.byType(LauncherCombo))
          .firstWhere((w) => w.items.contains('当前（current）'));
      expect(combo.items, ['当前（current）', '甲音色（alpha）']);
      expect(combo.value, '当前（current）');
    }
    expect(host.queries, 1);
    await tester.enterText(search, '');
    await tester.pumpAndSettle();
    expect(
        tester
            .widgetList<LauncherCombo>(find.byType(LauncherCombo))
            .any((w) => w.items.contains('乙音色（beta）')),
        isTrue);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    controller.dispose();
  });
  for (final kind in ['白名单', '黑名单', '全部静音', '恢复名单', '取消已有静音']) {
    testWidgets('$kind 正确保留选择并保存静音策略', (tester) async {
      Map<String, dynamic>? patch;
      final api = LauncherApi(client: MockClient((req) async {
        if (req.method == 'POST') {
          patch = (jsonDecode(req.body) as Map<String, dynamic>)['patch']
              as Map<String, dynamic>;
        }
        return http.Response(
            jsonEncode(switch (req.url.path) {
              '/api/config' => {
                  'ok': true,
                  'config': {
                    'care': {
                      'whitelist': ['missing', 'kept']
                    },
                    'group': {
                      'mutedGroups':
                          kind == '取消已有静音' ? ['*'] : ['missing', 'kept']
                    }
                  }
                },
              '/api/wechat/accounts' => {'ok': true, 'accounts': <Object?>[]},
              '/api/wechat/contacts' => {
                  'ok': true,
                  'contacts': [
                    {'wxid': 'kept', 'name': '保留联系人'}
                  ]
                },
              _ => {'ok': true},
            }),
            200,
            headers: {'content-type': 'application/json'});
      }));
      final controller = LauncherAppController(
          platform: LauncherPlatform(Directory.systemTemp.path), api: api);
      await _open(tester, BridgePage(controller: controller));
      await tester.tap(find.text('发言范围·黑白名单'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(kind == '白名单' ? '白名单' : '黑名单'));
      await tester.pumpAndSettle();
      if (kind != '取消已有静音') {
        expect(find.text('missing'), findsWidgets);
      }
      if (kind == '全部静音') {
        await tester.tap(find.text('全部静音'));
      } else if (kind == '恢复名单') {
        await tester.tap(find.text('全部静音'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('全部静音').first);
      } else if (kind == '取消已有静音') {
        expect(
            tester
                .widgetList<LauncherCheckbox>(find.byType(LauncherCheckbox))
                .any((w) => w.label == '全部静音' && w.value),
            isTrue);
        await tester.tap(find.text('全部静音').first);
      } else {
        await tester.tap(find.text('missing').first);
      }
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存范围'));
      await tester.pumpAndSettle();
      expect(
          patch?[kind == '白名单' ? 'care.whitelist' : 'group.mutedGroups'],
          kind == '全部静音'
              ? ['*']
              : kind == '恢复名单'
                  ? ['missing', 'kept']
                  : kind == '取消已有静音'
                      ? <String>[]
                      : ['kept']);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      controller.dispose();
    });
  }
}
