import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/theme/theme_bridge.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';

void main() {
  test(
      'runtime control requires declaration native consent and active identity',
      () async {
    final directory = await Directory.systemTemp.createTemp('theme-auth-');
    final host =
        LauncherAppController(platform: LauncherPlatform(directory.path));
    try {
      final package = LauncherThemePackage.parse(
          utf8.encode(jsonEncode({
            'schema': 1,
            'id': 'control-theme',
            'name': 'Control',
            'permissions': [
              'runtime.control',
              'storage',
              'settings.read',
              'settings.write',
              'window'
            ],
            'ui': {
              'layout': 'full',
              'engine': 'html',
              'entry': 'index.html',
              'fallback': 'native'
            }
          })),
          allowExecutable: true);
      host.activeExecutableTheme = LauncherExecutableTheme.parse(
          package: package, installDirectory: '', archiveFiles: {'index.html'});
      var active = true;
      var calls = 0;
      var allowed = false;
      final windows = <String>[];
      final bridge = ThemeBridge(host,
          isActive: () => active,
          openNative: (_) {},
          confirmRuntimeControl: (_) async => allowed,
          confirmSettingsUpdate: (_) async => allowed,
          windowOperation: (method) async {
            windows.add(method);
          },
          runtimeOperation: (_) async {
            calls++;
          });
      final capabilities = (bridge.call({
        'method': 'capabilities.get',
        'params': <String, Object?>{}
      }))['result'] as Map;
      expect(capabilities['settingsRead'], isTrue);
      expect(capabilities['settingsWrite'], isTrue);
      expect(capabilities['runtimeControl'], isTrue);
      expect(capabilities['storage'], isTrue);
      expect(
          (await bridge.callAsync({
            'method': 'settings.get',
            'params': <String, Object?>{}
          }))['result'],
          isNot(contains('backdrop')));
      expect(
          (await bridge.callAsync({
            'method': 'window.minimize',
            'params': <String, Object?>{}
          }))['ok'],
          true);
      expect(windows, ['window.minimize']);
      expect(
          (await bridge.callAsync({
            'method': 'window.close',
            'params': <String, Object?>{}
          }))['error'],
          {'code': 'METHOD_NOT_ALLOWED'});
      final update = {
        'method': 'settings.update',
        'params': {
          'patch': {'theme': 'light'}
        }
      };
      expect((await bridge.callAsync(update))['error'],
          {'code': 'PERMISSION_DENIED'});
      allowed = true;
      expect((await bridge.callAsync(update))['ok'], true);
      expect(host.config.theme, 'light');
      allowed = false;
      final request = {
        'method': 'runtime.start',
        'params': <String, Object?>{}
      };
      expect((await bridge.callAsync(request))['error'],
          {'code': 'PERMISSION_DENIED'});
      expect(calls, 0);
      allowed = true;
      expect((await bridge.callAsync(request))['ok'], true);
      expect(calls, 1);
      final consent = Completer<bool>();
      final stale = ThemeBridge(host,
          isActive: () => active,
          openNative: (_) {},
          confirmRuntimeControl: (_) => consent.future,
          runtimeOperation: (_) async {
            calls++;
          });
      final pending = stale.callAsync(request);
      expect((await bridge.callAsync(request))['error'], {'code': 'BUSY'});
      active = false;
      consent.complete(true);
      expect((await pending)['error'], {'code': 'THEME_INACTIVE'});
      expect(calls, 1);
      active = true;
      expect(
          (await bridge.callAsync({
            'method': 'storage.set',
            'params': {'key': 'accent', 'value': 'teal'}
          }))['ok'],
          true);
      expect(
          (await bridge.callAsync({
            'method': 'storage.get',
            'params': {'key': 'accent'}
          }))['result'],
          'teal');
      host.activeExecutableTheme = null;
      expect((await bridge.callAsync(request))['error'],
          {'code': 'PERMISSION_DENIED'});

      host.activeExecutableTheme = LauncherExecutableTheme.parse(
          package: LauncherThemePackage.parse(
              utf8.encode(jsonEncode({
                'schema': 1,
                'id': 'old-theme',
                'name': 'Old',
                'permissions': <String>[],
                'ui': {
                  'layout': 'full',
                  'engine': 'html',
                  'entry': 'index.html',
                  'fallback': 'native'
                }
              })),
              allowExecutable: true),
          installDirectory: '',
          archiveFiles: {'index.html'});
      await host.storageForTheme(package.id).set('label', 'candidate value');
      await host.storageForTheme('old-theme').set('label', 'old value');
      var initializing = true;
      final candidateBridge = ThemeBridge(host,
          isActive: () => initializing,
          openNative: (_) {},
          initializationPackage: package,
          initializationOnly: true);
      expect(
          (await candidateBridge.callAsync({
            'method': 'storage.get',
            'params': {'key': 'label'}
          }))['result'],
          'candidate value');
      expect(
          (await candidateBridge.callAsync({
            'method': 'settings.get',
            'params': <String, Object?>{}
          }))['ok'],
          true);
      expect((await candidateBridge.callAsync(update))['error'],
          {'code': 'METHOD_NOT_ALLOWED'});
      expect((await candidateBridge.callAsync(request))['error'],
          {'code': 'METHOD_NOT_ALLOWED'});
      expect(
          candidateBridge.call({
            'method': 'navigation.openNative',
            'params': {'page': 'settings'}
          })['error'],
          {'code': 'METHOD_NOT_ALLOWED'});
      initializing = false;
      expect((await candidateBridge.callAsync({
        'method': 'settings.get',
        'params': <String, Object?>{}
      }))['error'], {'code': 'THEME_INACTIVE'});
    } finally {
      host.dispose();
      await directory.delete(recursive: true);
    }
  });
}
