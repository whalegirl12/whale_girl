import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';

LauncherExecutableTheme candidate(String id) {
  final package = LauncherThemePackage.parse(
      utf8.encode(jsonEncode({
        'schema': 1,
        'id': id,
        'name': id,
        'ui': {
          'layout': 'full',
          'engine': 'html',
          'entry': 'index.html',
          'fallback': 'native'
        }
      })),
      allowExecutable: true);
  return LauncherExecutableTheme.parse(
      package: package, installDirectory: '', archiveFiles: {'index.html'});
}

void main() {
  test('only confirmed current candidate changes active and saved selection',
      () async {
    final directory = await Directory.systemTemp.createTemp('theme-activate-');
    final controller =
        LauncherAppController(platform: LauncherPlatform(directory.path));
    try {
      controller.selectPage(LauncherPage.plugins);
      final old = candidate('old-theme');
      final next = candidate('new-theme');
      controller.activeTheme = old.package;
      controller.activeExecutableTheme = old;
      controller.activeThemePluginId = old.package.id;
      final store = LauncherThemeStore(controller.platform.dataDirectory);
      await store.save(old.package, pluginId: old.package.id);
      controller.pendingTheme = next;
      expect(controller.activeExecutableTheme, same(old));
      controller.rejectPendingTheme(next);
      await controller.confirmPendingTheme(next);
      expect(controller.activeExecutableTheme, same(old));
      expect(store.loadSelection()?.pluginId, 'old-theme');
      expect(controller.page, LauncherPage.plugins);
      controller.pendingTheme = next;
      await controller.confirmPendingTheme(next);
      expect(controller.activeExecutableTheme, same(next));
      expect(store.loadSelection()?.pluginId, 'new-theme');
      expect(controller.page, LauncherPage.status);
    } finally {
      controller.dispose();
      await directory.delete(recursive: true);
    }
  });
  test('rejected candidate during persistence cannot replace saved selection',
      () async {
    final directory = await Directory.systemTemp.createTemp('theme-reject-');
    final controller =
        LauncherAppController(platform: LauncherPlatform(directory.path));
    try {
      final old = candidate('old-theme');
      final next = candidate('new-theme');
      final store = LauncherThemeStore(controller.platform.dataDirectory);
      await store.save(old.package, pluginId: old.package.id);
      controller.activeTheme = old.package;
      controller.activeExecutableTheme = old;
      controller.activeThemePluginId = 'old-theme';
      controller.pendingTheme = next;
      final confirming = controller.confirmPendingTheme(next);
      await Future<void>.delayed(Duration.zero);
      controller.rejectPendingTheme(next);
      await confirming;
      expect(controller.activeExecutableTheme, same(old));
      expect(store.loadSelection()?.pluginId, 'old-theme');
    } finally {
      controller.dispose();
      await directory.delete(recursive: true);
    }
  });
}
