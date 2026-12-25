import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/theme/theme_bridge.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';

void main() {
  late Directory root;
  late LauncherAppController controller;
  var writes = 0;
  var confirmations = 0;
  var approve = false;
  final bridges = <ThemeBridge>[];
  const permissions = [
    'voice.read',
    'voice.write',
    'moments.read',
    'moments.write',
    'moments.content.read',
    'persona.content.read',
    'persona.content.write',
    'persona.presets.read',
    'persona.presets.write',
    'bridge.read',
    'bridge.control',
    'reminders.settings.read',
    'reminders.settings.write'
  ];
  ThemeBridge create({bool granted = true, bool candidate = false}) {
    final bridge = ThemeBridge(controller,
        isActive: () => true,
        openNative: (_) {},
        initializationOnly: candidate,
        initializationPackage:
            LauncherThemePackage.parse(utf8.encode(jsonEncode({
          'schema': 1,
          'id': 'extended-test',
          'name': 'Extended',
          'metrics': {'corner': 8},
          'permissions': granted ? permissions : <String>[],
        }))),
        confirmBusinessUpdate: (_, __) async {
          confirmations++;
          return approve;
        });
    bridges.add(bridge);
    return bridge;
  }

  Future<Map<String, Object?>> call(ThemeBridge b, String method,
          [Map<String, Object?> params = const {}]) =>
      b.callAsync({'method': method, 'params': params});
  setUp(() {
    writes = 0;
    confirmations = 0;
    approve = false;
    root = Directory.systemTemp.createTempSync('extended-theme-');
    controller = LauncherAppController(
        platform: LauncherPlatform(root.path),
        api: LauncherApi(
            localRead: (path) async => switch (path) {
                  '/api/persona' => {
                      'ok': true,
                      'persona': {
                        'sourcePreset': 'first',
                        'name': '示例',
                        'customPrompt': '正文',
                        'ownerName': 'private-account'
                      }
                    },
                  '/api/persona/presets' => {
                      'ok': true,
                      'presets': [
                        {'id': 'first', 'name': '示例', 'path': 'private-file'}
                      ]
                    },
                  '/api/config' => {
                      'ok': true,
                      'config': {
                        'reminder': {
                          'enabled': true,
                          'maxPerDay': 3,
                          'quietAfterMinutes': 30
                        },
                        'token': 'private-token'
                      }
                    },
                  '/api/moments/publish-settings' => {
                      'ok': true,
                      'settings': {
                        'enabled': false,
                        'account': 'private-account'
                      }
                    },
                  _ => {'ok': true},
                },
            localWrite: (_, __) async {
              writes++;
              return {'ok': true};
            }));
  });
  tearDown(() {
    for (final b in bridges) {
      b.dispose();
    }
    bridges.clear();
    controller.dispose();
    root.deleteSync(recursive: true);
  });
  test('all extended reads and controls require distinct grants and activation',
      () async {
    final denied = create(granted: false), candidate = create(candidate: true);
    for (final method in [
      'voice.getStatus',
      'voice.getSettings',
      'voice.providers',
      'moments.getSettings',
      'moments.list',
      'persona.get',
      'persona.presets.list',
      'bridge.getStatus',
      'bridge.restart',
      'reminders.getSettings'
    ]) {
      expect(
          (await call(denied, method))['error'], {'code': 'PERMISSION_DENIED'},
          reason: method);
      expect((await call(candidate, method))['error'],
          {'code': 'METHOD_NOT_ALLOWED'},
          reason: method);
    }
    expect(confirmations, 0);
    expect(writes, 0);
  });
  test(
      'explicit content grant reads only approved fields and rejects source conflict',
      () async {
    final b = create();
    final persona = (await call(b, 'persona.get'))['result'] as Map;
    expect(persona['customPrompt'], '正文');
    expect(persona.toString(), isNot(contains('private')));
    expect((await call(b, 'persona.presets.list'))['result'].toString(),
        isNot(contains('private')));
    expect((await call(b, 'reminders.getSettings'))['result'],
        {'enabled': true, 'maxPerDay': 3, 'quietAfterMinutes': 30});
    expect((await call(b, 'moments.getSettings'))['result'].toString(),
        isNot(contains('private')));
    final update = {
      'patch': {'name': '修改'},
      'expectedSourcePreset': 'wrong'
    };
    expect((await call(b, 'persona.update', update))['error'],
        {'code': 'PERMISSION_DENIED'});
    expect(writes, 0);
    approve = true;
    expect((await call(b, 'persona.update', update))['error'],
        {'code': 'PERSONA_CONFLICT'});
    expect(writes, 0);
    expect(
        (await call(b, 'persona.update', {
          'patch': {'ownerName': 'blocked'},
          'expectedSourcePreset': 'first'
        }))['error'],
        {'code': 'INVALID_PARAMS'});
    expect(confirmations, 2);
  });
}
