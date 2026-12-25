import 'dart:convert';

import '../data/api/launcher_api.dart';

const int phoneKernelRequestBodyLimit = 8 * 1024 * 1024;
const int phoneKernelImageByteLimit = 8 * 1024 * 1024;

const Set<String> _getPaths = <String>{
  '/api/status',
  '/api/features',
  '/api/persona',
  '/api/persona/presets',
  '/api/config',
  '/api/settings',
  '/api/wechat/accounts',
  '/api/wechat/contacts',
  '/api/reminders',
  '/api/diary',
  '/api/moments/settings',
  '/api/moments/publish-settings',
  '/api/moments/latest',
  '/api/moments/comments/snapshot',
  '/api/stickers/status',
};

const Set<String> _postPaths = <String>{
  '/api/config',
  '/api/features',
  '/api/persona',
  '/api/persona/preset',
  '/api/persona/preset/save',
  '/api/persona/preset/rename',
  '/api/persona/preset/delete',
  '/api/settings',
  '/api/wechat/accounts/refresh',
  '/api/wechat/account',
  '/api/reminders/cancel',
  '/api/diary/generate',
  '/api/moments/settings',
  '/api/moments/publish-settings',
  '/api/moments/publish-test',
  '/api/moments/read',
  '/api/moments/action',
  '/api/moments/comments/settings',
  '/api/moments/comments/check',
  '/api/moments/comments/generate',
  '/api/moments/comments/reply',
  '/api/moments/comments/ignore',
  '/api/stickers/upload',
  '/api/stickers/test',
  '/api/stickers/category',
  '/api/stickers/delete',
  '/api/stickers/import-presets',
};

const Set<String> _offlineReads = <String>{
  '/api/config',
  '/api/persona',
  '/api/persona/presets',
  '/api/features',
  '/api/settings',
  '/api/reminders',
  '/api/moments/settings',
  '/api/moments/publish-settings',
};

final RegExp _uuid = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);
final RegExp _controlChars = RegExp(r'[\x00-\x1f]');

bool _stickerField(Object? value, int max) =>
    value is String &&
    value.isNotEmpty &&
    value.length <= max &&
    !_controlChars.hasMatch(value);

String _imageContentType(List<int> bytes) {
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4e &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0d &&
      bytes[5] == 0x0a &&
      bytes[6] == 0x1a &&
      bytes[7] == 0x0a) {
    return 'image/png';
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xff &&
      bytes[1] == 0xd8 &&
      bytes[2] == 0xff) {
    return 'image/jpeg';
  }
  if (bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38 &&
      (bytes[4] == 0x37 || bytes[4] == 0x39) &&
      bytes[5] == 0x61) {
    return 'image/gif';
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return 'image/webp';
  }
  return '';
}

Map<String, dynamic> _failure(String code, String error) =>
    <String, dynamic>{'ok': false, 'code': code, 'error': error};

Map<String, dynamic> _fromException(LauncherApiException error) {
  final code = switch (error.code) {
    'refused' || 'local' => 'offline',
    'timeout' => 'timeout',
    _ => 'unavailable',
  };
  final message = error.message.trim();
  return _failure(code, message.isEmpty ? '鲸鲸内核请求失败，请稍后重试。' : message);
}

Future<Map<String, dynamic>> _handleImageRequest(
  LauncherApi api,
  Map<String, dynamic> payload,
) async {
  final query = payload['query'];
  if (payload['method'] != 'GET' ||
      payload['path'] != '/api/stickers/image' ||
      payload.containsKey('body') ||
      payload.length != 3 ||
      query is! Map<String, dynamic> ||
      query.length != 2 ||
      !query.containsKey('emotion') ||
      !query.containsKey('name')) {
    return _failure('invalid_request', '这个内核操作不允许。');
  }
  final emotion = query['emotion'];
  final name = query['name'];
  if (emotion is! String ||
      name is! String ||
      !_stickerField(emotion, 80) ||
      !_stickerField(name, 420)) {
    return _failure('invalid_request', '表情包无效。');
  }
  try {
    final bytes = await api.getBytes(
      '/api/stickers/image',
      queryParameters: <String, String>{'emotion': emotion, 'name': name},
      timeoutSeconds: 8,
    );
    if (bytes.isEmpty) {
      return _failure('not_found', '表情包图片不可用。');
    }
    if (bytes.length > phoneKernelImageByteLimit) {
      return _failure('too_large', '图片超过手机预览上限。');
    }
    final contentType = _imageContentType(bytes);
    if (contentType.isEmpty) {
      return _failure('not_found', '表情包图片不可用。');
    }
    return <String, dynamic>{
      'ok': true,
      'data': <String, dynamic>{
        'data': base64Encode(bytes),
        'bytes': bytes.length,
        'contentType': contentType,
      },
    };
  } on LauncherApiException catch (error) {
    if (error.code == 'http') {
      return _failure('not_found', '表情包图片不可用。');
    }
    return _fromException(error);
  }
}

/// 启动器为手机控制台代理白名单内的内核 JSON GET/POST。
Future<Map<String, dynamic>> handlePhoneKernelRequest(
  LauncherApi api,
  Map<String, dynamic> payload,
) async {
  if (payload.keys.any((key) =>
      key != 'method' && key != 'path' && key != 'body' && key != 'query')) {
    return _failure('invalid_request', '这个内核操作不允许。');
  }
  final method = payload['method'];
  final rawPath = payload['path'];
  if ((method != 'GET' && method != 'POST') ||
      rawPath is! String ||
      rawPath.length > 2048 ||
      !rawPath.startsWith('/api/') ||
      rawPath.contains('\\') ||
      rawPath.contains('\u0000') ||
      rawPath.contains('#') ||
      rawPath.contains('//') ||
      rawPath.contains('%') ||
      rawPath.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
    return _failure('invalid_request', '这个内核操作不允许。');
  }
  final queryIndex = rawPath.indexOf('?');
  final pathOnly = queryIndex < 0 ? rawPath : rawPath.substring(0, queryIndex);
  if (pathOnly == '/api/stickers/image') {
    return _handleImageRequest(api, payload);
  }
  var target = rawPath;
  if (pathOnly == '/api/wechat/contacts') {
    final query = payload['query'];
    if (method != 'GET' ||
        queryIndex >= 0 ||
        query is! Map ||
        query.length != 2 ||
        query['type'] != 'user' ||
        query['q'] is! String) {
      return _failure('invalid_request', '联系人筛选条件无效。');
    }
    final q = query['q'] as String;
    if (q.length > 80 || _controlChars.hasMatch(q)) {
      return _failure('invalid_request', '联系人搜索内容无效。');
    }
    target = Uri(path: pathOnly, queryParameters: {'q': q, 'type': 'user'})
        .toString();
  } else if (payload.containsKey('query')) {
    return _failure('invalid_request', '这个内核操作不允许。');
  }

  if (method == 'GET') {
    if (payload.containsKey('body') ||
        !_getPaths.contains(pathOnly) && pathOnly != '/api/moments/result') {
      return _failure('invalid_request', '这个内核操作不允许。');
    }
    if (pathOnly == '/api/moments/result') {
      final uri = Uri.tryParse(rawPath);
      final id = uri?.queryParameters['id'];
      if (uri == null ||
          uri.path != pathOnly ||
          uri.queryParameters.length != 1 ||
          id == null ||
          !_uuid.hasMatch(id)) {
        return _failure('invalid_request', '任务编号无效。');
      }
    } else if (queryIndex >= 0) {
      return _failure('invalid_request', '这个内核操作不允许。');
    }
    try {
      final result = await api.get(target, timeoutSeconds: 4);
      if (!result.ok) {
        return _failure('rejected', result.error ?? '鲸鲸内核拒绝了请求。');
      }
      if (api.isOffline) {
        if (!_offlineReads.contains(pathOnly)) {
          return _failure('offline', '鲸鲸内核未运行。');
        }
        return <String, dynamic>{
          'ok': true,
          'data': result.data,
          'offline': true,
        };
      }
      return <String, dynamic>{'ok': true, 'data': result.data};
    } on LauncherApiException catch (error) {
      return _fromException(error);
    }
  }

  if (!_postPaths.contains(pathOnly) || queryIndex >= 0) {
    return _failure('invalid_request', '这个内核操作不允许。');
  }
  final body = payload['body'];
  if (body is! Map<String, dynamic>) {
    return _failure('invalid_request', '请求内容无效。');
  }
  int bodyBytes;
  try {
    bodyBytes = utf8.encode(jsonEncode(body)).length;
  } catch (_) {
    return _failure('invalid_request', '请求内容无法读取。');
  }
  if (bodyBytes > phoneKernelRequestBodyLimit) {
    return _failure('too_large', '请求内容过长。');
  }
  try {
    final result = await api.post(
      rawPath,
      body,
      timeoutSeconds: pathOnly == '/api/wechat/accounts/refresh' ? 32 : 25,
    );
    if (!result.ok) {
      return _failure('rejected', result.error ?? '鲸鲸内核拒绝了请求。');
    }
    return <String, dynamic>{
      'ok': true,
      'data': result.data,
      if (api.isOffline) 'offline': true,
    };
  } on LauncherApiException catch (error) {
    return _fromException(error);
  }
}
