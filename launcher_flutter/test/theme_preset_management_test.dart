import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/theme/theme_persona_presets_service.dart';
import 'package:whale_launcher/data/theme/theme_bridge_control_service.dart';

Matcher code(String x) =>
    isA<LauncherApiException>().having((e) => e.code, 'code', x);
void main() {
  test('preset management projects metadata and uses fixed native routes',
      () async {
    final writes = <String>[];
    var selections = 0;
    var ordinary = 0;
    final api = LauncherApi(
        localRead: (path) async => path == '/api/persona'
            ? {
                'ok': true,
                'persona': {'sourcePreset': 'current'}
              }
            : {
                'ok': true,
                'presets': [
                  {
                    'id': 'user-one',
                    'name': 'One',
                    'source': 'user',
                    'path': 'secret',
                    'customPrompt': 'secret'
                  }
                ]
              },
        localWrite: (path, body) async {
          writes.add(path);
          return {
            'ok': true,
            'preset': {'id': 'user-one', 'name': 'New', 'path': 'secret'}
          };
        });
    final service = ThemePersonaPresetsService(
        api: api,
        hasPermission: (_) => true,
        isActive: () => true,
        runWrite: (f) async {
          ordinary++;
          await f();
        },
        runSelection: (f) async {
          selections++;
          await f();
        });
    expect(await service.list(), [
      {'id': 'user-one', 'name': 'One', 'source': 'user'}
    ]);
    expect(await service.create('New', expectedSourcePreset: 'current'),
        {'id': 'user-one', 'name': 'New'});
    expect(await service.rename('user-one', 'New'),
        {'id': 'user-one', 'name': 'New'});
    await service.delete('user-one');
    expect(writes, [
      '/api/persona/preset/save',
      '/api/persona/preset/rename',
      '/api/persona/preset/delete'
    ]);
    expect(selections, 1);
    expect(ordinary, 2);
    api.close();
  });
  test('create refuses changed source and invalid names before writes',
      () async {
    var writes = 0;
    final api = LauncherApi(
        localRead: (_) async => {
              'ok': true,
              'persona': {'sourcePreset': 'new'}
            },
        localWrite: (_, __) async {
          writes++;
          return {'ok': true};
        });
    final s = ThemePersonaPresetsService(
        api: api,
        hasPermission: (_) => true,
        isActive: () => true,
        runWrite: (f) => f(),
        runSelection: (f) => f());
    await expectLater(s.create('Title', expectedSourcePreset: 'old'),
        throwsA(code('PERSONA_CONFLICT')));
    await expectLater(s.create('bad\nname', expectedSourcePreset: 'new'),
        throwsA(code('INVALID_PARAMS')));
    await expectLater(s.delete('../id'), throwsA(code('INVALID_PARAMS')));
    expect(writes, 0);
    api.close();
  });
  test('queued preset writes recheck identity and deadline', () async {
    var active = true, writes = 0;
    final gate = Completer<void>();
    final api = LauncherApi(localWrite: (_, __) async {
      writes++;
      return {'ok': true};
    });
    final s = ThemePersonaPresetsService(
        api: api,
        hasPermission: (_) => true,
        isActive: () => active,
        runWrite: (f) async {
          await gate.future;
          await f();
        },
        runSelection: (f) => f());
    final pending = s.delete('user-one');
    active = false;
    gate.complete();
    await expectLater(pending, throwsA(code('THEME_INACTIVE')));
    active = true;
    await expectLater(s.delete('user-one', deadline: DateTime(2000)),
        throwsA(code('THEME_TIMEOUT')));
    expect(writes, 0);
    api.close();
  });
  test('preset backend rejection stays failure and preserves fixed error',
      () async {
    final api = LauncherApi(
        localWrite: (_, __) async => {'ok': false, 'error': 'secret path'});
    final s = ThemePersonaPresetsService(
        api: api,
        hasPermission: (_) => true,
        isActive: () => true,
        runWrite: (f) => f(),
        runSelection: (f) => f());
    await expectLater(
        s.delete('user-one'), throwsA(code('PERSONA_OPERATION_FAILED')));
    api.close();
  });
  test(
      'bridge restart only invokes injected operation with permission and time',
      () async {
    var allowed = false, count = 0;
    final s = ThemeBridgeControlService(
        hasPermission: (_) => allowed,
        isActive: () => true,
        restartOperation: () async {
          count++;
        });
    await expectLater(s.restart(), throwsA(code('PERMISSION_DENIED')));
    allowed = true;
    await expectLater(
        s.restart(deadline: DateTime(2000)), throwsA(code('THEME_TIMEOUT')));
    expect(count, 0);
    await s.restart();
    expect(count, 1);
  });

  test('bridge restart maps host failures to a fixed theme error', () async {
    final s = ThemeBridgeControlService(
        hasPermission: (_) => true,
        isActive: () => true,
        restartOperation: () async => throw StateError('private detail'));
    await expectLater(s.restart(), throwsA(code('BRIDGE_OPERATION_FAILED')));
  });
}
