import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/platform/voice_host.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/theme/theme_voice_service.dart';
import 'package:whale_launcher/data/theme/theme_moments_service.dart';

class Host extends VoiceHost {
  Host() : super('fixture');
  bool available = true, fail = false;
  int loads = 0, saves = 0;
  Map<String, dynamic>? saved;
  Completer<void>? gate;
  @override
  bool get supported => available;
  @override
  Future<Map<String, dynamic>> call(String action,
      [Map<String, dynamic> body = const {}]) async {
    if (action == 'save') {
      saves++;
      saved = body;
      return {'ok': !fail};
    }
    loads++;
    if (gate != null) await gate!.future;
    return {
      'ok': true,
      'settings': {
        'Enabled': false,
        'Provider': 'volcengine',
        'Probability': 20,
        'Private': true,
        'Groups': false,
        'SynthTimeoutSec': 85,
        'Speed': 1,
        'secret': 'private',
        'Device': 'private/path',
        'Profiles': {'secret': true}
      }
    };
  }
}

class ChoiceHost extends Host {
  @override
  Future<Map<String, dynamic>> call(String action,
      [Map<String, dynamic> body = const {}]) async {
    if (action == 'models' || action == 'voices') {
      return {
        'ok': true,
        'choices': [
          {
            'Id': action == 'models' ? 'model-a' : 'voice-a',
            'Name': '选择',
            'private': 'secret'
          },
          {'Id': 'file:///private', 'Name': 'bad'}
        ]
      };
    }
    final data = await super.call(action, body);
    if (action == 'load') {
      data['providers'] = [
        {'Id': 'volcengine', 'Name': '火山', 'hasKey': true},
        {
          'Id': 'other',
          'Name': '另一服务',
          'defaults': {'Model': 'model-a', 'Voice': 'voice-a'}
        }
      ];
      (data['settings'] as Map).addAll(<String, Object>{
        'Model': 'model-a',
        'Voice': 'voice-a',
        'Instructions': 'old prompt',
        'Profiles': {
          'other': {
            'Model': 'model-a',
            'Voice': 'voice-a',
            'Instructions': 'target prompt'
          },
          'volcengine': {
            'ModelVoices': {'standard': 'voice-a'}
          }
        }
      });
    }
    return data;
  }
}

Matcher code(String c) =>
    isA<LauncherApiException>().having((e) => e.code, 'code', c);
void main() {
  test(
      'voice projection excludes host private settings and update preserves them',
      () async {
    final h = Host();
    final s = ThemeVoiceService(
        host: h, hasPermission: (_) => true, isActive: () => true);
    expect((await s.getStatus())['provider'], 'volcengine');
    expect((await s.getSettings()).toString(), isNot(contains('private/path')));
    await s.update({'probability': 30, 'speed': 1.5});
    expect((h.saved!['settings'] as Map)['Device'], 'private/path');
    expect(h.saved!['key'], '');
    expect((await s.getSettings()).containsKey('Profiles'), false);
  });
  test(
      'voice rejects unknown keys invalid numbers and permissions before host IO',
      () async {
    final h = Host();
    final s = ThemeVoiceService(
        host: h, hasPermission: (_) => true, isActive: () => true);
    for (final p in <Map<Object?, Object?>>[
      {},
      {'key': 'secret'},
      {'enabled': 'yes'},
      {'timeout': 91},
      {'speed': double.nan},
      {'probability': -1}
    ]) {
      await expectLater(s.update(p), throwsA(code('INVALID_PARAMS')));
    }
    expect(h.loads, 0);
    expect(h.saves, 0);
    await expectLater(
        ThemeVoiceService(
            host: h,
            hasPermission: (_) => false,
            isActive: () => true).getSettings(),
        throwsA(code('PERMISSION_DENIED')));
  });
  test('unsupported voice never invokes platform host', () async {
    final h = Host()..available = false;
    final s = ThemeVoiceService(
        host: h, hasPermission: (_) => true, isActive: () => true);
    expect(await s.getSettings(), {'supported': false});
    await expectLater(
        s.update({'enabled': false}), throwsA(code('UNSUPPORTED_PLATFORM')));
    expect(h.loads, 0);
  });
  test('voice late read and deadline cannot write, host failure hides details',
      () async {
    final h = Host()..gate = Completer<void>();
    var active = true;
    final s = ThemeVoiceService(
        host: h, hasPermission: (_) => true, isActive: () => active);
    final result = s.update({'enabled': false});
    active = false;
    h.gate!.complete();
    await expectLater(result, throwsA(code('THEME_INACTIVE')));
    expect(h.saves, 0);
    active = true;
    await expectLater(s.update({'enabled': false}, deadline: DateTime(2000)),
        throwsA(code('THEME_TIMEOUT')));
    expect(h.saves, 0);
    h.fail = true;
    await expectLater(
        s.update({'enabled': false}), throwsA(code('VOICE_OPERATION_FAILED')));
  });
  test('moments projection and whitelist update use only publish settings',
      () async {
    final writes = <Object?>[];
    final api = LauncherApi(
        localRead: (_) async => {
              'ok': true,
              'settings': {
                'featureEnabled': true,
                'enabled': false,
                'withImage': true,
                'interval': 6,
                'maxPerDay': 2,
                'publishAccount': 'private-account'
              }
            },
        localWrite: (path, body) async {
          writes.add([path, body]);
          return {'ok': true, 'settings': body};
        });
    final s = ThemeMomentsService(
        api: api, hasPermission: (_) => true, isActive: () => true);
    expect(
        (await s.getSettings()).toString(), isNot(contains('private-account')));
    final r = await s.update({'interval': 8, 'maxPerDay': 3});
    expect(r['interval'], 8);
    expect((writes.single as List).first, '/api/moments/publish-settings');
    api.close();
  });
  test('moments rejects private fields and implicit enable with zero writes',
      () async {
    var writes = 0;
    final api = LauncherApi(localWrite: (_, __) async {
      writes++;
      return {'ok': true};
    });
    final s = ThemeMomentsService(
        api: api, hasPermission: (_) => true, isActive: () => true);
    for (final patch in <Map<Object?, Object?>>[
      {},
      {'publishAccount': 'fake'},
      {'enabled': true},
      {'interval': double.infinity},
      {'maxPerDay': 1.5}
    ]) {
      await expectLater(s.update(patch), throwsA(code('INVALID_PARAMS')));
    }
    await expectLater(s.update({'withImage': false}, deadline: DateTime(2000)),
        throwsA(code('THEME_TIMEOUT')));
    expect(writes, 0);
    api.close();
  });
  test('moments missing permission and inactive reject before read', () async {
    var calls = 0;
    final api = LauncherApi(localRead: (_) async {
      calls++;
      return {'ok': true};
    });
    await expectLater(
        ThemeMomentsService(
            api: api,
            hasPermission: (_) => false,
            isActive: () => true).getSettings(),
        throwsA(code('PERMISSION_DENIED')));
    await expectLater(
        ThemeMomentsService(
            api: api,
            hasPermission: (_) => true,
            isActive: () => false).getSettings(),
        throwsA(code('THEME_INACTIVE')));
    expect(calls, 0);
    api.close();
  });
  test('moments late response is reported as timeout', () async {
    final gate = Completer<void>();
    final api = LauncherApi(localWrite: (_, __) async {
      await gate.future;
      return {'ok': true, 'settings': {'interval': 8}};
    });
    final service = ThemeMomentsService(
        api: api, hasPermission: (_) => true, isActive: () => true);
    final result = service.update({'interval': 8},
        deadline: DateTime.now().add(const Duration(milliseconds: 10)));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    gate.complete();
    await expectLater(result, throwsA(code('THEME_TIMEOUT')));
    api.close();
  });
  test('voice timeout during load cannot begin save', () async {
    final h = Host()..gate = Completer<void>();
    final s = ThemeVoiceService(
        host: h, hasPermission: (_) => true, isActive: () => true);
    final result = s.update({'enabled': false},
        deadline: DateTime.now().add(const Duration(milliseconds: 10)));
    final assertion = expectLater(result, throwsA(code('THEME_TIMEOUT')));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    h.gate!.complete();
    await assertion;
    expect(h.saves, 0);
  });
  test(
      'voice choices are fixed projections and selected profile is restored without key changes',
      () async {
    final h = ChoiceHost();
    final service = ThemeVoiceService(
        host: h, hasPermission: (_) => true, isActive: () => true);
    expect((await service.providers()).first.keys,
        containsAll(['id', 'name', 'supported']));
    final models = await service.models(provider: 'other');
    expect(models, [
      {'id': 'model-a', 'name': '选择'}
    ]);
    await service.update({'provider': 'other'});
    final settings = h.saved!['settings'] as Map;
    expect(settings['Provider'], 'other');
    expect(settings['Instructions'], 'target prompt');
    expect(((settings['Profiles'] as Map)['volcengine'] as Map)['ModelVoices'],
        {'standard': 'voice-a'});
    expect(h.saved!['key'], '');
    final prior = h.saves;
    await expectLater(service.update({'provider': 'missing'}),
        throwsA(code('INVALID_PARAMS')));
    await expectLater(
        service.update({'model': 'fake'}), throwsA(code('INVALID_PARAMS')));
    expect(h.saves, prior);
  });
  test(
      'moments content requires independent permission and only projects approved fields',
      () async {
    var reads = 0;
    final api = LauncherApi(localRead: (_) async {
      reads++;
      return {
        'ok': true,
        'snapshot': {
          'items': [
            {
              'id': 'p1',
              'text': '正文',
              'time': '刚刚',
              'nickname': '昵称',
              'account': 'private',
              'image': 'C:/private.png'
            }
          ]
        }
      };
    });
    final denied = ThemeMomentsService(
        api: api,
        hasPermission: (p) => p == 'moments.read',
        isActive: () => true);
    await expectLater(denied.list(), throwsA(code('PERMISSION_DENIED')));
    expect(reads, 0);
    final allowed = ThemeMomentsService(
        api: api,
        hasPermission: (p) => p == 'moments.content.read',
        isActive: () => true);
    expect(await allowed.list(), [
      {'id': 'p1', 'text': '正文', 'time': '刚刚', 'author': '昵称'}
    ]);
    await expectLater(allowed.list(limit: 0), throwsA(code('INVALID_PARAMS')));
    api.close();
  });
  test('moments content formats kernel create_time seconds locally', () async {
    final local = DateTime(2025, 12, 22, 16, 40);
    final seconds = local.millisecondsSinceEpoch ~/ 1000;
    final api = LauncherApi(localRead: (_) async {
      return {
        'ok': true,
        'snapshot': {
          'items': [
            {
              'id': 'p1',
              'text': '正文',
              'create_time': seconds,
              'nickname': '昵称',
              'account': 'private'
            }
          ]
        }
      };
    });
    final allowed = ThemeMomentsService(
        api: api,
        hasPermission: (p) => p == 'moments.content.read',
        isActive: () => true);
    final items = await allowed.list();
    expect(items.single['time'], '2025-12-22 16:40');
    expect(items.single.keys, ['id', 'text', 'time', 'author']);
    api.close();
  });
}
