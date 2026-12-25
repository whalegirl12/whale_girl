import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/theme/theme_bridge.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';

void main() {
  late LauncherAppController host;
  late Directory directory;
  var writes = 0;
  var reads = 0;
  var approved = false;
  var active = true;
  Completer<bool>? consent;
  const permissions = [
    'stickers.read',
    'stickers.write',
    'diagnostics.read',
    'plugins.read'
  ];
  final bridges = <ThemeBridge>[];
  ThemeBridge bridge(
      {List<String> grants = permissions, bool candidate = false}) {
    final result = ThemeBridge(
      host,
      isActive: () => active,
      openNative: (_) {},
      initializationOnly: candidate,
      initializationPackage: LauncherThemePackage.parse(utf8.encode(jsonEncode({
        'schema': 1,
        'id': 'business-bridge',
        'name': 'Business',
        'permissions': grants,
        'metrics': {'corner': 8},
      }))),
      confirmStickerRescan: () async =>
          consent == null ? approved : await consent!.future,
    );
    bridges.add(result);
    return result;
  }

  Future<Map<String, Object?>> call(ThemeBridge target, String method,
          [Map<String, Object?> params = const {}]) =>
      target.callAsync({'method': method, 'params': params});
  setUp(() {
    writes = 0;
    reads = 0;
    approved = false;
    active = true;
    consent = null;
    directory = Directory.systemTemp.createTempSync('theme-business-bridge-');
    host = LauncherAppController(
      // Linux normally derives data from HOME, which lets another test's
      // installed theme leak into this projection test. Keep each fixture's
      // plugin store inside its own temporary directory.
      platform: LauncherPlatform(directory.path, environment: {
        ...Platform.environment,
        'WHALE_DATA_HOME': directory.path,
      }),
      api: LauncherApi(localRead: (path) async {
        reads++;
        return {
          'ok': true,
          'enabled': true,
          'dir': 'private/local/path',
          'emotions': [
            {
              'key': 'happy',
              'label': '开心',
              'items': [
                {
                  'id': 'happy/one.png',
                  'path': 'private/local/path',
                  'metadata': {
                    'keywords': ['问候'],
                    'meaning': 'private body'
                  }
                }
              ]
            }
          ]
        };
      }, localWrite: (_, __) async {
        writes++;
        return {'ok': true};
      }),
    );
    host.snapshot = const LauncherRuntimeSnapshot(
        nodeUp: true,
        nodeReady: true,
        verifiedWechatAccount: 'private-account',
        error: 'private-error',
        gatewayStats: {'received': 7, 'private': 99});
  });
  tearDown(() {
    for (final item in bridges) {
      item.dispose();
    }
    bridges.clear();
    host.dispose();
    directory.deleteSync(recursive: true);
  });
  test('business reads require declarations and candidates cannot use them',
      () async {
    for (final method in [
      'stickers.getStatus',
      'stickers.list',
      'stickers.rescan',
      'diagnostics.summary',
      'plugins.list'
    ]) {
      expect((await call(bridge(grants: []), method))['error'],
          {'code': 'PERMISSION_DENIED'});
      expect((await call(bridge(candidate: true), method))['error'],
          {'code': 'METHOD_NOT_ALLOWED'});
    }
    expect(reads, 0);
    expect(writes, 0);
  });
  test('bridge projects approved business fields and rejects extra parameters',
      () async {
    final target = bridge();
    expect((await call(target, 'stickers.getStatus'))['result'], {
      'enabled': true,
      'total': 1,
      'categories': [
        {'id': 'happy', 'label': '开心', 'count': 1}
      ]
    });
    final stickers = (await call(
        target, 'stickers.list', {'category': 'happy', 'limit': 1}))['result'];
    expect(stickers.toString(), isNot(contains('private')));
    expect(stickers, [
      {
        'id': 'happy/one.png',
        'category': 'happy',
        'label': '开心',
        'tags': ['问候']
      }
    ]);
    final diagnostics =
        (await call(target, 'diagnostics.summary'))['result'] as Map;
    expect(diagnostics['hasError'], true);
    expect((diagnostics['counters'] as Map)['received'], 7);
    expect(diagnostics.toString(), isNot(contains('private')));
    expect((await call(target, 'plugins.list'))['result'], isEmpty);
    final priorReads = reads;
    for (final method in [
      'stickers.getStatus',
      'stickers.list',
      'stickers.rescan',
      'diagnostics.summary',
      'plugins.list'
    ]) {
      expect((await call(target, method, {'extra': true}))['error'],
          {'code': 'INVALID_PARAMS'});
    }
    for (final method in ['stickers.list', 'plugins.list']) {
      for (final limit in <Object?>[0, 101, 1.5, double.nan, '1', null]) {
        expect((await call(target, method, {'limit': limit}))['error'],
            {'code': 'INVALID_PARAMS'});
      }
    }
    expect(reads, priorReads);
    expect(writes, 0);
  });
  test(
      'rescan waits for native consent, serializes writes and refuses stale consent',
      () async {
    final target = bridge();
    expect((await call(target, 'stickers.rescan'))['error'],
        {'code': 'PERMISSION_DENIED'});
    expect(writes, 0);
    approved = true;
    expect((await call(target, 'stickers.rescan'))['result'], isNull);
    expect(writes, 1);
    consent = Completer<bool>();
    final pending = call(target, 'stickers.rescan');
    expect((await call(target, 'stickers.rescan'))['error'], {'code': 'BUSY'});
    active = false;
    consent!.complete(true);
    expect((await pending)['error'], {'code': 'THEME_INACTIVE'});
    expect(writes, 1);
    expect(host.isBusy, false);
  });
}
