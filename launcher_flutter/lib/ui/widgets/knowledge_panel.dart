import 'dart:convert';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import '../../data/api/launcher_api.dart';
import '../../app/theme/theme_settings_drafts.dart';
import 'launcher_widgets.dart';
import 'contact_picker.dart';

class KnowledgePanel extends StatefulWidget {
  const KnowledgePanel({super.key, required this.api, this.drafts});
  final LauncherApi api;
  final ThemeSettingsDrafts? drafts;
  @override
  State<KnowledgePanel> createState() => _KnowledgePanelState();
}

class _KnowledgePanelState extends State<KnowledgePanel> {
  final _text = TextEditingController();
  final _key = TextEditingController();
  String _scope = 'global';
  String? _id;
  String _targetLabel = '';
  static const _draftScope = 'launcher/settings/knowledge/editor';
  Map<String, Object?> _snapshot() => {
        'text': _text.text,
        'key': _key.text,
        'scope': _scope,
        'id': _id,
        'target': _targetLabel
      };
  void _stage() => widget.drafts?.update(_draftScope, _snapshot());
  @override
  void initState() {
    super.initState();
    final drafts = widget.drafts;
    if (drafts != null) {
      drafts.open(_draftScope, _snapshot());
      final values = drafts.read(_draftScope);
      _text.text = values['text'] as String;
      _key.text = values['key'] as String;
      _scope = values['scope'] as String;
      _id = values['id'] as String?;
      _targetLabel = values['target'] as String;
    }
    _text.addListener(_stage);
    _key.addListener(_stage);
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _stage();
  }

  Future<void> _pickTarget() async {
    final contacts = await widget.api.contacts();
    if (!mounted) return;
    final selected = await showContactPicker(context,
        contacts: contacts
            .where((e) =>
                _scope == 'group' ? contactIsGroup(e) : !contactIsGroup(e))
            .toList(),
        title: _scope == 'group' ? '选择知识所属群聊' : '选择知识所属联系人',
        groupsOnly: _scope == 'group');
    if (!mounted || selected == null || selected.isEmpty) return;
    final item = selected.single;
    final id = '${item['wxid'] ?? item['id'] ?? ''}'.trim();
    if (id.isEmpty) throw StateError('联系人缺少有效身份');
    setState(() {
      _key.text = jsonEncode(['wechat', id]);
      _targetLabel =
          '${item['remark'] ?? item['name'] ?? item['nickname'] ?? id}';
    });
  }

  String _status = '';
  bool _busy = false;
  List<Map<String, dynamic>> _entries = [];
  @override
  void dispose() {
    _text.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = '';
    });
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => _status = '操作失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _load() async {
    final r = await widget.api.get('/api/knowledge');
    if (!r.ok) throw StateError(r.error ?? '知识库不可用');
    if (mounted) {
      setState(() =>
          _entries = (r.data['entries'] as List).cast<Map<String, dynamic>>());
    }
  }

  Future<void> _post(String path, Map<String, dynamic> body) async {
    final r = await widget.api.post(path, body);
    if (!r.ok) throw StateError(r.error ?? '保存失败');
    await _load();
    if (mounted) setState(() => _status = '操作已完成');
  }

  Map<String, dynamic> get _target =>
      {'scope': _scope, 'key': _key.text.trim()};
  Future<void> _import() async {
    final file = await openFile(acceptedTypeGroups: [
      const XTypeGroup(label: '知识文档', extensions: ['txt', 'md'])
    ]);
    if (file == null) return;
    if (await file.length() > 1500000) throw StateError('文档超过大小限制');
    final text = utf8.decode(await file.readAsBytes());
    await _post(
        '/api/knowledge/import', {..._target, 'name': file.name, 'text': text});
  }

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Divider(),
        const Label('知识库'),
        const Small('明确教授的知识优先于自动记忆。个人或群聊范围只在对应身份、会话中检索。需要内核运行。'),
        LauncherButton('刷新知识库', onPressed: _busy ? null : () => _run(_load)),
        Wrap(
            spacing: 8,
            children: ['global', 'person', 'group']
                .map((scope) => LauncherButton(
                    '${_scope == scope ? "✓ " : ""}${{
                      'global': '全局',
                      'person': '个人',
                      'group': '群聊'
                    }[scope]}',
                    onPressed: _busy || _id != null
                        ? null
                        : () => setState(() {
                              _scope = scope;
                              _key.clear();
                              _targetLabel = '';
                            })))
                .toList()),
        if (_scope != 'global') ...[
          LauncherButton(_scope == 'group' ? '选择群聊' : '选择联系人',
              onPressed: _busy || _id != null ? null : () => _run(_pickTarget)),
          Small(_targetLabel.isNotEmpty
              ? _targetLabel
              : _key.text.isNotEmpty
                  ? '已绑定原知识的对象'
                  : '请选择知识所属对象'),
        ],
        LauncherField(controller: _text, hint: '知识正文，最多 2000 字', maxLines: 4),
        Wrap(spacing: 8, children: [
          LauncherButton(_id == null ? '新增知识' : '保存修改',
              onPressed: _busy
                  ? null
                  : () => _run(() async {
                        final savedText = _text.text;
                        final savedId = _id;
                        await _post('/api/knowledge/save', {
                          ..._target,
                          if (savedId != null) 'id': savedId,
                          'text': savedText
                        });
                        if (mounted &&
                            _id == savedId &&
                            _text.text == savedText) {
                          setState(() {
                            _id = null;
                            _text.clear();
                          });
                        }
                      })),
          LauncherButton('取消编辑',
              onPressed: _busy
                  ? null
                  : () => setState(() {
                        _id = null;
                        _text.clear();
                      })),
          LauncherButton('导入 TXT / Markdown',
              onPressed: _busy ? null : () => _run(_import)),
        ]),
        if (_status.isNotEmpty) Small(_status),
        ..._entries.map((e) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Small('${e['scope']} · ${e['source']} · ${e['updatedAt']}'),
              SelectableText('${e['text']}'),
              Wrap(spacing: 8, children: [
                LauncherButton('编辑',
                    onPressed: _busy
                        ? null
                        : () => setState(() {
                              _id = e['id'] as String;
                              _scope = e['scope'] as String;
                              _key.text = e['key'] as String;
                              _text.text = e['text'] as String;
                            })),
                LauncherButton('删除',
                    onPressed: _busy
                        ? null
                        : () => _run(() async {
                              if (!await showAppDialog(context,
                                  title: '删除知识',
                                  body: '确认删除这条知识？删除后将不再用于回答。',
                                  confirm: '删除')) {
                                return;
                              }
                              await _post(
                                  '/api/knowledge/delete', {'id': e['id']});
                            })),
              ]),
            ]))),
      ]);
}
