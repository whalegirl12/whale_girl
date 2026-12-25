import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/launcher_controller.dart';
import '../../app/theme/persona_operations.dart';
import '../../app/launcher_theme.dart';
import '../../data/api/launcher_api.dart';
import '../../ui/widgets/launcher_widgets.dart';
import '../../ui/widgets/contact_picker.dart';
import '../widgets/persona_preset_picker.dart';
import '../widgets/knowledge_panel.dart';

class PersonaPage extends StatefulWidget {
  const PersonaPage({super.key, required this.controller});
  final LauncherAppController controller;

  @override
  State<PersonaPage> createState() => _PersonaPageState();
}

class _PersonaPageState extends State<PersonaPage> {
  static const _draftScope = 'launcher/settings/persona';
  PersonaOperations get _ops => c.personaOperations;
  bool _draftReady = false;
  bool _restoringDraft = false;
  int _draftGeneration = -1;
  int _loadSequence = 0;
  bool _applyingPreset = false;
  final _formKey = GlobalKey<AutoSaveFormState>();
  final _name = TextEditingController();
  final _age = TextEditingController();
  final _job = TextEditingController();
  final _personality = TextEditingController();
  final _appearance = TextEditingController();
  final _experience = TextEditingController();
  final _custom = TextEditingController();
  final _owner = TextEditingController();
  final _aliases = TextEditingController();
  final _privateMaxChars = TextEditingController();
  final _groupMaxChars = TextEditingController();
  final _maxBubbles = TextEditingController();
  final _historyTurns = TextEditingController();
  final _groupHistoryTurns = TextEditingController();
  Map<String, String> _presetIds = {};
  String _preset = '';
  List<String> _presets = const <String>[];
  bool _loading = true;
  bool _saving = false;
  String? _error;
  String _sourcePreset = '';
  String _presetSource = '';
  Map<String, Map<String, dynamic>> _presetInfo = {};
  List<Map<String, dynamic>> _memoryChats = const <Map<String, dynamic>>[];
  String _memorySelection = '';
  String _memoryStatus = '启动内核后可读取对话列表。';
  bool _memoryBusy = false;
  double _emojiChance = 0;
  List<Map<String, String>> _masterAccounts = <Map<String, String>>[];

  LauncherAppController get c => widget.controller;

  Map<String, TextEditingController> get _draftFields => {
        'name': _name,
        'age': _age,
        'job': _job,
        'personality': _personality,
        'appearance': _appearance,
        'background': _experience,
        'customPrompt': _custom,
        'ownerName': _owner,
        'aliases': _aliases,
        'privateMaxChars': _privateMaxChars,
        'groupMaxChars': _groupMaxChars,
        'maxBubbles': _maxBubbles,
        'historyTurns': _historyTurns,
        'groupHistoryTurns': _groupHistoryTurns,
      };

  Map<String, Object?> _draftSnapshot() => {
        for (final entry in _draftFields.entries) entry.key: entry.value.text,
        'emojiChance': _emojiChance,
        'masterAccounts': _masterAccounts
            .map((entry) => Map<String, String>.from(entry))
            .toList(),
      };

  void _stageDraft() {
    if (!_draftReady ||
        _restoringDraft ||
        _draftGeneration != _ops.generation) {
      return;
    }
    c.themeSettingsDrafts.update(_draftScope, _draftSnapshot());
  }

  void _restoreDraft() {
    final draft = c.themeSettingsDrafts.read(_draftScope);
    for (final entry in _draftFields.entries) {
      entry.value.text = draft[entry.key] as String;
    }
    _emojiChance = (draft['emojiChance'] as num).toDouble();
    _masterAccounts = (draft['masterAccounts'] as List)
        .map((entry) => Map<String, String>.from(entry as Map))
        .toList();
  }

  @override
  void initState() {
    super.initState();
    for (final field in _draftFields.values) {
      field.addListener(_stageDraft);
    }
    _load();
  }

  @override
  void dispose() {
    for (final controller in <TextEditingController>[
      _name,
      _age,
      _job,
      _personality,
      _appearance,
      _experience,
      _custom,
      _owner,
      _aliases,
      _privateMaxChars,
      _groupMaxChars,
      _maxBubbles,
      _historyTurns,
      _groupHistoryTurns,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load({bool discardDraft = false}) async {
    final sequence = ++_loadSequence;
    setState(() => _loading = true);
    try {
      final presetsFuture = c.api.personPresets().then<Map<String, dynamic>?>(
            (value) => value,
            onError: (_) => null,
          );
      final results = await Future.wait<Object>([
        c.api.get('/api/persona'),
        c.api.settings(),
        c.api.config(),
      ]);
      final personaResult = results[0] as LauncherApiResult;
      if (!personaResult.ok) {
        throw LauncherApiException(personaResult.error ?? '读取人设失败');
      }
      final data = personaResult.data;
      if (!mounted || sequence != _loadSequence) return;
      final persona = data['persona'] is Map<String, dynamic>
          ? data['persona'] as Map<String, dynamic>
          : data;
      String str(String key) => '${persona[key] ?? ''}';
      final settings = results[1] as Map<String, dynamic>;
      final configData = results[2] as Map<String, dynamic>;
      final config =
          configData['config'] as Map<String, dynamic>? ?? <String, dynamic>{};
      final personaConfig =
          config['persona'] as Map<String, dynamic>? ?? <String, dynamic>{};
      final chatConfig =
          config['chat'] as Map<String, dynamic>? ?? <String, dynamic>{};
      final aliases = personaConfig['aliases'];
      final master = personaConfig['master'] as Map<String, dynamic>? ??
          <String, dynamic>{};
      final names = master['names'] is List
          ? (master['names'] as List).map((value) => '$value').toList()
          : const <String>[];
      final wxids = master['wxids'] is List
          ? (master['wxids'] as List).map((value) => '$value').toList()
          : const <String>[];
      final ownerContacts = master['ownerContacts'];
      final entries = ownerContacts is Map && ownerContacts['entries'] is List
          ? ownerContacts['entries'] as List
          : const <dynamic>[];
      setState(() {
        _restoringDraft = true;
        _name.text = str('name');
        _age.text = str('age');
        _job.text = str('job');
        _personality.text = str('personality');
        _appearance.text = str('appearance');
        _experience.text = str('background');
        _custom.text = str('customPrompt');
        _owner.text = '${settings['userName'] ?? ''}';
        _aliases.text =
            aliases is List ? aliases.map((item) => '$item').join('\n') : '';
        _privateMaxChars.text =
            '${persona['privateMaxChars'] ?? chatConfig['privateMaxChars'] ?? 100}';
        _groupMaxChars.text =
            '${persona['groupMaxChars'] ?? chatConfig['groupMaxChars'] ?? 70}';
        _maxBubbles.text =
            '${persona['maxBubbles'] ?? chatConfig['maxBubbles'] ?? 2}';
        _historyTurns.text = '${persona['historyTurns'] ?? 200}';
        _groupHistoryTurns.text = '${persona['groupHistoryTurns'] ?? 150}';
        _emojiChance =
            ((persona['emojiChance'] ?? chatConfig['emojiChance'] ?? 0) as num)
                    .toDouble() *
                100;
        _masterAccounts = entries.isEmpty
            ? <Map<String, String>>[
                for (var index = 0;
                    index <
                        (names.length > wxids.length
                            ? names.length
                            : wxids.length);
                    index++)
                  {
                    'name': index < names.length ? names[index] : '',
                    'wxid': index < wxids.length ? wxids[index] : '',
                    'wechatId': '',
                  }
              ]
            : entries.whereType<Map<String, dynamic>>().map((entry) {
                final value = Map<String, dynamic>.from(entry);
                return <String, String>{
                  'name': '${value['name'] ?? ''}',
                  'wxid': '${value['wxid'] ?? ''}',
                  'wechatId': '${value['wechatId'] ?? ''}',
                };
              }).toList();
        _sourcePreset = str('sourcePreset');
        // 已应用的人设变更优先于旧表单，不能把上一份人设草稿写回新预设。
        if (_ops.sourcePreset != _sourcePreset || discardDraft) {
          _ops.sourcePreset = _sourcePreset;
          _ops.generation++;
          c.themeSettingsDrafts.close(_draftScope);
        }
        _draftGeneration = _ops.generation;
        c.themeSettingsDrafts.open(_draftScope, _draftSnapshot());
        _restoreDraft();
        _draftReady = true;
        _restoringDraft = false;
        _preset = _sourcePreset;
        final source = data['presetSource'];
        _presetSource = source is String ? source : '';
        _loading = false;
        _error = null;
      });
      try {
        final presetData = await presetsFuture;
        if (presetData == null || !mounted || sequence != _loadSequence) return;
        final raw = presetData['presets'];
        if (raw is List) {
          setState(() {
            _presetIds = {
              for (final item in raw.whereType<Map<String, dynamic>>())
                '${item['name'] ?? item['id']}': '${item['id'] ?? ''}'
            };
            _presetInfo = {
              for (final item in raw.whereType<Map<String, dynamic>>())
                '${item['id']}': item
            };
            _presets = _presetIds.keys.toList();
            _preset = _presetIds.entries
                    .where((entry) => entry.value == _preset)
                    .map((entry) => entry.key)
                    .firstOrNull ??
                '';
          });
        }
      } catch (_) {}
    } on LauncherApiException catch (error) {
      if (!mounted || sequence != _loadSequence) return;
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  Future<void> _applyPreset() async {
    if (_loading || _applyingPreset) return;
    final id = _presetIds[_preset];
    if (id == null || id.isEmpty) return;
    _stageDraft();
    if (c.themeSettingsDrafts.isDirty(_draftScope) &&
        !await showAppDialog(context,
            title: '应用选中预设',
            body: '应用后将替换当前人设及未保存的编辑。确定继续？',
            confirm: '替换并应用')) {
      return;
    }
    if (!mounted) return;
    setState(() => _applyingPreset = true);
    // 先让正在写入的旧请求结束，再应用预设；排队中的旧草稿不再写入。
    _loadSequence++;
    try {
      await _ops.select(() async {
        final result = await c.api.post('/api/persona/preset', {'id': id});
        if (!result.ok) throw LauncherApiException(result.error ?? '应用失败');
      });
      if (!mounted) return;
      await _load();
    } catch (error) {
      if (mounted) {
        _draftGeneration = _ops.generation;
        setState(() => _error = '$error');
      }
    } finally {
      if (mounted) setState(() => _applyingPreset = false);
    }
  }

  Future<void> _save() async {
    if (_applyingPreset ||
        !_draftReady ||
        _draftGeneration != _ops.generation) {
      return;
    }
    _stageDraft();
    final savedDraft = _draftSnapshot();
    final generation = _draftGeneration;
    final sourcePreset = _sourcePreset;
    if (mounted) setState(() => _saving = true);
    try {
      await _ops.enqueue(() async {
        if (generation != _ops.generation) return;
        final current = await c.api.get('/api/persona');
        if (!current.ok) {
          throw LauncherApiException(current.error ?? '读取当前人设失败');
        }
        final persona = current.data['persona'] is Map
            ? current.data['persona'] as Map
            : current.data;
        if (generation != _ops.generation) return;
        if ('${persona['sourcePreset'] ?? ''}' != sourcePreset) {
          _ops.sourcePreset = null;
          _ops.generation++;
          if (mounted) await _load();
          return;
        }
        String text(String key) => (savedDraft[key] as String).trim();
        final masters =
            (savedDraft['masterAccounts'] as List).cast<Map<String, String>>();
        final result = await c.api.post('/api/persona', {
          'name': text('name'),
          'age': int.tryParse(text('age')) ?? 23,
          'job': text('job'),
          'personality': text('personality'),
          'appearance': text('appearance'),
          'background': text('background'),
          'customPrompt': text('customPrompt'),
          'ownerName': text('ownerName'),
          'aliases': text('aliases')
              .split(RegExp(r'\r?\n'))
              .map((line) => line.trim())
              .where((line) => line.isNotEmpty)
              .toList(growable: false),
          'privateMaxChars':
              (int.tryParse(text('privateMaxChars')) ?? 100).clamp(40, 800),
          'groupMaxChars':
              (int.tryParse(text('groupMaxChars')) ?? 70).clamp(20, 300),
          'maxBubbles': (int.tryParse(text('maxBubbles')) ?? 2).clamp(1, 8),
          'historyTurns':
              (int.tryParse(text('historyTurns')) ?? 200).clamp(4, 400),
          'groupHistoryTurns':
              (int.tryParse(text('groupHistoryTurns')) ?? 150).clamp(2, 300),
          'emojiChance': (savedDraft['emojiChance'] as num) / 100,
        });
        if (!result.ok) throw LauncherApiException(result.error ?? '保存失败');
        final ownerResult = await c.api.post(
            '/api/settings', <String, dynamic>{'userName': text('ownerName')});
        if (!ownerResult.ok) {
          throw LauncherApiException(ownerResult.error ?? '称呼保存失败');
        }
        await c.api.patchConfig(<String, dynamic>{
          'persona.master.names': masters
              .map((entry) => entry['name'] ?? '')
              .where((name) => name.trim().isNotEmpty)
              .toList(),
          'persona.master.wxids':
              masters.map((entry) => entry['wxid'] ?? '').toList(),
          'persona.master.ownerContacts': <String, dynamic>{
            'entries': masters,
          },
        });
        if (generation == _ops.generation) {
          final latestDraft = c.themeSettingsDrafts.read(_draftScope);
          c.themeSettingsDrafts.commit(_draftScope, savedDraft);
          c.themeSettingsDrafts.update(_draftScope, latestDraft);
        }
      });
      if (mounted) setState(() => _error = null);
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = '$error';
          _saving = false;
        });
      }
      rethrow;
    }
    if (mounted) setState(() => _saving = false);
  }

  Future<void> _editPersonaTitle() async {
    final id = _presetIds[_preset];
    if (_presetInfo[_preset]?['source'] == 'user') {
      await _presetAction('rename');
      return;
    }
    if (_preset.isNotEmpty && id != _sourcePreset) {
      if (mounted) setState(() => _error = '先应用选中的人设，再创建自定义名称。');
      return;
    }
    await _presetAction('save');
  }

  Future<void> _presetAction(String action) async {
    final id = _presetIds[_preset];
    try {
      if (action == 'save') {
        final name = await showAppPrompt(context,
            title: '另存为人设预设',
            label: '预设标题（1～40 字）',
            initial: _name.text,
            maxLength: 40);
        if (name == null || name.isEmpty) return;
        await _save();
        final result =
            await c.api.post('/api/persona/preset/save', {'name': name});
        if (!result.ok) throw LauncherApiException(result.error ?? '创建失败');
      } else {
        if (id == null) return;
        final body = <String, dynamic>{'id': id};
        if (action == 'rename') {
          final name = await showAppPrompt(context,
              title: '重命名预设', label: '预设标题', initial: _preset, maxLength: 40);
          if (name == null || name.isEmpty) return;
          body['name'] = name;
        } else if (action == 'delete' || action == 'reset-market') {
          if (!await showAppDialog(context,
              title: action == 'delete' ? '删除预设' : '恢复作者版本',
              body: action == 'delete' ? '删除后无法从启动器撤销。' : '将清除这个市场人设的本地修改。',
              danger: true)) {
            return;
          }
        } else if (action == 'update') {
          await _save();
          action = 'save';
          body['name'] = _preset;
        }
        Future<void> perform() async {
          final result = await c.api.post('/api/persona/preset/$action', body);
          if (!result.ok) throw LauncherApiException(result.error ?? '操作失败');
        }

        if (action == 'reset-market') {
          await _ops.select(perform);
        } else {
          await perform();
        }
      }
      if (mounted) await _load(discardDraft: action == 'reset-market');
    } catch (error) {
      if (mounted) {
        if (action == 'reset-market') _draftGeneration = _ops.generation;
        setState(() => _error = '$error');
      }
    }
  }

  Future<void> _export(bool promptOnly) async {
    try {
      if (!await showAppDialog(context,
          title: '打包分享',
          body: promptOnly
              ? '仅导出自定义补充提示词。请确认正文不含个人信息。'
              : '导出人设和表达设置，不含账号、密钥或聊天记忆。请检查正文是否含个人信息。',
          confirm: '继续')) {
        return;
      }
      if (!mounted) return;
      final title = await showAppPrompt(context,
          title: '打包分享', label: '分享包名称', initial: _name.text);
      if (title == null || title.isEmpty || !mounted) return;
      final author =
          await showAppPrompt(context, title: '打包分享', label: '作者昵称（公开显示）');
      if (author == null || author.isEmpty || !mounted) return;
      final id = await showAppPrompt(context,
          title: '打包分享',
          label: '包 ID：小写字母、数字、短横线',
          initial: 'persona-${DateTime.now().millisecondsSinceEpoch}',
          maxLength: 48);
      if (id == null || !mounted) return;
      final version = await showAppPrompt(context,
          title: '打包分享', label: '版本', initial: '1.0.0');
      if (version == null || !mounted) return;
      if (!RegExp(r'^[a-z][a-z0-9-]{0,47}$').hasMatch(id) ||
          !RegExp(r'^\d+\.\d+\.\d+(\.\d+)?$').hasMatch(version)) {
        throw const FormatException('包 ID 或版本无效');
      }
      final location = await getSaveLocation(
          suggestedName: '$id-$version.zip',
          acceptedTypeGroups: const [
            XTypeGroup(label: '人设插件包', extensions: ['zip'])
          ]);
      if (location == null) return;
      await _save();
      final result = await c.api.post('/api/persona/export', {});
      if (!result.ok) throw LauncherApiException(result.error ?? '导出失败');
      final original = result.data['persona'];
      if (original is! Map<String, dynamic>) {
        throw const FormatException('人设数据无效');
      }
      final document = promptOnly
          ? <String, dynamic>{'customPrompt': original['customPrompt']}
          : original;
      if (promptOnly && ('${document['customPrompt'] ?? ''}'.trim().isEmpty)) {
        throw const FormatException('仅分享提示词需要非空的自定义提示词');
      }
      final manifest = {
        'Id': id,
        'Name': title,
        'Author': author,
        'Version': version,
        'Api': 1,
        'Kind': 'persona',
        'MinAppVersion': promptOnly ? '4.1.0' : '4.1.5',
        'Description': promptOnly ? '纯提示词人设' : '可编辑的人设与表达设置',
        'AppCompatibility': [
          {'Api': 1, 'MinAppVersion': promptOnly ? '4.1.0' : '4.1.5'},
          {'Api': 2, 'MinAppVersion': '1.0.0'}
        ]
      };
      final archive = Archive();
      final payload = utf8.encode(jsonEncode(document));
      if (payload.length > (promptOnly ? 64 : 192) * 1024) {
        throw const FormatException('人设文件超出大小限制');
      }
      archive.addFile(
          ArchiveFile.bytes('plugin.json', utf8.encode(jsonEncode(manifest))));
      archive.addFile(ArchiveFile.bytes('persona.json', payload));
      await File(location.path)
          .writeAsBytes(ZipEncoder().encode(archive), flush: true);
      if (mounted) setState(() => _error = null);
    } catch (error) {
      if (mounted) setState(() => _error = '导出失败：$error');
    }
  }

  String _memoryKey(Map<String, dynamic> chat) =>
      '${chat['key'] ?? chat['chatId'] ?? ''}';

  String _memoryLabel(Map<String, dynamic> chat) =>
      '${chat['label'] ?? chat['title'] ?? '未命名对话'}（${_memoryKey(chat)}）';

  Future<void> _loadMemoryChats() async {
    if (_memoryBusy) return;
    setState(() {
      _memoryBusy = true;
      _memoryStatus = '正在读取对话列表…';
    });
    try {
      final result = await c.api.get('/api/memory/chats');
      if (!result.ok) {
        throw LauncherApiException(result.error ?? '读取对话失败');
      }
      final raw = result.data['chats'] ?? result.data['groups'];
      final chats = raw is List
          ? raw
              .whereType<Map<String, dynamic>>()
              .map(Map<String, dynamic>.from)
              .toList(growable: false)
          : const <Map<String, dynamic>>[];
      final keys = chats.map(_memoryKey).toList(growable: false);
      setState(() {
        _memoryChats = chats;
        _memorySelection =
            _memorySelection.isNotEmpty && keys.contains(_memorySelection)
                ? _memorySelection
                : keys.firstOrNull ?? '';
        _memoryStatus = chats.isEmpty ? '暂无已保存记忆的对话。' : '已列出保存记忆的对话。';
      });
    } catch (error) {
      if (mounted) setState(() => _memoryStatus = '读取对话失败：$error');
    } finally {
      if (mounted) setState(() => _memoryBusy = false);
    }
  }

  Future<void> _editMasterAccount([int? index]) async {
    final current = index == null ? <String, String>{} : _masterAccounts[index];
    try {
      final contacts = await c.api.contacts();
      if (!mounted) return;
      final selected = await showContactPicker(
        context,
        contacts: contacts.where((item) {
          final id = '${item['wxid'] ?? item['id'] ?? ''}'.trim().toLowerCase();
          return !contactIsGroup(item) &&
              id.isNotEmpty &&
              id != 'filehelper' &&
              id != 'unknown' &&
              !_masterAccounts.asMap().entries.any((entry) =>
                  entry.key != index &&
                  (entry.value['wxid'] ?? '').toLowerCase() == id);
        }).toList(),
        title: index == null ? '选择主人联系人' : '更换主人联系人',
        selectedIds: current['wxid']?.isNotEmpty == true
            ? <String>{current['wxid']!}
            : const <String>{},
      );
      if (selected == null || selected.isEmpty || !mounted) return;
      final contact = selected.first;
      final wxid = '${contact['wxid'] ?? contact['id'] ?? ''}'.trim();
      final name =
          '${contact['name'] ?? contact['nickname'] ?? contact['remark'] ?? contact['label'] ?? ''}'
              .trim();
      if (wxid.isEmpty || name.isEmpty) {
        setState(() => _error = '所选联系人缺少昵称或微信内部 ID，未修改主人名单。');
        return;
      }
      final entry = <String, String>{
        'name': name,
        'wxid': wxid,
        'wechatId': '${contact['wechatId'] ?? ''}'.trim(),
      };
      setState(() {
        if (index == null) {
          _masterAccounts.add(entry);
        } else {
          _masterAccounts[index] = entry;
        }
      });
      _stageDraft();
      _formKey.currentState?.changed(immediate: true);
    } catch (error) {
      if (mounted) setState(() => _error = '读取联系人失败：$error');
    }
  }

  void _removeMasterAccount(int index) {
    setState(() => _masterAccounts.removeAt(index));
    _stageDraft();
    _formKey.currentState?.changed(immediate: true);
  }

  Future<void> _resetSelectedMemory() async {
    if (_memoryBusy || _memorySelection.isEmpty) return;
    final key = _memorySelection;
    if (!_memoryChats.any((chat) => _memoryKey(chat) == key)) return;
    if (key.isEmpty) return;
    if (!await showAppDialog(
      context,
      title: '清空该对话记忆',
      body:
          '确定清空「${_memoryLabel(_memoryChats.firstWhere((chat) => _memoryKey(chat) == key))}」的全部内部记忆吗？\n\n'
          '将清除上下文聊天记录、摘要、人物卡、事件与关系记忆。\n'
          '微信聊天记录、其他会话记忆和人设设置保留。\n\n'
          '此操作无法直接撤销，请先确认已有备份。',
      confirm: '清空',
      danger: true,
    )) {
      return;
    }
    setState(() => _memoryBusy = true);
    try {
      final result = await c.api.post(
        '/api/memory/chats/reset',
        <String, dynamic>{'key': key, 'confirm': true},
      );
      if (!result.ok) {
        throw LauncherApiException(result.error ?? '清空失败');
      }
      if (mounted) {
        setState(() => _memoryStatus = '已清空「$_memorySelection」的内部记忆。');
      }
      await _loadMemoryChats();
    } catch (error) {
      if (mounted) setState(() => _memoryStatus = '清空失败：$error');
    } finally {
      if (mounted) setState(() => _memoryBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return AutoSaveForm(
        key: _formKey,
        save: _save,
        child: PageScroll(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              PageHeader(
                title: '人设',
                subtitle: '先设定内心，再选择表达。自动保存成功后，下一轮对话生效。',
                actions: <Widget>[
                  RefreshButton(onPressed: _loading ? null : _load),
                ],
              ),
              const SizedBox(height: 12),
              if (_loading) const LinearProgressIndicator(),
              if (_loading) const SizedBox(height: 8),
              if (_error != null)
                _ErrorBanner(message: _error!, onRetry: _load),
              LauncherCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    const H2('人设与预设'),
                    Small(_sourcePreset.isEmpty
                        ? '人设：手写/默认'
                        : '人设：来自 $_sourcePreset'),
                    const SizedBox(height: 10),
                    Row(children: <Widget>[
                      Expanded(
                        child: LauncherButton(
                          _preset.isEmpty ? '点击编辑人设名称' : _preset,
                          onPressed: _loading ? null : _editPersonaTitle,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: PersonaPresetPicker(
                          value: _preset,
                          items: _presets,
                          onChanged: (value) => setState(() {
                            _preset = value;
                            _error = null;
                          }),
                        ),
                      ),
                    ]),
                    const SizedBox(height: 10),
                    Wrap(spacing: 8, runSpacing: 8, children: <Widget>[
                      LauncherButton('应用选中预设',
                          onPressed: _preset.isEmpty || _applyingPreset
                              ? null
                              : _applyPreset),
                      LauncherButton('创建自定义人设',
                          onPressed: () => _presetAction('save')),
                      LauncherButton('打包分享', onPressed: () => _export(false)),
                      LauncherButton('仅分享提示词', onPressed: () => _export(true)),
                      LauncherButton('更新此预设',
                          onPressed: _preset.isEmpty
                              ? null
                              : () => _presetAction('update')),
                      LauncherButton('恢复作者版本',
                          onPressed: _presetSource == 'market'
                              ? () => _presetAction('reset-market')
                              : null),
                      LauncherButton('重命名',
                          onPressed: _presetInfo[_presetIds[_preset]]
                                      ?['source'] ==
                                  'user'
                              ? () => _presetAction('rename')
                              : null),
                      LauncherButton('删除预设',
                          danger: true,
                          onPressed: _preset.isEmpty ||
                                  _presetIds[_preset] == _sourcePreset
                              ? null
                              : () => _presetAction('delete')),
                    ]),
                    const SizedBox(height: 18),
                    Divider(color: colors.line, height: 1),
                    const SizedBox(height: 16),
                    const H2('内在性格'),
                    const SizedBox(height: 5),
                    const Small('这些基础字段决定它是不是。自定义内容用于补充，冲突时以当前基础字段为准。'),
                    const SizedBox(height: 14),
                    ResponsiveColumns(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Expanded(
                            flex: 4,
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  const Label('名字'),
                                  const SizedBox(height: 6),
                                  Small(
                                      '请务必与当前登录微信账号的昵称保持一致，避免群聊中因名称识别不一致而漏回消息。',
                                      color: colors.bad),
                                  const SizedBox(height: 7),
                                  LauncherField(controller: _name),
                                ]),
                          ),
                          const SizedBox(width: 12),
                          SizedBox(
                              width: 120,
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    const Label('年龄'),
                                    const SizedBox(height: 23),
                                    LauncherField(controller: _age),
                                  ])),
                        ]),
                    const SizedBox(height: 14),
                    LauncherField(label: '职业', controller: _job),
                    const SizedBox(height: 14),
                    LauncherField(
                        label: '性格',
                        controller: _personality,
                        minLines: 5,
                        maxLines: 8),
                    const SizedBox(height: 14),
                    LauncherField(
                      label: '她怎么叫你',
                      controller: _owner,
                    ),
                    const SizedBox(height: 14),
                    LauncherField(
                      label: '她的别名 / 外号（一行一个）',
                      controller: _aliases,
                      minLines: 3,
                      maxLines: 6,
                    ),
                    const SizedBox(height: 16),
                    Row(children: <Widget>[
                      const Expanded(child: H2('主人账号（可添加多位）')),
                      LauncherButton(
                        '添加主人',
                        onPressed: () => _editMasterAccount(),
                      ),
                    ]),
                    const SizedBox(height: 6),
                    const Small('内部 ID 用于授权核对；昵称用于提示词展示。'),
                    if (_masterAccounts.isEmpty)
                      const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Small('尚未添加主人账号。'),
                      )
                    else
                      for (var index = 0;
                          index < _masterAccounts.length;
                          index++)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Container(
                            padding: const EdgeInsets.all(9),
                            decoration: BoxDecoration(
                              border: Border.all(color: colors.line),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: <Widget>[
                                ValueText(
                                  (_masterAccounts[index]['name'] ?? '').isEmpty
                                      ? '${_masterAccounts[index]['wxid']}'
                                      : '${_masterAccounts[index]['name']} · ${_masterAccounts[index]['wxid']}',
                                  bold: false,
                                ),
                                LauncherButton(
                                  '编辑',
                                  onPressed: () => _editMasterAccount(index),
                                ),
                                LauncherButton(
                                  '删除',
                                  danger: true,
                                  onPressed: () => _removeMasterAccount(index),
                                ),
                              ],
                            ),
                          ),
                        ),
                    const SizedBox(height: 14),
                    _ExpandedSection(
                      icon: Icons.face_retouching_natural,
                      title: '外观与经历',
                      child: Column(children: <Widget>[
                        LauncherField(
                            label: '外观',
                            controller: _appearance,
                            minLines: 3,
                            maxLines: 6),
                        const SizedBox(height: 12),
                        LauncherField(
                            label: '经历',
                            controller: _experience,
                            minLines: 3,
                            maxLines: 6),
                      ]),
                    ),
                    const SizedBox(height: 10),
                    _ExpandedSection(
                      icon: Icons.record_voice_over_outlined,
                      title: '表达方式与自定义补充',
                      initiallyExpanded: true,
                      child: Column(children: <Widget>[
                        ResponsiveColumns(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Expanded(
                              child: LauncherField(
                                label: '私聊字数上限',
                                controller: _privateMaxChars,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: LauncherField(
                                label: '群聊字数上限',
                                controller: _groupMaxChars,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: LauncherField(
                                label: '最多分几条消息',
                                controller: _maxBubbles,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(children: <Widget>[
                          const Label('颜文字用量'),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Slider(
                              min: 0,
                              max: 100,
                              divisions: 20,
                              value: _emojiChance,
                              onChanged: (value) {
                                setState(() => _emojiChance = value);
                                _stageDraft();
                                _formKey.currentState?.changed();
                              },
                              onChangeEnd: (_) =>
                                  _formKey.currentState?.flush(),
                            ),
                          ),
                          SizedBox(
                            width: 44,
                            child: Small('${_emojiChance.round()}%'),
                          ),
                        ]),
                        const SizedBox(height: 12),
                        LauncherField(
                            label: '自定义补充',
                            controller: _custom,
                            minLines: 4,
                            maxLines: 8),
                      ]),
                    ),
                    const SizedBox(height: 10),
                    _ExpandedSection(
                      icon: Icons.manage_search_outlined,
                      title: '上下文与记忆',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          const Small(
                            '决定每轮带入多少历史，不改变人设。实际还受对话预算限制，越大通常越耗输入 token。',
                          ),
                          const SizedBox(height: 10),
                          ResponsiveColumns(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Expanded(
                                child: LauncherField(
                                  label: '私聊历史条数',
                                  controller: _historyTurns,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: LauncherField(
                                  label: '群聊历史条数',
                                  controller: _groupHistoryTurns,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          KnowledgePanel(
                            api: c.api,
                            drafts: c.themeSettingsDrafts,
                          ),
                          const SizedBox(height: 16),
                          const H2('清空指定对话记忆'),
                          const SizedBox(height: 6),
                          const Small(
                            '清除所选会话的内部历史、摘要和人物记忆；不删微信聊天记录、人设或其他会话。',
                          ),
                          const SizedBox(height: 10),
                          LauncherCombo(
                            value: _memorySelection,
                            items: _memoryChats
                                .map(_memoryKey)
                                .where((key) => key.isNotEmpty)
                                .toList(growable: false),
                            itemLabels: {
                              for (final chat in _memoryChats)
                                _memoryKey(chat): _memoryLabel(chat)
                            },
                            autoSave: false,
                            onChanged: (value) =>
                                setState(() => _memorySelection = value ?? ''),
                          ),
                          const SizedBox(height: 8),
                          Wrap(spacing: 8, runSpacing: 8, children: <Widget>[
                            LauncherButton(
                              '刷新对话列表',
                              onPressed: _memoryBusy ? null : _loadMemoryChats,
                            ),
                            LauncherButton(
                              '清空该对话记忆',
                              danger: true,
                              onPressed: _memoryBusy || _memorySelection.isEmpty
                                  ? null
                                  : _resetSelectedMemory,
                            ),
                          ]),
                          const SizedBox(height: 8),
                          Small(_memoryStatus),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(children: <Widget>[
                      LauncherButton(_saving ? '保存中…' : '保存人设',
                          kind: LauncherButtonKind.primary,
                          onPressed: _saving ? null : _save),
                      const SizedBox(width: 8),
                      LauncherButton('撤销未保存',
                          onPressed: () => _load(discardDraft: true)),
                    ]),
                  ],
                ),
              ),
            ],
          ),
        ));
  }
}

class _ExpandedSection extends StatelessWidget {
  const _ExpandedSection({
    required this.icon,
    required this.title,
    required this.child,
    this.initiallyExpanded = false,
  });
  final IconData icon;
  final String title;
  final Widget child;
  final bool initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return Container(
      decoration:
          BoxDecoration(border: Border(top: BorderSide(color: colors.line))),
      padding: const EdgeInsets.only(top: 10),
      child: LauncherExpander(
        title: title,
        initiallyExpanded: initiallyExpanded,
        trailing: Icon(icon, size: 17, color: colors.muted),
        child: child,
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: colors.bad.withValues(alpha: 0.08),
        border: Border.all(color: colors.bad.withValues(alpha: 0.45)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(children: <Widget>[
        Icon(Icons.info_outline, size: 16, color: colors.bad),
        const SizedBox(width: 8),
        Expanded(child: Small(message)),
        LauncherButton('重试', onPressed: onRetry),
      ]),
    );
  }
}
