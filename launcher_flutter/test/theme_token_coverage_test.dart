import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/main.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

void main() {
  test('packaged theme background resolves with fit and opacity metadata',
      () async {
    final directory = await Directory.systemTemp.createTemp('theme-bg-');
    final background = File('${directory.path}/background.png');
    await background.writeAsBytes(const <int>[1]);
    final package = LauncherThemePackage.parse(
      utf8.encode(jsonEncode(<String, dynamic>{
        'schema': 1,
        'id': 'background-theme',
        'name': 'Background',
        'colors': <String, dynamic>{'accent': '#39D98A'},
        'background': <String, dynamic>{
          'image': 'background.png',
          'fit': 'contain',
          'opacity': 0.55,
        },
        'ui': <String, dynamic>{
          'surfaces': <Object>[
            <String, dynamic>{
              'page': 'status',
              'engine': 'widget',
              'entry': 'page.json',
            },
          ],
        },
      })),
      allowExecutable: true,
    );
    await File('${directory.path}/page.json').writeAsString(
      '{"type":"text","text":"theme"}',
    );
    final executable = LauncherExecutableTheme.parse(
      package: package,
      installDirectory: directory.path,
      archiveFiles: const <String>{'background.png', 'page.json'},
      checkFiles: true,
    );
    expect(executable.backgroundPath, endsWith('background.png'));
    expect(package.backgroundFit, 'contain');
    expect(package.backgroundOpacity, 0.55);
    expect(File(executable.backgroundPath!).existsSync(), isTrue);
    await directory.delete(recursive: true);
  });

  testWidgets('distinct theme tokens reach every launcher page',
      (tester) async {
    tester.view.physicalSize = const Size(880, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final package = LauncherThemePackage.parse(
      utf8.encode(jsonEncode(<String, dynamic>{
        'schema': 1,
        'id': 'token-audit',
        'name': 'Token Audit',
        'colors': <String, dynamic>{
          'accent': '#39D98A',
          'background': '#101820',
          'surface': '#182A31',
          'text': '#F2F7F4',
          'muted': '#A4C1B2',
          'border': '#3C6653',
          'field': '#1E3530',
        },
        'font': <String, dynamic>{'family': 'SimSun', 'scale': 1.08},
        'metrics': <String, dynamic>{'corner': 21, 'spacing': 1.08},
        'dialog': <String, dynamic>{
          'surface': '#172B25',
          'border': '#4B8068',
          'corner': 19,
        },
      })),
    );
    final controller = LauncherAppController(
      platform: LauncherPlatform(Directory.systemTemp.path),
      pluginMarket: PluginMarketService(
        rootDirectory: Directory.systemTemp.path,
        client: MockClient((_) async => http.Response('[]', 200)),
      ),
      api: LauncherApi(
        client: MockClient((request) async {
          return http.Response(
            jsonEncode(<String, dynamic>{
              'ok': true,
              'nodeUp': false,
              'nodeReady': false,
              'config': <String, dynamic>{},
              'items': <dynamic>[],
              'emotions': <dynamic>[],
              'presets': <dynamic>[],
              'accounts': <dynamic>[],
              'persona': <String, dynamic>{},
            }),
            200,
            headers: const <String, String>{
              'content-type': 'application/json; charset=utf-8',
            },
          );
        }),
      ),
    );
    addTearDown(controller.dispose);
    controller.activeTheme = package;
    controller.activeThemePluginId = package.id;
    await tester.pumpWidget(LauncherApp(controller: controller));
    await tester.pump(const Duration(milliseconds: 200));

    final inherited = tester.widget<LauncherTheme>(
      find.byType(LauncherTheme).first,
    );
    expect(inherited.tokens.fontFamily, 'SimSun');
    expect(inherited.tokens.fontScale, closeTo(1.08, 0.001));
    expect(inherited.tokens.radius(18), 21);
    expect(inherited.tokens.dialogCornerBase, 19);
    expect(inherited.colors.accent, package.colors['accent']);
    expect(
      Theme.of(tester.element(find.byType(LauncherCard).first))
          .textTheme
          .bodyMedium
          ?.fontFamily,
      'SimSun',
    );

    for (final page in LauncherPage.values) {
      controller.selectPage(page);
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull, reason: page.name);
    }
    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
    // 紧凑导航用选中图标着色。页面里的颜色预览边框不能证明侧栏着色。
    final settingsIcon = find.descendant(
      of: find.byTooltip('设置'),
      matching: find.byIcon(Icons.settings_outlined),
    );
    expect(
        tester
            .widgetList<Icon>(settingsIcon)
            .where((icon) => icon.color == package.colors['accent']),
        hasLength(1));
    controller.selectPage(LauncherPage.themes);
    await tester.pump();
    expect(
        tester
            .widgetList<Icon>(settingsIcon)
            .where((icon) => icon.color == package.colors['accent']),
        isEmpty);
    expect(
        tester
            .widgetList<Icon>(find.descendant(
              of: find.byTooltip('外观与主题'),
              matching: find.byIcon(Icons.palette_outlined),
            ))
            .where((icon) => icon.color == package.colors['accent']),
        hasLength(1));
  });

  test('pages do not hard-code the default accent while consuming tokens', () {
    final offenders = <String>[];
    for (final file in Directory('lib/ui/pages')
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'))) {
      final source = file.readAsStringSync();
      if (source.contains('0xFF86ADFF')) offenders.add(file.path);
    }
    expect(offenders, isEmpty);
  });
}
