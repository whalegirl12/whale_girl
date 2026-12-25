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
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/data/theme/theme_top_bar.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/shell/launcher_shell.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';

LauncherChromeTokens _chromeTokens({
  bool showStatus = true,
  List<String> actions = const <String>[
    'settings',
    'announcement',
    'theme',
    'restart',
    'power',
  ],
}) {
  final package = LauncherThemePackage.parse(
    utf8.encode(jsonEncode(<String, dynamic>{
      'schema': 1,
      'id': 'shell-chrome-regression',
      'name': 'Shell Chrome Regression',
      'ui': <String, dynamic>{
        'chrome': <String, dynamic>{
          'navigation': <String, dynamic>{
            'layout': 'sidebar',
            'showLabels': true,
            'labels': <String, String>{
              'status': '导航总览',
              'persona': '导航角色',
              'bridge': '导航连线',
              'settings': '导航偏好',
            },
            'icons': <String, String>{
              'status': 'stickers',
              'persona': 'voice',
              'bridge': 'reminders',
              'settings': 'dashboard',
            },
            'groupLabels': <String, String>{
              'workspace': '自定义工作区',
              'connection': '自定义连接',
              'system': '自定义系统',
            },
          },
          'topBar': <String, dynamic>{
            'brandTitle': 'Whale Theme',
            'brandIcon': 'star',
            'showVersion': true,
            'showStatus': showStatus,
            'actions': actions,
          },
        },
      },
    })),
    allowExecutable: true,
  );
  return LauncherChromeTokens.fromPackage(package);
}

Widget _shell(LauncherAppController controller, LauncherChromeTokens tokens) {
  final colors = LauncherColors.dark();
  return MaterialApp(
    theme: buildLauncherTheme(colors, tokens: tokens),
    home: LauncherTheme(
      colors: colors,
      config: const LauncherUiConfig(),
      tokens: tokens,
      child: LauncherShell(controller: controller),
    ),
  );
}

LauncherAppController _controller(Directory directory) {
  return LauncherAppController(
    platform: LauncherPlatform(directory.path),
    api: LauncherApi(
      client: MockClient(
        (_) async => http.Response('{"ok":false,"error":"offline"}', 200),
      ),
      localRead: (_) async => <String, dynamic>{'ok': false},
    ),
    initialVersion: '9.9.9',
  );
}

void main() {
  testWidgets('failed full HTML theme automatically restores the native shell',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final directory =
        Directory.systemTemp.createTempSync('full-theme-recovery-');
    final controller = _controller(directory);
    addTearDown(() {
      controller.dispose();
      directory.deleteSync(recursive: true);
    });
    final package = LauncherThemePackage.parse(
        utf8.encode(jsonEncode({
          'schema': 1,
          'id': 'full-theme-test',
          'name': 'Full Theme Test',
          'ui': {
            'layout': 'full',
            'engine': 'html',
            'entry': 'ui/missing.html',
            'fallback': 'native'
          },
        })),
        allowExecutable: true);
    controller.activeTheme = package;
    controller.activeExecutableTheme = LauncherExecutableTheme.parse(
        package: package,
        installDirectory: directory.path,
        archiveFiles: {'ui/missing.html'});
    controller.snapshot =
        const LauncherRuntimeSnapshot(nodeUp: true, kernelPid: 4242);
    await tester.pumpWidget(_shell(controller, const LauncherChromeTokens()));
    expect(find.text('打开原生界面'), findsNothing);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('full-theme-return')), findsNothing);
    expect(controller.page, LauncherPage.settings);
    expect(controller.snapshot.kernelPid, 4242);
    controller.selectPage(LauncherPage.plugins);
    await tester.pumpWidget(_shell(controller, const LauncherChromeTokens()));
    expect(find.byKey(const ValueKey('full-theme-return')), findsNothing);
    controller.selectPage(LauncherPage.themes);
    await tester.pumpWidget(_shell(controller, const LauncherChromeTokens()));
    expect(find.byKey(const ValueKey('full-theme-return')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('full-theme-return')));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('full-theme-return')), findsNothing);
    expect(controller.page, LauncherPage.settings);
    expect(controller.snapshot.kernelPid, 4242);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });
  testWidgets('theme navigation renders custom labels, icons and groups',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final directory = Directory.systemTemp.createTempSync('shell-chrome-nav-');
    final controller = _controller(directory);
    addTearDown(() {
      controller.dispose();
      directory.deleteSync(recursive: true);
    });

    final tokens = _chromeTokens();
    await tester.pumpWidget(_shell(controller, tokens));
    await tester.pump();

    expect(find.text('自定义工作区'), findsOneWidget);
    expect(find.text('自定义连接'), findsOneWidget);
    expect(find.text('自定义系统'), findsOneWidget);

    final statusLabel = find.text('导航总览');
    expect(statusLabel, findsOneWidget);
    final statusCenter = tester.getCenter(statusLabel);
    final stickerIcons = find.byIcon(Icons.photo_library_outlined).evaluate();
    expect(
      stickerIcons.any((element) {
        final box = element.renderObject! as RenderBox;
        final center = box.localToGlobal(box.size.center(Offset.zero));
        return center.dx < statusCenter.dx &&
            (center.dy - statusCenter.dy).abs() < 10;
      }),
      isTrue,
    );

    final bridgeLabel = find.text('导航连线');
    expect(bridgeLabel, findsOneWidget);
    final bridgeCenter = tester.getCenter(bridgeLabel);
    final reminderIcons =
        find.byIcon(Icons.notifications_active_outlined).evaluate();
    expect(
      reminderIcons.any((element) {
        final box = element.renderObject! as RenderBox;
        final center = box.localToGlobal(box.size.center(Offset.zero));
        return center.dx < bridgeCenter.dx &&
            (center.dy - bridgeCenter.dy).abs() < 10;
      }),
      isTrue,
    );

    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('theme top bar renders brand, status and action order',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final directory = Directory.systemTemp.createTempSync('shell-chrome-top-');
    final controller = _controller(directory);
    addTearDown(() {
      controller.dispose();
      directory.deleteSync(recursive: true);
    });

    final tokens = _chromeTokens();
    await tester.pumpWidget(_shell(controller, tokens));
    await tester.pump();

    expect(find.text('Whale Theme'), findsOneWidget);
    expect(find.byIcon(Icons.star_rounded), findsOneWidget);
    expect(find.text('v9.9.9'), findsOneWidget);
    expect(find.byTooltip('查看内核、桥接与微信状态'), findsOneWidget);

    final settingsX = tester.getCenter(find.byTooltip('设置')).dx;
    final announcementX = tester.getCenter(find.byTooltip('通知')).dx;
    expect(find.byTooltip('外观与主题'), findsNothing);
    final restartX = tester.getCenter(find.byTooltip('重启')).dx;
    final powerX =
        tester.getCenter(find.byIcon(Icons.power_settings_new_rounded)).dx;
    expect(settingsX, lessThan(restartX));
    expect(announcementX, lessThan(settingsX));
    expect(restartX, lessThan(powerX));

    List<Rect> positions() => [
          for (final finder in [
            find.byIcon(Icons.star_rounded),
            find.text('v9.9.9'),
            for (final label in ['查看内核、桥接与微信状态', '通知', '设置', '重启', '启动'])
              find.byTooltip(label)
          ])
            tester.getRect(find.descendant(
                of: find.byKey(const ValueKey('launcher-top-bar')),
                matching: finder))
        ];
    final before = positions();
    final skin = ThemeTopBar.parse('''
      <template id="whale-topbar" style="background:#112233;color:#112233;height:1px">
        <button data-slot="power" style="position:absolute;left:0;display:none">开始</button>
        <span data-slot="brand" style="opacity:0">非常非常长的标题不能推动其它按钮</span>
      </template>''');
    controller.activeExecutableTheme = LauncherExecutableTheme(
        package: LauncherThemePackage.parse(utf8.encode(
            '{"schema":1,"id":"test-bar","name":"Test","colors":{"accent":"#2266AA"}}')),
        installDirectory: directory.path,
        surfaces: const [],
        topBar: skin);
    await tester.pumpWidget(_shell(controller,
        _chromeTokens(showStatus: false, actions: const ['power'])));
    await tester.pump();
    expect(find.text('开始'), findsOneWidget);
    final brand = find.text('非常非常长的标题不能推动其它按钮');
    expect(tester.widget<Text>(brand).style!.color, Colors.white);
    expect(positions(), before);
    tester.view.physicalSize = const Size(880, 660);
    await tester.pump();
    expect(positions(), hasLength(before.length));
    expect(tester.takeException(), isNull);
    controller.activeExecutableTheme = null;
    tester.view.physicalSize = const Size(1440, 900);
    await tester.pumpWidget(_shell(controller, tokens));
    await tester.pump();
    await tester.ensureVisible(find.text('外观与主题'));
    await tester.tap(find.text('外观与主题'));
    await tester.pump();
    expect(controller.page, LauncherPage.themes);
    final hiddenStatusTokens =
        _chromeTokens(showStatus: false, actions: const ['power']);
    await tester.pumpWidget(_shell(controller, hiddenStatusTokens));
    await tester.pump();
    expect(find.text('Whale Theme'), findsOneWidget);
    expect(find.byTooltip('查看内核、桥接与微信状态'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
