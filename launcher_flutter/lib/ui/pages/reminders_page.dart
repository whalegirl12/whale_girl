import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../app/launcher_controller.dart';
import '../../data/api/launcher_api.dart';
import '../../ui/widgets/launcher_widgets.dart';
import '../../ui/widgets/contact_picker.dart';

class RemindersPage extends StatefulWidget {
  const RemindersPage({super.key, required this.controller});
  final LauncherAppController controller;
  @override
  State<RemindersPage> createState() => _RemindersPageState();
}

class _RemindersPageState extends State<RemindersPage> {
  static const _draftScope = 'launcher/settings/reminders';
  final _time = TextEditingController();
  final _max = TextEditingController();
  final _quiet = TextEditingController();
  final _every = TextEditingController();
  final _jitter = TextEditingController();
  final _careMax = TextEditingController();
  final _careQuiet = TextEditingController();
  final _windows = TextEditingController();
  final _idleSilence = TextEditingController();
  final _idleCooldown = TextEditingController();
  final _idleMax = TextEditingController();
  final _idleWindows = TextEditingController();
  final _idleGroups = TextEditingController();
  bool _diary = false, _send = false, _reminder = false, _care = false;
  bool _idle = false;
  bool _onlyMaster = true, _groups = false, _others = false;
  bool _loading = true, _generating = false;
  String _status = '';
  String _diaryProgress = '';
  List<Map<String, dynamic>> _items = [];
  bool _draftReady = false;
  bool _restoringDraft = false;
  LauncherAppController get c => widget.controller;

  Map<String, TextEditingController> get _draftFields => {
        'diary.time': _time,
        'reminder.maxPerDay': _max,
        'reminder.quietAfterMinutes': _quiet,
        'care.everyMinutes': _every,
        'care.jitterMinutes': _jitter,
        'care.maxPerDay': _careMax,
        'care.quietAfterMinutes': _careQuiet,
        'care.windows': _windows,
        'groupIdle.silenceMinutes': _idleSilence,
        'groupIdle.cooldownMinutes': _idleCooldown,
        'groupIdle.maxPerDay': _idleMax,
        'groupIdle.windows': _idleWindows,
        'groupIdle.groups': _idleGroups,
      };

  Map<String, Object?> _draftSnapshot() => {
        for (final entry in _draftFields.entries) entry.key: entry.value.text,
        'diary.enabled': _diary,
        'diary.sendToOwner': _send,
        'reminder.enabled': _reminder,
        'care.enabled': _care,
        'care.onlyMaster': _onlyMaster,
        'care.allowGroups': _groups,
        'care.allowOthers': _others,
        'groupIdle.enabled': _idle,
      };

  void _stageDraft() {
    if (!_draftReady || _restoringDraft) return;
    c.themeSettingsDrafts.update(_draftScope, _draftSnapshot());
  }

  void _change(VoidCallback action) {
    setState(action);
    _stageDraft();
  }

  void _restoreDraft() {
    final draft = c.themeSettingsDrafts.read(_draftScope);
    for (final entry in _draftFields.entries) {
      entry.value.text = draft[entry.key] as String;
    }
    _diary = draft['diary.enabled'] as bool;
    _send = draft['diary.sendToOwner'] as bool;
    _reminder = draft['reminder.enabled'] as bool;
    _care = draft['care.enabled'] as bool;
    _onlyMaster = draft['care.onlyMaster'] as bool;
    _groups = draft['care.allowGroups'] as bool;
    _others = draft['care.allowOthers'] as bool;
    _idle = draft['groupIdle.enabled'] as bool;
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
    for (final field in [
      _time,
      _max,
      _quiet,
      _every,
      _jitter,
      _careMax,
      _careQuiet,
      _windows,
      _idleSilence,
      _idleCooldown,
      _idleMax,
      _idleWindows,
      _idleGroups
    ]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final (response, items) = await (c.api.config(), c.api.reminders()).wait;
      if (!mounted) return;
      final config = response['config'] as Map<String, dynamic>? ?? {};
      final diary = config['diary'] as Map<String, dynamic>? ?? {};
      final reminder = config['reminder'] as Map<String, dynamic>? ?? {};
      final care = config['care'] as Map<String, dynamic>? ?? {};
      final idle = config['groupIdle'] as Map<String, dynamic>? ?? {};
      setState(() {
        // 刷新提醒列表也会重新读取配置，不能覆盖宿主保留的未保存输入。
        _restoringDraft = true;
        _diary = diary['enabled'] == true;
        _send = diary['sendToOwner'] == true;
        _time.text = '${diary['time'] ?? '23:00'}';
        _reminder = reminder['enabled'] == true;
        _max.text = '${reminder['maxPerDay'] ?? 0}';
        _quiet.text = '${reminder['quietAfterMinutes'] ?? 30}';
        _care = care['enabled'] == true;
        _onlyMaster = care['onlyMaster'] != false;
        _groups = care['allowGroups'] == true;
        _others = care['allowOthers'] == true;
        _every.text = '${care['everyMinutes'] ?? 60}';
        _jitter.text = '${care['jitterMinutes'] ?? 10}';
        _careMax.text = '${care['maxPerDay'] ?? 0}';
        _careQuiet.text = '${care['quietAfterMinutes'] ?? 30}';
        _windows.text = care['windows'] is List
            ? (care['windows'] as List).join(', ')
            : '09:00-12:00, 14:00-23:00';
        _idle = idle['enabled'] == true;
        _idleSilence.text = '${idle['silenceMinutes'] ?? 60}';
        _idleCooldown.text = '${idle['cooldownMinutes'] ?? 120}';
        _idleMax.text = '${idle['maxPerDay'] ?? 2}';
        _idleWindows.text =
            idle['windows'] is List ? (idle['windows'] as List).join('\n') : '';
        _idleGroups.text =
            idle['groups'] is List ? (idle['groups'] as List).join('\n') : '';
        c.themeSettingsDrafts.open(_draftScope, _draftSnapshot());
        _restoreDraft();
        _draftReady = true;
        _restoringDraft = false;
        _items = items;
        _loading = false;
        _status = '';
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _status = '读取失败：$error';
        });
      }
    }
  }

  Future<void> _save() async {
    if (_loading) return;
    _stageDraft();
    final savedDraft = _draftSnapshot();
    final patch = <String, dynamic>{
      'diary.enabled': _diary,
      'diary.sendToOwner': _send,
      'diary.time': _time.text.trim(),
      'reminder.enabled': _reminder,
      'care.enabled': _care,
      'care.windows': _windows.text
          .split(RegExp(r'[,，\n]'))
          .map((v) => v.trim())
          .where((v) => v.isNotEmpty)
          .toList(),
      'care.onlyMaster': _onlyMaster,
      'care.allowGroups': _groups,
      'care.allowOthers': _others,
      'groupIdle.enabled': _idle,
      'groupIdle.windows': _idleWindows.text
          .split(RegExp(r'[\r\n]'))
          .map((value) => value.trim())
          .where((value) => value.isNotEmpty)
          .toList(),
      'groupIdle.groups': _idleGroups.text
          .split(RegExp(r'[\r\n,，]'))
          .map((value) => value.trim())
          .where((value) => value.isNotEmpty)
          .toList(),
    };
    for (final entry in {
      'reminder.maxPerDay': _max,
      'reminder.quietAfterMinutes': _quiet,
      'care.everyMinutes': _every,
      'care.jitterMinutes': _jitter,
      'care.maxPerDay': _careMax,
      'care.quietAfterMinutes': _careQuiet,
      'groupIdle.silenceMinutes': _idleSilence,
      'groupIdle.cooldownMinutes': _idleCooldown,
      'groupIdle.maxPerDay': _idleMax,
    }.entries) {
      final number = int.tryParse(entry.value.text.trim());
      if (number == null || number < 0) {
        if (mounted) setState(() => _status = '次数与分钟数须为非负整数');
        throw const FormatException('次数与分钟数须为非负整数');
      }
      patch[entry.key] = number;
    }
    final ok = await c.savePatch(patch, done: '主动与提醒设置已保存');
    if (!ok) throw StateError(c.statusText);
    // 保存期间的新输入仍是草稿，不应被较早请求的成功响应清掉。
    final latestDraft = c.themeSettingsDrafts.read(_draftScope);
    c.themeSettingsDrafts.commit(_draftScope, savedDraft);
    c.themeSettingsDrafts.update(_draftScope, latestDraft);
    if (mounted) setState(() => _status = c.statusText);
  }

  Future<void> _generate() async {
    setState(() => _generating = true);
    try {
      final result = await c.api.post('/api/diary/generate', {});
      if (!result.ok) throw LauncherApiException(result.error ?? '生成失败');
      if (mounted) {
        setState(
            () => _diaryProgress = '${result.data['message'] ?? '正在生成日记…'}');
      }
      await _pollDiary();
    } catch (error) {
      if (mounted) setState(() => _status = '$error');
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  Future<void> _pollDiary() async {
    for (var attempt = 0; attempt < 120 && mounted; attempt++) {
      await Future<void>.delayed(const Duration(seconds: 1));
      final result = await c.api.get('/api/diary', timeoutSeconds: 8);
      if (!result.ok) throw LauncherApiException(result.error ?? '读取日记状态失败');
      final status = '${result.data['status'] ?? 'unknown'}';
      final message = '${result.data['message'] ?? ''}';
      if (mounted) {
        setState(() => _diaryProgress = message.isEmpty ? status : message);
      }
      if (!{'running', 'pending', 'queued'}.contains(status)) {
        return;
      }
    }
    if (mounted) setState(() => _diaryProgress = '仍在生成；可稍后查看日记文件夹。');
  }

  Future<void> _pickGroups() async {
    try {
      final contacts = await c.api.contacts();
      if (!mounted) return;
      final selected = await showContactPicker(
        context,
        contacts: contacts,
        title: '选择群聊',
        groupsOnly: true,
        multiple: true,
        selectedIds: _idleGroups.text
            .split(RegExp(r'[,，\n]'))
            .map((value) => value.trim())
            .where((value) => value.isNotEmpty)
            .toSet(),
      );
      if (selected == null || !mounted) return;
      setState(() => _idleGroups.text = selected
          .map((item) => '${item['wxid'] ?? item['id'] ?? ''}')
          .where((id) => id.isNotEmpty)
          .join('\n'));
      AutoSaveForm.of(context)?.changed(immediate: true);
    } catch (error) {
      if (mounted) setState(() => _status = '读取群聊失败：$error');
    }
  }

  String _reminderStatus(Object? raw) => switch ('$raw') {
        'pending' => '待发送',
        'sending' => '发送中',
        'retrying' => '重试中',
        'done' => '已发送',
        'failed' => '发送失败',
        'cancelled' => '已取消',
        'unconfirmed' => '结果待确认',
        _ => '$raw',
      };

  Future<void> _cancel(String id) async {
    if (!await showAppDialog(context,
        title: '取消提醒', body: '确定取消这条提醒？', confirm: '取消提醒', danger: true)) {
      return;
    }
    try {
      final result = await c.api.post('/api/reminders/cancel', {'id': id});
      if (!result.ok) throw StateError(result.error ?? '取消失败');
      await _load();
    } catch (error) {
      if (mounted) setState(() => _status = '$error');
    }
  }

  Widget _number(String label, TextEditingController controller) => SizedBox(
      width: 230,
      child: LauncherField(
          label: label,
          controller: controller,
          keyboardType: TextInputType.number));
  @override
  Widget build(BuildContext context) => AutoSaveForm(
      save: _save,
      child: PageScroll(
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          PageHeader(
              title: '主动与提醒',
              subtitle: '到点自动发送；发送失败 5 分钟后重试一次；过期的不会补发。',
              actions: [RefreshButton(onPressed: _load)]),
          const SizedBox(height: 12),
          if (_loading) const LinearProgressIndicator(),
          LauncherCard(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                const H2('日记'),
                const SizedBox(height: 8),
                const Small('把当天的聊天，写成一篇 Markdown 日记'),
                Wrap(spacing: 16, children: [
                  LauncherCheckbox(
                      value: _diary,
                      label: '每天自动写',
                      onChanged: (v) => _change(() => _diary = v)),
                  LauncherCheckbox(
                      value: _send,
                      label: '写完发给主人',
                      onChanged: (v) => _change(() => _send = v)),
                ]),
                const SizedBox(height: 10),
                SizedBox(
                    width: 160,
                    child: LauncherField(label: '生成时间', controller: _time)),
                const SizedBox(height: 8),
                const Small('每天最多一篇；只记录主人私聊；当天已有就跳过；错过时间会补写；失败每 5 分钟重试，最多 3 次。'),
                const SizedBox(height: 12),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  LauncherButton(
                    '保存日记设置',
                    kind: LauncherButtonKind.primary,
                    onPressed: _save,
                  ),
                  LauncherButton('立即写一篇',
                      onPressed:
                          c.snapshot.nodeUp && !_generating ? _generate : null),
                  LauncherButton('打开文件夹',
                      onPressed: () => c.platform
                          .openPath(p.join(c.platform.dataDirectory, 'diary'))),
                ]),
                if (_diaryProgress.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Small('生成状态：$_diaryProgress'),
                ],
              ])),
          const SizedBox(height: 12),
          LauncherCard(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                const H2('提醒规则'),
                const SizedBox(height: 8),
                LauncherCheckbox(
                    value: _reminder,
                    label: '开启提醒',
                    onChanged: (v) => _change(() => _reminder = v)),
                const SizedBox(height: 10),
                Wrap(spacing: 16, runSpacing: 12, children: [
                  _number('每天最多提醒几次（0 = 不限）', _max),
                  _number('刚聊过先跳过（分钟）', _quiet),
                ]),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: LauncherButton(
                    '保存规则',
                    kind: LauncherButtonKind.primary,
                    onPressed: _save,
                  ),
                ),
              ])),
          const SizedBox(height: 12),
          LauncherCard(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                const H2('主动搭话'),
                const SizedBox(height: 8),
                Wrap(spacing: 16, runSpacing: 6, children: [
                  LauncherCheckbox(
                      value: _care,
                      label: '开启定时关心',
                      onChanged: (v) => _change(() => _care = v)),
                  LauncherCheckbox(
                      value: _onlyMaster,
                      label: '只找主人',
                      onChanged: (v) => _change(() => _onlyMaster = v)),
                  LauncherCheckbox(
                      value: _groups,
                      label: '允许定时关心群聊',
                      onChanged: (v) => _change(() => _groups = v)),
                  LauncherCheckbox(
                      value: _others,
                      label: '允许主动找别人',
                      onChanged: (v) => _change(() => _others = v)),
                ]),
                const SizedBox(height: 10),
                Wrap(spacing: 16, runSpacing: 12, children: [
                  _number('间隔（分钟）', _every),
                  _number('随机浮动（分钟）', _jitter),
                  _number('每天最多次数（0 = 不限）', _careMax),
                  _number('刚聊过先跳过（分钟）', _careQuiet),
                ]),
                const SizedBox(height: 12),
                LauncherField(label: '主动搭话时段（逗号分隔）', controller: _windows),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: LauncherButton(
                    '保存主动搭话',
                    kind: LauncherButtonKind.primary,
                    onPressed: _save,
                  ),
                ),
              ])),
          const SizedBox(height: 12),
          LauncherCard(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                const H2('群聊冷场开话题'),
                const SizedBox(height: 6),
                const Small('群里没人说话时，鲸鲸主动开个轻松话题；一次冷场只开口一次，等群友再次发言后重新计时。'),
                const SizedBox(height: 8),
                LauncherCheckbox(
                    value: _idle,
                    label: '开启群聊冷场开话题',
                    onChanged: (v) => _change(() => _idle = v)),
                const SizedBox(height: 10),
                Wrap(spacing: 16, runSpacing: 12, children: [
                  _number('安静多久后开口（分钟）', _idleSilence),
                  _number('同一群两次至少间隔（分钟）', _idleCooldown),
                  _number('每个群每天最多几次', _idleMax),
                ]),
                const SizedBox(height: 10),
                LauncherField(
                  label: '允许时段（每行一个，可跨零点）',
                  controller: _idleWindows,
                  minLines: 2,
                  maxLines: 4,
                ),
                const SizedBox(height: 10),
                LauncherField(
                  label: '选择群聊 ID（每行一个，最多 20 个）',
                  controller: _idleGroups,
                  minLines: 3,
                  maxLines: 6,
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: LauncherButton('从联系人中选择群聊', onPressed: _pickGroups),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: LauncherButton(
                    '保存群聊开话题',
                    kind: LauncherButtonKind.primary,
                    onPressed: _save,
                  ),
                ),
              ])),
          const SizedBox(height: 12),
          LauncherCard(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                const H2('提醒列表'),
                const SizedBox(height: 10),
                if (!_loading && _items.isEmpty) const Small('还没有提醒'),
                for (final item in _items)
                  Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Row(children: [
                        Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                              ValueText(
                                  formatReminderDueTime(item), bold: false),
                              Small(
                                  '目标：${item['name'] ?? item['wxid'] ?? '（未知目标）'}'),
                              Small('${item['text'] ?? item['content'] ?? ''}'),
                              Small(_reminderStatus(item['status'] ?? '等待')),
                              if ('${item['error'] ?? ''}'.isNotEmpty)
                                Small('错误：${item['error']}'),
                            ])),
                        LauncherButton('取消',
                            onPressed: c.snapshot.nodeUp
                                ? () => _cancel('${item['id'] ?? ''}')
                                : null),
                      ])),
              ])),
          const SizedBox(height: 10),
          Small(_status),
        ]),
      ));
}
