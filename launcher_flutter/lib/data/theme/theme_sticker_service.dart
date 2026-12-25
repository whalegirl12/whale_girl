import '../api/launcher_api.dart';

/// 图库路径、图片正文和标注正文留在宿主，只向主题提供选择器所需的逻辑字段。
class ThemeStickerService {
  ThemeStickerService({
    required this.api,
    required this.hasPermission,
    required this.isActive,
  });

  final LauncherApi api;
  final bool Function(String permission) hasPermission;
  final bool Function() isActive;

  void _check(String permission) {
    if (!isActive()) {
      throw const LauncherApiException('主题已失效', code: 'THEME_INACTIVE');
    }
    if (!hasPermission(permission)) {
      throw const LauncherApiException('主题未获授权', code: 'PERMISSION_DENIED');
    }
  }

  Never _failed() => throw const LauncherApiException('表情包操作失败',
      code: 'STICKERS_OPERATION_FAILED');

  bool _category(Object? value) =>
      value is String &&
      value.isNotEmpty &&
      value.length <= 120 &&
      !value.contains(RegExp(r'[/\\\x00-\x1f]')) &&
      value != '.' &&
      value != '..' &&
      (!value.contains(':') ||
          value.startsWith('x:') ||
          value.startsWith('pack:'));

  bool _id(Object? value) {
    if (value is! String || value.isEmpty || value.length > 512) return false;
    final relative = value.startsWith('pack:') ? value.substring(5) : value;
    return !relative.contains(RegExp(r'[:\\\x00-\x1f]')) &&
        !relative
            .split('/')
            .any((part) => part.isEmpty || part == '.' || part == '..');
  }

  String? _label(Object? value) => value is String &&
          value.trim().isNotEmpty &&
          value.length <= 80 &&
          !value.contains(RegExp(r'[/\\\x00-\x1f]')) &&
          !RegExp(r'^[a-zA-Z]:').hasMatch(value)
      ? value
      : null;

  Future<Map<String, dynamic>> _read() async {
    _check('stickers.read');
    Map<String, dynamic> data;
    try {
      data = (await api.stickersStatus()).data;
    } catch (_) {
      _check('stickers.read');
      _failed();
    }
    _check('stickers.read');
    if (data['ok'] != true || data['emotions'] is! List) _failed();
    return data;
  }

  List<Map<Object?, Object?>> _groups(Map<String, dynamic> data) => [
        for (final item in data['emotions'] as List)
          if (item is Map && _category(item['key']) && item['items'] is List)
            item,
      ];

  Future<Map<String, Object?>> getStatus() async {
    final data = await _read();
    final categories = <Map<String, Object?>>[];
    var total = 0;
    for (final group in _groups(data)) {
      final count = (group['items'] as List)
          .where((item) => item is Map && _id(item['id']))
          .length;
      total += count;
      categories.add(Map<String, Object?>.unmodifiable({
        'id': group['key'],
        'label': _label(group['label']) ?? group['key'],
        'count': count,
      }));
    }
    return Map<String, Object?>.unmodifiable({
      'enabled': data['enabled'] == true,
      'total': total,
      'categories': List<Map<String, Object?>>.unmodifiable(categories),
    });
  }

  Future<List<Map<String, Object?>>> list(
      {int limit = 100, String? category}) async {
    _check('stickers.read');
    if (limit < 1 ||
        limit > 100 ||
        (category != null && !_category(category))) {
      throw const LauncherApiException('表情包列表参数无效', code: 'INVALID_PARAMS');
    }
    final data = await _read();
    final result = <Map<String, Object?>>[];
    for (final group in _groups(data)) {
      if (category != null && group['key'] != category) continue;
      for (final item in group['items'] as List) {
        if (item is! Map || !_id(item['id'])) continue;
        final metadata = item['metadata'];
        final tags = <String>{};
        if (metadata is Map) {
          for (final field in ['emotion', 'intent', 'tone', 'keywords']) {
            final values = metadata[field];
            if (values is! List) continue;
            for (final value in values.take(16)) {
              final label = _label(value);
              if (label != null && tags.length < 32) tags.add(label);
            }
          }
        }
        result.add(Map<String, Object?>.unmodifiable({
          'id': item['id'],
          'category': group['key'],
          'label': _label(group['label']) ?? group['key'],
          'tags': List<String>.unmodifiable(tags),
        }));
        if (result.length == limit) {
          return List<Map<String, Object?>>.unmodifiable(result);
        }
      }
    }
    return List<Map<String, Object?>>.unmodifiable(result);
  }

  Future<void> rescan() async {
    _check('stickers.write');
    LauncherApiResult response;
    try {
      response = await api.post('/api/stickers/rescan', <String, Object?>{});
    } catch (_) {
      _check('stickers.write');
      _failed();
    }
    _check('stickers.write');
    if (!response.ok) _failed();
  }
}
