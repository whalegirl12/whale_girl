import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/theme/theme_bridge.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';

LauncherThemePackage themeWith(List<String> permissions) => LauncherThemePackage(
      schema: 1,
      id: 'reminder-test',
      name: 'Reminder Test',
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
      metadata: {'permissions': permissions},
    );

void main() {
  test('reminder writes require permission and a successful host confirmation',
      () async {
    final directory = await Directory.systemTemp.createTemp('theme-reminder-');
    final writes = <Map<String, dynamic>>[];
    var confirmations = 0;
    final api = LauncherApi(
      localRead: (path) async => path == '/api/reminders'
          ? {'ok': true, 'items': [
              {'id': 'r1', 'wxid': 'peer', 'text': '开会', 'dueAt': 123, 'status': 'pending'},
              {'id': 'r2', 'wxid': 'peer2', 'name': 'private', 'error': 'private'},
              {'id': 'r3', 'chatId': {'secret': true}, 'wxid': 'peer3', 'dueAt': double.nan},
            ]}
          : null,
      localWrite: (path, body) async {
        writes.add({'path': path, 'body': body});
        if (path == '/api/reminders/create') {
          return {'ok': true,
            'item': {'id': 'r-created', 'dueAt': body is Map ? body['at'] : null,
              'status': 'pending', 'wxid': 'must-not-leak'}};
        }
        return {'ok': true};
      },
    );
    final controller = LauncherAppController(
        platform: LauncherPlatform(directory.path), api: api);
    final denied = ThemeBridge(controller,
        initializationPackage: themeWith(const ['reminders.read']),
        isActive: () => true,
        openNative: (_) {},
        confirmReminderOperation: (_, __) async {
          confirmations++;
          return true;
        });
    final allowed = ThemeBridge(controller,
        initializationPackage: themeWith(const ['reminders.read', 'reminders.write']),
        isActive: () => true,
        openNative: (_) {},
        confirmReminderOperation: (_, __) async {
          confirmations++;
          return false;
        });
    final approved = ThemeBridge(controller,
        initializationPackage: themeWith(const ['reminders.write']),
        isActive: () => true,
        openNative: (_) {},
        confirmReminderOperation: (_, __) async => true);
    addTearDown(() {
      denied.dispose();
      allowed.dispose();
      approved.dispose();
      controller.dispose();
      directory.deleteSync(recursive: true);
    });

    final list = await denied.callAsync({
      'method': 'reminders.list',
      'params': <String, Object?>{},
    });
    expect(list['ok'], true);
    expect(list['result'], [
      {'id': 'r1', 'chatId': 'peer', 'text': '开会', 'dueAt': 123, 'status': 'pending'},
      {'id': 'r2', 'chatId': 'peer2'},
      {'id': 'r3', 'chatId': 'peer3'},
    ]);
    final unauthorized = await denied.callAsync({'method': 'reminders.create', 'params': {
      'chatId': 'peer', 'text': '开会', 'dueAt': DateTime.now().millisecondsSinceEpoch + 60000,
    }});
    expect(unauthorized['error'], {'code': 'PERMISSION_DENIED'});
    final cancelled = await allowed.callAsync({'method': 'reminders.create', 'params': {
      'chatId': 'peer', 'text': '开会', 'dueAt': DateTime.now().millisecondsSinceEpoch + 60000,
    }});
    expect(cancelled['error'], {'code': 'PERMISSION_DENIED'});
    expect(confirmations, 1);
    expect(writes, isEmpty);
    final dueAt = DateTime.now().millisecondsSinceEpoch + 120000;
    final created = await approved.callAsync({'method': 'reminders.create', 'params': {
      'chatId': 'peer', 'text': '开会', 'dueAt': dueAt, 'chatType': 'group',
    }});
    expect(created['result'], {'id': 'r-created', 'dueAt': dueAt, 'status': 'pending'});
    expect(writes, [
      {'path': '/api/reminders/create', 'body': {
        'chatId': 'peer', 'text': '开会', 'at': dueAt, 'chatType': 'group',
      }}
    ]);
    final removed = await approved.callAsync({'method': 'reminders.cancel', 'params': {
      'id': 'r-created',
    }});
    expect(removed['ok'], true);
    expect(writes.last, {'path': '/api/reminders/cancel', 'body': {'id': 'r-created'}});
  });

  test('invalid or expired reminder times are rejected before confirmation',
      () async {
    final directory = await Directory.systemTemp.createTemp('theme-reminder-invalid-');
    var confirmations = 0;
    final controller = LauncherAppController(
        platform: LauncherPlatform(directory.path),
        api: LauncherApi(localWrite: (path, body) async => {'ok': true}));
    final bridge = ThemeBridge(controller,
        initializationPackage: themeWith(const ['reminders.write']),
        isActive: () => true,
        openNative: (_) {},
        confirmReminderOperation: (_, __) async {
          confirmations++;
          return true;
        });
    addTearDown(() {
      bridge.dispose();
      controller.dispose();
      directory.deleteSync(recursive: true);
    });
    final result = await bridge.callAsync({'method': 'reminders.create', 'params': {
      'chatId': 'peer', 'text': '过期', 'dueAt': DateTime.now().millisecondsSinceEpoch - 1,
    }});
    expect(result['error'], {'code': 'INVALID_PARAMS'});
    expect(confirmations, 0);
    for (final params in [
      {'chatId': 'peer\nother', 'text': '测试', 'dueAt': DateTime.now().millisecondsSinceEpoch + 60000},
      {'chatId': 'peer', 'text': '测试', 'dueAt': 8640000000000001},
      {'chatId': 'peer', 'text': '测试', 'dueAt': double.infinity},
      {'chatId': 'peer', 'text': '测试', 'dueAt': DateTime.now().millisecondsSinceEpoch + 60000, 'extra': true},
    ]) {
      final rejected = await bridge.callAsync({'method': 'reminders.create', 'params': params});
      expect(rejected['error'], {'code': 'INVALID_PARAMS'});
    }
    final rejectedCancel = await bridge.callAsync({'method': 'reminders.cancel', 'params': {'id': 'id\nother'}});
    expect(rejectedCancel['error'], {'code': 'INVALID_PARAMS'});
    expect(confirmations, 0);
  });

  test('inactive candidate, permission and busy state never write reminders', () async {
    final directory = await Directory.systemTemp.createTemp('theme-reminder-boundary-');
    var writes = 0;
    var active = true;
    final controller = LauncherAppController(
        platform: LauncherPlatform(directory.path),
        api: LauncherApi(localWrite: (_, __) async { writes++; return {'ok': false}; }));
    final bridge = ThemeBridge(controller,
        initializationPackage: themeWith(const ['reminders.write']),
        isActive: () => active, openNative: (_) {},
        confirmReminderOperation: (_, __) async { active = false; return true; });
    final candidate = ThemeBridge(controller,
        initializationPackage: themeWith(const ['reminders.read', 'reminders.write']),
        initializationOnly: true,
        isActive: () => true, openNative: (_) {},
        confirmReminderOperation: (_, __) async => true);
    addTearDown(() {
      bridge.dispose(); candidate.dispose(); controller.dispose();
      directory.deleteSync(recursive: true);
    });
    expect((await bridge.callAsync({'method': 'reminders.list', 'params': <String, Object?>{}}))['error'],
        {'code': 'PERMISSION_DENIED'});
    expect((await candidate.callAsync({'method': 'reminders.list', 'params': <String, Object?>{}}))['error'],
        {'code': 'METHOD_NOT_ALLOWED'});
    final request = {'method': 'reminders.cancel', 'params': {'id': 'r1'}};
    expect(controller.acquireThemeRuntimeOperation(), true);
    expect((await bridge.callAsync(request))['error'], {'code': 'BUSY'});
    controller.releaseThemeRuntimeOperation();
    expect((await bridge.callAsync(request))['error'], {'code': 'THEME_INACTIVE'});
    expect(writes, 0);
    active = true;
    expect(controller.acquireThemeRuntimeOperation(), true);
    controller.releaseThemeRuntimeOperation();
  });

  test('reminder backend failure or malformed creation result cannot report success', () async {
    final directory = await Directory.systemTemp.createTemp('theme-reminder-errors-');
    var successfulResponse = false;
    final controller = LauncherAppController(
        platform: LauncherPlatform(directory.path),
        api: LauncherApi(localWrite: (_, __) async => successfulResponse
            ? {'ok': true, 'item': {'id': 'r1', 'dueAt': double.infinity, 'status': 'pending'}}
            : {'ok': false, 'error': 'private backend detail'}));
    final bridge = ThemeBridge(controller,
        initializationPackage: themeWith(const ['reminders.write']),
        isActive: () => true, openNative: (_) {},
        confirmReminderOperation: (_, __) async => true);
    addTearDown(() {
      bridge.dispose(); controller.dispose(); directory.deleteSync(recursive: true);
    });
    final params = {'chatId': 'peer', 'text': '提醒', 'dueAt': DateTime.now().millisecondsSinceEpoch + 60000};
    expect(await bridge.callAsync({'method': 'reminders.create', 'params': params}),
        {'ok': false, 'error': {'code': 'REMINDERS_OPERATION_FAILED'}});
    expect(await bridge.callAsync({'method': 'reminders.cancel', 'params': {'id': 'r1'}}),
        {'ok': false, 'error': {'code': 'REMINDERS_OPERATION_FAILED'}});
    successfulResponse = true;
    expect(await bridge.callAsync({'method': 'reminders.create', 'params': params}),
        {'ok': false, 'error': {'code': 'REMINDERS_OPERATION_FAILED'}});
  });
}
