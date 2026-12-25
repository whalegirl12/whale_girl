import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/theme/theme_sticker_service.dart';

class _Api extends LauncherApi {
  int reads = 0;
  final writes = <Map<String, Object?>>[];
  Completer<void>? waiting;
  bool failRead = false;
  bool failWrite = false;
  Map<String, dynamic> payload = {
    'ok': true,
    'enabled': true,
    'dir': r'C:\private\stickers',
    'testChat': 'private account',
    'config': {'apiKey': 'private key'},
    'emotions': [
      {
        'key': 'happy',
        'label': '开心',
        'count': 99,
        'items': [
          {
            'id': 'happy/one.png',
            'name': 'one.png',
            'path': r'C:\private\one.png',
            'hash': 'private hash',
            'metadata': {
              'emotion': ['开心'],
              'intent': ['鼓励'],
              'tone': ['开心'],
              'keywords': ['加油'],
              'summary': 'private summary',
              'meaning': 'private meaning',
              'visibleText': ['private picture text'],
              'vector': [1, 2],
            }
          },
          {
            'id': 'happy/two.gif',
            'metadata': {
              'keywords': ['笑']
            }
          },
        ]
      },
      {
        'key': 'x:自定义',
        'label': '自定义',
        'items': [
          {'id': '自定义/a.png'}
        ]
      },
      {
        'key': 'pack:demo',
        'label': '主题表情',
        'items': [
          {'id': 'pack:demo/images/a.webp'}
        ]
      },
    ],
  };

  @override
  Future<LauncherStickerStatus> stickersStatus() async {
    reads++;
    await waiting?.future;
    if (failRead) throw const LauncherApiException('private backend detail');
    return LauncherStickerStatus(data: payload, online: true);
  }

  @override
  Future<LauncherApiResult> post(String path, Object? body,
      {int? timeoutSeconds}) async {
    writes.add({'path': path, 'body': body});
    await waiting?.future;
    return LauncherApiResult(
        ok: !failWrite, data: {'error': 'private backend detail'});
  }
}

void main() {
  late _Api api;
  late ThemeStickerService service;
  late Set<String> permissions;
  late bool active;
  Matcher code(String value) =>
      isA<LauncherApiException>().having((error) => error.code, 'code', value);
  setUp(() {
    api = _Api();
    active = true;
    permissions = {'stickers.read', 'stickers.write'};
    service = ThemeStickerService(
        api: api, hasPermission: permissions.contains, isActive: () => active);
  });
  tearDown(() => api.close());

  test('status counts safe items and exposes category fields only', () async {
    final result = await service.getStatus();
    expect(result, {
      'enabled': true,
      'total': 4,
      'categories': [
        {'id': 'happy', 'label': '开心', 'count': 2},
        {'id': 'x:自定义', 'label': '自定义', 'count': 1},
        {'id': 'pack:demo', 'label': '主题表情', 'count': 1},
      ]
    });
    expect(result.toString(), isNot(contains('private')));
    expect(() => result['total'] = 0, throwsUnsupportedError);
  });

  test('list exposes logical ids, category labels and bounded tags only',
      () async {
    final result = await service.list(limit: 1, category: 'happy');
    expect(result, [
      {
        'id': 'happy/one.png',
        'category': 'happy',
        'label': '开心',
        'tags': ['开心', '鼓励', '加油']
      }
    ]);
    expect(result.toString(), isNot(contains('private')));
    expect(() => result.first['path'] = 'changed', throwsUnsupportedError);
    expect(() => (result.first['tags'] as List).add('changed'),
        throwsUnsupportedError);
    expect(await service.list(category: 'missing'), isEmpty);
  });

  test('malformed entries and absolute paths never cross the projection',
      () async {
    api.payload['emotions'] = [
      {
        'key': r'C:\private\folder',
        'label': 'bad',
        'items': [
          {'id': 'ok.png'}
        ]
      },
      {
        'key': '/private/folder',
        'label': 'bad',
        'items': [
          {'id': 'ok.png'}
        ]
      },
      {
        'key': 'happy',
        'label': r'C:\private\label',
        'items': [
          {'id': r'C:\private\one.png'},
          {'id': '/private/two.png'},
          {'id': '../private.png'},
          {'id': 'happy/../private.png'},
          {
            'id': {'secret': true}
          },
          {
            'id': 'happy/safe.png',
            'metadata': {
              'emotion': [
                r'C:\private\tag',
                '/private/tag',
                '安全',
                <String, Object?>{}
              ]
            }
          },
        ]
      },
      {'key': 'broken', 'items': 'invalid'},
      {
        'key': {'secret': true},
        'items': <Object?>[]
      },
    ];
    expect(await service.list(), [
      {
        'id': 'happy/safe.png',
        'category': 'happy',
        'label': 'happy',
        'tags': ['安全']
      }
    ]);
    expect((await service.getStatus())['total'], 1);
  });

  test('permission and inactive rejection perform no API calls', () async {
    permissions.clear();
    await expectLater(service.getStatus(), throwsA(code('PERMISSION_DENIED')));
    await expectLater(service.list(), throwsA(code('PERMISSION_DENIED')));
    await expectLater(service.rescan(), throwsA(code('PERMISSION_DENIED')));
    active = false;
    await expectLater(service.getStatus(), throwsA(code('THEME_INACTIVE')));
    expect(api.reads, 0);
    expect(api.writes, isEmpty);
  });

  test('invalid filters reject before API read', () async {
    for (final limit in [0, 101]) {
      await expectLater(
          service.list(limit: limit), throwsA(code('INVALID_PARAMS')));
    }
    for (final category in ['', '../bad', r'C:\private', '/private']) {
      await expectLater(
          service.list(category: category), throwsA(code('INVALID_PARAMS')));
    }
    expect(api.reads, 0);
  });

  test('rescan uses only the rescan route and needs no read permission',
      () async {
    permissions.remove('stickers.read');
    await service.rescan();
    expect(api.writes, [
      {'path': '/api/stickers/rescan', 'body': <String, Object?>{}}
    ]);
    expect(api.reads, 0);
  });

  test('late responses reject replaced themes and revoked permission',
      () async {
    api.waiting = Completer<void>();
    final pending = service.list();
    active = false;
    api.waiting!.complete();
    await expectLater(pending, throwsA(code('THEME_INACTIVE')));
    active = true;
    api.waiting = Completer<void>();
    final rescan = service.rescan();
    permissions.remove('stickers.write');
    api.waiting!.complete();
    await expectLater(rescan, throwsA(code('PERMISSION_DENIED')));
  });

  test('backend failures expose a fixed error code without backend details',
      () async {
    api.failRead = true;
    await expectLater(
        service.getStatus(), throwsA(code('STICKERS_OPERATION_FAILED')));
    api.failRead = false;
    api.payload = {'ok': true, 'emotions': 'invalid'};
    await expectLater(
        service.list(), throwsA(code('STICKERS_OPERATION_FAILED')));
    api.failWrite = true;
    await expectLater(
        service.rescan(), throwsA(code('STICKERS_OPERATION_FAILED')));
  });
}
