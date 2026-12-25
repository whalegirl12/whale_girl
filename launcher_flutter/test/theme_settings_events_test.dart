import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/theme/theme_bridge.dart';
import 'package:whale_launcher/app/theme/theme_runtime_subscription.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';

void main() {
  test('visible subscription reads settings through the actual sync bridge',
      () async {
    final directory =
        Directory.systemTemp.createTempSync('theme-settings-events-');
    final host =
        LauncherAppController(platform: LauncherPlatform(directory.path));
    final package = LauncherThemePackage.parse(
        utf8.encode(jsonEncode({
          'schema': 1,
          'id': 'event-theme',
          'name': 'Event Theme',
          'permissions': ['settings.read'],
          'ui': {
            'layout': 'full',
            'engine': 'html',
            'entry': 'index.html',
            'fallback': 'native'
          }
        })),
        allowExecutable: true);
    var active = true;
    final bridge = ThemeBridge(host,
        initializationPackage: package,
        isActive: () => active,
        openNative: (_) {});
    final settings = <Map<String, Object?>>[];
    final navigation = <Map<String, Object?>>[];
    Map<String, Object?> read(String method) =>
        bridge.call({'method': method, 'params': <String, Object?>{}});
    final subscription = ThemeRuntimeSubscription(
        source: host,
        readStatus: () => read('runtime.getStatus'),
        emit: (_) {},
        readSettings: () => read('settings.get'),
        emitSettings: settings.add,
        readNavigation: () => read('navigation.getCurrent'),
        emitNavigation: navigation.add);
    addTearDown(() {
      subscription.stop();
      bridge.dispose();
      host.dispose();
      directory.deleteSync(recursive: true);
    });

    subscription.start();
    expect(settings, hasLength(1));
    final nextTheme = host.config.theme == 'dark' ? 'light' : 'dark';
    await host.updateConfig(
        host.config.copyWith(theme: nextTheme, backdrop: 'private/file.png'));
    host.selectPage(LauncherPage.themes);
    host.selectPage(LauncherPage.themes);
    expect(settings, hasLength(2));
    expect(settings.last['theme'], nextTheme);
    expect(settings.last.containsKey('backdrop'), false);
    expect(navigation, [
      {'page': 'status'},
      {'page': 'themes'}
    ]);
    active = false;
    host.selectPage(LauncherPage.settings);
    expect(navigation, hasLength(2));
    expect(settings, hasLength(2));
  });
}
