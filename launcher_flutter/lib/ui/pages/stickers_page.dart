import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../app/launcher_controller.dart';
import '../../app/launcher_stickers_operations.dart';
import '../../app/launcher_theme.dart';
import '../../data/api/launcher_api.dart';
import '../../ui/tokens/launcher_tokens.dart';
import '../../ui/widgets/launcher_widgets.dart';

part 'sticker_dialogs.dart';
part 'sticker_pack_dialogs.dart';

const _listFields = <String>[
  'visibleText',
  'emotion',
  'intent',
  'tone',
  'action',
  'useWhen',
  'avoidWhen',
  'keywords',
];
const _metadataFields = <String>[
  'summary',
  'meaning',
  ..._listFields,
  'intensity',
  'enabled',
  'source',
];
const _modeLabels = <String, String>{
  'category': '分类选图',
  'smart': '智能选图',
  'strict': '严格智能',
};
const _sourceLabels = <String, String>{
  'official': '内置',
  'manual': '手动',
  'ai': '看图',
  'pending': '待标注',
  'pack': '资源包',
};
const _statusFilters = <String, String>{
  'all': '全部状态',
  'annotated': '已有含义',
  'pending': '待标注',
  'disabled': '已停用',
};
const _sourceFilters = <String, String>{
  'all': '全部来源',
  'official': '内置',
  'manual': '手动',
  'ai': '看图',
  'pending': '待标注',
  'pack': '资源包',
};

class StickersPage extends StatefulWidget {
  const StickersPage({
    super.key,
    required this.controller,
    this.pickPackFile,
    this.choosePackSavePath,
  });
  final LauncherAppController controller;
  final Future<XFile?> Function()? pickPackFile;
  final Future<String?> Function(String suggestedName)? choosePackSavePath;

  @override
  State<StickersPage> createState() => _StickersPageState();
}

class _StickersPageState extends State<StickersPage> {
  bool _enabled = false;
  bool _fallback = false;
  bool _ensureSend = false;
  bool _collectReceived = false;
  bool _online = false;
  late bool _kernelReady;
  int _loadGeneration = 0;
  int _kernelGeneration = 0;
  bool _lastNodeUp = false;
  bool _loading = true;
  bool _busy = false;
  bool _refreshing = false;
  bool _selecting = false;
  double _probability = 70;
  String _mode = 'smart';
  String _directory = '';
  String _configuredDirectory = '';
  String _statusFilter = 'all';
  String _sourceFilter = 'all';
  String? _category;
  String? _error;
  String? _notice;
  final _testChat = TextEditingController();
  final _search = TextEditingController();
  final _directoryField = TextEditingController();
  final Set<String> _selected = <String>{};
  List<Map<String, dynamic>> _groups = const <Map<String, dynamic>>[];
  List<Map<String, dynamic>> _installedPacks = const <Map<String, dynamic>>[];
  List<Map<String, dynamic>> _packCatalog = const <Map<String, dynamic>>[];
  Map<String, dynamic> _maintenance = const <String, dynamic>{};
  bool _packsLoading = false;
  bool _catalogLoading = false;
  bool _catalogRequested = false;
  bool _packMarketVisible = false;
  String? _packListError;
  String? _catalogError;
  int _pendingJobs = 0;

  LauncherAppController get c => widget.controller;
  LauncherStickersOperations get stickersOperations =>
      LauncherStickersOperations(c.api);
  void _packSetState(VoidCallback update) => setState(update);

  static const _draftScope = 'launcher/settings/stickers';
  bool _draftReady = false, _restoringDraft = false;
  Map<String, Object?> _draftSnapshot() => {
        'enabled': _enabled,
        'mode': _mode,
        'fallback': _fallback,
        'ensureSend': _ensureSend,
        'collectReceived': _collectReceived,
        'probability': _probability,
        'directory': _directoryField.text,
      };
  void _stageDraft() {
    if (_draftReady && !_restoringDraft) {
      c.themeSettingsDrafts.update(_draftScope, _draftSnapshot());
    }
  }

  void _openDraft() {
    c.themeSettingsDrafts.open(_draftScope, _draftSnapshot());
    final values = c.themeSettingsDrafts.read(_draftScope);
    _enabled = values['enabled'] as bool;
    _mode = values['mode'] as String;
    _fallback = values['fallback'] as bool;
    _ensureSend = values['ensureSend'] as bool;
    _collectReceived = values['collectReceived'] as bool;
    _probability = (values['probability'] as num).toDouble();
    _directoryField.text = values['directory'] as String;
    _draftReady = true;
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _stageDraft();
  }

  @override
  void initState() {
    super.initState();
    _kernelReady = c.snapshot.nodeReady;
    _lastNodeUp = c.snapshot.nodeUp;
    c.addListener(_controllerChanged);
    _directoryField.addListener(_stageDraft);
    _load();
  }

  @override
  void dispose() {
    c.removeListener(_controllerChanged);
    _testChat.dispose();
    _search.dispose();
    _directoryField.dispose();
    super.dispose();
  }

  void _controllerChanged() {
    if (!mounted) return;
    final nodeUp = c.snapshot.nodeUp;
    final becameUp = !_lastNodeUp && nodeUp;
    _lastNodeUp = nodeUp;
    final becameReady = _kernelReady != c.snapshot.nodeReady;
    _kernelReady = c.snapshot.nodeReady;
    if (becameReady) _kernelGeneration++;
    if (!nodeUp || !_kernelReady) {
      if (_online) {
        setState(() => _online = false);
      } else {
        setState(() {});
      }
      return;
    }
    setState(() {});
    if ((becameUp || becameReady) && !_loading && !_refreshing) {
      unawaited(_load(silent: true));
    }
  }

  Future<void> _load({
    bool silent = false,
    bool refreshPacks = true,
  }) async {
    final generation = ++_loadGeneration;
    if (silent) {
      setState(() => _refreshing = true);
    } else {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    var online = true;
    try {
      Map<String, dynamic> data;
      try {
        final status = await c.api.stickersStatus();
        data = status.data;
        online = c.snapshot.nodeUp && _kernelReady && status.online;
      } on LauncherApiException catch (error) {
        if (error.code == 'endpoint') rethrow;
        online = false;
        final local =
            await c.platform.localConfiguration('/api/stickers/status');
        if (local == null || local['ok'] != true) rethrow;
        data = local;
      } catch (_) {
        online = false;
        final local =
            await c.platform.localConfiguration('/api/stickers/status');
        if (local == null || local['ok'] != true) rethrow;
        data = local;
      }
      if (!mounted || generation != _loadGeneration) return;
      final rawGroups = data['emotions'];
      final groups = rawGroups is List
          ? rawGroups
              .whereType<Map<dynamic, dynamic>>()
              .map((raw) => _normalizeGroup(Map<String, dynamic>.from(raw)))
              .toList(growable: false)
          : const <Map<String, dynamic>>[];
      final validKeys = <String>{
        for (final group in groups)
          for (final entry in _entries(group)) entry.key,
      };
      final enabled = data['enabled'] == true;
      setState(() {
        _restoringDraft = true;
        _online = online;
        _enabled = enabled;
        _mode = '${data['mode'] ?? ''}';
        if (!_modeLabels.containsKey(_mode)) _mode = 'smart';
        _fallback = data['fallback'] == true;
        _ensureSend =
            data['ensureSend'] == true || data['demandEnsure'] == true;
        _collectReceived = data['collectReceived'] == true;
        _probability =
            ((data['demandChance'] as num?)?.toDouble() ?? 0.7) * 100;
        _directory = '${data['dir'] ?? data['libraryDir'] ?? ''}';
        _configuredDirectory = '${data['configuredDir'] ?? _directory}';
        _directoryField.text = _configuredDirectory;
        _testChat.text = '${data['testChat'] ?? '文件传输助手'}';
        _maintenance = data['maintenance'] is Map
            ? Map<String, dynamic>.from(data['maintenance'] as Map)
            : const <String, dynamic>{};
        _pendingJobs =
            data['pending'] is num ? (data['pending'] as num).toInt() : 0;
        _groups = groups;
        if (!enabled) {
          _installedPacks = const <Map<String, dynamic>>[];
          _packCatalog = const <Map<String, dynamic>>[];
          _catalogRequested = false;
          _packMarketVisible = false;
          _packsLoading = false;
          _catalogLoading = false;
          _packListError = null;
          _catalogError = null;
        }
        if (_category != null &&
            !groups.any((group) => _key(group) == _category)) {
          _category = null;
        }
        _selected.removeWhere((value) => !validKeys.contains(value));
        _error = null;
        if (!silent) _notice = null;
        _loading = false;
        _openDraft();
        _restoringDraft = false;
        _refreshing = false;
      });
      if (refreshPacks && online && enabled) {
        unawaited(_reloadPackData());
      }
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _online = false;
        _loading = false;
        _refreshing = false;
        _error = '$error';
      });
    }
  }

  Map<String, dynamic> _normalizeGroup(Map<String, dynamic> group) {
    final items = group['items'];
    final normalized = items is List
        ? items.whereType<Map<dynamic, dynamic>>().map((raw) {
            final item = Map<String, dynamic>.from(raw);
            item['hash'] = '${item['hash'] ?? ''}';
            item['metadata'] = _normalizeMetadata(item['metadata']);
            return item;
          }).toList(growable: false)
        : const <Map<String, dynamic>>[];
    return <String, dynamic>{
      ...group,
      'items': normalized,
      'count': normalized.length,
    };
  }

  Map<String, dynamic> _normalizeMetadata(Object? raw) {
    final value =
        raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    final result = <String, dynamic>{
      'summary': '${value['summary'] ?? ''}',
      'meaning': '${value['meaning'] ?? ''}',
      'intensity': switch (value['intensity']) {
        num number => number.round().clamp(1, 5),
        String text => int.tryParse(text)?.clamp(1, 5) ?? 3,
        _ => 3,
      },
      'enabled': value['enabled'] != false,
      'source': _sourceLabels.containsKey('${value['source'] ?? ''}')
          ? '${value['source']}'
          : 'pending',
    };
    for (final field in _listFields) {
      final list = value[field];
      result[field] = list is List
          ? list
              .map((item) => '$item'.trim())
              .where((item) => item.isNotEmpty)
              .toList(growable: false)
          : <String>[];
    }
    return result;
  }

  String _key(Map<String, dynamic> group) =>
      '${group['key'] ?? group['emotion'] ?? ''}';

  String _label(Map<String, dynamic> group) =>
      '${group['label'] ?? group['emotion'] ?? group['key'] ?? ''}';

  bool _isPackGroup(Map<String, dynamic>? group) =>
      group != null &&
      ('${group['packId'] ?? ''}'.trim().isNotEmpty ||
          _key(group).startsWith('pack:'));

  Map<String, dynamic>? get _currentGroup {
    for (final group in _groups) {
      if (_key(group) == _category) return group;
    }
    return null;
  }

  List<_Entry> _entries(Map<String, dynamic> group) {
    final items = group['items'];
    if (items is! List) return const <_Entry>[];
    return items.whereType<Map<dynamic, dynamic>>().map((raw) {
      final item = Map<String, dynamic>.from(raw);
      final metadata = _normalizeMetadata(item['metadata']);
      final hash = '${item['hash'] ?? ''}';
      final key = _key(group);
      final rawPackId = '${group['packId'] ?? ''}'.trim();
      final packId = rawPackId.isNotEmpty
          ? rawPackId
          : key.startsWith('pack:')
              ? key.substring(5)
              : '';
      return _Entry(
        emotion: key,
        label: _label(group),
        item: item,
        metadata: metadata,
        packId: packId,
        packEnabled: group['enabled'] != false,
        key: hash.isNotEmpty
            ? hash
            : '${_key(group)}/${item['id'] ?? item['name'] ?? ''}',
      );
    }).toList(growable: false);
  }

  List<_Entry> get _allEntries => <_Entry>[
        for (final group in _groups) ..._entries(group),
      ];

  List<_Entry> get _searchableEntries => <_Entry>[
        for (final group in _groups)
          if (!_isPackGroup(group) || group['enabled'] != false)
            ..._entries(group),
      ];

  bool _isPackEntry(_Entry entry) =>
      entry.packId.isNotEmpty ||
      entry.emotion.startsWith('pack:') ||
      entry.id.startsWith('pack:');

  bool _annotated(Map<String, dynamic> metadata) =>
      '${metadata['source'] ?? 'pending'}' != 'pending' &&
      ('${metadata['summary'] ?? ''}'.trim().isNotEmpty ||
          '${metadata['meaning'] ?? ''}'.trim().isNotEmpty);

  List<_Entry> _filteredEntries() {
    final group = _currentGroup;
    final query = _search.text.trim().toLowerCase();
    final narrow =
        query.isNotEmpty || _statusFilter != 'all' || _sourceFilter != 'all';
    final candidates = group == null ? _searchableEntries : _entries(group);
    return candidates.where((entry) {
      if (group != null && !narrow) return true;
      final annotated = _annotated(entry.metadata);
      if (_statusFilter == 'annotated' && !annotated) return false;
      if (_statusFilter == 'pending' && annotated) return false;
      if (_statusFilter == 'disabled' && entry.metadata['enabled'] != false) {
        return false;
      }
      if (_sourceFilter != 'all' &&
          '${entry.metadata['source']}' != _sourceFilter) {
        return false;
      }
      return query.isEmpty || _searchText(entry).contains(query);
    }).toList(growable: false);
  }

  String _searchText(_Entry entry) {
    final metadata = entry.metadata;
    return <String>[
      entry.label,
      '${entry.item['name'] ?? ''}',
      '${entry.item['id'] ?? ''}',
      '${metadata['summary'] ?? ''}',
      '${metadata['meaning'] ?? ''}',
      for (final field in _listFields)
        for (final value in (metadata[field] as List? ?? const <Object>[]))
          '$value',
    ].join('\n').toLowerCase();
  }

  Map<String, dynamic> _saveMetadata(Map<String, dynamic> raw) {
    final metadata = _normalizeMetadata(raw);
    return <String, dynamic>{
      for (final field in _metadataFields) field: metadata[field],
    };
  }

  Future<void> _save({bool reload = false}) async {
    if (_busy || !_draftReady) return;
    setState(() => _busy = true);
    final savedDraft = _draftSnapshot();
    var ok = true;
    try {
      await stickersOperations.saveConfig(<String, dynamic>{
        'features.stickers': _enabled,
        'sticker.mode': _mode,
        'sticker.fallback': _mode == 'smart' && _fallback,
        'sticker.ensureSend': _ensureSend,
        'sticker.demandChance': _probability / 100,
        'sticker.collectReceived': _collectReceived,
        if (_directoryField.text.trim().isNotEmpty)
          'sticker.dir': _directoryField.text.trim(),
      });
    } catch (_) {
      ok = false;
    }
    if (ok) {
      final latest = c.themeSettingsDrafts.read(_draftScope);
      c.themeSettingsDrafts.commit(_draftScope, savedDraft);
      c.themeSettingsDrafts.update(_draftScope, latest);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = ok ? null : c.statusText;
    });
    if (ok && reload) await _load(silent: true);
  }

  Future<void> _rescan() async {
    if (!_online || _busy) {
      await _load();
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await stickersOperations.rescan();
      await _load(silent: true);
      if (mounted) setState(() => _notice = '图库与含义索引已重新检查');
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickDirectory() async {
    final selected = await getDirectoryPath(confirmButtonText: '选择');
    if (selected == null) return;
    setState(() {
      _directoryField.text = selected;
      _configuredDirectory = selected;
    });
    await _save(reload: true);
  }

  Future<void> _testSend() async {
    try {
      await stickersOperations.testSend(
          _testChat.text.trim(), _currentGroup == null ? null : _category);
      if (!mounted) return;
      await showAppDialog(
        context,
        title: '测试已排队',
        body: '排队不代表送达，请到微信确认。',
        confirm: '知道了',
      );
    } catch (error) {
      if (mounted) {
        await showAppDialog(
          context,
          title: '测试失败',
          body: '$error',
          confirm: '知道了',
        );
      }
    }
  }

  Future<void> _mutate(String endpoint, Map<String, dynamic> body) async {
    if (!_online) {
      setState(() => _error = '内核未启动，图库当前只读');
      return;
    }
    try {
      if (endpoint == 'category') {
        await stickersOperations.category(
            action: body['action'] as String,
            label: body['label'] as String,
            newLabel: body['newLabel'] as String?);
      } else if (endpoint == 'import-presets') {
        await stickersOperations.importPresets();
      } else {
        throw const LauncherApiException('不支持的表情操作');
      }
      await _load(silent: true);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _categoryAction(String action) async {
    final group = _currentGroup;
    if (action != 'add' && group == null) return;
    final label = _label(group ?? const <String, dynamic>{});
    if (action == 'remove') {
      if (!await showAppDialog(
        context,
        title: '删除分类',
        body: '只删除分类登记，分类文件夹和图片会保留在磁盘。',
        danger: true,
        confirm: '删除分类',
      )) {
        return;
      }
      await _mutate('category', {'action': action, 'label': label});
      return;
    }
    if (!mounted) return;
    final next = await showAppPrompt(
      context,
      title: action == 'add' ? '新分类' : '分类改名',
      label: '分类名称',
      initial: action == 'add' ? '' : label,
    );
    if (next == null || next.trim().isEmpty) return;
    await _mutate('category', {
      'action': action,
      'label': action == 'add' ? next.trim() : label,
      if (action == 'rename') 'newLabel': next.trim(),
    });
  }

  Future<void> _upload() async {
    final emotion = _category;
    if (!_online ||
        !_enabled ||
        emotion == null ||
        _isPackGroup(_currentGroup)) {
      return;
    }
    final files = await openFiles(
      acceptedTypeGroups: const <XTypeGroup>[
        XTypeGroup(
          label: '图片',
          extensions: <String>['png', 'jpg', 'jpeg', 'gif', 'webp'],
        ),
      ],
    );
    if (files.isEmpty) return;
    if (!mounted) return;
    final added = <String>{};
    try {
      setState(() {
        _busy = true;
        _error = null;
      });
      // 内核每批至多接收 5 张，并为文件名附加内容指纹。
      for (var start = 0; start < files.length; start += 5) {
        final payload = <Map<String, String>>[];
        for (final file in files.skip(start).take(5)) {
          if (await file.length() > 4 * 1024 * 1024) {
            throw LauncherApiException('${file.name} 超过单张 4 MiB 限制');
          }
          payload.add({
            'name': file.name,
            'data': base64Encode(await file.readAsBytes()),
          });
        }
        if (!mounted || !_online || !_enabled) return;
        added.addAll(await stickersOperations.uploadBatch(
            emotion: emotion, files: payload));
      }
      if (!mounted) return;
      await _load(silent: true);
      if (!mounted) return;
      final matches = _entries(_currentGroup ?? const <String, dynamic>{})
          .where((entry) => added.contains(entry.item['name']))
          .toList();
      setState(() {
        _notice =
            files.length == 1 ? '图片已添加，可以补充它的意思' : '已添加 ${added.length} 张图片';
        if (files.length > 1) {
          _selecting = true;
          _selected
            ..clear()
            ..addAll(matches.map((entry) => entry.key));
        }
      });
      if (files.length == 1 && matches.isNotEmpty) {
        await _editSticker(matches.first.item, emotion);
      }
    } catch (error) {
      if (mounted && added.isNotEmpty) await _load(silent: true);
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteImage(_Entry entry) async {
    if (_isPackEntry(entry)) {
      setState(() => _error = '资源包内的图片不能单独删除，请卸载整个表情包。');
      return;
    }
    if (!await showAppDialog(context,
            title: '删除图片',
            body: '将从磁盘删除「${entry.item['name']}」，其他副本和已有标注会保留。',
            danger: true,
            confirm: '删除图片') ||
        !mounted) {
      return;
    }
    await stickersOperations.deleteImage(
        emotion: entry.emotion, name: entry.id, hash: entry.hash);
    await _load(silent: true);
  }

  Future<void> _toggleEnabled(_Entry entry) async {
    if (!_online || _busy) return;
    final id = '${entry.item['id'] ?? entry.item['name'] ?? ''}';
    if (entry.hash.isEmpty || id.isEmpty) {
      setState(() => _error = '这张图还没有内容哈希，请先重新扫描');
      return;
    }
    final metadata = _saveMetadata(entry.metadata)
      ..['enabled'] = entry.metadata['enabled'] == false;
    try {
      setState(() => _busy = true);
      await stickersOperations.saveMeaning(
          emotion: entry.emotion,
          name: id,
          hash: entry.hash,
          metadata: metadata);
      await _load(silent: true);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<_Entry> _selectedEntries() {
    final seen = <String>{};
    return _allEntries
        .where((entry) =>
            _selected.contains(entry.key) &&
            seen.add(entry.hash.isEmpty ? entry.key : entry.hash))
        .toList(growable: false);
  }

  Future<void> _commonTags() async {
    final entries = _selectedEntries();
    if (entries.isEmpty || !_online) return;
    final input = await showAppPrompt(
      context,
      title: '共同标签',
      label: '多个标签用逗号分隔',
      initial: '',
      maxLength: 160,
    );
    if (input == null) return;
    final tags = input
        .split(RegExp(r'[,，、\s]+'))
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList(growable: false);
    if (tags.isEmpty) return;
    var saved = 0;
    final failures = <String>[];
    setState(() => _busy = true);
    for (final entry in entries) {
      final metadata = _saveMetadata(entry.metadata);
      metadata['keywords'] = <String>{
        ...(metadata['keywords'] as List? ?? const <Object>[])
            .map((value) => '$value'),
        ...tags,
      }.toList(growable: false);
      metadata['source'] = 'manual';
      try {
        final result = await stickersOperations.saveMeaningBatch([
          {
            'emotion': entry.emotion,
            'name': '${entry.item['id'] ?? entry.item['name'] ?? ''}',
            'hash': entry.hash,
            'metadata': metadata,
            'failureLabel': entry.item['name'] ?? entry.id,
          }
        ]);
        saved += result['saved'] as int;
        failures.addAll((result['failures'] as List).cast<String>());
      } catch (error) {
        failures.add('${entry.item['name'] ?? entry.id}：$error');
      }
    }
    await _load(silent: true);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _notice = '已为 $saved 张图片补充共同标签';
      _error = failures.isEmpty ? null : failures.take(3).join('\n');
    });
  }

  void _showRecognitionError(String message) {
    setState(() => _error = message);
  }

  Future<void> _importMeanings() async {
    final file = await openFile(
      acceptedTypeGroups: const <XTypeGroup>[
        XTypeGroup(label: '表情含义', extensions: <String>['json']),
      ],
    );
    if (file == null || !_online) return;
    Object? decoded;
    try {
      decoded = jsonDecode(await file.readAsString());
    } catch (_) {
      if (mounted) setState(() => _error = '无法读取含义文件，请选择有效的 JSON 文件');
      return;
    }
    if (!mounted) return;
    final rows = <Map<String, dynamic>>[];
    if (decoded is List) {
      rows.addAll(decoded
          .whereType<Map<dynamic, dynamic>>()
          .map(Map<String, dynamic>.from));
    } else if (decoded is Map) {
      final items = decoded['items'];
      if (items is List) {
        rows.addAll(items
            .whereType<Map<dynamic, dynamic>>()
            .map(Map<String, dynamic>.from));
      } else {
        for (final entry in decoded.entries) {
          if (entry.value is Map) {
            rows.add(<String, dynamic>{
              'hash': '${entry.key}',
              'metadata': Map<String, dynamic>.from(
                entry.value as Map<dynamic, dynamic>,
              ),
            });
          }
        }
      }
    }
    if (rows.isEmpty) {
      setState(() => _error = '文件中没有可导入的图片含义');
      return;
    }
    final byHash = <String, _Entry>{
      for (final entry in _allEntries)
        if (entry.hash.isNotEmpty) entry.hash: entry,
    };
    final conflicts = rows
        .where((row) => byHash[row['hash']]?.metadata['source'] == 'manual')
        .length;
    if (conflicts > 0 &&
        !await showAppDialog(context,
            title: '覆盖现有手动标注？',
            body: '本次导入包含 $conflicts 条已手动标注的记录，同一张图的所有副本都会使用新含义。',
            confirm: '继续导入',
            cancel: '取消')) {
      return;
    }
    if (!mounted) return;
    var imported = 0;
    final failures = <String>[];
    setState(() => _busy = true);
    for (final row in rows) {
      final hash = '${row['hash'] ?? ''}';
      final entry = byHash[hash];
      if (entry == null) {
        failures.add('${hash.isEmpty ? '缺少哈希' : hash}：图库中不存在');
        continue;
      }
      final raw = row['metadata'] is Map
          ? Map<String, dynamic>.from(row['metadata'] as Map)
          : <String, dynamic>{
              for (final field in _metadataFields)
                if (row.containsKey(field)) field: row[field],
            };
      final metadata = _saveMetadata(raw)..['source'] = 'manual';
      if (!_annotated(metadata)) {
        failures.add('$hash：缺少画面或含义');
        continue;
      }
      final result = await stickersOperations.saveMeaningBatch([
        {
          'emotion': entry.emotion,
          'name': entry.id,
          'hash': entry.hash,
          'metadata': metadata,
          'failureLabel': hash,
        }
      ]);
      imported += result['saved'] as int;
      failures.addAll((result['failures'] as List).cast<String>());
    }
    await _load(silent: true);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _notice = '已导入 $imported 张图片的含义';
      _error = failures.isEmpty ? null : failures.take(3).join('\n');
    });
  }

  Future<void> _exportMeanings() async {
    final entries =
        _allEntries.where((entry) => _annotated(entry.metadata)).toList();
    if (entries.isEmpty) {
      setState(() => _notice = '还没有可导出的含义资料');
      return;
    }
    final location = await getSaveLocation(
      suggestedName:
          'whale-sticker-meanings-${DateTime.now().toIso8601String().substring(0, 10)}.json',
      acceptedTypeGroups: const <XTypeGroup>[
        XTypeGroup(label: '表情含义', extensions: <String>['json']),
      ],
    );
    if (location == null) return;
    final byHash = <String, Map<String, dynamic>>{};
    for (final entry in entries) {
      if (entry.hash.isEmpty) continue;
      byHash.putIfAbsent(
        entry.hash,
        () => <String, dynamic>{
          'hash': entry.hash,
          'name': entry.item['id'] ?? entry.item['name'],
          'category': entry.label,
          'metadata': _saveMetadata(entry.metadata),
        },
      );
    }
    final target = File(location.path);
    await target.writeAsString(
      '${const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
            'format': 'whale-sticker-meanings/1',
            'exportedAt': DateTime.now().toUtc().toIso8601String(),
            'items': byHash.values.toList(growable: false),
          })}\n',
      flush: true,
    );
    if (mounted) setState(() => _notice = '含义资料已导出到 ${target.path}');
  }

  Widget _image(Map<dynamic, dynamic> item, String emotion) {
    Widget broken(BuildContext context, Object error, StackTrace? stack) =>
        const Icon(Icons.broken_image_outlined, size: 34);
    final path = item['path'];
    if (path is String && path.isNotEmpty) {
      return Image.file(
        File(path),
        fit: BoxFit.contain,
        cacheWidth: 280,
        errorBuilder: broken,
      );
    }
    final name = emotion.startsWith('pack:')
        ? '${item['id'] ?? ''}'
        : '${item['id'] ?? item['name'] ?? ''}';
    if (!c.api.endpointVerified) {
      return const Icon(Icons.broken_image_outlined, size: 34);
    }
    if (c.api.usesDesktopIpc || c.api.localIpcResolver != null) {
      return _StickerImage(
        api: c.api,
        emotion: emotion,
        name: name,
      );
    }
    final uri = c.api.endpointUri(
      '/api/stickers/image',
      <String, String>{'emotion': emotion, 'name': name},
    );
    return Image.network(
      uri.toString(),
      fit: BoxFit.contain,
      cacheWidth: 280,
      errorBuilder: broken,
    );
  }

  Widget _statusCard(LauncherColors colors) {
    final total = _allEntries.length;
    final annotated = _allEntries.where((e) => _annotated(e.metadata)).length;
    final pending = total - annotated;
    final disabled =
        _allEntries.where((e) => e.metadata['enabled'] == false).length;
    final duplicate = total -
        _allEntries
            .where((entry) => entry.hash.isNotEmpty)
            .map((entry) => entry.hash)
            .toSet()
            .length;
    return LauncherCard(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Wrap(
        spacing: 16,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          _Pill(
            icon:
                _online ? Icons.cloud_done_outlined : Icons.cloud_off_outlined,
            label: _online ? '内核在线' : '离线只读',
            color: _online ? colors.ok : colors.warn,
          ),
          _Pill(
            icon: _enabled ? Icons.bolt_outlined : Icons.power_settings_new,
            label: _enabled ? '发送已启用' : '发送已关闭',
            color: _enabled ? colors.ok : colors.dim,
          ),
          _Pill(
            icon: Icons.photo_library_outlined,
            label: '$total 张 · $annotated 有含义',
            color: colors.text2,
          ),
          if (pending > 0)
            _Pill(
              icon: Icons.help_outline,
              label: '$pending 待标注',
              color: colors.warn,
            ),
          if (disabled > 0)
            _Pill(
              icon: Icons.visibility_off_outlined,
              label: '$disabled 停用',
              color: colors.dim,
            ),
          if (duplicate > 0)
            _Pill(
              icon: Icons.content_copy_outlined,
              label: '$duplicate 张重复图',
              color: colors.text2,
            ),
          if (_pendingJobs > 0)
            _Pill(
              icon: Icons.outbox_outlined,
              label: '$_pendingJobs 个发送任务',
              color: colors.accent,
            ),
          if (_refreshing)
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          if (const {'pending', 'running'}.contains(_maintenance['phase']))
            Small(
              '正在整理旧图 ${_maintenance['done'] ?? 0}/${_maintenance['total'] ?? 0}',
              color: colors.warn,
            ),
        ],
      ),
    );
  }

  Widget _settingsCard(LauncherColors colors) {
    return LauncherCard(
      child: ResponsiveColumns(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Wrap(
                  spacing: 14,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    LauncherCheckbox(
                      value: _enabled,
                      label: '启用表情包 · 仅前台发送',
                      onChanged: (value) {
                        setState(() => _enabled = value);
                        _save(reload: true);
                      },
                    ),
                    SizedBox(
                      width: 142,
                      child: LauncherCombo(
                        value: _mode,
                        items: _modeLabels.keys.toList(growable: false),
                        itemLabels: _modeLabels,
                        autoSave: false,
                        onChanged: (value) {
                          if (value == null) return;
                          setState(() {
                            _mode = value;
                            if (value != 'smart') _fallback = false;
                          });
                          _save();
                        },
                      ),
                    ),
                    LauncherCheckbox(
                      value: _fallback,
                      label: '智能模式缺候选时回退分类',
                      onChanged: _mode != 'smart'
                          ? (_) {}
                          : (value) {
                              setState(() => _fallback = value);
                              _save();
                            },
                    ),
                    LauncherCheckbox(
                      value: _ensureSend,
                      label: '必发提醒轮次',
                      onChanged: (value) {
                        setState(() => _ensureSend = value);
                        _save();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Small(
                  switch (_mode) {
                    'smart' => '在本地挑出最多 3 张候选，只把简短图意交给聊天模型。',
                    'strict' => '没有合适候选时不配图，也不会退回分类随机发送。',
                    _ => '按分类随机挑图。要按图片含义匹配聊天内容，请切到「智能选图」。',
                  },
                  maxLines: 2,
                  color: colors.text2,
                ),
                const SizedBox(height: 8),
                Row(
                  children: <Widget>[
                    const SizedBox(width: 82, child: Label('提醒频率')),
                    Expanded(
                      child: Slider(
                        value: _probability,
                        min: 0,
                        max: 100,
                        divisions: 100,
                        label: '${_probability.round()}%',
                        onChanged: _busy
                            ? null
                            : (value) => setState(() => _probability = value),
                        onChangeEnd: (_) => _save(),
                      ),
                    ),
                    SizedBox(
                      width: 52,
                      child: Small('${_probability.round()}%'),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 12,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    LauncherCheckbox(
                      value: _collectReceived,
                      label: '自动收集收到的表情包',
                      onChanged: (value) {
                        setState(() => _collectReceived = value);
                        _save();
                      },
                    ),
                    LauncherButton(
                      '打开收集文件夹',
                      icon: Icons.folder_special_outlined,
                      onPressed: c.openDataDirectory,
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 20),
          Container(width: 1, color: colors.line),
          const SizedBox(width: 20),
          SizedBox(
            width: 310,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                const Label('图库目录'),
                const SizedBox(height: 6),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: LauncherField(
                        controller: _directoryField,
                        hint: _directory.isEmpty ? '尚未设置' : _directory,
                        onChanged: (value) => _configuredDirectory = value,
                      ),
                    ),
                    const SizedBox(width: 6),
                    LauncherButton(
                      '选择',
                      icon: Icons.folder_open_outlined,
                      onPressed: _pickDirectory,
                    ),
                    LauncherButton(
                      '应用',
                      icon: Icons.check,
                      onPressed: () => _save(reload: true),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: LauncherField(
                        controller: _testChat,
                        hint: '文件传输助手',
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    const SizedBox(width: 6),
                    LauncherButton(
                      '测试发送',
                      icon: Icons.send_outlined,
                      onPressed:
                          !_online || !_enabled || _testChat.text.trim().isEmpty
                              ? null
                              : _testSend,
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Small(
                  '会向微信发一条真实消息，排队不代表送达。',
                  maxLines: 2,
                  color: colors.dim,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _toolbar(LauncherColors colors) {
    final group = _currentGroup;
    final canWrite = _online && _enabled && !_busy;
    final batch = _StickerBatchPlan(_filteredEntries());
    final filtered = _search.text.trim().isNotEmpty ||
        _statusFilter != 'all' ||
        _sourceFilter != 'all';
    final scope = filtered ? '筛选结果' : (group == null ? '全部分类' : _label(group));
    final String hint;
    if (_loading || _refreshing) {
      hint = '正在读取图库…';
    } else if (!_kernelReady) {
      hint = '请先启动内核，启动后此页会自动刷新。';
    } else if (!_enabled) {
      hint = '请先勾选上方的「启用表情包」。';
    } else if (!_online) {
      hint = '图库连接中断，请点「重新扫描」重试。';
    } else if (_busy) {
      hint = '正在处理图库，请稍候。';
    } else if (batch.missing > 0) {
      hint = '$scope 中有 ${batch.missing} 张无法读取，请检查图片格式并重新扫描。';
    } else if (batch.pending.isEmpty) {
      hint = '$scope 没有待标注图片。重看单张图请点「编辑含义」里的「AI 识别预览」。';
    } else {
      hint = '$scope · 相同图片只识别一次，确认后才会发给看图模型。';
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            SizedBox(
              width: 220,
              child: TextField(
                controller: _search,
                style: TextStyle(
                  color: colors.text,
                  fontSize: LauncherTokens.body,
                ),
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search, size: 18),
                  hintText: '搜索含义、动作或图中文字',
                ),
                onChanged: (_) => setState(() {
                  if (_search.text.trim().isNotEmpty) _category = null;
                }),
              ),
            ),
            SizedBox(
              width: 132,
              child: LauncherCombo(
                value: _statusFilter,
                items: _statusFilters.keys.toList(growable: false),
                itemLabels: _statusFilters,
                autoSave: false,
                onChanged: (value) {
                  if (value != null) setState(() => _statusFilter = value);
                },
              ),
            ),
            SizedBox(
              width: 122,
              child: LauncherCombo(
                value: _sourceFilter,
                items: _sourceFilters.keys.toList(growable: false),
                itemLabels: _sourceFilters,
                autoSave: false,
                onChanged: (value) {
                  if (value != null) setState(() => _sourceFilter = value);
                },
              ),
            ),
            if (_category != null)
              LauncherButton(
                '返回分类',
                icon: Icons.arrow_back,
                onPressed: () => setState(() {
                  _category = null;
                  _search.clear();
                  _statusFilter = 'all';
                  _sourceFilter = 'all';
                }),
              ),
            LauncherButton(
              _selecting ? '完成选择' : '批量选择',
              icon: _selecting ? Icons.check : Icons.checklist,
              onPressed: () {
                if (_selecting) {
                  setState(() {
                    _selecting = false;
                    _selected.clear();
                  });
                } else {
                  setState(() => _selecting = true);
                }
              },
            ),
            LauncherButton(
              '添加图片',
              icon: Icons.add_photo_alternate_outlined,
              kind: LauncherButtonKind.primary,
              onPressed: canWrite && group != null && !_isPackGroup(group)
                  ? _upload
                  : null,
            ),
            if (group != null)
              LauncherButton(
                '制作分享',
                icon: Icons.inventory_2_outlined,
                onPressed: canWrite ? _startPackSharing : null,
              ),
            LauncherButton(
              '新分类',
              icon: Icons.create_new_folder_outlined,
              onPressed: canWrite ? () => _categoryAction('add') : null,
            ),
            if (_category?.startsWith('x:') == true)
              LauncherButton(
                '分类改名',
                icon: Icons.drive_file_rename_outline,
                onPressed: canWrite ? () => _categoryAction('rename') : null,
              ),
            if (_category?.startsWith('x:') == true)
              LauncherButton(
                '删除分类',
                danger: true,
                onPressed: canWrite ? () => _categoryAction('remove') : null,
              ),
            LauncherButton(
              '导入预设',
              icon: Icons.download_outlined,
              onPressed: canWrite
                  ? () => _mutate('import-presets', <String, dynamic>{})
                  : null,
            ),
            LauncherButton(
              '本地匹配测试',
              icon: Icons.route_outlined,
              onPressed: _online ? _testMatch : null,
            ),
            LauncherButton(
              '含义导入',
              icon: Icons.file_open_outlined,
              onPressed: canWrite ? _importMeanings : null,
            ),
            LauncherButton(
              '含义导出',
              icon: Icons.save_alt_outlined,
              onPressed: _exportMeanings,
            ),
            LauncherButton(
              '识别未标注图片（${batch.pending.length} 张）',
              icon: Icons.auto_awesome_outlined,
              onPressed: canWrite && !_refreshing && !_loading
                  ? () => _batchRecognize(batch)
                  : null,
            ),
            Small(hint, color: colors.text2, maxLines: 3),
            if (group != null)
              LauncherButton(
                _isPackGroup(group) ? '打开数据目录' : '打开本分类',
                icon: Icons.folder_open_outlined,
                onPressed: _isPackGroup(group)
                    ? c.openDataDirectory
                    : () =>
                        c.platform.openPath(p.join(_directory, _label(group))),
              ),
          ],
        ),
        if (_selecting) ...<Widget>[
          const SizedBox(height: 8),
          LauncherCard(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            color: colors.accentDim,
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                ValueText('已选 ${_selectedEntries().length} 张'),
                LauncherButton(
                  '共同标签',
                  icon: Icons.sell_outlined,
                  onPressed: _selectedEntries().isEmpty || !_online
                      ? null
                      : _commonTags,
                ),
                LauncherButton(
                  '识别所选',
                  icon: Icons.auto_awesome_outlined,
                  onPressed: _selectedEntries().isEmpty || !canWrite
                      ? null
                      : () => _batchRecognize(
                            _StickerBatchPlan(_selectedEntries()),
                          ),
                ),
                LauncherButton(
                  '制作分享',
                  icon: Icons.inventory_2_outlined,
                  onPressed: _selectedEntries().isEmpty || !canWrite
                      ? null
                      : () => _startPackSharing(entries: _selectedEntries()),
                ),
                LauncherButton(
                  '取消选择',
                  kind: LauncherButtonKind.top,
                  onPressed: () => setState(() {
                    _selecting = false;
                    _selected.clear();
                  }),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _categoryGallery(
    LauncherColors colors,
    List<Map<String, dynamic>> groups,
  ) {
    return GridView.builder(
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 190,
        mainAxisExtent: 142,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
      ),
      itemCount: groups.length,
      itemBuilder: (context, index) {
        final group = groups[index];
        final entries = _entries(group);
        final annotated =
            entries.where((entry) => _annotated(entry.metadata)).length;
        final sample = entries.firstOrNull;
        return InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => setState(() {
            _category = _key(group);
            _search.clear();
            _statusFilter = 'all';
            _sourceFilter = 'all';
          }),
          child: LauncherCard(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: Center(
                    child: sample == null
                        ? const Icon(Icons.photo_library_outlined, size: 34)
                        : _image(sample.item, sample.emotion),
                  ),
                ),
                const SizedBox(height: 5),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Small(
                        _label(group),
                        maxLines: 1,
                        color: colors.text,
                      ),
                    ),
                    if (_isPackGroup(group))
                      Icon(
                        Icons.inventory_2_outlined,
                        size: 14,
                        color: group['enabled'] == false
                            ? colors.dim
                            : colors.accent,
                      ),
                    if (group['discovered'] == true)
                      Icon(
                        Icons.folder_shared_outlined,
                        size: 14,
                        color: colors.accent,
                      ),
                  ],
                ),
                Small(
                  _isPackGroup(group) && group['enabled'] == false
                      ? '${entries.length} 张 · 已停用'
                      : '${entries.length} 张 · $annotated 有含义',
                  color: _isPackGroup(group) && group['enabled'] == false
                      ? colors.dim
                      : null,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _itemGallery(LauncherColors colors, List<_Entry> entries) {
    return GridView.builder(
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 238,
        mainAxisExtent: 218,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
      ),
      itemCount: entries.length,
      itemBuilder: (context, index) {
        final entry = entries[index];
        final selected = _selected.contains(entry.key);
        final annotated = _annotated(entry.metadata);
        final enabled = entry.metadata['enabled'] != false;
        final source = '${entry.metadata['source']}';
        final summary = '${entry.metadata['summary'] ?? ''}'.trim().isNotEmpty
            ? '${entry.metadata['summary']}'
            : '${entry.metadata['meaning'] ?? ''}'.trim().isNotEmpty
                ? '${entry.metadata['meaning']}'
                : '${entry.item['name'] ?? entry.item['id'] ?? '未命名图片'}';
        return LauncherCard(
          padding: const EdgeInsets.all(9),
          borderColor: selected ? colors.accent : null,
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: _selecting
                ? () => setState(() {
                      if (!_selected.add(entry.key)) {
                        _selected.remove(entry.key);
                      }
                    })
                : () =>
                    _editSticker(entry.item, entry.emotion, readOnly: !_online),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      Opacity(
                        opacity: enabled ? 1 : 0.45,
                        child: _image(entry.item, entry.emotion),
                      ),
                      Positioned(
                        left: 2,
                        top: 2,
                        child: _SourceBadge(
                          label: _sourceLabels[source] ?? source,
                          color: switch (source) {
                            'official' => colors.accent,
                            'manual' => colors.ok,
                            'ai' => colors.warn,
                            'pack' => colors.accent,
                            _ => colors.dim,
                          },
                        ),
                      ),
                      if (_selecting)
                        Positioned(
                          right: 2,
                          top: 2,
                          child: Icon(
                            selected
                                ? Icons.check_circle
                                : Icons.radio_button_unchecked,
                            color: selected ? colors.accent : colors.muted,
                            size: 22,
                          ),
                        ),
                      if (!enabled)
                        const Center(
                          child: Icon(Icons.visibility_off_outlined, size: 30),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 7),
                Small(
                  summary,
                  maxLines: 2,
                  color: annotated ? colors.text2 : colors.warn,
                ),
                const SizedBox(height: 4),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Small(
                        '${entry.label} · ${_visibleText(entry.metadata)}',
                        maxLines: 1,
                      ),
                    ),
                    Tooltip(
                      message: enabled ? '停用这张图' : '启用这张图',
                      child: Switch(
                        value: enabled,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        onChanged: _online && !_busy
                            ? (_) => _toggleEnabled(entry)
                            : null,
                      ),
                    ),
                    Tooltip(
                      message: '编辑含义',
                      child: IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        onPressed: () => _editSticker(
                          entry.item,
                          entry.emotion,
                          readOnly: !_online,
                        ),
                      ),
                    ),
                    if (_online && !_isPackEntry(entry))
                      IconButton(
                        tooltip: '删除图片',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.delete_outline, size: 18),
                        onPressed: _busy ? null : () => _deleteImage(entry),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _visibleText(Map<String, dynamic> metadata) {
    final visible = metadata['visibleText'];
    if (visible is List && visible.isNotEmpty) return '配字 ${visible.first}';
    final intent = metadata['intent'];
    if (intent is List && intent.isNotEmpty) return '${intent.first}';
    return _annotated(metadata) ? '已标注' : '待标注';
  }

  Widget _gallery(LauncherColors colors) {
    if (_loading) {
      return Center(
        child: CircularProgressIndicator(color: colors.accent),
      );
    }
    if (_error != null && _groups.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.broken_image_outlined, size: 28, color: colors.bad),
            const SizedBox(height: 8),
            const Small('无法读取图库'),
            const SizedBox(height: 4),
            SizedBox(
              width: 520,
              child: Small(_error!, textAlign: TextAlign.center),
            ),
            const SizedBox(height: 8),
            LauncherButton('重试', onPressed: _load),
          ],
        ),
      );
    }
    if (_groups.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.photo_library_outlined, size: 30, color: colors.dim),
            const SizedBox(height: 8),
            const Small('还没有表情包分类'),
            const SizedBox(height: 8),
            LauncherButton('打开数据目录', onPressed: c.openDataDirectory),
          ],
        ),
      );
    }
    final query = _search.text.trim().toLowerCase();
    final narrow =
        query.isNotEmpty || _statusFilter != 'all' || _sourceFilter != 'all';
    if (_category == null && !narrow) {
      return _categoryGallery(colors, _groups);
    }
    final entries = _filteredEntries();
    if (entries.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.search_off, size: 28, color: colors.dim),
            const SizedBox(height: 8),
            const Small('没有符合当前条件的图片'),
            const SizedBox(height: 8),
            LauncherButton(
              '清除筛选',
              onPressed: () => setState(() {
                _search.clear();
                _statusFilter = 'all';
                _sourceFilter = 'all';
              }),
            ),
          ],
        ),
      );
    }
    return _itemGallery(colors, entries);
  }

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return PageScroll(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          PageHeader(
            title: '表情包',
            subtitle: '放入图片后点「重新扫描」。内置表情已有含义，自己的图片可以手写或用看图模型标注。',
            actions: <Widget>[
              LauncherButton(
                '添加图片',
                icon: Icons.add_photo_alternate_outlined,
                kind: LauncherButtonKind.primary,
                onPressed: _online &&
                        _enabled &&
                        !_busy &&
                        _currentGroup != null &&
                        !_isPackGroup(_currentGroup)
                    ? _upload
                    : null,
              ),
              LauncherButton(
                '重新扫描',
                icon: Icons.manage_search_outlined,
                onPressed: _busy ? null : _rescan,
              ),
              RefreshButton(onPressed: _busy ? null : _load),
              LauncherButton(
                '打开总目录',
                icon: Icons.folder_open_outlined,
                onPressed: _directory.isEmpty
                    ? c.openDataDirectory
                    : () => c.platform.openPath(_directory),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _statusCard(colors),
          const SizedBox(height: 10),
          _settingsCard(colors),
          const SizedBox(height: 10),
          _toolbar(colors),
          if (_error != null) ...<Widget>[
            const SizedBox(height: 8),
            LauncherCard(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              color: colors.bad.withValues(alpha: 0.08),
              borderColor: colors.bad.withValues(alpha: 0.35),
              child: Row(
                children: <Widget>[
                  Icon(Icons.error_outline, size: 18, color: colors.bad),
                  const SizedBox(width: 8),
                  Expanded(child: Small(_error!, color: colors.bad)),
                  IconButton(
                    tooltip: '关闭提示',
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => setState(() => _error = null),
                  ),
                ],
              ),
            ),
          ],
          if (_notice != null) ...<Widget>[
            const SizedBox(height: 8),
            LauncherCard(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              color: colors.ok.withValues(alpha: 0.08),
              borderColor: colors.ok.withValues(alpha: 0.28),
              child: Row(
                children: <Widget>[
                  Icon(Icons.check_circle_outline, size: 18, color: colors.ok),
                  const SizedBox(width: 8),
                  Expanded(child: Small(_notice!)),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          LauncherCard(
            padding: const EdgeInsets.all(10),
            child: SizedBox(
              height: MediaQuery.sizeOf(context).height < 760 ? 260 : 330,
              child: _gallery(colors),
            ),
          ),
          const SizedBox(height: 10),
          _packManagerCard(colors),
        ],
      ),
    );
  }
}

class _Entry {
  const _Entry({
    required this.emotion,
    required this.label,
    required this.item,
    required this.metadata,
    required this.packId,
    required this.packEnabled,
    required this.key,
  });

  final String emotion;
  final String label;
  final Map<String, dynamic> item;
  final Map<String, dynamic> metadata;
  final String packId;
  final bool packEnabled;
  final String key;

  String get hash => '${item['hash'] ?? ''}';
  String get id => '${item['id'] ?? item['name'] ?? key}';
  bool get isPack => packId.isNotEmpty || emotion.startsWith('pack:');
}

class _Pill extends StatelessWidget {
  const _Pill({
    required this.icon,
    required this.label,
    required this.color,
  });

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 5),
          Small(label, color: color),
        ],
      );
}

class _SourceBadge extends StatelessWidget {
  const _SourceBadge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: LauncherTheme.of(context).colors.cardBg,
          borderRadius: BorderRadius.circular(5),
          border: Border.all(color: color.withValues(alpha: 0.55)),
        ),
        child: Small(label, color: color, maxLines: 1),
      );
}

class _StickerImage extends StatefulWidget {
  const _StickerImage({
    required this.api,
    required this.emotion,
    required this.name,
  });

  final LauncherApi api;
  final String emotion;
  final String name;

  @override
  State<_StickerImage> createState() => _StickerImageState();
}

class _StickerImageState extends State<_StickerImage> {
  Future<Uint8List>? _future;
  String _identity = '';

  String get _nextIdentity => '${widget.emotion}\u0000${widget.name}';

  void _ensureFuture() {
    if (!widget.api.endpointVerified) {
      _future = null;
      _identity = '';
      return;
    }
    final identity = _nextIdentity;
    if (_future != null && _identity == identity) return;
    _identity = identity;
    _future = widget.api.getBytes(
      '/api/stickers/image',
      queryParameters: <String, String>{
        'emotion': widget.emotion,
        'name': widget.name,
      },
    );
  }

  @override
  void didUpdateWidget(covariant _StickerImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.api != widget.api) {
      _future = null;
      _identity = '';
    }
  }

  @override
  Widget build(BuildContext context) {
    _ensureFuture();
    final future = _future;
    if (future == null) {
      return const Icon(Icons.broken_image_outlined, size: 34);
    }
    return FutureBuilder<Uint8List>(
      future: future,
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        if (snapshot.hasError) {
          return const Icon(Icons.broken_image_outlined, size: 34);
        }
        if (bytes == null) {
          return const SizedBox(width: 34, height: 34);
        }
        return Image.memory(
          bytes,
          fit: BoxFit.contain,
          cacheWidth: 280,
          errorBuilder: (context, error, stackTrace) =>
              const Icon(Icons.broken_image_outlined, size: 34),
        );
      },
    );
  }
}
