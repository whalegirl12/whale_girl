import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/theme/theme_bridge.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';

void main() {
  late LauncherAppController host;
  late ThemeBridge bridge;
  late bool active;
  LauncherPage? selected;
  setUp(() {
    active = true;
    selected = null;
    host = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path));
    bridge = ThemeBridge(host,
        isActive: () => active, openNative: (page) => selected = page);
  });
  tearDown(() {
    bridge.dispose();
    host.dispose();
  });
  Map<String, Object?> call(String method,
          [Map<String, Object?> params = const {}]) =>
      bridge.call({'method': method, 'params': params});

  test('status exposes only the approved projection', () {
    host.snapshot = const LauncherRuntimeSnapshot(
        nodeUp: true,
        nodeReady: true,
        verifiedWechatAccount: 'private-account',
        wechatWindow: 'private-window');
    final result = call('runtime.getStatus')['result'] as Map;
    expect(result['running'], true);
    expect(result.keys.toSet(), {
      'running',
      'ready',
      'bridgeConnected',
      'wechatConnected',
      'uptimeSeconds',
      'busy'
    });
    expect(result.toString(), isNot(contains('private')));
  });
  test('unrecognized and write operations are denied', () {
    for (final method in ['runtime.start', 'settings.update', 'process.exec']) {
      expect(call(method)['error'], {'code': 'METHOD_NOT_ALLOWED'});
    }
    expect(call('settings.get')['error'], {'code': 'PERMISSION_DENIED'});
  });
  test('native navigation accepts known routes only', () {
    expect(call('navigation.openNative', {'page': 'settings'})['ok'], true);
    expect(selected, LauncherPage.settings);
    expect(call('navigation.openNative', {'page': '../secret'})['ok'], false);
    expect(call('navigation.openNative', {'page': 'status', 'extra': 1})['ok'],
        false);
  });
  test('theme navigation shares selected page without opening native UI', () {
    expect(call('navigation.getCurrent')['result'], {'page': 'status'});
    expect(call('navigation.navigate', {'page': 'themes'})['ok'], true);
    expect(host.page, LauncherPage.themes);
    expect(selected, isNull);
    expect(call('navigation.getCurrent')['result'], {'page': 'themes'});
    expect(call('navigation.getCurrent', {'page': 'status'})['ok'], false);
    expect(call('navigation.navigate', {'page': '../secret'})['ok'], false);
    expect(call('navigation.navigate', {'page': 'status', 'extra': 1})['ok'],
        false);
    active = false;
    expect(call('navigation.navigate', {'page': 'status'})['error'],
        {'code': 'THEME_INACTIVE'});
    expect(host.page, LauncherPage.themes);
  });

  test('candidate may read the route but cannot navigate', () async {
    final candidate = ThemeBridge(host,
        isActive: () => true, openNative: (_) {}, initializationOnly: true);
    addTearDown(candidate.dispose);
    host.selectPage(LauncherPage.reminders);
    final read = {
      'method': 'navigation.getCurrent',
      'params': <String, Object?>{}
    };
    final write = {
      'method': 'navigation.navigate',
      'params': {'page': 'themes'}
    };
    expect(candidate.call(read)['result'], {'page': 'reminders'});
    expect((await candidate.callAsync(read))['result'], {'page': 'reminders'});
    expect(candidate.call(write)['error'], {'code': 'METHOD_NOT_ALLOWED'});
    expect((await candidate.callAsync(write))['error'],
        {'code': 'METHOD_NOT_ALLOWED'});
    expect(host.page, LauncherPage.reminders);
  });
  test('stale and disposed themes cannot call the host', () {
    active = false;
    expect(call('app.getInfo')['error'], {'code': 'THEME_INACTIVE'});
    active = true;
    bridge.dispose();
    expect(call('app.getInfo')['error'], {'code': 'THEME_INACTIVE'});
  });
  test('malformed requests fail without throwing', () {
    for (final input in <Object?>[
      null,
      <Object?>[],
      'text',
      {'method': 'app.getInfo'},
      {'method': 'app.getInfo', 'params': <String, Object?>{}, 'extra': true}
    ]) {
      expect(bridge.call(input)['error'], {'code': 'INVALID_REQUEST'});
    }
    expect(call('runtime.getStatus', {'extra': 1})['ok'], false);
  });
}
