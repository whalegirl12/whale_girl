import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/theme/theme_persona_editor_service.dart';
import 'package:whale_launcher/data/theme/theme_bridge_status_service.dart';
import 'package:whale_launcher/data/theme/theme_reminder_rules_service.dart';

Matcher code(String value) =>
    isA<LauncherApiException>().having((e) => e.code, 'code', value);
void main() {
  test('persona fixed projection and expected-source guarded writes', () async {
    final writes = <Object?>[];
    var source = 'one';
    final api = LauncherApi(
        localRead: (_) async => {
              'ok': true,
              'persona': {
                'name': 'Test',
                'sourcePreset': source,
                'age': 23,
                'customPrompt': 'body',
                'ownerName': 'private',
                'wxid': 'private',
                'path': 'private'
              }
            },
        localWrite: (path, body) async {
          writes.add(body);
          return {'ok': true};
        });
    final service = ThemePersonaEditorService(
        api: api,
        hasPermission: (_) => true,
        isActive: () => true,
        runWrite: (action) => action());
    final value = await service.get();
    expect(value.keys.toSet(), {'name', 'sourcePreset', 'age', 'customPrompt'});
    await service.update({'name': 'Updated'}, expectedSourcePreset: 'one');
    expect(writes, [
      {'name': 'Updated'}
    ]);
    source = 'two';
    await expectLater(
        service.update({'name': 'Old'}, expectedSourcePreset: 'one'),
        throwsA(code('PERSONA_CONFLICT')));
    expect(writes.length, 1);
    for (final patch in <Map<String, Object?>>[
      {'ownerName': 'bad'},
      {'age': 1.5},
      {'emojiChance': double.nan},
      {'customPrompt': 'x' * 24001},
      {}
    ]) {
      await expectLater(service.update(patch, expectedSourcePreset: 'two'),
          throwsA(code('INVALID_PARAMS')));
    }
    await expectLater(
        service.update({'name': 'Late'},
            expectedSourcePreset: 'two', deadline: DateTime(2000)),
        throwsA(code('THEME_TIMEOUT')));
    api.close();
  });
  test('persona requires separate body permission and checks queued activity',
      () async {
    var allowed = false, active = true;
    var writes = 0;
    final gate = Completer<void>();
    final api = LauncherApi(
        localRead: (_) async => {
              'ok': true,
              'persona': {'sourcePreset': 'one'}
            },
        localWrite: (_, __) async {
          writes++;
          return {'ok': true};
        });
    final service = ThemePersonaEditorService(
        api: api,
        hasPermission: (_) => allowed,
        isActive: () => active,
        runWrite: (action) async {
          await gate.future;
          await action();
        });
    await expectLater(service.get(), throwsA(code('PERMISSION_DENIED')));
    allowed = true;
    final pending =
        service.update({'name': 'Draft'}, expectedSourcePreset: 'one');
    active = false;
    gate.complete();
    await expectLater(pending, throwsA(code('THEME_INACTIVE')));
    expect(writes, 0);
    api.close();
  });
  test('bridge snapshot exposes flags without account and error content',
      () async {
    final service = ThemeBridgeStatusService(
        readSnapshot: () => const LauncherRuntimeSnapshot(
            bridgeOnline: true,
            verifiedWechatAccount: 'secret',
            wechatWindow: 'secret',
            wechatAccountIssue: 'secret',
            bridgeLastSeenSeconds: -20),
        hasPermission: (_) => true,
        isActive: () => true);
    final value = await service.getStatus();
    expect(value, {
      'connected': true,
      'wechatConnected': false,
      'uiaReady': false,
      'listenerReady': false,
      'lastSeenSeconds': -1,
      'accountIssue': true
    });
    expect(value.toString(), isNot(contains('secret')));
  });
  test('bridge checks permission and stale async snapshot', () async {
    var active = true, allowed = false;
    final gate = Completer<LauncherRuntimeSnapshot>();
    final service = ThemeBridgeStatusService(
        readSnapshot: () => gate.future,
        hasPermission: (_) => allowed,
        isActive: () => active);
    await expectLater(service.getStatus(), throwsA(code('PERMISSION_DENIED')));
    allowed = true;
    final pending = service.getStatus();
    active = false;
    gate.complete(const LauncherRuntimeSnapshot());
    await expectLater(pending, throwsA(code('THEME_INACTIVE')));
  });
  test('reminder rule projection and whitelist-only patch', () async {
    final writes = <Object?>[];
    final api = LauncherApi(
        localRead: (_) async => {
              'ok': true,
              'config': {
                'reminder': {
                  'enabled': true,
                  'maxPerDay': 4,
                  'quietAfterMinutes': 15,
                  'token': 'private'
                },
                'apiKey': 'private'
              }
            },
        localWrite: (_, body) async {
          writes.add(body);
          return {'ok': true};
        });
    final service = ThemeReminderRulesService(
        api: api, hasPermission: (_) => true, isActive: () => true);
    expect(await service.get(),
        {'enabled': true, 'maxPerDay': 4, 'quietAfterMinutes': 15});
    await service.update({'enabled': false, 'maxPerDay': 5});
    expect(writes, [
      {
        'patch': {'reminder.enabled': false, 'reminder.maxPerDay': 5}
      }
    ]);
    for (final patch in <Map<String, Object?>>[
      {'token': 'bad'},
      {'maxPerDay': -1},
      {'quietAfterMinutes': 1.5},
      {'enabled': 1},
      {}
    ]) {
      await expectLater(service.update(patch), throwsA(code('INVALID_PARAMS')));
    }
    expect(writes.length, 1);
    api.close();
  });
  test('rules deny undeclared access before any request', () async {
    var reads = 0;
    final api = LauncherApi(localRead: (_) async {
      reads++;
      return {'ok': true};
    });
    final service = ThemeReminderRulesService(
        api: api, hasPermission: (_) => false, isActive: () => true);
    await expectLater(service.get(), throwsA(code('PERMISSION_DENIED')));
    await expectLater(
        service.update({'enabled': true}), throwsA(code('PERMISSION_DENIED')));
    expect(reads, 0);
    api.close();
  });
}
