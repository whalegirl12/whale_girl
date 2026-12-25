import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/shell/launcher_shell.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_theme_surface.dart';

void main() {
  for (final full in [true, false]) {
    testWidgets('${full ? 'full' : 'partial'} theme reminder write reaches native confirmation', (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final directory = Directory.systemTemp.createTempSync('reminder-shell-');
      File('${directory.path}/stub.json').writeAsStringSync('{"type":"text","text":"Theme test"}');
      var writes = 0;
      final controller = LauncherAppController(
        platform: LauncherPlatform(directory.path),
        api: LauncherApi(localRead: (_) async => {'ok': false},
            localWrite: (_, __) async { writes++; return {'ok': true}; }),
      );
      addTearDown(() { controller.dispose(); directory.deleteSync(recursive: true); });
      final package = LauncherThemePackage.parse(utf8.encode(jsonEncode({
        'schema': 1, 'id': 'reminder-shell', 'name': 'Reminder shell',
        'permissions': ['reminders.write'],
        'ui': full ? {
          'layout': 'full', 'engine': 'html', 'entry': 'ui/index.html', 'fallback': 'native',
        } : {'engine': 'html', 'entry': 'ui/index.html', 'pages': ['status']},
      })), allowExecutable: true);
      controller.activeTheme = package;
      // The renderer is a stand-in: this test exercises the real shell callbacks without a native WebView.
      controller.activeExecutableTheme = LauncherExecutableTheme(
        package: package, installDirectory: directory.path,
        surfaces: const [LauncherThemeSurface(pages: {'status'},
          engine: LauncherThemeSurfaceEngine.widget, entry: 'stub.json', script: '',
          className: '', mode: 'replace')],
      );
      final colors = LauncherColors.dark();
      await tester.pumpWidget(MaterialApp(home: LauncherTheme(
        colors: colors, config: const LauncherUiConfig(), tokens: const LauncherChromeTokens(),
        child: LauncherShell(controller: controller),
      )));
      final host = tester.widget<LauncherThemeSurfaceHost>(find.byType(LauncherThemeSurfaceHost));
      final capabilities = host.onThemeRequest!({'method': 'capabilities.get', 'params': <String, Object?>{}});
      expect((capabilities['result'] as Map)['remindersWrite'], true);
      final pending = Future.value(host.onThemeAsyncRequest!({
        'method': 'reminders.cancel', 'params': {'id': 'r-visible'},
      }));
      await tester.pump();
      expect(find.text('主题请求取消提醒'), findsOneWidget);
      expect(find.textContaining('r-visible'), findsOneWidget);
      expect(writes, 0);
      await tester.tap(find.text('取消').last);
      await tester.pump();
      expect((await pending)['error'], {'code': 'PERMISSION_DENIED'});
      expect(writes, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
