import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/theme/theme_persona_service.dart';
import 'package:whale_launcher/app/theme/persona_operations.dart';

class _Api extends LauncherApi {
  int reads = 0;
  final writes = <Map<String, dynamic>>[];
  Completer<void>? waiting;
  bool success = true;
  Completer<void>? writeWaiting;

  @override
  Future<Map<String, dynamic>> personPresets() async {
    reads++;
    await waiting?.future;
    return {
      'presets': [
        {'id': 'user:quiet', 'name': '安静', 'customPrompt': 'private text'},
        {'id': 'builtin', 'name': '默认', 'wxid': 'private account'},
        {'name': 'malformed'},
      ],
      'config': {'apiKey': 'private token'},
    };
  }

  @override
  Future<LauncherApiResult> post(String path, Object? body,
      {int? timeoutSeconds}) async {
    expect(path, '/api/persona/preset');
    writes.add(Map<String, dynamic>.from(body! as Map));
    await writeWaiting?.future;
    return LauncherApiResult(ok: success, data: {});
  }
}

void main() {
  late _Api api;
  late ThemePersonaService service;
  late Set<String> permissions;
  late bool active;
  setUp(() {
    api = _Api();
    permissions = {'persona.read', 'persona.write'};
    active = true;
    service = ThemePersonaService(
        api: api, hasPermission: permissions.contains, isActive: () => active);
  });
  tearDown(() => api.close());
  Matcher code(String value) =>
      isA<LauncherApiException>().having((error) => error.code, 'code', value);

  test('list projects labels without persona body or sensitive config',
      () async {
    final result = await service.list();
    expect(result, [
      {'id': 'user:quiet', 'name': '安静'},
      {'id': 'builtin', 'name': '默认'},
    ]);
    expect(result.toString(), isNot(contains('private')));
  });
  test('permission rejection performs no API operations', () async {
    permissions.clear();
    await expectLater(service.list(), throwsA(code('PERMISSION_DENIED')));
    await expectLater(
        service.select('builtin'), throwsA(code('PERMISSION_DENIED')));
    expect(api.reads, 0);
    expect(api.writes, isEmpty);
  });
  test('selection uses existing preset API with id only', () async {
    permissions.remove('persona.read');
    await service.select('user:quiet');
    expect(api.writes, [
      {'id': 'user:quiet'}
    ]);
  });
  test('unknown preset cannot mutate persona', () async {
    await expectLater(
        service.select('unknown'), throwsA(code('INVALID_PARAMS')));
    expect(api.writes, isEmpty);
  });
  test('late preset list cannot write after theme is replaced', () async {
    api.waiting = Completer<void>();
    final pending = service.select('builtin');
    active = false;
    api.waiting!.complete();
    await expectLater(pending, throwsA(code('THEME_INACTIVE')));
    expect(api.writes, isEmpty);
  });
  test('API rejection does not expose its response body', () async {
    api.success = false;
    await expectLater(
        service.select('builtin'), throwsA(code('PERSONA_OPERATION_FAILED')));
  });
  test('queued selection expires before POST and does not invalidate drafts',
      () async {
    final operations = PersonaOperations();
    final gate = Completer<void>();
    final nativeSave = operations.enqueue(() => gate.future);
    service = ThemePersonaService(
        api: api,
        hasPermission: permissions.contains,
        isActive: () => active,
        runSelection: operations.select);
    final selection = service.select('builtin',
        deadline: DateTime.now().add(const Duration(milliseconds: 100)));
    final rejected = expectLater(selection, throwsA(code('THEME_TIMEOUT')));
    await Future<void>.delayed(const Duration(milliseconds: 150));
    gate.complete();
    await nativeSave;
    await rejected;
    expect(api.writes, isEmpty);
    expect(operations.generation, 0);
    await operations.enqueue(() async {});
  });
  test(
      'successful write invalidates old drafts even when theme becomes inactive',
      () async {
    final operations = PersonaOperations();
    api.writeWaiting = Completer<void>();
    service = ThemePersonaService(
        api: api,
        hasPermission: permissions.contains,
        isActive: () => active,
        runSelection: operations.select);
    final selection = service.select('builtin');
    final rejected = expectLater(selection, throwsA(code('THEME_INACTIVE')));
    while (api.writes.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    active = false;
    api.writeWaiting!.complete();
    await rejected;
    expect(operations.generation, 1);
  });
  test('queued selection cannot write after document replacement', () async {
    final operations = PersonaOperations()..sourcePreset = 'old';
    final gate = Completer<void>();
    final nativeSave = operations.enqueue(() => gate.future);
    service = ThemePersonaService(
        api: api,
        hasPermission: permissions.contains,
        isActive: () => active,
        runSelection: operations.select);
    final selection = service.select('builtin');
    final rejected = expectLater(selection, throwsA(code('THEME_INACTIVE')));
    // Let the preset lookup finish while the native save still owns the queue.
    await Future<void>.delayed(Duration.zero);
    expect(api.reads, 1);
    expect(api.writes, isEmpty);
    active = false;
    gate.complete();
    await nativeSave;
    await rejected;
    expect(api.writes, isEmpty);
    expect(operations.generation, 0);
    expect(operations.sourcePreset, 'old');
    active = true;
    await service.select('builtin');
    expect(operations.generation, 1);
  });
  test('failed selection leaves current draft generation usable for retry',
      () async {
    final operations = PersonaOperations()..sourcePreset = 'old';
    service = ThemePersonaService(
        api: api,
        hasPermission: permissions.contains,
        isActive: () => active,
        runSelection: operations.select);
    api.success = false;
    await expectLater(
        service.select('builtin'), throwsA(code('PERSONA_OPERATION_FAILED')));
    expect(operations.generation, 0);
    expect(operations.sourcePreset, 'old');
    api.success = true;
    await service.select('builtin');
    expect(operations.generation, 1);
    expect(operations.sourcePreset, isNull);
  });
}
