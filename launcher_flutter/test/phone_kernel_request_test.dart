import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/platform/phone_kernel_request.dart';

class _Api extends LauncherApi {
  _Api({
    this.offline = false,
    this.getHandler,
    this.postHandler,
    this.bytesHandler,
  });

  bool offline;
  final Future<LauncherApiResult> Function(String path, int timeout)?
      getHandler;
  final Future<LauncherApiResult> Function(
      String path, Object? body, int? timeout)? postHandler;
  Future<Uint8List> Function(
          String path, Map<String, String>? queryParameters, int timeout)?
      bytesHandler;
  final List<(String, int)> getCalls = <(String, int)>[];
  final List<(String, Object?, int?)> postCalls = <(String, Object?, int?)>[];
  final List<(String, Map<String, String>?, int)> byteCalls =
      <(String, Map<String, String>?, int)>[];

  @override
  bool get isOffline => offline;

  @override
  Future<LauncherApiResult> get(
    String path, {
    int timeoutSeconds = 10,
  }) async {
    getCalls.add((path, timeoutSeconds));
    if (getHandler != null) return getHandler!(path, timeoutSeconds);
    return LauncherApiResult(
      ok: true,
      data: <String, dynamic>{'ok': true, 'path': path},
    );
  }

  @override
  Future<LauncherApiResult> post(
    String path,
    Object? body, {
    int? timeoutSeconds,
  }) async {
    postCalls.add((path, body, timeoutSeconds));
    if (postHandler != null) return postHandler!(path, body, timeoutSeconds);
    return const LauncherApiResult(
        ok: true, data: <String, dynamic>{'ok': true});
  }

  @override
  Future<Uint8List> getBytes(
    String path, {
    Map<String, String>? queryParameters,
    int timeoutSeconds = 10,
  }) async {
    byteCalls.add((path, queryParameters, timeoutSeconds));
    if (bytesHandler != null) {
      return bytesHandler!(path, queryParameters, timeoutSeconds);
    }
    return Uint8List(0);
  }
}

void main() {
  test('评论助手允许查询状态和五种受限操作', () async {
    final api = _Api();
    addTearDown(api.close);
    for (final action in [
      'snapshot',
      'settings',
      'check',
      'generate',
      'reply',
      'ignore'
    ]) {
      final result = await handlePhoneKernelRequest(api, {
        'method': action == 'snapshot' ? 'GET' : 'POST',
        'path': '/api/moments/comments/$action',
        if (action != 'snapshot') 'body': {'account': 'test'},
      });
      expect(result['ok'], true);
    }
    expect(api.getCalls.length, 1);
    expect(api.postCalls.length, 5);
    for (final type in ['user', 'group']) {
      final result = await handlePhoneKernelRequest(api, {
        'method': 'GET',
        'path': '/api/wechat/contacts',
        'query': {'q': '小鱼&', 'type': type},
      });
      expect(result['ok'], type == 'user');
    }
    expect(Uri.parse(api.getCalls.last.$1).queryParameters['q'], '小鱼&');
  });

  test('只代理白名单内的内核 GET/POST 并传递固定超时', () async {
    final api = _Api();
    addTearDown(api.close);

    final status = await handlePhoneKernelRequest(
      api,
      <String, dynamic>{'method': 'GET', 'path': '/api/status'},
    );
    expect(status['ok'], true);
    expect((status['data'] as Map<String, dynamic>)['path'], '/api/status');
    expect(api.getCalls.single.$1, '/api/status');
    expect(api.getCalls.single.$2, 4);

    const id = '123e4567-e89b-12d3-a456-426614174000';
    final result = await handlePhoneKernelRequest(
      api,
      <String, dynamic>{
        'method': 'GET',
        'path': '/api/moments/result?id=$id',
      },
    );
    expect(result['ok'], true);
    expect(api.getCalls.last.$1, '/api/moments/result?id=$id');

    final saved = await handlePhoneKernelRequest(
      api,
      <String, dynamic>{
        'method': 'POST',
        'path': '/api/config',
        'body': <String, dynamic>{
          'patch': <String, dynamic>{'group.freeChat': true},
        },
      },
    );
    expect(saved['ok'], true);
    expect(api.postCalls.single.$1, '/api/config');
    expect(api.postCalls.single.$3, 25);
  });

  test('拒绝任意路径、查询、编码绕过和非白名单方法', () async {
    final api = _Api();
    addTearDown(api.close);
    final invalid = <Map<String, dynamic>>[
      <String, dynamic>{'method': 'DELETE', 'path': '/api/status'},
      <String, dynamic>{'method': 'GET', 'path': '/api/config/reset'},
      <String, dynamic>{'method': 'GET', 'path': '/api/status?probe=1'},
      <String, dynamic>{'method': 'GET', 'path': '/api/%73tatus'},
      <String, dynamic>{'method': 'GET', 'path': '/api/../api/status'},
      <String, dynamic>{
        'method': 'GET',
        'path': 'http://127.0.0.1/api/status',
      },
      <String, dynamic>{
        'method': 'GET',
        'path': '/api/status',
        'body': <String, dynamic>{},
      },
      <String, dynamic>{
        'method': 'GET',
        'path': '/api/moments/result?id=not-a-uuid',
      },
      <String, dynamic>{
        'method': 'POST',
        'path': '/api/config/reset',
        'body': <String, dynamic>{},
      },
      <String, dynamic>{
        'method': 'POST',
        'path': '/api/config',
        'body': 'invalid',
      },
      <String, dynamic>{
        'method': 'POST',
        'path': '/api/config',
        'body': <String, dynamic>{},
        'extra': true,
      },
    ];
    for (final payload in invalid) {
      final result = await handlePhoneKernelRequest(api, payload);
      expect(result['ok'], false, reason: '$payload');
      expect(result['code'], 'invalid_request', reason: '$payload');
    }
    expect(api.getCalls, isEmpty);
    expect(api.postCalls, isEmpty);
  });

  test('允许 4 MiB 图片的 base64 上传，拒绝超过 8 MiB 的请求体', () async {
    final api = _Api();
    addTearDown(api.close);
    final image = base64Encode(List<int>.filled(4 * 1024 * 1024, 0));
    final upload = <String, dynamic>{
      'method': 'POST',
      'path': '/api/stickers/upload',
      'body': <String, dynamic>{
        'emotion': 'cute',
        'files': <Map<String, dynamic>>[
          <String, dynamic>{'name': 'a.png', 'data': image},
        ],
      },
    };
    final accepted = await handlePhoneKernelRequest(api, upload);
    expect(accepted['ok'], true);
    expect(api.postCalls, hasLength(1));

    final oversized = await handlePhoneKernelRequest(
      api,
      <String, dynamic>{
        'method': 'POST',
        'path': '/api/stickers/upload',
        'body': <String, dynamic>{
          'data': 'x' * (phoneKernelRequestBodyLimit + 1),
        },
      },
    );
    expect(oversized['ok'], false);
    expect(oversized['code'], 'too_large');
    expect(api.postCalls, hasLength(1));
  });

  test('表情预览使用独立 query 白名单、getBytes 和严格图片校验', () async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final api = _Api(
        bytesHandler: (path, query, timeout) async => Uint8List.fromList(png));
    addTearDown(api.close);
    final result = await handlePhoneKernelRequest(
      api,
      <String, dynamic>{
        'method': 'GET',
        'path': '/api/stickers/image',
        'query': <String, dynamic>{'emotion': 'cute', 'name': 'a.png'},
      },
    );
    expect(result['ok'], true);
    final data = result['data'] as Map<String, dynamic>;
    expect(data['contentType'], 'image/png');
    expect(data['bytes'], png.length);
    expect(base64Decode(data['data'] as String), png);
    expect(api.byteCalls.single.$1, '/api/stickers/image');
    expect(api.byteCalls.single.$2,
        <String, String>{'emotion': 'cute', 'name': 'a.png'});
    expect(api.byteCalls.single.$3, 8);

    for (final payload in <Map<String, dynamic>>[
      <String, dynamic>{
        'method': 'GET',
        'path': '/api/stickers/image',
        'query': <String, dynamic>{'emotion': 'cute'},
      },
      <String, dynamic>{
        'method': 'GET',
        'path': '/api/stickers/image',
        'query': <String, dynamic>{
          'emotion': 'cute',
          'name': 'a.png',
          'extra': 'x',
        },
      },
      <String, dynamic>{
        'method': 'GET',
        'path': '/api/stickers/image',
        'query': <String, dynamic>{'emotion': '', 'name': 'a.png'},
      },
      <String, dynamic>{
        'method': 'GET',
        'path': '/api/stickers/image',
        'query': <String, dynamic>{
          'emotion': 'cute',
          'name': 'bad\u0000name',
        },
      },
      <String, dynamic>{
        'method': 'GET',
        'path': '/api/status',
        'query': <String, dynamic>{'emotion': 'cute', 'name': 'a.png'},
      },
      <String, dynamic>{
        'method': 'GET',
        'path': '/api/stickers/image',
        'query': <String, dynamic>{'emotion': 'cute', 'name': 'a.png'},
        'body': <String, dynamic>{},
      },
    ]) {
      final rejected = await handlePhoneKernelRequest(api, payload);
      expect(rejected['ok'], false, reason: '$payload');
      expect(rejected['code'], 'invalid_request', reason: '$payload');
    }

    final invalidBytes = _Api(
      bytesHandler: (path, query, timeout) async =>
          Uint8List.fromList(utf8.encode('not an image')),
    );
    addTearDown(invalidBytes.close);
    final notImage = await handlePhoneKernelRequest(
      invalidBytes,
      <String, dynamic>{
        'method': 'GET',
        'path': '/api/stickers/image',
        'query': <String, dynamic>{'emotion': 'cute', 'name': 'a.png'},
      },
    );
    expect(notImage['ok'], false);
    expect(notImage['code'], 'not_found');

    final oversized = _Api(
      bytesHandler: (path, query, timeout) async =>
          Uint8List(phoneKernelImageByteLimit + 1),
    );
    addTearDown(oversized.close);
    final tooLarge = await handlePhoneKernelRequest(
      oversized,
      <String, dynamic>{
        'method': 'GET',
        'path': '/api/stickers/image',
        'query': <String, dynamic>{'emotion': 'cute', 'name': 'a.png'},
      },
    );
    expect(tooLarge['ok'], false);
    expect(tooLarge['code'], 'too_large');
  });

  test('离线与失败只返回结构化结果，不重放请求', () async {
    final offline = _Api(
      offline: true,
      getHandler: (path, timeout) async => LauncherApiResult(
        ok: true,
        data: <String, dynamic>{'ok': true, 'path': path},
      ),
      postHandler: (path, body, timeout) async => const LauncherApiResult(
          ok: true, data: <String, dynamic>{'ok': true}),
    );
    addTearDown(offline.close);
    final status = await handlePhoneKernelRequest(
      offline,
      <String, dynamic>{'method': 'GET', 'path': '/api/status'},
    );
    expect(status['ok'], false);
    expect(status['code'], 'offline');

    final config = await handlePhoneKernelRequest(
      offline,
      <String, dynamic>{'method': 'GET', 'path': '/api/config'},
    );
    expect(config['ok'], true);
    expect(config['offline'], true);

    final saved = await handlePhoneKernelRequest(
      offline,
      <String, dynamic>{
        'method': 'POST',
        'path': '/api/config',
        'body': <String, dynamic>{
          'patch': <String, dynamic>{'group.freeChat': true},
        },
      },
    );
    expect(saved['ok'], true);
    expect(saved['offline'], true);
    expect(offline.getCalls, hasLength(2));
    expect(offline.postCalls, hasLength(1));

    final failing = _Api(
      getHandler: (path, timeout) async =>
          throw const LauncherApiException('离线', code: 'refused'),
      postHandler: (path, body, timeout) async =>
          throw const LauncherApiException('超时', code: 'timeout'),
    );
    addTearDown(failing.close);
    final refused = await handlePhoneKernelRequest(
      failing,
      <String, dynamic>{'method': 'GET', 'path': '/api/status'},
    );
    expect(refused['code'], 'offline');
    final timeout = await handlePhoneKernelRequest(
      failing,
      <String, dynamic>{
        'method': 'POST',
        'path': '/api/config',
        'body': <String, dynamic>{
          'patch': <String, dynamic>{'group.freeChat': false},
        },
      },
    );
    expect(timeout['code'], 'timeout');
    expect(failing.postCalls, hasLength(1));
  });
}
