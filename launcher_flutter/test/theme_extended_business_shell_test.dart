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
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/shell/launcher_shell.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_theme_surface.dart';

void main() {
  for (final full in [true, false]) {
    testWidgets(
        '${full ? 'full' : 'partial'} theme rule updates require native consent and fixed config keys',
        (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final directory = Directory.systemTemp.createTempSync('rules-shell-');
      File('${directory.path}/stub.json')
          .writeAsStringSync('{"type":"text","text":"Theme test"}');
      final writes = <Map<String, Object?>>[];
      final controller = LauncherAppController(
        platform: LauncherPlatform(directory.path),
        api: LauncherApi(client: MockClient((request) async {
          if (request.method == 'POST') {
            writes.add(
                {'path': request.url.path, 'body': jsonDecode(request.body)});
          }
          return http.Response('{"ok":true}', 200,
              headers: {'content-type': 'application/json'});
        })),
      );
      addTearDown(() {
        controller.dispose();
        directory.deleteSync(recursive: true);
      });
      final package = LauncherThemePackage.parse(
          utf8.encode(jsonEncode({
            'schema': 1,
            'id': 'rules-shell',
            'name': 'Rules shell',
            'permissions': ['reminders.settings.write'],
            'ui': full
                ? {
                    'layout': 'full',
                    'engine': 'html',
                    'entry': 'ui/index.html',
                    'fallback': 'native',
                  }
                : {
                    'engine': 'html',
                    'entry': 'ui/index.html',
                    'pages': ['status']
                  },
          })),
          allowExecutable: true);
      controller.activeTheme = package;
      // The test exercises real Shell callbacks without creating a platform WebView.
      controller.activeExecutableTheme = LauncherExecutableTheme(
        package: package,
        installDirectory: directory.path,
        surfaces: const [
          LauncherThemeSurface(
              pages: {'status'},
              engine: LauncherThemeSurfaceEngine.widget,
              entry: 'stub.json',
              script: '',
              className: '',
              mode: 'replace')
        ],
      );
      final colors = LauncherColors.dark();
      await tester.pumpWidget(MaterialApp(
          home: LauncherTheme(
        colors: colors,
        config: const LauncherUiConfig(),
        tokens: const LauncherChromeTokens(),
        child: LauncherShell(controller: controller),
      )));
      final host = tester.widget<LauncherThemeSurfaceHost>(
          find.byType(LauncherThemeSurfaceHost));
      final capabilities = host.onThemeRequest!(
          {'method': 'capabilities.get', 'params': <String, Object?>{}});
      expect((capabilities['result'] as Map)['reminderSettingsWrite'], true);
      final cancelled = Future.value(host.onThemeAsyncRequest!({
        'method': 'reminders.updateSettings',
        'params': <String, Object?>{
          'patch': {'enabled': true}
        },
      }));
      await tester.pumpAndSettle();
      expect(find.text('主题请求修改提醒规则'), findsOneWidget);
      expect(find.textContaining('启用：开启'), findsOneWidget);
      expect(writes, isEmpty);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect((await cancelled)['error'], {'code': 'PERMISSION_DENIED'});
      expect(writes, isEmpty);

      final approved = Future.value(host.onThemeAsyncRequest!({
        'method': 'reminders.updateSettings',
        'params': <String, Object?>{
          'patch': {'enabled': true}
        },
      }));
      await tester.pumpAndSettle();
      expect(find.text('主题请求修改提醒规则'), findsOneWidget);
      expect(find.textContaining('启用：开启'), findsOneWidget);
      expect(writes, isEmpty);
      await tester.tap(find.text('确认').last);
      await tester.pumpAndSettle();
      expect(await approved, {'ok': true, 'result': null});
      expect(writes, [
        {
          'path': '/api/config',
          'body': <String, Object?>{
            'patch': {'reminder.enabled': true}
          }
        }
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
