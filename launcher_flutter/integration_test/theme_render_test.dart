import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const directory = String.fromEnvironment('THEME_DIR');
  for (final name in [
    'html-partial-theme',
    'html-minimal-theme',
    'html-light-theme',
    'html-full-theme'
  ]) {
    final path = '$directory/$name.zip';
    testWidgets('$name renders installed assets and navigates after ready',
        (tester) async {
      final root = await Directory.systemTemp.createTemp('whale-render-');
      final c = LauncherAppController(platform: LauncherPlatform(root.path));
      try {
        final market = c.pluginMarket;
        final zip = ZipDecoder().decodeBytes(await File(path).readAsBytes());
        final script = zip.findFile('ui/app.js')!;
        final source = utf8.decode(script.content);
        // 在安装校验前注入渲染探针，不修改已安装文件。
        zip.addFile(ArchiveFile.string(
            'ui/app.js', source.replaceFirst('await whale.theme.ready();', r"""
await whale.theme.ready();
;setTimeout(async () => {
  const layout = document.querySelector('.layout');
  const styled = [...document.querySelectorAll('link[rel=stylesheet]')].every(link => link.sheet?.cssRules.length > 0) &&
    (!layout || getComputedStyle(layout).display === 'grid');
  const image = [...document.images].every(img => img.naturalWidth > 0);
  const fits = document.documentElement.scrollWidth <= document.documentElement.clientWidth;
  await whale.navigation.navigate(!styled ? 'persona' : !image ? 'bridge' : !fits ? 'reminders' : 'diagnostics');
}, 450);
""")));
        await market.install(market
            .validatePackage(Uint8List.fromList(ZipEncoder().encode(zip))));
        final item = (await market.listInstalled()).single;
        final partial = name == 'html-partial-theme';
        c.selectPage(partial ? LauncherPage.status : LauncherPage.themes);
        await tester.pumpWidget(app.LauncherApp(controller: c));
        Object? failure;
        final applied = c
            .applyThemePackage(item.id, item.bundle.entryBytes)
            .catchError((Object error) {
          failure = error;
        });
        for (var i = 0;
            i < 300 &&
                [LauncherPage.themes, LauncherPage.status].contains(c.page) &&
                failure == null;
            i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(failure, isNull, reason: c.statusText);
        expect(c.page, LauncherPage.diagnostics,
            reason:
                'persona = missing CSS, bridge = missing SVG, reminders = overflow, themes = no navigation. ${c.statusText}');
        await applied;
        expect(c.activeThemePluginId, item.id);
        await tester.tap(find.descendant(
            of: find.byKey(const ValueKey('launcher-top-bar')),
            matching: find.byTooltip('设置')));
        await tester.pump(const Duration(milliseconds: 300));
        expect(c.page, LauncherPage.settings);
        expect(find.text('管理外观与主题'), findsNothing);
        final themes = find.text('外观与主题').evaluate().isEmpty
            ? find.byTooltip('外观与主题')
            : find.text('外观与主题');
        await tester.ensureVisible(themes);
        await tester.pump();
        await tester.tap(themes);
        await tester.pump(const Duration(milliseconds: 300));
        expect(c.page, LauncherPage.themes);
        expect(find.text('恢复内置'), findsOneWidget);
        // 恢复操作会清理旧版共享回退文件，测试不得碰已有的个人配置。
        final store = LauncherThemeStore(c.platform.dataDirectory);
        if (File(store.fallbackPath).existsSync() ||
            File(store.workspaceFallbackPath).existsSync()) {
          return;
        }
        await tester.tap(find.text('恢复内置'));
        final editor = find.text('自定义内置外观');
        for (var i = 0; i < 30 && editor.evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(c.activeTheme, isNull);
        expect(editor, findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        c.dispose();
        // Windows 在 WebView 销毁后可能短暂持有临时文件。
        for (var attempt = 0;; attempt++) {
          try {
            await root.delete(recursive: true);
            break;
          } on FileSystemException catch (error) {
            if (error.osError?.errorCode != 32 || attempt >= 20) rethrow;
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
        }
      }
    }, skip: !Platform.isWindows || directory.isEmpty);
  }
}
