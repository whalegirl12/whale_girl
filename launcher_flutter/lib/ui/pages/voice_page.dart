import 'package:material_ui/material_ui.dart';
import '../../app/launcher_controller.dart';
import '../../platform/voice_host.dart';
import '../../ui/widgets/launcher_widgets.dart';

class VoicePage extends StatefulWidget {
  const VoicePage({super.key, required this.controller, this.voiceHost});
  final LauncherAppController controller;
  final VoiceHost? voiceHost;
  @override
  State<VoicePage> createState() => _VoicePageState();
}

class _VoicePageState extends State<VoicePage> {
  static const _scope = 'launcher/settings/voice';
  bool _draftReady = false;
  bool _restoringDraft = false;
  Map<String, TextEditingController> get _draftFields => {
        'key': _key,
        'model': _model,
        'voice': _voice,
        'preview': _preview,
        'speed': _speed,
        'instructions': _instructions,
        'hotkey': _hotkey,
        'timeout': _timeout,
        'probability': _probability,
        'search': _search,
      };
  Map<String, Object?> _draftSnapshot() => {
        'settings': Map<String, dynamic>.from(_settings),
        for (final entry in _draftFields.entries) entry.key: entry.value.text,
      };
  void _stageDraft() {
    if (!_draftReady || _restoringDraft) return;
    widget.controller.themeSettingsDrafts.update(_scope, _draftSnapshot());
  }

  void _change(VoidCallback action) {
    setState(action);
    _stageDraft();
  }

  void _restoreDraft() {
    final draft = widget.controller.themeSettingsDrafts.read(_scope);
    _settings = Map<String, dynamic>.from(draft['settings'] as Map);
    for (final entry in _draftFields.entries) {
      entry.value.text = draft[entry.key] as String;
    }
  }

  late final host =
      widget.voiceHost ?? VoiceHost(widget.controller.platform.rootDirectory);
  final _key = TextEditingController();
  final _model = TextEditingController();
  final _voice = TextEditingController();
  final _preview = TextEditingController(text: '你好呀，我是鲸鲸。');
  final _speed = TextEditingController();
  final _instructions = TextEditingController();
  final _hotkey = TextEditingController();
  final _timeout = TextEditingController();
  final _probability = TextEditingController();
  final _search = TextEditingController();
  Map<String, dynamic> _settings = {};
  List<Map<String, dynamic>> _providers = [],
      _devices = [],
      _models = [],
      _voices = [];
  bool _loading = true, _busy = false, _cancelling = false;
  String? _testId;
  final Map<String, int> _requestRevision = {};
  String _status = '正在读取语音配置…';
  String _deviceError = '';
  String get provider => '${_settings['Provider'] ?? 'breezeblue'}';
  Map<String, dynamic>? get providerInfo =>
      _providers.where((p) => p['Id'] == provider).firstOrNull;

  @override
  void initState() {
    super.initState();
    for (final field in _draftFields.values) {
      field.addListener(_stageDraft);
    }
    _search.addListener(_refreshSearch);
    _load();
  }

  void _refreshSearch() => setState(() {});

  @override
  void dispose() {
    for (final editor in [
      _key,
      _model,
      _voice,
      _speed,
      _preview,
      _instructions,
      _hotkey,
      _timeout,
      _probability,
      _search
    ]) {
      editor.dispose();
    }
    super.dispose();
  }

  List<Map<String, dynamic>> _maps(dynamic raw) =>
      raw is List ? raw.whereType<Map<String, dynamic>>().toList() : [];

  Future<void> _load() async {
    try {
      final result = await host.call('load');
      if (!mounted) return;
      _change(() {
        _restoringDraft = true;
        _settings = Map<String, dynamic>.from(result['settings'] as Map);
        _providers = _maps(result['providers']);
        final selectedProvider = _providers
            .where((row) => row['Id'] == _settings['Provider'])
            .firstOrNull;
        _models = _maps(selectedProvider?['models']);
        _voices = _maps(selectedProvider?['voices']);
        _deviceError = '${result['deviceError'] ?? ''}';
        _devices = _maps(result['devices']);
        _model.text = '${_settings['Model'] ?? ''}';
        _voice.text = '${_settings['Voice'] ?? ''}';
        if (_settings['Provider'] == 'volcengine') {
          _model.text = '${_settings['Model'] ?? 'standard'}';
          _voice.text =
              '${_settings[_model.text == 'clone' ? 'CloneVoice' : 'StandardVoice'] ?? _settings['Voice'] ?? ''}';
        }
        _speed.text = '${_settings['Speed'] ?? 1.0}';
        _instructions.text = '${_settings['Instructions'] ?? ''}';
        _hotkey.text = '${_settings['RecordingHotkey'] ?? 'Ctrl+Alt'}';
        _timeout.text = '${_settings['SynthTimeoutSec'] ?? 85}';
        _probability.text = '${_settings['Probability'] ?? 25}';
        widget.controller.themeSettingsDrafts.open(_scope, _draftSnapshot());
        _restoreDraft();
        _draftReady = true;
        _restoringDraft = false;
        _loading = false;
        _status = '配置已读取。停止输入 0.3 秒或离开输入框后自动保存。';
      });
    } catch (error) {
      if (mounted) {
        _change(() {
          _loading = false;
          _status = '$error';
        });
      }
    }
  }

  Map<String, dynamic> _snapshot() {
    final chance = double.tryParse(_probability.text);
    final timeout = double.tryParse(_timeout.text);
    final speed = double.tryParse(_speed.text);
    if (chance == null || !chance.isFinite || chance < 0 || chance > 100) {
      throw const FormatException('概率须为 0～100');
    }
    if (timeout == null || !timeout.isFinite || timeout < 5 || timeout > 90) {
      throw const FormatException('合成超时须为 5～90 秒');
    }
    if (provider == 'volcengine' &&
        (speed == null || !speed.isFinite || speed < 0.5 || speed > 2)) {
      throw const FormatException('火山引擎语速倍率须为 0.5～2.0');
    }
    final standardVoice = _model.text == 'standard'
        ? _voice.text.trim()
        : '${_settings['StandardVoice'] ?? ''}';
    final cloneVoice = _model.text == 'clone'
        ? _voice.text.trim()
        : '${_settings['CloneVoice'] ?? ''}';
    return {
      ..._settings,
      'Model': _model.text.trim(),
      'Voice': _voice.text.trim(),
      if (provider == 'volcengine') ...{
        'StandardVoice': standardVoice,
        'CloneVoice': cloneVoice,
        'Speed': speed,
      },
      'Instructions': _instructions.text.trim(),
      'RecordingHotkey': _hotkey.text.trim(),
      'Probability': chance,
      'SynthTimeoutSec': timeout
    };
  }

  Future<void> _save() async {
    if (_loading || !host.supported || _settings.isEmpty) return;
    _stageDraft();
    _rememberModelVoice();
    final savedDraft = _draftSnapshot();
    final snapshot = _snapshot();
    final key = _key.text;
    try {
      final result =
          await host.call('save', {'settings': snapshot, 'key': key});
      if (result['ok'] == false) throw StateError('语音设置保存失败');
      final latest = widget.controller.themeSettingsDrafts.read(_scope);
      // 成功写入的密钥无需继续留在内存草稿；飞行中新输入仍归用户所有。
      final baseline = Map<String, Object?>.from(savedDraft)..['key'] = '';
      if (latest['key'] == key) latest['key'] = '';
      widget.controller.themeSettingsDrafts.commit(_scope, baseline);
      widget.controller.themeSettingsDrafts.update(_scope, latest);
      if (mounted) {
        _change(() {
          if (_key.text == key) _key.clear();
          _status = '语音发送设置已保存。';
        });
      }
    } catch (error) {
      if (mounted) _change(() => _status = '保存失败：$error');
      rethrow;
    }
  }

  Future<void> _action(String action) async {
    if (_busy) return;
    if (action == 'test') {
      if (!await showAppDialog(context,
          title: '发送测试语音',
          body: '将保存配置并向文件传输助手发送真实语音。请确认微信与桥接已启动，录音时不要切换会话。',
          confirm: '发送测试')) {
        return;
      }
    }
    if (mounted) {
      _change(() {
        _busy = true;
        _status = '正在执行…';
      });
    }
    try {
      if (action == 'test') await _save();
      final providerAtStart = provider;
      final revision = (_requestRevision[action] ?? 0) + 1;
      _requestRevision[action] = revision;
      final result = action == 'test'
          ? await host.sendTest((id, message) {
              if (!mounted || _cancelling) return;
              _change(() {
                _testId = id;
                _status = message;
              });
            })
          : await host.call(action, {
              'provider': provider,
              'key': _key.text,
              'model': _model.text,
              if (action == 'preview') ...{
                'settings': _snapshot(),
                'text': _preview.text
              },
              'search': _search.text
            });
      if (!mounted) return;
      if (_requestRevision[action] != revision || provider != providerAtStart) return;
      _change(() {
        if (action == 'models') _models = _maps(result['choices']);
        if (action == 'voices') _voices = _maps(result['choices']);
        _status = '${result['message'] ?? '读取成功'}';
      });
    } catch (error) {
      if (mounted) _change(() => _status = '$error');
    } finally {
      if (mounted) {
        _change(() {
          _busy = false;
          _testId = null;
          _cancelling = false;
        });
      }
    }
  }

  void _rememberModelVoice() {
    if (provider == 'volcengine') return;
    final profiles = Map<String, dynamic>.from((_settings['Profiles'] as Map?) ?? {});
    final profile = Map<String, dynamic>.from((profiles[provider] as Map?) ?? {});
    final voices = Map<String, dynamic>.from((profile['ModelVoices'] as Map?) ?? {});
    if (_model.text.trim().isNotEmpty && _voice.text.trim().isNotEmpty) {
      voices[_model.text.trim()] = _voice.text.trim();
    }
    profiles[provider] = {...profile, 'ModelVoices': voices};
    _settings['Profiles'] = profiles;
  }

  void _changeModel(String id) {
    if (provider == 'volcengine' || id.trim().isEmpty || id.trim() == _model.text.trim()) return;
    _rememberModelVoice();
    final profiles = Map<String, dynamic>.from((_settings['Profiles'] as Map?) ?? {});
    final profile = Map<String, dynamic>.from((profiles[provider] as Map?) ?? {});
    final voices = Map<String, dynamic>.from((profile['ModelVoices'] as Map?) ?? {});
    final defaults = providerInfo?['defaults'] as Map? ?? const {};
    _change(() {
      _model.text = id.trim();
      _voice.text = '${voices[id.trim()] ?? defaults['Voice'] ?? ''}';
      _voices = [];
      _settings['Profiles'] = {...profiles, provider: {...profile, 'ModelVoices': voices}};
      _search.clear();
    });
    AutoSaveForm.of(context)?.changed(immediate: true);
  }

  Future<void> _cancelTest() async {
    final id = _testId;
    if (id == null || _cancelling) return;
    _change(() {
      _cancelling = true;
      _status = '正在取消本次测试…';
    });
    try {
      await host.call('cancel-test', {'testId': id});
    } catch (error) {
      if (mounted && _testId == id) {
        _change(() {
          _cancelling = false;
          _status = '取消请求失败，请重试。$error';
        });
      }
    }
  }

  void _changeProvider(String? label) {
    if (label == null) return;
    _rememberModelVoice();
    for (final key in ['models', 'voices']) {
      _requestRevision[key] = (_requestRevision[key] ?? 0) + 1;
    }
    final next = _providers.firstWhere((p) => p['Name'] == label);
    final profiles =
        Map<String, dynamic>.from((_settings['Profiles'] as Map?) ?? {});
    profiles[provider] = {
      'Model': _model.text,
      'Voice': _voice.text,
      'Instructions': _instructions.text,
      if (provider != 'volcengine')
        'ModelVoices': Map<String, dynamic>.from(
            ((profiles[provider] as Map?)?['ModelVoices'] as Map?) ?? {}),
      if (provider == 'volcengine') ...{
        'StandardVoice': _model.text == 'standard'
            ? _voice.text
            : '${_settings['StandardVoice'] ?? ''}',
        'CloneVoice': _model.text == 'clone'
            ? _voice.text
            : '${_settings['CloneVoice'] ?? ''}',
        'Speed': _speed.text,
      },
    };
    final profile = profiles[next['Id']] ?? next['defaults'];
    _change(() {
      _settings['Profiles'] = profiles;
      _settings['Provider'] = next['Id'];
      _key.clear();
      _models = _maps(next['models']);
      _voices = _maps(next['voices']);
      if (profile is Map) {
        _model.text = '${profile['Model'] ?? ''}';
        final modelVoices = Map<String, dynamic>.from(
            (profile['ModelVoices'] as Map?) ?? {});
        _voice.text = '${modelVoices[_model.text] ?? profile['Voice'] ?? ''}';
        _instructions.text = '${profile['Instructions'] ?? ''}';
      }
      if (next['Id'] == 'volcengine') {
        _model.text =
            '${profile is Map ? profile['Model'] ?? 'standard' : 'standard'}';
        _voice.text =
            '${profile is Map ? profile[_model.text == 'clone' ? 'CloneVoice' : 'StandardVoice'] ?? profile['Voice'] ?? '' : ''}';
        if (profile is Map) {
          _settings['StandardVoice'] =
              profile['StandardVoice'] ?? profile['Voice'] ?? '';
          _settings['CloneVoice'] = profile['CloneVoice'] ?? '';
        }
        _speed.text = '${profile is Map ? profile['Speed'] ?? 1.0 : 1.0}';
      }
    });
  }

  Widget _choices(String label, List<Map<String, dynamic>> options,
      TextEditingController editor) {
    final query = _search.text.trim().toLowerCase();
    // 保留正在使用的音色，筛选不能悄悄改掉用户选择。
    if (editor == _voice && query.isNotEmpty) {
      options = options
          .where((item) =>
              item['Id'] == editor.text ||
              '${item['Id'] ?? ''}'.toLowerCase().contains(query) ||
              '${item['Name'] ?? ''}'.toLowerCase().contains(query))
          .toList();
    }
    return FieldRow(
        label: label,
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (options.isNotEmpty)
            LauncherCombo(
                value: options
                        .where((e) => e['Id'] == editor.text)
                        .map((e) => '${e['Name']}（${e['Id']}）')
                        .firstOrNull ??
                    '',
                items: options.map((e) => '${e['Name']}（${e['Id']}）').toList(),
                onChanged: (value) {
                  final picked = options
                      .firstWhere((e) => '${e['Name']}（${e['Id']}）' == value);
                  if (editor == _model) {
                    _changeModel('${picked['Id']}');
                  } else {
                    _change(() => editor.text = '${picked['Id']}');
                    AutoSaveForm.of(context)?.changed(immediate: true);
                  }
                }),
          LauncherField(controller: editor, hint: '$label ID'),
        ]));
  }

  @override
  Widget build(BuildContext context) => AutoSaveForm(
      save: _save,
      child: PageScroll(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        PageHeader(
            title: '语音发送',
            actions: [RefreshButton(onPressed: _busy ? null : _load)]),
        const SizedBox(height: 12),
        Small(_status),
        const SizedBox(height: 12),
        if (_loading) const LinearProgressIndicator(),
        if (!_loading && _settings.isNotEmpty) ...[
          LauncherCard(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                const H2('语音发送（实验性）'),
                const SizedBox(height: 8),
                LauncherCheckbox(
                    value: _settings['Enabled'] == true,
                    label: '启用语音发送（实验性）',
                    enabled: host.supported,
                    onChanged: (value) =>
                        _change(() => _settings['Enabled'] = value)),
                const Small('录音需要微信前台和虚拟声卡。失败转文字；已发送的消息不会撤回。'),
                const SizedBox(height: 10),
                LauncherField(label: '自动发送概率（%）', controller: _probability),
                Wrap(spacing: 16, children: [
                  LauncherCheckbox(
                      value: _settings['Groups'] == true,
                      label: '群聊',
                      onChanged: (v) => _change(() => _settings['Groups'] = v)),
                  LauncherCheckbox(
                      value: _settings['Private'] == true,
                      label: '私聊',
                      onChanged: (v) =>
                          _change(() => _settings['Private'] = v)),
                ]),
                LauncherField(label: '微信录音快捷键', controller: _hotkey),
                const SizedBox(height: 10),
                LauncherField(label: '合成超时（5～90 秒）', controller: _timeout),
              ])),
          const SizedBox(height: 12),
          LauncherCard(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                const H2('模型与音色'),
                const SizedBox(height: 10),
                FieldRow(
                    label: '语音厂商',
                    child: LauncherCombo(
                        value: '${providerInfo?['Name'] ?? ''}',
                        items: _providers.map((p) => '${p['Name']}').toList(),
                        onChanged: _changeProvider)),
                const SizedBox(height: 10),
                LauncherField(
                    label: '当前厂商 API Key（留空保留）',
                    controller: _key,
                    obscure: true),
                Small(providerInfo?['hasKey'] == true
                    ? '当前厂商已保存 Key'
                    : '当前厂商未保存 Key'),
                const SizedBox(height: 10),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  LauncherButton('打开当前厂商的 Key 页面',
                      onPressed: () => widget.controller.platform
                          .openPath('${providerInfo?['KeyUrl']}')),
                  if (provider != 'volcengine')
                    LauncherButton('测试 API Key 连接',
                        onPressed: _busy ? null : () => _action('check-key')),
                  if (provider != 'volcengine')
                    LauncherButton('刷新模型',
                        onPressed: _busy ? null : () => _action('models')),
                  if (provider != 'volcengine')
                    LauncherButton('刷新音色',
                        onPressed: _busy ? null : () => _action('voices')),
                ]),
                const SizedBox(height: 10),
                if (provider == 'volcengine') ...[
                  FieldRow(
                      label: '合成模式',
                      child: LauncherCombo(
                          value: _model.text,
                          items: const ['standard', 'clone'],
                          itemLabels: const {
                            'standard': '标准音色 2.0',
                            'clone': '已有复刻音色 2.0',
                          },
                          onChanged: (mode) {
                            if (mode == null) return;
                            _change(() {
                              _settings[_model.text == 'clone'
                                  ? 'CloneVoice'
                                  : 'StandardVoice'] = _voice.text;
                              _model.text = mode;
                              _voice.text =
                                  '${_settings[mode == 'clone' ? 'CloneVoice' : 'StandardVoice'] ?? ''}';
                            });
                            AutoSaveForm.of(context)?.changed(immediate: true);
                          })),
                  if (_model.text == 'clone')
                    const Small('复刻音色需先在火山引擎控制台完成训练并取得音色 ID。'),
                  if (_model.text == 'clone')
                    LauncherField(label: '复刻音色 ID', controller: _voice)
                  else ...[
                    LauncherField(
                        label: '音色搜索',
                        controller: _search,
                        hint: '输入名称或 ID，留空查看所有预设'),
                    LauncherButton('查询标准音色',
                        onPressed: _busy ? null : () => _action('voices')),
                    _choices('标准音色 ID', _voices, _voice),
                  ],
                  LauncherField(
                      label: '语速倍率（0.5～2.0）',
                      controller: _speed,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true)),
                  LauncherField(label: '试听文本', controller: _preview),
                  const Small('试听会调用火山引擎并消耗合成额度，仅在本机播放。'),
                  LauncherButton('本地试听',
                      onPressed: _busy ? null : () => _action('preview')),
                ] else ...[
                  _choices('模型', _models, _model),
                  const SizedBox(height: 10),
                  LauncherField(label: '音色搜索', controller: _search),
                  const SizedBox(height: 10),
                  _choices('音色', _voices, _voice),
                ],
                const SizedBox(height: 10),
                if (provider != 'volcengine')
                  LauncherField(
                      label: '语气指令', controller: _instructions, maxLines: 3),
              ])),
          const SizedBox(height: 12),
          LauncherCard(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                const H2('声卡与测试'),
                if (!_loading && _devices.isEmpty)
                  Small(_deviceError.isEmpty
                      ? '未读到播放设备。请检查 VB-CABLE 驱动并点「刷新声卡」。'
                      : '读取播放设备失败：$_deviceError'),
                const SizedBox(height: 8),
                const Small('微信麦克风选 CABLE Output，播放端选 CABLE Input。录音时切换会话会中止。'),
                const SizedBox(height: 10),
                LauncherCombo(
                    value: _devices
                            .where((d) => d['id'] == _settings['Device'])
                            .map((d) => '${d['name']}（${d['id']}）')
                            .firstOrNull ??
                        '',
                    items: _devices
                        .map((d) => '${d['name']}（${d['id']}）')
                        .toList(),
                    onChanged: (label) => _change(() => _settings['Device'] =
                        _devices.firstWhere(
                            (d) => '${d['name']}（${d['id']}）' == label)['id'])),
                const SizedBox(height: 10),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  LauncherButton('刷新声卡', onPressed: _load),
                  LauncherButton('安装 VB-CABLE 官方驱动', onPressed: () async {
                    if (!await showAppDialog(context,
                        title: '安装虚拟声卡',
                        body: '将启动已校验的 VB-CABLE 官方安装程序；按提示安装并重启电脑。',
                        confirm: '打开安装程序')) {
                      return;
                    }
                    try {
                      final result = await widget.controller.handlePhoneAction(
                          'voice-install-driver', {'confirm': true});
                      if (result['ok'] != true) {
                        throw StateError('${result['error'] ?? '驱动安装程序未能启动'}');
                      }
                      if (mounted) {
                        _change(() => _status = '请完成驱动安装并重启，然后刷新声卡。');
                      }
                    } catch (error) {
                      if (mounted) _change(() => _status = '打开驱动安装程序失败：$error');
                    }
                  }),
                  LauncherButton('保存语音配置',
                      kind: LauncherButtonKind.primary,
                      onPressed: _busy
                          ? null
                          : () async {
                              try {
                                await _save();
                              } catch (_) {/* Error is shown in status. */}
                            }),
                  if (_testId != null)
                    LauncherButton('取消本次测试',
                        onPressed: _cancelling ? null : _cancelTest)
                  else
                    LauncherButton('发送测试语音到文件传输助手',
                        onPressed: _busy || _settings['Enabled'] != true
                            ? null
                            : () => _action('test')),
                ]),
              ])),
        ],
      ])));
}
