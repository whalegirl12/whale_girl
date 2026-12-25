import 'dart:convert';
import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/launcher_controller.dart';
import '../../app/launcher_settings_service.dart';
import '../../app/launcher_theme.dart';
import '../../data/api/legacy_memory_import.dart';
import '../../data/config/settings_schema.dart';
import '../../ui/tokens/launcher_tokens.dart';
import '../../ui/widgets/launcher_widgets.dart';

/// 把连接测试结果转成状态栏文案。
///
/// `/api/settings/test` 成功时把 `{provider, model, ms, sample, ...}` 整个放在
/// `probe` 对象里，`message/sample` 只在 `probe` 内；`test-service` / `test-vision`
/// 则把 `message/sample` 放在顶层。顶层非空字符串优先，Map 只按键取值，
/// 绝不把整个 `probe` Map 字符串化后贴给用户。
String formatServiceTestStatus(Map<String, dynamic> result) {
  final probe = result['probe'];
  final nested = probe is Map ? probe : const <Object?, Object?>{};
  String pick(String key) {
    final top = result[key];
    if (top is String && top.trim().isNotEmpty) return top.trim();
    final inner = nested[key];
    return inner is String ? inner.trim() : '';
  }

  final message = pick('message');
  final sample = pick('sample');
  final probeText = probe is String ? probe.trim() : '';
  final base = message.isNotEmpty
      ? message
      : probeText.isNotEmpty
          ? probeText
          : '接口调用成功';
  return sample.isEmpty ? base : '$base $sample';
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.controller});

  final LauncherAppController controller;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  static const List<String> _tabs = <String>['聊天', '看图', '语音', '搜索'];
  final TextEditingController _provider = TextEditingController();
  final TextEditingController _baseUrl = TextEditingController();
  final TextEditingController _model = TextEditingController();
  final TextEditingController _apiKey = TextEditingController();
  final TextEditingController _temperature = TextEditingController();
  final TextEditingController _maxTokens = TextEditingController();
  final TextEditingController _frequencyPenalty = TextEditingController();
  final TextEditingController _presencePenalty = TextEditingController();
  final TextEditingController _requestTimeout = TextEditingController();
  final TextEditingController _adminSpell = TextEditingController();
  final TextEditingController _adminMinutes = TextEditingController();
  final Map<String, TextEditingController> _fieldControllers =
      <String, TextEditingController>{};
  final Map<String, dynamic> _fieldValues = <String, dynamic>{};

  Map<String, dynamic> _config = <String, dynamic>{};
  Map<String, dynamic> _settings = <String, dynamic>{};
  List<String> _providers = <String>[];
  Future<void> _saveTail = Future<void>.value();

  Future<void> _enqueueSave(Future<void> Function() action) {
    final result = _saveTail.then((_) => action());
    _saveTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  LauncherSettingsSchema? _schema;
  int _tab = 0;
  int _advancedTab = -1;
  bool _loading = true;
  bool _busy = false;
  bool _thinking = false;
  bool _memoryBusy = false;
  String _memoryStatus = '';
  bool _adminConfigured = false;
  String _status = '正在读取设置…';

  LauncherAppController get c => widget.controller;
  LauncherSettingsService get settingsService => LauncherSettingsService(c.api);

  final Set<String> _businessScopes = {};
  bool _restoringBusiness = false;
  Map<String, TextEditingController> get _chatEditors => {
        'provider': _provider,
        'baseUrl': _baseUrl,
        'model': _model,
        'apiKey': _apiKey,
        'temperature': _temperature,
        'maxTokens': _maxTokens,
        'frequencyPenalty': _frequencyPenalty,
        'presencePenalty': _presencePenalty,
        'requestTimeout': _requestTimeout,
      };
  String _scope(String id) => 'launcher/settings/business/$id';
  Map<String, Object?> _businessSnapshot(String id) {
    if (id == 'chat') {
      return {
        for (final e in _chatEditors.entries) e.key: e.value.text,
        'thinking': _thinking
      };
    }
    if (id == 'admin') {
      return {'spell': _adminSpell.text, 'minutes': _adminMinutes.text};
    }
    final group = _schema!.group(id)!;
    return {
      for (final f in group.fields)
        f.path: _isTextLike(f) ? _controllerFor(f).text : _fieldValues[f.path]
    };
  }

  void _stageBusinessDrafts() {
    if (_loading || _restoringBusiness) return;
    for (final id in _businessScopes) {
      c.themeSettingsDrafts.update(_scope(id), _businessSnapshot(id));
    }
  }

  void _openBusinessDrafts() {
    _restoringBusiness = true;
    final ids = ['chat', 'admin', for (final g in _schema!.groups) g.id];
    for (final id in ids) {
      c.themeSettingsDrafts.open(_scope(id), _businessSnapshot(id));
      final values = c.themeSettingsDrafts.read(_scope(id));
      if (id == 'chat') {
        for (final e in _chatEditors.entries) {
          e.value.text = values[e.key] as String;
        }
        _thinking = values['thinking'] as bool;
      } else if (id == 'admin') {
        _adminSpell.text = values['spell'] as String;
        _adminMinutes.text = values['minutes'] as String;
      } else {
        for (final f in _schema!.group(id)!.fields) {
          if (_isTextLike(f)) {
            _controllerFor(f).text = values[f.path] as String;
          } else {
            _fieldValues[f.path] = values[f.path];
          }
        }
      }
      _businessScopes.add(id);
    }
    _restoringBusiness = false;
  }

  void _commitBusiness(String id, Map<String, Object?> saved) {
    final latest = c.themeSettingsDrafts.read(_scope(id));
    final baseline = Map<String, Object?>.from(saved);
    final secrets = id == 'chat'
        ? ['apiKey']
        : id == 'admin'
            ? ['spell']
            : _schema!
                .group(id)!
                .fields
                .where((f) => f.kind == 'secret')
                .map((f) => f.path);
    for (final key in secrets) {
      baseline[key] = '';
      if (latest[key] == saved[key]) latest[key] = '';
    }
    c.themeSettingsDrafts.commit(_scope(id), baseline);
    c.themeSettingsDrafts.update(_scope(id), latest);
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _stageBusinessDrafts();
  }

  @override
  void initState() {
    super.initState();
    for (final editor in [..._chatEditors.values, _adminSpell, _adminMinutes]) {
      editor.addListener(_stageBusinessDrafts);
    }
    _load();
  }

  @override
  void dispose() {
    _stageBusinessDrafts();
    _provider.dispose();
    _baseUrl.dispose();
    _model.dispose();
    _apiKey.dispose();
    _temperature.dispose();
    _maxTokens.dispose();
    _frequencyPenalty.dispose();
    _presencePenalty.dispose();
    _requestTimeout.dispose();
    _adminSpell.dispose();
    _adminMinutes.dispose();
    for (final controller in _fieldControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _status = '正在读取设置…';
      });
    }
    try {
      final results = await Future.wait([
        c.api.config(),
        c.api.settings(),
        if (_schema == null)
          rootBundle
              .loadString('assets/config/windows-settings.json')
              .then((raw) => jsonDecode(raw) as Map<String, dynamic>),
      ]);
      if (!mounted) return;
      _schema ??= LauncherSettingsSchema.fromJson(results[2]);
      final configResult = results[0];
      final settingsResult = results[1];
      final config = configResult['config'];
      _config = config is Map<String, dynamic>
          ? Map<String, dynamic>.from(config)
          : <String, dynamic>{};
      _settings = settingsResult;

      final providers = settingsResult['providers'];
      const providerOrder = <String>[
        'deepseek',
        'zhipu',
        'siliconflow',
        'qwen',
        'doubao',
        'ollama',
        'custom',
        'opencode'
      ];
      _providers = providers is Map
          ? <String>[
              ...providerOrder.where((key) => providers.containsKey(key)),
              ...providers.keys.map((key) => '$key').where(
                    (key) => !providerOrder.contains(key) && key != 'tju',
                  ),
            ]
          : <String>[];

      final savedProvider = _read('provider');
      final migrateTju = savedProvider == 'tju';
      _fill(_provider, migrateTju ? 'deepseek' : savedProvider);
      _fill(_baseUrl, _read('baseUrl'));
      _fill(
          _model,
          migrateTju
              ? '${((_settings['providers'] as Map?)?['deepseek'] as Map?)?['model'] ?? 'deepseek-flash'}'
              : _read('model'));
      if (migrateTju) {
        final deepseek =
            ((_settings['providers'] as Map?)?['deepseek'] as Map?);
        if (deepseek != null) {
          _fill(
              _baseUrl, '${deepseek['baseUrl'] ?? 'https://api.deepseek.com'}');
        }
      }
      const provider = 'deepseek';
      _fill(_temperature, _read('$provider.temperature', fallback: '0.95'));
      _fill(_maxTokens, _read('$provider.maxTokens', fallback: '700'));
      _fill(_frequencyPenalty,
          _read('$provider.frequencyPenalty', fallback: '0'));
      _fill(
          _presencePenalty, _read('$provider.presencePenalty', fallback: '0'));
      _fill(
        _requestTimeout,
        _read('$provider.timeoutMs', fallback: '45000'),
      );
      _fill(_adminMinutes, _read('admin.minutes', fallback: '30'));
      _thinking = _read('thinking') == 'true';
      final secrets = configResult['secrets'];
      _adminConfigured = secrets is Map && secrets['admin.spell'] == true;
      _loadFieldValues();
      _openBusinessDrafts();
      if (!mounted) return;
      setState(() {
        _loading = false;
        _status = '设置已读取。停止输入 0.3 秒或离开输入框后自动保存。';
      });
      if (migrateTju) {
        _reportSave(_saveChat);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _status = '读取配置失败：$error';
      });
    }
  }

  String _read(String path, {String fallback = ''}) {
    final fromSettings = _valueAt(_settings, path);
    if (fromSettings != null && '$fromSettings'.isNotEmpty) {
      return '$fromSettings';
    }
    final fromConfig = _valueAt(_config, path);
    if (fromConfig != null && '$fromConfig'.isNotEmpty) {
      return '$fromConfig';
    }
    return fallback;
  }

  Object? _valueAt(Map<String, dynamic> root, String path) {
    Object? current = root;
    for (final part in path.split('.')) {
      if (current is Map && current.containsKey(part)) {
        current = current[part];
      } else {
        return null;
      }
    }
    return current;
  }

  void _fill(TextEditingController controller, String value) {
    if (controller.text != value) controller.text = value;
  }

  num? _number(TextEditingController controller) {
    final text = controller.text.trim();
    if (text.isEmpty) return null;
    return num.tryParse(text);
  }

  void _loadFieldValues() {
    final schema = _schema;
    if (schema == null) return;
    for (final group in schema.groups) {
      for (final field in group.fields) {
        if (group.id == 'api.chat') continue;
        final value = _readField(field);
        _fieldValues[field.path] = value;
        if (_isTextLike(field)) {
          final controller = _controllerFor(field);
          final text = value is List
              ? value.join('\n')
              : value == null
                  ? ''
                  : '$value';
          if (controller.text != text) controller.text = text;
        }
      }
    }
  }

  bool _isTextLike(SettingsFieldSpec field) => const <String>{
        'text',
        'secret',
        'multiline',
        'file',
        'color',
        'num',
        'selectnum',
        'select',
        'sliderInput',
      }.contains(field.kind);

  Object? _readField(SettingsFieldSpec field) {
    if (field.kind == 'secret') return '';
    final path = field.readPath;
    switch (field.interfaceKind) {
      case 'settings':
        return _valueAt(_settings, path);
      case 'launcher-json':
        return _valueAt(c.config.toJson(), path);
      default:
        final configPath = path.startsWith('config.')
            ? path.substring('config.'.length)
            : path;
        return _valueAt(_config, configPath);
    }
  }

  TextEditingController _controllerFor(SettingsFieldSpec field) {
    return _fieldControllers.putIfAbsent(
      field.path,
      () => TextEditingController()..addListener(_stageBusinessDrafts),
    );
  }

  dynamic _currentFieldValue(SettingsFieldSpec field) {
    if (_isTextLike(field)) {
      final text = _controllerFor(field).text.trim();
      if (field.kind == 'sliderInput' && field.isInteger) {
        return int.tryParse(text, radix: 10);
      }
      if (field.numeric) return num.tryParse(text);
      if (field.kind == 'multiline') {
        return text
            .split('\n')
            .map((line) => line.trim())
            .where((line) => line.isNotEmpty)
            .toList();
      }
      return text;
    }
    return _fieldValues[field.path];
  }

  Future<void> _saveGroup(SettingsGroupSpec group) async {
    _stageBusinessDrafts();
    final savedDraft = _businessSnapshot(group.id);
    if (mounted) setState(() => _busy = true);
    final settingsBody = <String, dynamic>{};
    final patch = <String, dynamic>{};
    for (final field in group.fields) {
      if (group.id == 'api.vision' && !_fieldVisible(group, field)) continue;
      final value = _currentFieldValue(field);
      if (field.numeric && value == null) {
        if (mounted) setState(() => _busy = false);
        throw FormatException('${field.label}必须填写有效数字');
      }
      if (value == null) continue;
      if (value is num &&
          (!value.isFinite ||
              (field.isInteger && value != value.roundToDouble()))) {
        if (mounted) setState(() => _busy = false);
        throw FormatException(
            '${field.label}必须填写${field.isInteger ? '整数' : '有限数字'}');
      }
      // 组合控件的 max 只限制滑条，手填值使用单独的 inputMax。
      final min = field.inputMin ?? field.min;
      final max = field.kind == 'sliderInput'
          ? field.inputMax
          : field.inputMax ?? field.max;
      if (value is num &&
          ((min != null && value < min) || (max != null && value > max))) {
        if (mounted) setState(() => _busy = false);
        throw FormatException('${field.label}超出允许范围');
      }
      if (value is String && value.isEmpty && field.kind == 'secret') continue;
      switch (field.interfaceKind) {
        case 'settings':
          settingsBody[field.requestPath] = value;
        case 'config-patch':
          final requestPath = field.requestPath.startsWith('patch.')
              ? field.requestPath.substring('patch.'.length)
              : field.requestPath;
          patch[requestPath] = value;
        case 'launcher-json':
          break;
      }
    }
    if (group.id == 'api.vision' && _stringValue('visionProvider').isEmpty) {
      settingsBody['visionModel'] = '';
    }
    try {
      await _enqueueSave(() async {
        await settingsService.saveGroup(
            settings: settingsBody, configPatch: patch);
      });
      if (!mounted) return;
      setState(() {
        _status = '${group.title}设置已保存。';
        _commitBusiness(group.id, savedDraft);
        for (final field in group.fields.where((f) => f.kind == 'secret')) {
          final sent = field.interfaceKind == 'settings'
              ? settingsBody[field.requestPath]
              : patch[field.requestPath.replaceFirst(RegExp(r'^patch\.'), '')];
          final controller = _controllerFor(field);
          if (sent is String &&
              sent.isNotEmpty &&
              controller.text.trim() == sent) {
            controller.clear();
          }
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _status = '${group.title}保存失败：$error');
      rethrow;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reportSave(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      if (mounted) {
        setState(() {
          _status = '保存失败：$error';
          _busy = false;
        });
      }
    }
  }

  bool _reconcileVision() {
    final choices = _visionProviders();
    final group = _schema?.group('api.vision');
    if (group == null) return false;
    final provider = group.fields.firstWhere((f) => f.path == 'visionProvider');
    final previous = _controllerFor(provider).text;
    if (choices.containsKey(previous)) return false;
    final key = choices.containsKey(_provider.text)
        ? _provider.text
        : choices.keys.first;
    _fieldValues[provider.path] = key;
    _controllerFor(provider).text = key;
    final model = group.fields.firstWhere((f) => f.path == 'visionModel');
    _controllerFor(model).text =
        _modelsFor(key, includeVision: true).firstOrNull ?? _model.text;
    return true;
  }

  Future<void> _saveChat() async {
    _stageBusinessDrafts();
    final savedDraft = _businessSnapshot('chat');
    final chat = _schema?.group('api.chat');
    final limits = {
      if (chat != null)
        for (final field in chat.fields) field.path: field
    };
    for (final entry in <String, TextEditingController>{
      'deepseek.temperature': _temperature,
      'deepseek.maxTokens': _maxTokens,
      'deepseek.frequencyPenalty': _frequencyPenalty,
      'deepseek.presencePenalty': _presencePenalty,
      'deepseek.timeoutMs': _requestTimeout,
    }.entries) {
      final field = limits[entry.key];
      final value = _number(entry.value);
      if (value == null ||
          !value.isFinite ||
          (field?.isInteger == true && value != value.roundToDouble()) ||
          (field?.min != null && value < field!.min!) ||
          (field?.max != null && value > field!.max!)) {
        throw FormatException(
            '${field?.label ?? entry.key}必须填写允许范围内的${field?.isInteger == true ? '整数' : '数字'}');
      }
    }
    if (mounted) setState(() => _busy = true);
    final body = <String, dynamic>{
      'provider': _provider.text.trim(),
      'baseUrl': _baseUrl.text.trim(),
      'model': _model.text.trim(),
      'thinking': _thinking,
      'mock': false,
    };
    _reconcileVision();
    final visionProvider = _stringValue('visionProvider');
    body['visionProvider'] = visionProvider;
    body['visionModel'] =
        visionProvider.isEmpty ? '' : _stringValue('visionModel');
    if (visionProvider == 'custom') {
      body['visionBaseUrl'] = _stringValue('visionBaseUrl');
    }
    final key = _apiKey.text.trim();
    if (key.isNotEmpty) body['apiKey'] = key;
    const provider = 'deepseek';
    final patch = <String, dynamic>{};
    final values = <String, num?>{
      '$provider.temperature': _number(_temperature),
      '$provider.maxTokens': _number(_maxTokens),
      '$provider.frequencyPenalty': _number(_frequencyPenalty),
      '$provider.presencePenalty': _number(_presencePenalty),
      '$provider.timeoutMs': _number(_requestTimeout),
    };
    for (final entry in values.entries) {
      if (entry.value != null) patch[entry.key] = entry.value;
    }
    try {
      await _enqueueSave(() async {
        await settingsService.saveGroup(settings: body, configPatch: patch);
      });
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = 'API 接入设置已保存。';
        _commitBusiness('chat', savedDraft);
        if (_apiKey.text.trim() == key) _apiKey.clear();
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = 'API 接入保存失败：$error';
      });
      rethrow;
    }
  }

  Future<void> _testConnection() => _testCurrentService();

  Future<void> _testCurrentService() async {
    if (_busy) return;
    final tab = _tab;
    if (!await showAppDialog(context,
        title: '测试连接',
        body: '将保存当前接口设置并调用服务商，可能产生少量费用。语音测试会上传选择的音频，不会发送微信消息。',
        confirm: '继续测试')) {
      return;
    }
    try {
      if (tab == 0) {
        await _saveChat();
      } else {
        final group = _apiGroup(tab);
        if (group == null) throw StateError('设置尚未加载');
        await _saveGroup(group);
      }
      if (!mounted) return;
      final body = <String, dynamic>{};
      if (tab == 2) {
        final audio = await openFile(acceptedTypeGroups: const [
          XTypeGroup(label: 'WAV 音频', extensions: ['wav'])
        ]);
        if (audio == null) {
          if (mounted) setState(() => _status = '已取消测试。');
          return;
        }
        if (await audio.length() > 2 * 1024 * 1024) {
          throw const FormatException('音频不能超过 2 MiB');
        }
        body['audio'] = base64Encode(await audio.readAsBytes());
      }
      if (mounted) {
        setState(() {
          _busy = true;
          _status = '正在测试接口…';
        });
      }
      final result = switch (tab) {
        0 => await settingsService.testChat(),
        1 => await settingsService.testVision({}),
        2 => await settingsService
            .testService('voice', {'provider': 'voice', ...body}),
        _ => await settingsService
            .testService('deepseek', {'provider': 'deepseek'}),
      };
      if (mounted) {
        setState(() => _status = formatServiceTestStatus(result));
      }
    } catch (error) {
      if (mounted) setState(() => _status = '测试失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resetFields(String title, List<String> paths) async {
    if (_busy || paths.isEmpty) return;
    if (!await showAppDialog(context,
        title: '恢复默认',
        body: '把「$title」改回默认值？\n\n只改这 ${paths.length} 项；API Key 和聊天记忆不会被清掉。',
        confirm: '恢复默认')) {
      return;
    }
    await _reportSave(() async {
      if (!await AutoSaveForm.flushAll()) throw StateError('请先修正尚未保存的设置');
      if (mounted) setState(() => _busy = true);
      final result = await _enqueueReset(paths);
      await _load();
      final unknown = result['unknown'];
      if (mounted) {
        setState(() {
          _busy = false;
          _status =
              '「$title」已恢复默认（${paths.length} 项）${unknown is List && unknown.isNotEmpty ? '，${unknown.length} 项不是可恢复项' : ''}';
        });
      }
    });
  }

  Future<Map<String, dynamic>> _enqueueReset(List<String> paths) async {
    late Map<String, dynamic> result;
    await _enqueueSave(() async {
      result = await settingsService.reset(paths);
      bool affected(String id) {
        if (paths.isEmpty) return true;
        final fields = id == 'chat'
            ? ['provider', 'baseUrl', 'model', 'thinking', 'deepseek']
            : id == 'admin'
                ? ['admin']
                : _schema!.group(id)!.fields.map((f) => f.path);
        return fields.any((field) => paths.any((path) =>
            field == path ||
            field.startsWith('$path.') ||
            path.startsWith('$field.')));
      }

      final resetScopes = _businessScopes.where(affected).toList();
      for (final id in resetScopes) {
        c.themeSettingsDrafts.close(_scope(id));
        _businessScopes.remove(id);
      }
    });
    return result;
  }

  Future<void> _saveAdmin() async {
    _stageBusinessDrafts();
    final savedDraft = _businessSnapshot('admin');
    final spell = _adminSpell.text.trim();
    final minutes = _number(_adminMinutes)?.toInt();
    if (minutes == null || minutes < 1 || minutes > 1440) {
      throw StateError('管理员有效分钟数必须在 1–1440 之间');
    }
    await _enqueueSave(() async {
      final ok = await c.savePatch(
        <String, dynamic>{
          if (spell.isNotEmpty) 'admin.spell': spell,
          'admin.minutes': minutes,
        },
        done: '管理员魔咒已保存',
      );
      if (!ok) throw StateError(c.statusText);
    });
    if (!mounted) return;
    setState(() {
      _status = '管理员魔咒已保存。';
      _commitBusiness('admin', savedDraft);
      if (_adminSpell.text.trim() == spell) _adminSpell.clear();
      if (spell.isNotEmpty) _adminConfigured = true;
    });
  }

  Future<void> _clearAdmin() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await settingsService.clearAdminSecret();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _adminConfigured = false;
        _status = '管理员魔咒已清除。';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = '清除失败：$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return PageScroll(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AutoSaveForm(
              save: () async {
                if (_loading) return;
                if (_tab == 0) {
                  await _saveChat();
                } else {
                  final group = _apiGroup(_tab);
                  if (group != null) await _saveGroup(group);
                }
              },
              child: _apiCard(colors)),
          const SizedBox(height: 14),
          AutoSaveForm(save: _saveAdmin, child: _adminCard(colors)),
          const SizedBox(height: 14),
          _advancedCard(colors),
          const SizedBox(height: 10),
          LauncherCard(
            padding: const EdgeInsets.fromLTRB(14, 9, 14, 9),
            child: Row(
              children: <Widget>[
                if (_loading || _busy) ...<Widget>[
                  SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.5,
                      color: colors.accent,
                    ),
                  ),
                  const SizedBox(width: 9),
                ],
                Expanded(child: Small(_status, color: colors.muted)),
                RefreshButton(onPressed: _busy ? null : _load),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _apiCard(LauncherColors colors) {
    final group = _apiGroup(_tab);
    return LauncherCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const H2('API 接入'),
          const SizedBox(height: 6),
          const Small(
            '聊天、看图、语音识别、搜索分页签。模型、接口地址和采样参数沿用现有配置，不创建新的配置格式。',
            maxLines: 3,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (var i = 0; i < _tabs.length; i++)
                LauncherChip(
                  label: _tabs[i],
                  selected: _tab == i,
                  onTap: () async {
                    if (!await AutoSaveForm.flushAll()) return;
                    if (mounted) setState(() => _tab = i);
                  },
                ),
            ],
          ),
          const SizedBox(height: 14),
          if (_tab == 0) ..._chatFields() else _pendingTab(),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              LauncherButton(
                _busy ? '处理中…' : '保存 API 接入',
                kind: LauncherButtonKind.primary,
                icon: Icons.save_outlined,
                onPressed: _busy
                    ? null
                    : _tab == 0
                        ? () => _reportSave(_saveChat)
                        : group == null
                            ? null
                            : () => _reportSave(() => _saveGroup(group)),
              ),
              if (_tab == 0)
                LauncherButton('采样恢复默认',
                    onPressed: _busy
                        ? null
                        : () => _resetFields('采样参数', const [
                              'deepseek.temperature',
                              'deepseek.maxTokens',
                              'deepseek.frequencyPenalty',
                              'deepseek.presencePenalty',
                              'deepseek.timeoutMs',
                            ])),
              if (_tab == 1)
                LauncherButton('从聊天复制',
                    onPressed: _busy
                        ? null
                        : () => _reportSave(() async {
                              if (!await AutoSaveForm.flushAll()) {
                                throw StateError('请先修正尚未保存的设置');
                              }
                              await _enqueueSave(() async {
                                await c.api
                                    .saveSettings({'visionCopyFromChat': true});
                              });
                              await _load();
                              if (mounted) {
                                setState(() => _status = '已从聊天复制接口地址和看图模型。');
                              }
                            })),
              LauncherButton(
                _tab == 1
                    ? '测试视觉'
                    : _tab == 2
                        ? '测试语音'
                        : _tab == 3
                            ? '测试搜索'
                            : '测试连接',
                icon: Icons.network_check,
                onPressed: _busy
                    ? null
                    : _tab == 0
                        ? _testConnection
                        : _testCurrentService,
              ),
            ],
          ),
        ],
      ),
    );
  }

  List<Widget> _chatFields() {
    final providerItems = <String>{
      ..._providers,
      if (_provider.text.trim().isNotEmpty &&
          !_providers.contains(_provider.text.trim()) &&
          _provider.text.trim() != 'tju')
        _provider.text.trim(),
    }.toList(growable: false);
    final providerInfo = (_settings['providers'] as Map?)?[_provider.text];
    final providerHint =
        providerInfo is Map ? '${providerInfo['hint'] ?? ''}' : '';
    return <Widget>[
      FieldRow(
        label: '模型服务商',
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (providerItems.isEmpty)
              LauncherField(
                controller: _provider,
                hint: '例如 deepseek、qwen、custom',
              )
            else
              LauncherCombo(
                value: _provider.text,
                items: providerItems,
                itemLabels: {
                  for (final key in providerItems)
                    key:
                        '${((_settings['providers'] as Map?)?[key] as Map?)?['label'] ?? key}（$key）',
                },
                onChanged: (value) {
                  if (value == null) return;
                  final providers = _settings['providers'];
                  final preset = providers is Map ? providers[value] : null;
                  setState(() {
                    _provider.text = value;
                    if (preset is Map) {
                      _baseUrl.text = '${preset['baseUrl'] ?? ''}';
                      _model.text = '${preset['model'] ?? ''}';
                    }
                  });
                },
              ),
            if (providerHint.isNotEmpty) ...<Widget>[
              const SizedBox(height: 5),
              Small(providerHint),
            ],
          ],
        ),
      ),
      const SizedBox(height: 10),
      FieldRow(
        label: '接口地址',
        child: LauncherField(
          controller: _baseUrl,
          hint: 'https://api.example.com/v1',
        ),
      ),
      const SizedBox(height: 10),
      FieldRow(
        label: '模型名',
        child: LauncherModelField(
            controller: _model,
            candidates: _modelsFor(_provider.text),
            onChanged: (_) => setState(() {})),
      ),
      const SizedBox(height: 10),
      FieldRow(
        label: 'API Key',
        note: _apiKey.text.isEmpty
            ? '已保存：${_settings['keyMasked'] ?? '未设置'}；留空保留'
            : '只保存到本机配置',
        child: LauncherField(
          controller: _apiKey,
          hint: '输入新 Key 后保存',
          obscure: true,
        ),
      ),
      const SizedBox(height: 10),
      LauncherCheckbox(
        value: _thinking,
        onChanged: (value) => setState(() => _thinking = value),
        label: '启用深度思考（由当前模型服务支持情况决定）',
      ),
      const SizedBox(height: 12),
      const Label('采样'),
      const SizedBox(height: 8),
      LayoutBuilder(
        builder: (context, constraints) {
          final twoColumns = constraints.maxWidth >= 560;
          final fields = <Widget>[
            _compactField('温度', _temperature, '0.7'),
            _compactField('最多 token', _maxTokens, '700'),
            _compactField('频率惩罚', _frequencyPenalty, '0'),
            _compactField('在场惩罚', _presencePenalty, '0'),
            _compactField('请求超时(ms)', _requestTimeout, '60000'),
          ];
          if (!twoColumns) {
            return Column(
              children: <Widget>[
                for (var i = 0; i < fields.length; i++) ...<Widget>[
                  fields[i],
                  if (i != fields.length - 1) const SizedBox(height: 10),
                ],
              ],
            );
          }
          return Wrap(
            spacing: 18,
            runSpacing: 10,
            children: <Widget>[
              for (final field in fields)
                SizedBox(width: (constraints.maxWidth - 18) / 2, child: field),
            ],
          );
        },
      ),
    ];
  }

  Widget _compactField(
    String label,
    TextEditingController controller,
    String hint,
  ) {
    return LauncherField(label: label, controller: controller, hint: hint);
  }

  Widget _pendingTab() {
    final group = _apiGroup(_tab);
    if (group == null) {
      return const Small('字段表尚未加载。');
    }
    return _genericGroup(group);
  }

  SettingsGroupSpec? _apiGroup(int index) {
    final id = switch (index) {
      0 => 'api.chat',
      1 => 'api.vision',
      2 => 'api.voice',
      3 => 'api.search',
      _ => '',
    };
    return _schema?.group(id);
  }

  Widget _adminCard(LauncherColors colors) {
    return LauncherCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const H2('管理员魔咒'),
          const SizedBox(height: 6),
          const Small(
            '主人在微信私聊发送魔咒后，可在同一私聊发送管理命令。口令只显示是否已设置。',
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Icon(
                _adminConfigured
                    ? Icons.check_circle_outline
                    : Icons.info_outline,
                size: 16,
                color: _adminConfigured ? colors.ok : colors.muted,
              ),
              const SizedBox(width: 7),
              Small(_adminConfigured ? '已设置管理员魔咒' : '未设置管理员魔咒'),
            ],
          ),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (context, constraints) {
              final spell = LauncherField(
                label: '管理员口令',
                controller: _adminSpell,
                hint: _adminConfigured ? '输入新口令可替换' : '设置后只显示是否已设置',
                obscure: true,
              );
              final minutes = LauncherField(
                label: '有效期（分钟）',
                controller: _adminMinutes,
                hint: '30',
                keyboardType: TextInputType.number,
              );
              if (constraints.maxWidth < 560) {
                return Column(
                  children: <Widget>[
                    spell,
                    const SizedBox(height: 10),
                    minutes,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  Expanded(flex: 3, child: spell),
                  const SizedBox(width: 12),
                  SizedBox(width: 170, child: minutes),
                ],
              );
            },
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              LauncherButton(
                '保存魔咒',
                onPressed: _busy ? null : () => _reportSave(_saveAdmin),
              ),
              LauncherButton(
                '清除魔咒',
                danger: true,
                onPressed: _busy ? null : _clearAdmin,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _advancedCard(LauncherColors colors) {
    final groups =
        _schema?.groupsInSection('advanced') ?? const <SettingsGroupSpec>[];
    return LauncherCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const H2('高级模式'),
          const SizedBox(height: 6),
          const Small('群聊、微信数据与管道、联网与链接、服务端口。点页签展开对应分组。'),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (var i = 0; i < groups.length; i++)
                LauncherChip(
                  label: groups[i].title,
                  selected: _advancedTab == i,
                  onTap: () async {
                    if (!await AutoSaveForm.flushAll()) return;
                    if (mounted) {
                      setState(() => _advancedTab = _advancedTab == i ? -1 : i);
                    }
                  },
                ),
            ],
          ),
          if (_advancedTab >= 0) ...<Widget>[
            const SizedBox(height: 12),
            if (_advancedTab >= groups.length)
              const Small('字段表尚未加载。')
            else ...<Widget>[
              _genericGroup(groups[_advancedTab]),
              const SizedBox(height: 10),
              Align(
                  alignment: Alignment.centerLeft,
                  child: LauncherButton('这一组恢复默认',
                      onPressed: _busy
                          ? null
                          : () {
                              final group = groups[_advancedTab];
                              _resetFields(
                                  group.title,
                                  group.fields
                                      .where((field) => field.kind != 'secret')
                                      .map((field) => field.path)
                                      .toList());
                            })),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: LauncherButton(
                  '保存${groups[_advancedTab].title}',
                  icon: Icons.save_outlined,
                  onPressed: _busy
                      ? null
                      : () =>
                          _reportSave(() => _saveGroup(groups[_advancedTab])),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Future<void> _importLegacyMemory() async {
    if (_memoryBusy) return;
    if (!await AutoSaveForm.flushAll() || !mounted) return;
    setState(() {
      _memoryBusy = true;
      _memoryStatus = '正在检查旧版记忆…';
    });
    final service = LegacyMemoryImport(
      c.api,
      offlineAutoUpgrade: c.platform.runAutoMemoryUpgrade,
    );
    try {
      if (!c.snapshot.nodeReady) {
        setState(() => _memoryStatus = '内核未运行，正在执行停机转换…');
        final applied = await service.autoUpgradeOffline();
        if (!mounted) return;
        setState(() {
          _memoryStatus = applied['status'] == 'done'
              ? '已自动转换，共 ${applied['chats'] ?? 0} 个会话、'
                  '${applied['messages'] ?? 0} 条原文；原文件已备份。'
              : '没有需要转换的旧记忆。';
        });
        return;
      }
      final status = await service.inspect();
      if (!mounted) return;
      if (status['pending'] != true) {
        setState(() => _memoryStatus = '没有发现待转换的旧版记忆，或已经转过了。');
        return;
      }
      final plan = status['plan'] is Map
          ? status['plan'] as Map<String, dynamic>
          : const <String, dynamic>{};
      final accepted = await showAppDialog(context,
          title: '转换旧版记忆',
          body:
              '发现旧版记忆：\n\n· 新增 ${plan['imported'] ?? 0} 个聊天\n· 合并 ${plan['merged'] ?? 0} 个已有聊天\n· 补进 ${plan['messages'] ?? 0} 条消息 / ${plan['notes'] ?? 0} 条偏好\n\n开始转换吗？原文件会保留，转换前也会自动备份当前记忆。',
          confirm: '开始转换');
      if (!mounted) return;
      if (!accepted) {
        setState(() => _memoryStatus = '已取消，什么都没改。');
        return;
      }
      setState(() => _memoryStatus = '正在转换…');
      final result = await service.apply();
      if (!mounted) return;
      if (result['idle'] == true) {
        setState(() => _memoryStatus = '没有需要转换的旧记忆。');
        return;
      }
      final summary =
          '完成：新增 ${result['imported'] ?? 0} 个聊天、合并 ${result['merged'] ?? 0} 个，补进 ${result['messages'] ?? 0} 条消息 / ${result['notes'] ?? 0} 条偏好。';
      setState(() => _memoryStatus = summary);
      await showAppDialog(context,
          title: '记忆已导入',
          body: '记忆已导入并转换格式。\n\n$summary\n\n原文件保留在 data/memory/legacy/。');
      if (!mounted) return;
      await service.acknowledge();
    } catch (error) {
      if (mounted) setState(() => _memoryStatus = '旧版记忆操作失败：$error');
    } finally {
      if (mounted) setState(() => _memoryBusy = false);
    }
  }

  Widget _legacyMemoryBlock() =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Divider(),
        const Label('旧版记忆'),
        const SizedBox(height: 6),
        const Small('内核运行时可检查并导入旧版快照。转换前会备份当前记忆，原文件保留。'),
        const SizedBox(height: 8),
        LauncherButton(_memoryBusy ? '正在处理…' : '重新检查并转换',
            onPressed: _memoryBusy ? null : _importLegacyMemory),
        if (_memoryStatus.isNotEmpty) ...[
          const SizedBox(height: 6),
          Small(_memoryStatus),
        ],
      ]);
  Widget _groupReplyMode() {
    final occasional = _fieldValues['group.requireAt'] == false ||
        _fieldValues['group.freeChat'] == true;
    return FieldRow(
        label: '群聊回复方式',
        note: '主人和发言范围仍按各自的设置判断。',
        child: LauncherCombo(
            value: occasional ? '允许偶尔插话' : '被点名时回复',
            items: const ['被点名时回复', '允许偶尔插话'],
            enabled: !_busy,
            autoSave: false,
            onChanged: (value) async {
              if (value == null || _busy) return;
              setState(() => _busy = true);
              try {
                await _enqueueSave(() async {
                  await settingsService.saveGroup(configPatch: {
                    'group.requireAt': true,
                    'group.freeChat': value == '允许偶尔插话'
                  });
                });
                if (mounted) {
                  setState(() {
                    _fieldValues['group.requireAt'] = true;
                    _fieldValues['group.freeChat'] = value == '允许偶尔插话';
                    _status = '群聊回复方式已保存。';
                  });
                }
              } catch (error) {
                if (mounted) setState(() => _status = '群聊回复方式保存失败：$error');
              } finally {
                if (mounted) setState(() => _busy = false);
              }
            }));
  }

  Widget _genericGroup(SettingsGroupSpec group) {
    final colors = LauncherTheme.of(context).colors;
    final content = Builder(
        builder: (formContext) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (group.note.isNotEmpty) ...<Widget>[
                  Small(group.note),
                  const SizedBox(height: 10),
                ],
                if (group.id == 'advanced.group') ...[
                  _groupReplyMode(),
                  const SizedBox(height: 10),
                ],
                for (final field in group.fields)
                  if (_fieldVisible(group, field)) ...<Widget>[
                    _genericField(field, formContext),
                    const SizedBox(height: 10),
                  ],
                if (group.id == 'advanced.runtime') _legacyMemoryBlock(),
                if (group.fields.isEmpty)
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: colors.fieldBg,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: colors.line),
                    ),
                    child: const Small('这一组没有可编辑字段。'),
                  ),
              ],
            ));
    if (group.section == 'api') return content;
    return AutoSaveForm(
        key: ValueKey(group.id), save: () => _saveGroup(group), child: content);
  }

  bool _fieldVisible(SettingsGroupSpec group, SettingsFieldSpec field) {
    if (group.id == 'advanced.group') {
      if ({'group.requireAt', 'group.freeChat'}.contains(field.path)) {
        return false;
      }
      if (field.path == 'group.freeChatChance' &&
          _fieldValues['group.requireAt'] != false &&
          _fieldValues['group.freeChat'] != true) {
        return false;
      }
    }
    if (group.id == 'api.vision') {
      final provider = _stringValue('visionProvider');
      if (provider.isEmpty &&
          {'visionModel', 'visionBaseUrl', 'visionApiKey'}
              .contains(field.path)) {
        return false;
      }
      if (field.path == 'visionBaseUrl' && provider != 'custom') return false;
    }
    final condition = field.visibleWhen;
    if (condition != null) {
      final value = _fieldValues['${condition['field']}'];
      if (condition.containsKey('equals') && value != condition['equals']) {
        return false;
      }
      if (condition.containsKey('notEquals') &&
          value == condition['notEquals']) {
        return false;
      }
    }
    if (group.id == 'api.voice' &&
        const <String>{
          'voice.apiKey',
          'voice.baseUrl',
          'voice.model',
        }.contains(field.path)) {
      return _stringValue('voice.provider') != 'follow';
    }
    return true;
  }

  Map<String, String> _visionProviders() {
    final providers = _settings['providers'];
    final choices = <String, String>{};
    if (providers is Map) {
      final chat = providers[_provider.text];
      if (chat is Map &&
          (chat['visionModels'] as List? ?? []).contains(_model.text)) {
        choices[''] = '自动跟随聊天模型';
      }
      for (final entry in providers.entries) {
        final info = entry.value;
        if (info is Map && (info['visionModels'] as List? ?? []).isNotEmpty) {
          choices['${entry.key}'] = '${info['label']}（${entry.key}）';
        }
      }
    }
    choices['custom'] = '自定义（自己填接口地址和模型）';
    return choices;
  }

  List<String> _modelsFor(String provider, {bool includeVision = false}) {
    final info = (_settings['providers'] as Map?)?[provider];
    if (info is! Map) return [];
    return <String>{
      if (includeVision)
        ...List<String>.from((info['visionModels'] as List?) ?? []),
      ...List<String>.from((info['models'] as List?) ?? []),
    }.toList();
  }

  String _stringValue(String path) {
    final controller = _fieldControllers[path];
    if (controller != null) return controller.text;
    final draft = _fieldValues[path];
    if (draft != null) return '$draft';
    final settings = _valueAt(_settings, path);
    if (settings != null) return '$settings';
    return _read(path);
  }

  Widget _dialogueBudget(SettingsFieldSpec field, BuildContext formContext) {
    const tiers = {
      2000: '极简 2,000',
      5500: '默认 5,500',
      10000: '标准 10,000',
      20000: '重度 20,000',
    };
    final min = (field.min ?? 2000).toDouble();
    final max = (field.max ?? 20000).toDouble();
    final step = field.step ?? 100;
    final controller = _controllerFor(field);
    final colors = LauncherTheme.of(context).colors;

    void choose(int next) {
      final text = '$next';
      if (text == controller.text) return;
      controller.value = TextEditingValue(
          text: text, selection: TextSelection.collapsed(offset: text.length));
      AutoSaveForm.of(formContext)?.changed();
    }

    return FieldRow(
      label: field.label,
      child: ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (context, editing, _) {
          final number = int.tryParse(editing.text.trim(), radix: 10);
          // 输入框可以超出常用范围，限制滑块位置时不能改写用户的精确值。
          final position = (number ?? 5500).toDouble().clamp(min, max);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Row(children: [
                  Expanded(
                      child: Slider(
                    value: position,
                    min: min,
                    max: max,
                    divisions: ((max - min) / step).round(),
                    activeColor: colors.accent,
                    inactiveColor: colors.surface3,
                    onChanged: (value) => choose(value.round()),
                  )),
                  const SizedBox(width: 8),
                  SizedBox(
                      width: 104,
                      child: LauncherField(
                        controller: controller,
                        keyboardType: TextInputType.number,
                      )),
                ]),
              ),
              const SizedBox(height: 4),
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final tier in tiers.entries)
                  LauncherChip(
                    label: tier.value,
                    selected: number == tier.key,
                    onTap: () => choose(tier.key),
                  ),
              ]),
              const SizedBox(height: 6),
              const Small('每轮带入的聊天记录和记忆。滑条范围 2,000–20,000，手动输入最低 1,000。'),
              if (number == null || number < (field.inputMin ?? 1000))
                Small('请填写不低于 1,000 的整数。', color: colors.warn)
              else if (number > max)
                Small('单轮输入最多 64,000 token，包含人设和对话。请为人设留出空间。',
                    color: colors.warn),
            ],
          );
        },
      ),
    );
  }

  Widget _genericField(SettingsFieldSpec field, BuildContext formContext) {
    if (field.kind == 'sliderInput' && field.path == 'memory.dialogueBudget') {
      return _dialogueBudget(field, formContext);
    }
    final colors = LauncherTheme.of(context).colors;
    if (field.kind == 'multiselect') {
      final selected =
          List<String>.from((_fieldValues[field.path] as List?) ?? []);
      return FieldRow(
          label: field.label,
          child: Wrap(spacing: 12, runSpacing: 8, children: [
            for (final option in field.options)
              LauncherCheckbox(
                value: selected.contains(option.value),
                label: option.label,
                onChanged: (enabled) {
                  setState(() {
                    if (enabled) {
                      selected.add(option.value);
                    } else {
                      selected.remove(option.value);
                    }
                    _fieldValues[field.path] = selected;
                  });
                },
              )
          ]));
    }
    if (field.path == 'visionModel') {
      return FieldRow(
          label: field.label,
          child: LauncherModelField(
              controller: _controllerFor(field),
              candidates: _modelsFor(_stringValue('visionProvider'),
                  includeVision: true)));
    }
    if (field.path == 'visionProvider') {
      final choices = _visionProviders();
      return FieldRow(
          label: field.label,
          child: LauncherCombo(
              value: choices[_stringValue(field.path)] ?? '',
              items: choices.values.toList(),
              onChanged: (label) {
                final key =
                    choices.entries.firstWhere((e) => e.value == label).key;
                setState(() {
                  _fieldValues[field.path] = key;
                  _controllerFor(field).text = key;
                  final model = _schema!
                      .group('api.vision')!
                      .fields
                      .firstWhere((f) => f.path == 'visionModel');
                  final url = _schema!
                      .group('api.vision')!
                      .fields
                      .firstWhere((f) => f.path == 'visionBaseUrl');
                  final preset = (_settings['providers'] as Map?)?[key];
                  if (key == 'custom') {
                    if (_controllerFor(url).text.isEmpty) {
                      _controllerFor(url).text = _baseUrl.text;
                    }
                    if (_controllerFor(model).text.isEmpty) {
                      _controllerFor(model).text = _model.text;
                    }
                  } else if (preset is Map) {
                    final list = _modelsFor(key, includeVision: true);
                    _controllerFor(model).text = list.firstOrNull ?? '';
                  }
                });
              }));
    }
    if (field.kind == 'bool') {
      return FieldRow(
        label: field.label,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            LauncherCheckbox(
              value: _fieldValues[field.path] == true,
              onChanged: (value) {
                setState(() => _fieldValues[field.path] = value);
              },
              label: field.hint.isEmpty ? field.label : field.hint,
            ),
          ],
        ),
      );
    }
    if (field.options.isNotEmpty) {
      final current = '${_fieldValues[field.path] ?? ''}';
      final option = field.options.where((item) => item.value == current);
      final label = option.isEmpty ? current : option.first.label;
      return FieldRow(
        label: field.label,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            LauncherCombo(
              value: label,
              items: field.options.map((item) => item.label).toList(),
              onChanged: (selected) {
                if (selected == null) return;
                final picked = field.options
                    .where((item) => item.label == selected)
                    .firstOrNull;
                setState(() {
                  _fieldValues[field.path] = picked?.value ?? selected;
                  if (_isTextLike(field)) {
                    _controllerFor(field).text = picked?.value ?? selected;
                  }
                });
              },
            ),
            if (field.hint.isNotEmpty) ...<Widget>[
              const SizedBox(height: 4),
              Small(field.hint),
            ],
          ],
        ),
      );
    }
    if (field.kind == 'slider') {
      final min = (field.min ?? 0).toDouble();
      final max = (field.max ?? 100).toDouble();
      final raw = _fieldValues[field.path];
      final value = raw is num ? raw.toDouble().clamp(min, max) : min;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: <Widget>[
            SizedBox(width: 118, child: Label(field.label)),
            Expanded(
              child: Slider(
                value: value,
                min: min,
                max: max,
                divisions: max > min ? (max - min).round() : null,
                activeColor: colors.accent,
                inactiveColor: colors.surface3,
                onChanged: (next) {
                  setState(() {
                    _fieldValues[field.path] =
                        field.isInteger ? next.round() : next;
                  });
                  AutoSaveForm.of(formContext)?.changed();
                },
              ),
            ),
            SizedBox(
              width: 74,
              child: Small(
                '${field.isInteger ? value.round() : value.toStringAsFixed(1)}${field.unit}',
                textAlign: TextAlign.right,
              ),
            ),
          ],
        ),
      );
    }
    final controller = _controllerFor(field);
    return FieldRow(
      label: field.label,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          LauncherField(
            controller: controller,
            hint: field.hint,
            obscure: field.kind == 'secret',
            maxLines: field.kind == 'multiline' ? 3 : 1,
            minLines: field.kind == 'multiline' ? 3 : null,
            keyboardType: field.numeric ? TextInputType.number : null,
          ),
          if (field.unit.isNotEmpty) ...<Widget>[
            const SizedBox(height: 3),
            Small(field.unit),
          ],
        ],
      ),
    );
  }
}
