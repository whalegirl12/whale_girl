import 'dart:async';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/launcher_controller.dart';
import '../../app/launcher_moments_operations.dart';
import '../../app/launcher_theme.dart';
import '../../data/api/launcher_api.dart';
import '../tokens/launcher_tokens.dart';
import '../../ui/widgets/launcher_widgets.dart';

class MomentsPage extends StatefulWidget {
  const MomentsPage({super.key, required this.controller});
  final LauncherAppController controller;

  @override
  State<MomentsPage> createState() => _MomentsPageState();
}

class _MomentsPageState extends State<MomentsPage> {
  bool _enabled = false;
  bool _scheduled = false;
  bool _moodImages = true;
  bool _onlySelf = false;
  double _hours = 6;
  double _daily = 1;
  final _hoursField = TextEditingController();
  final _dailyField = TextEditingController();
  final _keyword = TextEditingController();
  final _publisher = TextEditingController();
  final _manualPublisher = TextEditingController();
  final _comment = TextEditingController();
  final _replyTo = TextEditingController();
  List<Map<String, dynamic>> _posts = const <Map<String, dynamic>>[];
  bool _reading = false;
  String? _readError;
  bool _autoLike = false;
  int _autoReadHours = 0;
  String _autoStatus = '正在读取自动策略…';
  String _action = 'like';
  Map<String, dynamic> _commentSnapshot = const <String, dynamic>{};
  Map<String, dynamic> _commentSettings = <String, dynamic>{
    'enabled': false,
    'auto': false,
    'interval': 15,
    'limit': 10,
    'start': '08:00',
    'end': '23:00',
    'daily': 20,
    'whitelist': <Map<String, dynamic>>[],
    'prompt': '',
  };
  final _whitelistId = TextEditingController();
  final _whitelistName = TextEditingController();
  final _commentPrompt = TextEditingController();
  final _commentInterval = TextEditingController(text: '15');
  final _commentLimit = TextEditingController(text: '10');
  final _commentDaily = TextEditingController(text: '20');
  final _commentStart = TextEditingController(text: '08:00');
  final _commentEnd = TextEditingController(text: '23:00');
  bool _commentBusy = false;
  bool _commentSaving = false;
  String? _commentError;
  Timer? _commentPoll;
  Map<String, dynamic> _autoCommentSettings = <String, dynamic>{
    'enabled': false,
    'maxPerDay': 3,
    'minGapMinutes': 120,
    'maxChars': 20,
    'window': '09:00-23:00',
    'useImage': true,
    'targets': <String>[],
  };
  Map<String, dynamic> _autoCommentStatus = const <String, dynamic>{};
  Map<String, String> _autoCommentTargets = <String, String>{};
  final _autoCommentDaily = TextEditingController(text: '3');
  final _autoCommentGap = TextEditingController(text: '120');
  final _autoCommentChars = TextEditingController(text: '20');
  final _autoCommentWindow = TextEditingController(text: '09:00-23:00');
  bool _autoCommentSaving = false;
  String _autoCommentMessage = '';
  String _autoCommentPreview = '';

  static const _publishScope = 'launcher/settings/moments/publish';
  static const _autoScope = 'launcher/settings/moments/auto-comment';
  final _draftReady = <String>{};
  bool _restoringDraft = false;

  Map<String, Object?> _publishDraft() => {
        'enabled': _enabled,
        'scheduled': _scheduled,
        'images': _moodImages,
        'hours': _hoursField.text,
        'daily': _dailyField.text,
      };
  Map<String, Object?> _autoDraft() => {
        'enabled': _autoCommentSettings['enabled'] == true,
        'images': _autoCommentSettings['useImage'] == true,
        'daily': _autoCommentDaily.text,
        'gap': _autoCommentGap.text,
        'chars': _autoCommentChars.text,
        'window': _autoCommentWindow.text,
        'targets': Map<String, String>.from(_autoCommentTargets),
      };
  Map<String, Object?> _draft(String scope) =>
      scope == _publishScope ? _publishDraft() : _autoDraft();
  void _stage(String scope) {
    if (!_restoringDraft && _draftReady.contains(scope)) {
      c.themeSettingsDrafts.update(scope, _draft(scope));
    }
  }

  void _openDraft(String scope) {
    c.themeSettingsDrafts.open(scope, _draft(scope));
    final values = c.themeSettingsDrafts.read(scope);
    if (scope == _publishScope) {
      _enabled = values['enabled'] as bool;
      _scheduled = values['scheduled'] as bool;
      _moodImages = values['images'] as bool;
      _hoursField.text = values['hours'] as String;
      _dailyField.text = values['daily'] as String;
      _hours = double.tryParse(_hoursField.text) ?? 6;
      _daily = double.tryParse(_dailyField.text) ?? 1;
    } else {
      _autoCommentSettings = {
        ..._autoCommentSettings,
        'enabled': values['enabled'],
        'useImage': values['images']
      };
      _autoCommentDaily.text = values['daily'] as String;
      _autoCommentGap.text = values['gap'] as String;
      _autoCommentChars.text = values['chars'] as String;
      _autoCommentWindow.text = values['window'] as String;
      _autoCommentTargets = Map<String, String>.from(values['targets'] as Map);
    }
    _draftReady.add(scope);
  }

  void _commitDraft(String scope, Map<String, Object?> saved) {
    final latest = c.themeSettingsDrafts.read(scope);
    c.themeSettingsDrafts.commit(scope, saved);
    c.themeSettingsDrafts.update(scope, latest);
  }

  String? _commentDraftScope;
  bool _restoringExtra = false, _policyReady = false;
  static const _policyScope = 'launcher/settings/moments/policy';
  static const _inputScope = 'launcher/settings/moments/input';
  Map<String, TextEditingController> get _inputEditors => {
        'keyword': _keyword,
        'publisher': _publisher,
        'manualPublisher': _manualPublisher,
        'comment': _comment,
        'replyTo': _replyTo,
        'whitelistId': _whitelistId,
        'whitelistName': _whitelistName,
      };
  Map<String, TextEditingController> get _assistantEditors => {
        'prompt': _commentPrompt,
        'interval': _commentInterval,
        'limit': _commentLimit,
        'daily': _commentDaily,
        'start': _commentStart,
        'end': _commentEnd,
      };
  Map<String, Object?> _assistantSnapshot() => {
        for (final e in _assistantEditors.entries) e.key: e.value.text,
        'settings': {
          for (final k in ['enabled', 'auto', 'whitelist'])
            k: _commentSettings[k]
        },
      };
  Map<String, Object?> _inputSnapshot() => {
        for (final e in _inputEditors.entries) e.key: e.value.text,
        'onlySelf': _onlySelf,
        'action': _action,
      };
  void _stageExtra() {
    if (_restoringExtra) return;
    c.themeSettingsDrafts.update(_inputScope, _inputSnapshot());
    if (_policyReady) {
      c.themeSettingsDrafts
          .update(_policyScope, {'like': _autoLike, 'read': _autoReadHours});
    }
    if (_commentDraftScope != null) {
      c.themeSettingsDrafts.update(_commentDraftScope!, _assistantSnapshot());
    }
  }

  void _openAssistant() {
    final scope =
        'launcher/settings/moments/assistant/${Uri.encodeComponent(_commentAccount)}';
    c.themeSettingsDrafts.open(scope, _assistantSnapshot());
    final values = c.themeSettingsDrafts.read(scope);
    for (final e in _assistantEditors.entries) {
      e.value.text = values[e.key] as String;
    }
    _commentSettings
        .addAll(Map<String, dynamic>.from(values['settings'] as Map));
    _commentDraftScope = scope;
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _stageExtra();
  }

  LauncherAppController get c => widget.controller;
  LauncherMomentsOperations get momentsOperations =>
      LauncherMomentsOperations(c.api);

  @override
  void initState() {
    super.initState();
    _restoringExtra = true;
    c.themeSettingsDrafts.open(_inputScope, _inputSnapshot());
    final inputs = c.themeSettingsDrafts.read(_inputScope);
    for (final e in _inputEditors.entries) {
      e.value.text = inputs[e.key] as String;
    }
    _onlySelf = inputs['onlySelf'] as bool;
    _action = inputs['action'] as String;
    _restoringExtra = false;
    for (final field in [
      ..._inputEditors.values,
      ..._assistantEditors.values
    ]) {
      field.addListener(_stageExtra);
    }
    for (final field in [_hoursField, _dailyField]) {
      field.addListener(() => _stage(_publishScope));
    }
    for (final field in [
      _autoCommentDaily,
      _autoCommentGap,
      _autoCommentChars,
      _autoCommentWindow
    ]) {
      field.addListener(() => _stage(_autoScope));
    }
    _loadSettings();
    _loadAutoSettings();
    _loadAutoComment();
    _loadLatest();
    _loadCommentSnapshot();
  }

  @override
  void dispose() {
    _hoursField.dispose();
    _dailyField.dispose();
    _keyword.dispose();
    _publisher.dispose();
    _manualPublisher.dispose();
    _comment.dispose();
    _replyTo.dispose();
    _whitelistId.dispose();
    _whitelistName.dispose();
    _commentPrompt.dispose();
    _commentInterval.dispose();
    _commentLimit.dispose();
    _commentDaily.dispose();
    _commentStart.dispose();
    _commentEnd.dispose();
    _autoCommentDaily.dispose();
    _autoCommentGap.dispose();
    _autoCommentChars.dispose();
    _autoCommentWindow.dispose();
    _commentPoll?.cancel();
    super.dispose();
  }

  String get _commentAccount => '${_commentSnapshot['account'] ?? ''}';

  Future<void> _loadCommentSnapshot({bool pollUntilIdle = false}) async {
    try {
      final snapshot = await momentsOperations.loadCommentSnapshot();
      if (!mounted) return;
      final settings = snapshot['settings'];
      setState(() {
        _restoringExtra = true;
        _commentSnapshot = Map<String, dynamic>.from(snapshot);
        if (settings is Map<String, dynamic>) {
          _commentSettings = Map<String, dynamic>.from(settings);
          _commentPrompt.text = '${settings['prompt'] ?? ''}';
          _commentInterval.text = '${settings['interval'] ?? 15}';
          _commentLimit.text = '${settings['limit'] ?? 10}';
          _commentDaily.text = '${settings['daily'] ?? 20}';
          _commentStart.text = '${settings['start'] ?? '08:00'}';
          _commentEnd.text = '${settings['end'] ?? '23:00'}';
        }
        _openAssistant();
        _restoringExtra = false;
        _commentBusy = snapshot['busy'] == true;
        _commentError = snapshot['error'] is String &&
                (snapshot['error'] as String).isNotEmpty
            ? snapshot['error'] as String
            : null;
      });
      if (_commentBusy) {
        _scheduleCommentPoll();
      } else if (!_commentBusy) {
        _commentPoll?.cancel();
        _commentPoll = null;
      }
    } catch (error) {
      if (mounted) setState(() => _commentError = '$error');
      if (pollUntilIdle && mounted) {
        _scheduleCommentPoll();
      }
    }
  }

  void _scheduleCommentPoll() {
    if (_commentPoll?.isActive == true) return;
    _commentPoll = Timer(const Duration(milliseconds: 700), () {
      _commentPoll = null;
      if (mounted) _loadCommentSnapshot(pollUntilIdle: true);
    });
  }

  Future<void> _commentAction(String action,
      {String? id, String? content}) async {
    if (_commentBusy) return;
    setState(() {
      _commentBusy = true;
      _commentError = null;
    });
    try {
      final account = _commentAccount;
      await momentsOperations.commentAction(action,
          account: account, id: id, content: content);
      await _loadCommentSnapshot(pollUntilIdle: true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _commentBusy = false;
          _commentError = '$error';
        });
      }
    }
  }

  Future<void> _saveCommentSettings(Map<String, dynamic> updated) async {
    if (_commentSaving) return;
    setState(() => _commentSaving = true);
    final scope = _commentDraftScope;
    final saved = _assistantSnapshot()
      ..['settings'] = {
        for (final k in ['enabled', 'auto', 'whitelist']) k: updated[k]
      };
    try {
      final revision = _commentSnapshot['revision'];
      await momentsOperations.saveCommentSettings(
          account: _commentAccount,
          revision: revision is int ? revision : 0,
          settings: updated);
      if (scope != null) _commitDraft(scope, saved);
      if (mounted && scope == _commentDraftScope) {
        setState(() {
          _commentSettings = Map<String, dynamic>.from(updated);
          _commentError = null;
        });
      }
      await _loadCommentSnapshot();
    } catch (error) {
      if (mounted) setState(() => _commentError = '$error');
    } finally {
      if (mounted) setState(() => _commentSaving = false);
    }
  }

  Future<void> _pickWhitelistContacts() async {
    try {
      final contacts = await momentsOperations.contacts();
      if (!mounted) return;
      final selected = await showDialog<List<Map<String, dynamic>>>(
        context: context,
        builder: (context) => _CommentContactsDialog(contacts: contacts),
      );
      if (selected == null || !mounted) return;
      final current = (_commentSettings['whitelist'] as List?)
              ?.whereType<Map<String, dynamic>>()
              .toList() ??
          <Map<String, dynamic>>[];
      final merged = <String, Map<String, dynamic>>{
        for (final item in current) '${item['id']}': item,
        for (final item in selected) '${item['id']}': item,
      };
      await _saveCommentSettings(
          _updatedCommentSettings('whitelist', merged.values.toList()));
    } catch (error) {
      if (mounted) setState(() => _commentError = '读取联系人失败：$error');
    }
  }

  Future<void> _editCommentDraft(Map<String, dynamic> item) async {
    final id = '${item['id'] ?? ''}';
    if (id.isEmpty || item['status'] == 'uncertain') return;
    final draft = await showAppPrompt(context,
        title: '编辑回复',
        label: '回复内容',
        initial: '${item['draft'] ?? ''}',
        maxLength: 500);
    if (draft == null || draft.isEmpty || !mounted) return;
    await _commentAction('reply', id: id, content: draft);
  }

  Future<void> _generateCommentDraft(Map<String, dynamic> item) async {
    final id = '${item['id'] ?? ''}';
    if (id.isEmpty || item['status'] == 'uncertain') return;
    await _commentAction('generate', id: id);
  }

  Map<String, dynamic> _updatedCommentSettings(String key, dynamic value) =>
      <String, dynamic>{..._commentSettings, key: value};

  Widget _buildAutoComment(LauncherColors colors) {
    final enabled = _autoCommentSettings['enabled'] == true;
    final useImage = _autoCommentSettings['useImage'] == true;
    final count = _autoCommentStatus['count'] ?? 0;
    final maxPerDay = _autoCommentSettings['maxPerDay'] ?? 3;
    final inWindow = _autoCommentStatus['inWindow'] == true;
    final accountReady = _autoCommentStatus['accountReady'] == true;
    final targets = _autoCommentTargets.entries.toList(growable: false);
    return LauncherCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const H2('朋友圈主动评论'),
        const SizedBox(height: 4),
        const Small('读取朋友圈快照后，挑一条名单内好友的新动态，用你的人设写一句评论。默认关闭；只评论本地缓存里已有的动态。'),
        const SizedBox(height: 10),
        Wrap(spacing: 18, runSpacing: 8, children: [
          LauncherCheckbox(
            value: enabled,
            label: '启用主动评论',
            onChanged: _autoCommentSaving
                ? null
                : (value) => _saveAutoComment(enabled: value),
          ),
          LauncherCheckbox(
            value: useImage,
            label: '有配图时先看图',
            onChanged: _autoCommentSaving
                ? null
                : (value) => _saveAutoComment(useImage: value),
          ),
        ]),
        const SizedBox(height: 6),
        Small('今日已评论 $count / $maxPerDay'
            ' · ${inWindow ? '在当前时段内' : '不在生效时段'}'
            '${accountReady ? '' : ' · 桥接未确认账号'}'),
        if (_autoCommentMessage.isNotEmpty) ...[
          const SizedBox(height: 4),
          Small(_autoCommentMessage),
        ],
        const SizedBox(height: 10),
        LauncherExpander(
          title: '主动评论设置与目标好友',
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Label('每天最多'),
                  SizedBox(
                      width: 72,
                      child: LauncherField(
                        key: const ValueKey('auto-comment-daily'),
                        controller: _autoCommentDaily,
                        keyboardType: TextInputType.number,
                      )),
                  const Label('最小间隔（分钟）'),
                  SizedBox(
                      width: 84,
                      child: LauncherField(
                        key: const ValueKey('auto-comment-gap'),
                        controller: _autoCommentGap,
                        keyboardType: TextInputType.number,
                      )),
                  const Label('每条最多字数'),
                  SizedBox(
                      width: 72,
                      child: LauncherField(
                        key: const ValueKey('auto-comment-chars'),
                        controller: _autoCommentChars,
                        keyboardType: TextInputType.number,
                      )),
                ]),
            const SizedBox(height: 10),
            Row(children: [
              const Label('生效时段'),
              const SizedBox(width: 8),
              SizedBox(
                  width: 95,
                  child: LauncherField(
                    key: const ValueKey('auto-comment-window'),
                    controller: _autoCommentWindow,
                    hint: '09:00-23:00',
                  )),
              const Spacer(),
              LauncherButton('保存频率与时段',
                  onPressed: _autoCommentSaving ? null : _saveAutoComment),
            ]),
            const Divider(),
            const Small('目标好友为空时只评论主人；名单里的人按微信 ID 匹配，通讯录里没有的人不会被评论。'),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: LauncherButton('选择目标好友',
                  onPressed:
                      _autoCommentSaving ? null : _pickAutoCommentTargets),
            ),
            for (final entry in targets)
              ListTile(
                dense: true,
                title: Text(entry.value),
                subtitle: Text(entry.key),
                trailing: IconButton(
                  tooltip: '移出目标',
                  icon: const Icon(Icons.close),
                  onPressed: _autoCommentSaving
                      ? null
                      : () => _saveAutoComment(removeTarget: entry.key),
                ),
              ),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              LauncherButton('试写一条（不发送）',
                  onPressed: _autoCommentSaving ? null : _previewAutoComment),
            ]),
            if (_autoCommentPreview.isNotEmpty) ...[
              const SizedBox(height: 8),
              Small(_autoCommentPreview),
            ],
          ]),
        ),
      ]),
    );
  }

  Widget _buildCommentAssistant(LauncherColors colors) {
    final pending = (_commentSnapshot['pending'] as List?)
            ?.whereType<Map<String, dynamic>>()
            .toList() ??
        const <Map<String, dynamic>>[];
    final history = (_commentSnapshot['history'] as List?)
            ?.whereType<Map<String, dynamic>>()
            .toList() ??
        const <Map<String, dynamic>>[];
    final whitelist = (_commentSettings['whitelist'] as List?)
            ?.whereType<Map<String, dynamic>>()
            .toList() ??
        const <Map<String, dynamic>>[];
    final account = _commentSnapshot['account'] is String
        ? (_commentSnapshot['account'] as String)
        : '';
    return LauncherCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Expanded(child: H2('朋友圈评论助手')),
          if (_commentBusy) const Small('处理中…'),
          IconButton(
            tooltip: '刷新评论助手',
            onPressed: () => _loadCommentSnapshot(pollUntilIdle: true),
            icon: const Icon(Icons.refresh),
          ),
        ]),
        const SizedBox(height: 4),
        Small(account.isEmpty ? '微信账号未连接' : '当前账号：$account'),
        const SizedBox(height: 12),
        Wrap(spacing: 18, runSpacing: 8, children: [
          Text('待处理 ${pending.length}'),
          Text('今日已回复 ${_commentSnapshot['today'] ?? 0}'),
          Text('已忽略 ${_commentSnapshot['ignored'] ?? 0}'),
          Text('运行状态：${_commentBusy ? '处理中' : '空闲'}'),
        ]),
        if (_commentSnapshot['lastCheck'] is num) ...[
          const SizedBox(height: 4),
          Small(
              '上次检查：${DateTime.fromMillisecondsSinceEpoch((_commentSnapshot['lastCheck'] as num).toInt()).toLocal()}'),
        ],
        if (_commentError != null) ...[
          const SizedBox(height: 8),
          Row(children: [
            Icon(Icons.error_outline, color: colors.bad, size: 18),
            const SizedBox(width: 6),
            Expanded(child: Small('最近后台错误：$_commentError', color: colors.bad)),
          ]),
        ],
        const SizedBox(height: 12),
        Wrap(spacing: 12, runSpacing: 8, children: [
          LauncherCheckbox(
            value: _commentSettings['enabled'] == true,
            label: '启用评论助手',
            onChanged: _commentBusy
                ? null
                : (value) => _saveCommentSettings(
                    _updatedCommentSettings('enabled', value)),
          ),
          LauncherCheckbox(
            value: _commentSettings['auto'] == true,
            label: '白名单自动回复',
            onChanged: _commentBusy && _commentSettings['auto'] != true
                ? null
                : (value) => _saveCommentSettings(
                    _updatedCommentSettings('auto', value)),
          ),
          LauncherButton('立即检查新评论',
              kind: LauncherButtonKind.primary,
              onPressed: _commentBusy ? null : () => _commentAction('check')),
        ]),
        const SizedBox(height: 12),
        LauncherExpander(
          title: '自动回复设置与白名单',
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Label('检查间隔（分钟）'),
                  SizedBox(
                      width: 90,
                      child: LauncherField(
                        key: const ValueKey('comment-interval'),
                        controller: _commentInterval,
                        keyboardType: TextInputType.number,
                      )),
                  const Label('扫描动态数'),
                  SizedBox(
                      width: 80,
                      child: LauncherField(
                        key: const ValueKey('comment-limit'),
                        controller: _commentLimit,
                        keyboardType: TextInputType.number,
                      )),
                  const Label('每日上限'),
                  SizedBox(
                      width: 80,
                      child: LauncherField(
                        key: const ValueKey('comment-daily'),
                        controller: _commentDaily,
                        keyboardType: TextInputType.number,
                      )),
                ]),
            const SizedBox(height: 8),
            Row(children: [
              const Small('回复时段'),
              const SizedBox(width: 8),
              SizedBox(
                  width: 95,
                  child: LauncherField(
                    controller: _commentStart,
                  )),
              const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 8),
                  child: Small('至')),
              SizedBox(
                  width: 95,
                  child: LauncherField(
                    controller: _commentEnd,
                  )),
              const Spacer(),
              LauncherButton('保存参数',
                  onPressed: _commentBusy || _commentSaving
                      ? null
                      : () => _saveCommentSettings({
                            ..._commentSettings,
                            'interval':
                                int.tryParse(_commentInterval.text) ?? 15,
                            'limit': int.tryParse(_commentLimit.text) ?? 10,
                            'daily': int.tryParse(_commentDaily.text) ?? 20,
                            'start': _commentStart.text.trim(),
                            'end': _commentEnd.text.trim(),
                          })),
            ]),
            const SizedBox(height: 8),
            LauncherField(
                label: '自定义回复提示词（可留空）',
                controller: _commentPrompt,
                minLines: 2,
                maxLines: 4),
            Align(
                alignment: Alignment.centerRight,
                child: LauncherButton('保存提示词',
                    onPressed: _commentBusy || _commentSaving
                        ? null
                        : () => _saveCommentSettings(_updatedCommentSettings(
                            'prompt', _commentPrompt.text)))),
            const Divider(),
            const Small('自动回复仅对下列微信 ID 生效。白名单为空时不会自动回复。'),
            Row(children: [
              Expanded(
                  child:
                      LauncherField(label: '微信 ID', controller: _whitelistId)),
              const SizedBox(width: 8),
              Expanded(
                  child:
                      LauncherField(label: '显示名称', controller: _whitelistName)),
              const SizedBox(width: 8),
              LauncherButton('添加',
                  onPressed: _commentBusy
                      ? null
                      : () {
                          final id = _whitelistId.text.trim();
                          if (id.isEmpty) return;
                          final next = [
                            ...whitelist.where((entry) => entry['id'] != id),
                            {'id': id, 'name': _whitelistName.text.trim()}
                          ];
                          _whitelistId.clear();
                          _whitelistName.clear();
                          _saveCommentSettings(
                              _updatedCommentSettings('whitelist', next));
                        }),
            ]),
            Align(
              alignment: Alignment.centerLeft,
              child: LauncherButton('搜索并选择联系人',
                  onPressed: _commentBusy ? null : _pickWhitelistContacts),
            ),
            for (final person in whitelist)
              ListTile(
                dense: true,
                title: Text('${person['name'] ?? person['id']}'),
                subtitle: Text('${person['id'] ?? ''}'),
                trailing: IconButton(
                  tooltip: '移除白名单',
                  icon: const Icon(Icons.close),
                  onPressed: _commentBusy
                      ? null
                      : () => _saveCommentSettings(
                            _updatedCommentSettings(
                                'whitelist',
                                whitelist
                                    .where(
                                        (entry) => entry['id'] != person['id'])
                                    .toList()),
                          ),
                ),
              ),
          ]),
        ),
        const SizedBox(height: 10),
        LauncherExpander(
          title: '待处理评论（${pending.length}）',
          initiallyExpanded: true,
          child: pending.isEmpty
              ? const Small('暂无待处理评论。检查成功后，新评论会显示在这里。')
              : Column(
                  children: pending
                      .map((item) =>
                          _buildCommentItem(item, colors, history: false))
                      .toList()),
        ),
        const SizedBox(height: 8),
        LauncherExpander(
          title: '处理记录（${history.length}）',
          child: history.isEmpty
              ? const Small('还没有处理记录。')
              : Column(
                  children: history
                      .map((item) =>
                          _buildCommentItem(item, colors, history: true))
                      .toList()),
        ),
      ]),
    );
  }

  Widget _buildCommentItem(Map<String, dynamic> item, LauncherColors colors,
      {required bool history}) {
    final id = '${item['id'] ?? ''}';
    final status = '${item['status'] ?? 'pending'}';
    final uncertain = status == 'uncertain';
    String field(String key) => '${item[key] ?? ''}';
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: colors.surface3, borderRadius: BorderRadius.circular(8)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
            '${field('author')} · ${field('time').isEmpty ? status : DateTime.fromMillisecondsSinceEpoch((item['time'] as num?)?.toInt() ?? 0).toLocal()}'),
        if (field('post').isNotEmpty) ...[
          const SizedBox(height: 5),
          Small('朋友圈：${field('post')}')
        ],
        const SizedBox(height: 4),
        Text('评论：${field('text')}'),
        if (field('draft').isNotEmpty) ...[
          const SizedBox(height: 4),
          Small('回复草稿：${field('draft')}')
        ],
        if (field('reason').isNotEmpty) ...[
          const SizedBox(height: 4),
          Small('待处理原因：${field('reason')}')
        ],
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 6, children: [
          if (!history && !uncertain)
            LauncherButton('重新生成',
                onPressed: _commentBusy || id.isEmpty
                    ? null
                    : () => _generateCommentDraft(item)),
          if (!history && !uncertain)
            LauncherButton('编辑并发送',
                onPressed: _commentBusy || id.isEmpty
                    ? null
                    : () => _editCommentDraft(item)),
          if (!history)
            LauncherButton(uncertain ? '人工核实后忽略' : '忽略',
                onPressed: _commentBusy || id.isEmpty
                    ? null
                    : () => _commentAction('ignore', id: id)),
        ]),
      ]),
    );
  }

  Future<void> _loadSettings() async {
    try {
      final data = await momentsOperations.loadPublishSettings();
      final value = data['settings'] is Map<String, dynamic>
          ? data['settings'] as Map<String, dynamic>
          : data;
      if (!mounted) return;
      setState(() {
        _restoringDraft = true;
        _enabled = value['featureEnabled'] == true;
        _scheduled = value['enabled'] == true;
        _moodImages = value['withImage'] != false;
        _hours = (value['interval'] as num?)?.toDouble() ?? 6;
        _daily = (value['maxPerDay'] as num?)?.toDouble() ?? 1;
        _hoursField.text = '$_hours';
        _dailyField.text = '${_daily.round()}';
        _openDraft(_publishScope);
        _restoringDraft = false;
      });
    } catch (error) {
      if (mounted) setState(() => _readError = '读取发表设置失败：$error');
    }
  }

  Future<void> _loadAutoSettings() async {
    try {
      final result = await momentsOperations.loadAutomationSettings();
      final data = result['settings'] is Map<String, dynamic>
          ? result['settings'] as Map<String, dynamic>
          : result;
      if (!mounted) return;
      setState(() {
        _restoringExtra = true;
        _autoLike = data['autoLike'] == true;
        _autoReadHours = (data['autoReadEveryHours'] as num?)?.toInt() ?? 0;
        c.themeSettingsDrafts
            .open(_policyScope, {'like': _autoLike, 'read': _autoReadHours});
        final policy = c.themeSettingsDrafts.read(_policyScope);
        _autoLike = policy['like'] as bool;
        _autoReadHours = policy['read'] as int;
        _policyReady = true;
        _restoringExtra = false;
        _autoStatus = _autoLike
            ? '自动点赞已开，每天最多 ${data['autoLikeMaxPerDay'] ?? 0} 条。'
            : '自动点赞已关。';
      });
    } catch (error) {
      if (mounted) setState(() => _autoStatus = '读取自动策略失败：$error');
    }
  }

  Future<void> _saveAutoSettings() async {
    if (!_policyReady) return;
    final saved = {'like': _autoLike, 'read': _autoReadHours};
    try {
      await momentsOperations.saveAutomationSettings({
        'moments.autoLike': _autoLike,
        'moments.autoReadEveryHours': _autoReadHours,
      });
      _commitDraft(_policyScope, saved);
      if (mounted) setState(() => _autoStatus = '自动策略已保存。');
    } catch (error) {
      if (mounted) setState(() => _autoStatus = '保存失败：$error');
    }
  }

  Future<void> _loadAutoComment() async {
    try {
      final result = await momentsOperations.loadAutoComment();
      final settings = result['settings'];
      final status = result['status'];
      if (!mounted) return;
      setState(() {
        if (settings is Map<String, dynamic>) {
          _restoringDraft = true;
          _autoCommentSettings = Map<String, dynamic>.from(settings);
          _autoCommentDaily.text = '${settings['maxPerDay'] ?? 3}';
          _autoCommentGap.text = '${settings['minGapMinutes'] ?? 120}';
          _autoCommentChars.text = '${settings['maxChars'] ?? 20}';
          _autoCommentWindow.text = '${settings['window'] ?? '09:00-23:00'}';
          final ids = (settings['targets'] as List?)
                  ?.whereType<String>()
                  .toList(growable: false) ??
              const <String>[];
          final known = Map<String, String>.from(_autoCommentTargets);
          _autoCommentTargets = <String, String>{
            for (final id in ids) id: known[id] ?? id,
          };
          _openDraft(_autoScope);
          _restoringDraft = false;
        }
        if (status is Map<String, dynamic>) {
          _autoCommentStatus = Map<String, dynamic>.from(status);
        }
      });
    } catch (error) {
      if (mounted) {
        setState(() => _autoCommentMessage = '读取主动评论设置失败：$error');
      }
    }
  }

  Future<void> _saveAutoComment(
      {bool? enabled, bool? useImage, String? removeTarget}) async {
    if (_autoCommentSaving || !_draftReady.contains(_autoScope)) return;
    final targets = Map<String, String>.from(_autoCommentTargets);
    if (removeTarget != null) targets.remove(removeTarget);
    final nextEnabled = enabled ?? _autoCommentSettings['enabled'] == true;
    final nextUseImage = useImage ?? _autoCommentSettings['useImage'] == true;
    final window = _autoCommentWindow.text.trim();
    final body = <String, dynamic>{
      'moments.autoComment': nextEnabled,
      'moments.autoCommentUseImage': nextUseImage,
      'moments.autoCommentMaxPerDay':
          int.tryParse(_autoCommentDaily.text.trim()) ?? 3,
      'moments.autoCommentMinGapMinutes':
          int.tryParse(_autoCommentGap.text.trim()) ?? 120,
      'moments.autoCommentMaxChars':
          int.tryParse(_autoCommentChars.text.trim()) ?? 20,
      'moments.autoCommentWindow': window.isEmpty ? '09:00-23:00' : window,
      'moments.autoCommentTargets': targets.keys.join(' '),
    };
    setState(() {
      _autoCommentSaving = true;
      _autoCommentMessage = '';
      _autoCommentSettings = <String, dynamic>{
        ..._autoCommentSettings,
        'enabled': nextEnabled,
        'useImage': nextUseImage,
      };
      _autoCommentTargets = targets;
    });
    _stage(_autoScope);
    final savedDraft = _autoDraft();
    try {
      await momentsOperations.saveAutoComment(body);
      _commitDraft(_autoScope, savedDraft);
      if (!mounted) return;
      setState(() => _autoCommentMessage = '主动评论设置已保存。');
      await _loadAutoComment();
    } catch (error) {
      if (mounted) setState(() => _autoCommentMessage = '保存失败：$error');
    } finally {
      if (mounted) setState(() => _autoCommentSaving = false);
    }
  }

  Future<void> _pickAutoCommentTargets() async {
    try {
      final contacts = await momentsOperations.contacts();
      if (!mounted) return;
      final selected = await showDialog<List<Map<String, dynamic>>>(
        context: context,
        builder: (context) => _CommentContactsDialog(contacts: contacts),
      );
      if (selected == null || !mounted || selected.isEmpty) return;
      final targets = Map<String, String>.from(_autoCommentTargets);
      for (final item in selected) {
        final id = '${item['id'] ?? ''}'.trim();
        if (id.isNotEmpty) targets[id] = '${item['name'] ?? id}';
      }
      setState(() => _autoCommentTargets = targets);
      await _saveAutoComment();
    } catch (error) {
      if (mounted) setState(() => _autoCommentMessage = '读取联系人失败：$error');
    }
  }

  Future<void> _previewAutoComment() async {
    setState(() {
      _autoCommentSaving = true;
      _autoCommentPreview = '';
      _autoCommentMessage = '';
    });
    try {
      final result = await momentsOperations.previewAutoComment();
      final comment = '${result['comment'] ?? ''}';
      final item = result['item'];
      final nickname =
          item is Map<String, dynamic> ? '${item['nickname'] ?? ''}' : '';
      if (mounted) {
        setState(() => _autoCommentPreview = comment.isEmpty
            ? '没有可写评论的动态'
            : '试写${nickname.isEmpty ? '' : '（$nickname 的动态）'}：$comment');
      }
    } catch (error) {
      if (mounted) setState(() => _autoCommentPreview = '试写失败：$error');
    } finally {
      if (mounted) setState(() => _autoCommentSaving = false);
    }
  }

  Future<void> _loadLatest() async {
    try {
      final snapshot = await momentsOperations.loadLatest();
      if (snapshot == null) return;
      final raw = snapshot['items'] ?? snapshot['posts'];
      if (raw is! List || !mounted) return;
      setState(() {
        _posts = raw
            .whereType<Map<String, dynamic>>()
            .map(Map<String, dynamic>.from)
            .toList(growable: false);
      });
    } catch (_) {
      // The latest snapshot is optional; explicit reads still surface errors.
    }
  }

  Future<void> _save() async {
    if (!_draftReady.contains(_publishScope)) throw StateError('请先读取发表设置');
    _stage(_publishScope);
    final savedDraft = _publishDraft();
    await momentsOperations.savePublishSettings({
      'featureEnabled': _enabled,
      'enabled': _scheduled,
      'withImage': _moodImages,
      'interval': _hours,
      'maxPerDay': _daily.round(),
    });
    _commitDraft(_publishScope, savedDraft);
  }

  Future<void> _publishNow() async {
    if (!await showAppDialog(context,
        title: '立即发表',
        body: '根据近期聊天生成并真实发表一条朋友圈，执行后请在微信中确认。',
        confirm: '生成并发表')) {
      return;
    }
    try {
      await _save();
      await momentsOperations
          .publishTest({'confirm': true, 'withImage': _moodImages});
    } catch (error) {
      if (mounted) setState(() => _readError = '$error');
    }
  }

  Future<void> _openImageFolder(String emotion) async {
    try {
      final result = await momentsOperations.publishFolder(emotion);
      final directory = result['dir'];
      if (directory is! String || directory.isEmpty) {
        throw StateError('没有返回图片目录');
      }
      await c.platform.openPath(directory);
    } catch (error) {
      if (mounted) setState(() => _readError = '$error');
    }
  }

  Future<void> _read() async {
    setState(() {
      _reading = true;
      _readError = null;
    });
    try {
      final snapshot = await momentsOperations.read(
          limit: 20,
          keyword: _keyword.text.trim(),
          username: _publisher.text.trim(),
          own: _onlySelf,
          isActive: () => mounted);
      final raw = snapshot['posts'] ?? snapshot['items'];
      if (!mounted) return;
      setState(() {
        _reading = false;
        _posts = raw is List
            ? raw
                .whereType<Map<String, dynamic>>()
                .map((item) => Map<String, dynamic>.from(item))
                .toList()
            : const <Map<String, dynamic>>[];
      });
    } on LauncherApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _reading = false;
        _readError = error.message;
      });
    }
  }

  Future<void> _interact() async {
    if (_reading) return;
    final publisher = _manualPublisher.text.trim();
    final keyword = _keyword.text.trim();
    if (publisher.isEmpty || keyword.isEmpty) {
      setState(() => _readError = '执行互动需要同时填写发布者准确昵称和正文关键词。');
      return;
    }
    setState(() {
      _reading = true;
      _readError = null;
    });
    try {
      final state = await momentsOperations.interact(
          action: _action,
          publisher: publisher,
          keyword: keyword,
          content: _comment.text,
          replyTo: _replyTo.text.trim(),
          isActive: () => mounted);
      if (state['status'] != 'done') {
        throw LauncherApiException('${state['error'] ?? '互动状态未确认'}');
      }
      if (mounted) {
        setState(() => _readError = '互动已执行；请在微信里确认结果，不要重复操作。');
      }
    } catch (error) {
      if (mounted) setState(() => _readError = '$error');
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  Future<void> _copyDraft() async {
    if (_comment.text.trim().isEmpty) return;
    await Clipboard.setData(ClipboardData(text: _comment.text));
    if (mounted) {
      setState(() => _readError = '文案已复制，请在微信朋友圈中粘贴并手动发表。');
    }
  }

  static String _autoReadLabel(int hours) => switch (hours) {
        4 => '每 4 小时',
        6 => '每 6 小时',
        12 => '每 12 小时',
        _ => '关闭',
      };

  static int _autoReadHoursFromLabel(String label) => switch (label) {
        '每 4 小时' => 4,
        '每 6 小时' => 6,
        '每 12 小时' => 12,
        _ => 0,
      };

  static String _actionLabel(String value) => switch (value) {
        'unlike' => '取消点赞',
        'comment' => '评论',
        'reply' => '回复评论',
        _ => '点赞',
      };

  static String _actionValue(String label) => switch (label) {
        '取消点赞' => 'unlike',
        '评论' => 'comment',
        '回复评论' => 'reply',
        _ => 'like',
      };

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return AutoSaveForm(
        save: _save,
        child: PageScroll(
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                PageHeader(
                  title: '朋友圈',
                  subtitle:
                      '读取使用当前桥接账号的本地缓存，未浏览过的动态可能不在缓存里。互动会短暂操作微信窗口，执行后请在微信中确认。',
                  actions: <Widget>[RefreshButton(onPressed: _loadSettings)],
                ),
                const SizedBox(height: 12),
                _buildCommentAssistant(colors),
                const SizedBox(height: 12),
                _buildAutoComment(colors),
                const SizedBox(height: 12),
                LauncherCard(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        const H2('自动发表朋友圈（OCR 实验）'),
                        const SizedBox(height: 5),
                        const Small('定时发表会参考近期微信群聊和私聊，包含与主人的聊天。'),
                        const SizedBox(height: 10),
                        Wrap(spacing: 16, runSpacing: 8, children: <Widget>[
                          LauncherCheckbox(
                              value: _enabled,
                              label: '启用朋友圈发表',
                              onChanged: (value) => setState(() {
                                    _enabled = value;
                                    _stage(_publishScope);
                                  })),
                          LauncherCheckbox(
                              value: _scheduled,
                              label: '定时自动发表',
                              onChanged: (value) => setState(() {
                                    _scheduled = value;
                                    _stage(_publishScope);
                                  })),
                          LauncherCheckbox(
                              value: _moodImages,
                              label: '按情绪配一张图片',
                              onChanged: (value) => setState(() {
                                    _moodImages = value;
                                    _stage(_publishScope);
                                  })),
                        ]),
                        const SizedBox(height: 6),
                        const Small(
                            '后台模式仅支持手动纯文字发表，请预先打开空白的微信发表面板并确认可见范围。定时发表和配图需选择仅前台模式。'),
                        const SizedBox(height: 14),
                        Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: <Widget>[
                              const Label('每隔（小时）'),
                              const SizedBox(width: 8),
                              SizedBox(
                                  width: 72,
                                  child: LauncherField(
                                      controller: _hoursField,
                                      keyboardType: TextInputType.number,
                                      onChanged: (value) => _hours =
                                          double.tryParse(value) ?? _hours)),
                              const SizedBox(width: 26),
                              const Label('每天最多'),
                              const SizedBox(width: 8),
                              SizedBox(
                                  width: 72,
                                  child: LauncherField(
                                      controller: _dailyField,
                                      keyboardType: TextInputType.number,
                                      onChanged: (value) => _daily =
                                          double.tryParse(value) ?? _daily)),
                            ]),
                        const SizedBox(height: 12),
                        Wrap(spacing: 8, runSpacing: 8, children: <Widget>[
                          LauncherButton('保存自动发表设置',
                              kind: LauncherButtonKind.primary,
                              onPressed: _save),
                          LauncherButton('立即发表一条',
                              onPressed:
                                  c.snapshot.nodeUp ? _publishNow : null),
                        ]),
                        const SizedBox(height: 8),
                        const Small(
                            '立即发表会根据近期聊天生成文案，不占自动发表额度。按文案心情从开心、傲娇或炸毛目录选图，间隔支持小数小时，每日上限填 0 表示不限。'),
                        const SizedBox(height: 10),
                        Wrap(spacing: 8, runSpacing: 8, children: <Widget>[
                          LauncherButton('开心图片目录',
                              onPressed: c.snapshot.nodeUp
                                  ? () => _openImageFolder('happy')
                                  : null),
                          LauncherButton('傲娇图片目录',
                              onPressed: c.snapshot.nodeUp
                                  ? () => _openImageFolder('cute')
                                  : null),
                          LauncherButton('炸毛图片目录',
                              onPressed: c.snapshot.nodeUp
                                  ? () => _openImageFolder('angry')
                                  : null),
                        ]),
                        const SizedBox(height: 8),
                        const Small(
                            '内置配图与表情包使用相同的开心、傲娇、炸毛图片；每类 9 张，自动滚加。也可加入 PNG/JPG，单张最多 8 MB。'),
                      ]),
                ),
                const SizedBox(height: 12),
                LauncherCard(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Row(children: <Widget>[
                          const Expanded(
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                H2('读取本地缓存'),
                                SizedBox(height: 4),
                                Small('不打开微信界面，也不下载媒体。'),
                              ])),
                          LauncherCheckbox(
                              value: _onlySelf,
                              label: '只看自己',
                              onChanged: (value) =>
                                  setState(() => _onlySelf = value)),
                        ]),
                        const SizedBox(height: 12),
                        LauncherField(
                            label: '正文关键词（可留空）', controller: _keyword),
                        const SizedBox(height: 12),
                        LauncherField(
                            label: '发布者内部 ID（可留空，不是昵称）',
                            controller: _publisher),
                        const SizedBox(height: 12),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: LauncherButton(_reading ? '读取中…' : '读取最近 20 条',
                              kind: LauncherButtonKind.primary,
                              onPressed: _reading ? null : _read),
                        ),
                        const SizedBox(height: 6),
                        const Small('本页不保存历史；离开页面即清空输入。读取结果会留一份最快缓存给主人回答。'),
                        const SizedBox(height: 14),
                        Divider(color: colors.line, height: 1),
                        const SizedBox(height: 12),
                        LauncherCheckbox(
                          value: _autoLike,
                          label: '自动点赞（模型判断）',
                          onChanged: (value) {
                            setState(() => _autoLike = value);
                            _saveAutoSettings();
                          },
                        ),
                        const SizedBox(height: 4),
                        const Small('广告、求助、讣告、负面情绪和纯图片动态会跳过。'),
                        const SizedBox(height: 10),
                        Row(children: <Widget>[
                          const Small('自动读取'),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 132,
                            child: LauncherCombo(
                              value: _autoReadLabel(_autoReadHours),
                              items: const <String>[
                                '关闭',
                                '每 4 小时',
                                '每 6 小时',
                                '每 12 小时',
                              ],
                              onChanged: (value) {
                                setState(() {
                                  _autoReadHours = _autoReadHoursFromLabel(
                                    value ?? '关闭',
                                  );
                                });
                                _saveAutoSettings();
                              },
                            ),
                          ),
                        ]),
                        const SizedBox(height: 6),
                        Small(_autoStatus),
                      ]),
                ),
                const SizedBox(height: 12),
                LauncherCard(
                  child: LauncherExpander(
                    title: '手动互动',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        const Small(
                          '用上方的正文关键词和下方发布者准确昵称定位动态。后台模式不会主动唤醒微信，请保持窗口展开。',
                        ),
                        const SizedBox(height: 12),
                        ResponsiveColumns(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Expanded(
                              child: LauncherField(
                                label: '发布者准确昵称',
                                controller: _manualPublisher,
                              ),
                            ),
                            const SizedBox(width: 12),
                            SizedBox(
                              width: 150,
                              child: LauncherCombo(
                                value: _actionLabel(_action),
                                items: const <String>[
                                  '点赞',
                                  '取消点赞',
                                  '评论',
                                  '回复评论',
                                ],
                                onChanged: (value) => setState(
                                  () => _action = _actionValue(value ?? '点赞'),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        LauncherField(
                          label: '评论内容 / 发布文案草稿',
                          controller: _comment,
                          minLines: 2,
                          maxLines: 5,
                        ),
                        const SizedBox(height: 12),
                        LauncherField(
                          label: '被回复者昵称（仅回复评论）',
                          controller: _replyTo,
                        ),
                        const SizedBox(height: 12),
                        Wrap(spacing: 8, runSpacing: 8, children: <Widget>[
                          LauncherButton(
                            '执行所选互动',
                            onPressed: _reading ? null : _interact,
                          ),
                          LauncherButton(
                            '复制文案',
                            onPressed: _copyDraft,
                          ),
                        ]),
                        const SizedBox(height: 8),
                        const Small(
                          '互动只代表界面操作已执行，未核验微信服务器结果；显示“未确认”时不要重复操作。',
                        ),
                      ],
                    ),
                  ),
                ),
                if (_readError != null || _posts.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 12),
                  LauncherCard(
                    child: _readError != null
                        ? Row(children: <Widget>[
                            Icon(Icons.error_outline,
                                color: colors.bad, size: 18),
                            const SizedBox(width: 8),
                            Expanded(child: Small('读取失败：$_readError')),
                            LauncherButton('重试', onPressed: _read),
                          ])
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                                const H2('读取结果'),
                                const SizedBox(height: 8),
                                for (final post in _posts)
                                  Container(
                                    margin: const EdgeInsets.only(bottom: 8),
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                        color: colors.surface3,
                                        borderRadius: BorderRadius.circular(8)),
                                    child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: <Widget>[
                                          Small(
                                              '${post['nickname'] ?? post['author'] ?? post['who'] ?? '未知发布者'} · ${formatMomentsTime(post)}',
                                              color: colors.text2),
                                          const SizedBox(height: 4),
                                          Text(
                                              '${post['text'] ?? post['content'] ?? ''}',
                                              style: TextStyle(
                                                  color: colors.text,
                                                  fontSize: 12.5)),
                                        ]),
                                  ),
                              ]),
                  ),
                ],
              ]),
        ));
  }
}

class _CommentContactsDialog extends StatefulWidget {
  const _CommentContactsDialog({required this.contacts});
  final List<Map<String, dynamic>> contacts;

  @override
  State<_CommentContactsDialog> createState() => _CommentContactsDialogState();
}

class _CommentContactsDialogState extends State<_CommentContactsDialog> {
  final _search = TextEditingController();
  final Map<String, Map<String, dynamic>> _selected = {};

  @override
  void initState() {
    super.initState();
    _search.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim().toLowerCase();
    final contacts = widget.contacts.where((item) {
      final id = '${item['wxid'] ?? item['id'] ?? ''}'.trim();
      if (id.isEmpty || id.endsWith('@chatroom')) return false;
      return query.isEmpty ||
          ['name', 'nickname', 'remark', 'label', 'wxid', 'id'].any(
            (key) => '${item[key] ?? ''}'.toLowerCase().contains(query),
          );
    }).toList();
    return LauncherDialog(
      width: 560,
      title: const H2('选择白名单联系人'),
      actions: [
        Small('已选 ${_selected.length} 人'),
        LauncherButton('取消', onPressed: () => Navigator.pop(context)),
        LauncherButton('添加所选',
            kind: LauncherButtonKind.primary,
            onPressed: () => Navigator.pop(
                context, _selected.values.toList(growable: false))),
      ],
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        LauncherField(controller: _search, hint: '搜索昵称、备注或微信 ID'),
        const SizedBox(height: 10),
        SizedBox(
          height: 300,
          child: contacts.isEmpty
              ? const Center(child: Small('没有匹配的联系人'))
              : ListView.builder(
                  itemCount: contacts.length,
                  itemBuilder: (context, index) {
                    final item = contacts[index];
                    final id = '${item['wxid'] ?? item['id'] ?? ''}'.trim();
                    final name =
                        '${item['remark'] ?? item['nickname'] ?? item['name'] ?? id}';
                    return CheckboxListTile(
                      dense: true,
                      value: _selected.containsKey(id),
                      title: Text(name),
                      subtitle: Text(id),
                      onChanged: (checked) => setState(() {
                        if (checked == true) {
                          _selected[id] = {'id': id, 'name': name};
                        } else {
                          _selected.remove(id);
                        }
                      }),
                    );
                  },
                ),
        ),
      ]),
    );
  }
}
