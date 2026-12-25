import '../api/launcher_api.dart';
import '../../platform/voice_host.dart';

/// Theme code sees bounded voice options; credentials and device details stay in the host.
class ThemeVoiceService {
  ThemeVoiceService(
      {required this.host,
      required this.hasPermission,
      required this.isActive});
  final VoiceHost host;
  final bool Function(String) hasPermission;
  final bool Function() isActive;
  void _check(String permission, [DateTime? deadline]) {
    if (!isActive()) {
      throw const LauncherApiException('主题已失效', code: 'THEME_INACTIVE');
    }
    if (!hasPermission(permission)) {
      throw const LauncherApiException('主题未获授权', code: 'PERMISSION_DENIED');
    }
    if (deadline != null && !DateTime.now().isBefore(deadline)) {
      throw const LauncherApiException('语音操作超时', code: 'THEME_TIMEOUT');
    }
  }

  Never _failed() => throw const LauncherApiException('语音设置不可用',
      code: 'VOICE_OPERATION_FAILED');
  Future<Map<String, dynamic>> _load(String permission,
      [DateTime? deadline]) async {
    _check(permission, deadline);
    if (!host.supported) {
      throw const LauncherApiException('当前平台不支持语音适配',
          code: 'UNSUPPORTED_PLATFORM');
    }
    Map<String, dynamic> response;
    try {
      response = await host.call('load');
    } catch (_) {
      _check(permission, deadline);
      _failed();
    }
    _check(permission, deadline);
    if (response['ok'] == false || response['settings'] is! Map) _failed();
    return Map<String, dynamic>.from(response['settings'] as Map);
  }

  bool _logical(Object? value) =>
      value is String &&
      value.isNotEmpty &&
      value.length <= 200 &&
      !value.contains(RegExp(r'[\\\x00-\x1f]')) &&
      !value.startsWith('/') &&
      !value.contains('://') &&
      !value.startsWith('file:');
  String _selection(Object? value) => _logical(value) ? value as String : '';
  Future<Map<String, dynamic>> _catalogLoad(String permission,
      [DateTime? deadline]) async {
    _check(permission, deadline);
    if (!host.supported) {
      throw const LauncherApiException('当前平台不支持语音适配',
          code: 'UNSUPPORTED_PLATFORM');
    }
    Map<String, dynamic> data;
    try {
      data = await host.call('load');
    } catch (_) {
      _check(permission, deadline);
      _failed();
    }
    _check(permission, deadline);
    if (data['ok'] == false ||
        data['providers'] is! List ||
        data['settings'] is! Map) {
      _failed();
    }
    return data;
  }

  List<Map<String, Object?>> _providers(Map<String, dynamic> data) => [
        for (final row in data['providers'] as List)
          if (row is Map &&
              row['Id'] is String &&
              RegExp(r'^[a-zA-Z0-9_-]{1,80}$').hasMatch(row['Id'] as String) &&
              row['Name'] is String)
            {
              'id': row['Id'],
              'name': (row['Name'] as String)
                  .substring(0, (row['Name'] as String).length.clamp(0, 160)),
              'supported': true
            }
      ];
  Future<List<Map<String, Object?>>> providers() async {
    _check('voice.read');
    if (!host.supported) return const [];
    return List.unmodifiable(_providers(await _catalogLoad('voice.read'))
        .map((e) => Map<String, Object?>.unmodifiable(e)));
  }

  Future<List<Map<String, Object?>>> _choices(String provider, String? model,
      String permission, DateTime? deadline) async {
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,80}$').hasMatch(provider) ||
        (model != null && !_logical(model))) {
      throw const LauncherApiException('语音选项参数无效', code: 'INVALID_PARAMS');
    }
    final data = await _catalogLoad(permission, deadline);
    if (!_providers(data).any((e) => e['id'] == provider)) {
      throw const LauncherApiException('服务商不存在', code: 'INVALID_PARAMS');
    }
    if (model != null &&
        !(await _choices(provider, null, permission, deadline))
            .any((item) => item['id'] == model)) {
      throw const LauncherApiException('模型不在当前服务商选项中', code: 'INVALID_PARAMS');
    }
    Map<String, dynamic> result;
    try {
      result = await host.call(model == null ? 'models' : 'voices', {
        'provider': provider,
        'key': '',
        'model': model ?? '',
        'search': ''
      });
    } catch (_) {
      _check(permission, deadline);
      _failed();
    }
    _check(permission, deadline);
    if (result['ok'] != true || result['choices'] is! List) _failed();
    return List.unmodifiable([
      for (final row in (result['choices'] as List).take(500))
        if (row is Map && _logical(row['Id']) && row['Name'] is String)
          Map<String, Object?>.unmodifiable({
            'id': row['Id'],
            'name': (row['Name'] as String)
                .substring(0, (row['Name'] as String).length.clamp(0, 160))
          })
    ]);
  }

  Future<List<Map<String, Object?>>> models(
          {required String provider, DateTime? deadline}) =>
      _choices(provider, null, 'voice.read', deadline);
  Future<List<Map<String, Object?>>> voices(
          {required String provider,
          required String model,
          DateTime? deadline}) =>
      _choices(provider, model, 'voice.read', deadline);
  num _number(Object? value, num fallback, num min, num max) =>
      value is num && value.isFinite && value >= min && value <= max
          ? value
          : fallback;
  Map<String, Object?> _project(Map<String, dynamic> value) =>
      Map.unmodifiable({
        'supported': true,
        'provider': _selection(value['Provider']),
        'model': _selection(value['Model']),
        'voice': _selection(value['Voice']),
        'enabled': value['Enabled'] == true,
        'probability': _number(value['Probability'], 25, 0, 100),
        'privateChats': value['Private'] == true,
        'groups': value['Groups'] == true,
        'timeout': _number(value['SynthTimeoutSec'], 85, 5, 90),
        'speed': _number(value['Speed'], 1, .5, 2),
      });
  Future<Map<String, Object?>> getStatus() async {
    _check('voice.read');
    if (!host.supported) {
      return const {
        'supported': false,
        'enabled': false,
        'provider': '',
        'hasError': false
      };
    }
    final value = await _load('voice.read');
    final provider = value['Provider'];
    return Map.unmodifiable({
      'supported': true,
      'enabled': value['Enabled'] == true,
      'provider': provider is String &&
              RegExp(r'^[a-zA-Z0-9_-]{1,80}$').hasMatch(provider)
          ? provider
          : '',
      'hasError': false
    });
  }

  Future<Map<String, Object?>> getSettings() async {
    _check('voice.read');
    if (!host.supported) return const {'supported': false};
    return _project(await _load('voice.read'));
  }

  void validatePatch(Map<Object?, Object?> patch) {
    const booleans = {'enabled', 'privateChats', 'groups'};
    const ranges = {
      'probability': [0, 100],
      'timeout': [5, 90],
      'speed': [.5, 2]
    };
    if (patch.isEmpty) {
      throw const LauncherApiException('参数为空', code: 'INVALID_PARAMS');
    }
    for (final e in patch.entries) {
      if (booleans.contains(e.key) && e.value is bool) continue;
      if ({'provider', 'model', 'voice'}.contains(e.key) && _logical(e.value)) {
        continue;
      }
      final range = ranges[e.key];
      final v = e.value;
      if (range != null &&
          v is num &&
          v.isFinite &&
          v >= range[0] &&
          v <= range[1]) {
        continue;
      }
      throw const LauncherApiException('语音参数无效', code: 'INVALID_PARAMS');
    }
  }

  Future<Map<String, Object?>> update(Map<Object?, Object?> patch,
      {DateTime? deadline}) async {
    _check('voice.write', deadline);
    validatePatch(patch);
    final current = await _load('voice.write', deadline);
    var next = Map<String, dynamic>.from(current);
    if (patch.containsKey('provider') &&
        patch['provider'] != current['Provider']) {
      final data = await _catalogLoad('voice.write', deadline);
      final rows = (data['providers'] as List)
          .whereType<Map<Object?, Object?>>()
          .where((e) => e['Id'] == patch['provider']);
      if (rows.isEmpty) {
        throw const LauncherApiException('服务商不存在', code: 'INVALID_PARAMS');
      }
      final profiles = Map<String, dynamic>.from(
          current['Profiles'] is Map ? current['Profiles'] as Map : {});
      const profileKeys = [
        'Model',
        'Voice',
        'Instructions',
        'StandardVoice',
        'CloneVoice',
        'Speed',
        'ModelVoices'
      ];
      profiles['${current['Provider']}'] = {
        if (profiles[current['Provider']] is Map)
          ...Map<String, dynamic>.from(profiles[current['Provider']] as Map),
        for (final k in profileKeys)
          if (current.containsKey(k)) k: current[k]
      };
      final target = profiles[patch['provider']] ?? rows.first['defaults'];
      next['Provider'] = patch['provider'];
      for (final k in profileKeys) {
        next[k] = target is Map ? target[k] : null;
      }
      next['Profiles'] = profiles;
    }
    const keys = {
      'enabled': 'Enabled',
      'privateChats': 'Private',
      'groups': 'Groups',
      'probability': 'Probability',
      'timeout': 'SynthTimeoutSec',
      'speed': 'Speed',
      'provider': 'Provider',
      'model': 'Model',
      'voice': 'Voice'
    };
    for (final e in patch.entries) {
      next[keys[e.key]!] = e.value;
    }
    if (patch.containsKey('speed') && next['Provider'] != 'volcengine') {
      throw const LauncherApiException('当前服务商不支持语速', code: 'INVALID_PARAMS');
    }
    if (patch.keys.any((key) => {'provider', 'model', 'voice'}.contains(key))) {
      final provider = _selection(next['Provider']),
          model = _selection(next['Model']),
          voice = _selection(next['Voice']);
      if (!(await _choices(provider, null, 'voice.write', deadline))
              .any((e) => e['id'] == model) ||
          !(await _choices(provider, model, 'voice.write', deadline))
              .any((e) => e['id'] == voice)) {
        throw const LauncherApiException('模型或音色不在当前服务商选项中',
            code: 'INVALID_PARAMS');
      }
      if (provider == 'volcengine') {
        next[model == 'clone' ? 'CloneVoice' : 'StandardVoice'] = voice;
      }
    }
    _check('voice.write', deadline);
    try {
      final response = await host.call('save', {'settings': next, 'key': ''});
      if (response['ok'] != true) _failed();
    } on LauncherApiException {
      rethrow;
    } catch (_) {
      _check('voice.write', deadline);
      _failed();
    }
    _check('voice.write');
    return _project(next);
  }
}
