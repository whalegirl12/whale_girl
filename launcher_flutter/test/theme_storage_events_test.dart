import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/theme/theme_bridge.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';

void main() {
  test('storage mutations publish metadata without exposing stored values',
      () async {
    final directory = Directory.systemTemp.createTempSync('theme-storage-event-');
    final host = LauncherAppController(
        platform: LauncherPlatform(directory.path));
    final bridge = ThemeBridge(
      host,
      initializationPackage: LauncherThemePackage(
        schema: 1,
        id: 'storage-events',
        name: 'Storage Events',
        author: '',
        version: '1.0.0',
        colors: const {},
        fontFamily: '',
        fontScale: 1,
        corner: 0,
        spacing: 1,
        dialogSurface: null,
        dialogBorder: null,
        dialogCorner: 0,
        metadata: const {
          'permissions': ['storage']
        },
      ),
      isActive: () => true,
      openNative: (_) {},
    );
    addTearDown(() {
      bridge.dispose();
      host.dispose();
      directory.deleteSync(recursive: true);
    });

    Map<String, Object?>? current() => host.themeStorageChange('storage-events');
    Future<Map<String, Object?>> call(String method,
            [Map<String, Object?> params = const {}]) =>
        bridge.callAsync({'method': method, 'params': params});

    expect(current(), isNull);
    await call('storage.get', {'key': 'layout'});
    expect(current(), isNull);

    await call('storage.set', {'key': 'layout', 'value': {'density': 'wide'}});
    expect(current(), {'revision': 1, 'operation': 'set', 'key': 'layout'});
    expect(current().toString(), isNot(contains('density')));
    await call('storage.set', {'key': 'layout', 'value': {'density': 'wide'}});
    expect(current(), {'revision': 1, 'operation': 'set', 'key': 'layout'});

    await call('storage.remove', {'key': 'layout'});
    expect(current(), {'revision': 2, 'operation': 'remove', 'key': 'layout'});

    await call('storage.set', {'key': 'other', 'value': 1});
    await call('storage.clear');
    expect(current(), {'revision': 4, 'operation': 'clear'});
    await call('storage.clear');
    expect(current(), {'revision': 4, 'operation': 'clear'});
  });
}
