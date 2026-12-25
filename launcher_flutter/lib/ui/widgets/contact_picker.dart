import 'package:material_ui/material_ui.dart';

import 'launcher_widgets.dart';

bool contactIsGroup(Map<String, dynamic> item) {
  if (item['isGroup'] is bool) return item['isGroup'] == true;
  final type = '${item['type'] ?? ''}'.toLowerCase();
  final id = '${item['wxid'] ?? item['id'] ?? ''}'.toLowerCase();
  return type.contains('group') ||
      type.contains('群') ||
      id.endsWith('@chatroom');
}

Future<List<Map<String, dynamic>>?> showContactPicker(
  BuildContext context, {
  required List<Map<String, dynamic>> contacts,
  required String title,
  bool groupsOnly = false,
  bool multiple = false,
  Set<String> selectedIds = const <String>{},
}) =>
    showDialog<List<Map<String, dynamic>>>(
      context: context,
      builder: (context) => _ContactPickerDialog(
        contacts: contacts,
        title: title,
        groupsOnly: groupsOnly,
        multiple: multiple,
        selectedIds: selectedIds,
      ),
    );

class _ContactPickerDialog extends StatefulWidget {
  const _ContactPickerDialog({
    required this.contacts,
    required this.title,
    required this.groupsOnly,
    required this.multiple,
    required this.selectedIds,
  });
  final List<Map<String, dynamic>> contacts;
  final String title;
  final bool groupsOnly;
  final bool multiple;
  final Set<String> selectedIds;

  @override
  State<_ContactPickerDialog> createState() => _ContactPickerDialogState();
}

class _ContactPickerDialogState extends State<_ContactPickerDialog> {
  final _search = TextEditingController();
  late final Set<String> _selected = {...widget.selectedIds};

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim().toLowerCase();
    final available = [
      ...widget.contacts,
      // 联系人缓存暂缺不等于用户取消选择，保留原 ID 供用户查看和移除。
      for (final id in widget.selectedIds)
        if (!widget.contacts
            .any((item) => '${item['wxid'] ?? item['id'] ?? ''}' == id))
          <String, dynamic>{'wxid': id, 'name': id},
    ];
    final eligible = available.where((item) {
      if (widget.groupsOnly && !contactIsGroup(item)) return false;
      return true;
    }).toList(growable: false);
    final rows = eligible.where((item) {
      return query.isEmpty ||
          ['name', 'nickname', 'remark', 'wechatId', 'wxid', 'id'].any(
            (key) => '${item[key] ?? ''}'.toLowerCase().contains(query),
          );
    }).toList(growable: false);
    return LauncherDialog(
      width: 560,
      title: H2(widget.title),
      actions: [
        if (widget.multiple) Small('已选 ${_selected.length} / 20 个'),
        LauncherButton('取消', onPressed: () => Navigator.pop(context)),
        LauncherButton('选择', kind: LauncherButtonKind.primary, onPressed: () {
          Navigator.pop(
              context,
              eligible
                  .where((item) => _selected.contains(
                        '${item['wxid'] ?? item['id'] ?? ''}',
                      ))
                  .toList(growable: false));
        }),
      ],
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        LauncherField(
            controller: _search,
            hint: '搜索名字、备注、微信号或内部 ID',
            onChanged: (_) => setState(() {})),
        const SizedBox(height: 8),
        SizedBox(
          height: 300,
          child: rows.isEmpty
              ? const Center(child: Small('没有匹配的联系人'))
              : ListView.builder(
                  itemCount: rows.length,
                  itemBuilder: (context, index) {
                    final item = rows[index];
                    final id = '${item['wxid'] ?? item['id'] ?? ''}';
                    final name =
                        '${item['name'] ?? item['nickname'] ?? item['remark'] ?? item['label'] ?? id}';
                    final checked = _selected.contains(id);
                    return InkWell(
                      onTap: () => setState(() {
                        if (!widget.multiple) _selected.clear();
                        if (checked) {
                          _selected.remove(id);
                        } else {
                          if (widget.multiple && _selected.length >= 20) {
                            return;
                          }
                          _selected.add(id);
                        }
                      }),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        child: Row(children: [
                          Icon(checked
                              ? Icons.check_box
                              : Icons.check_box_outline_blank),
                          const SizedBox(width: 8),
                          Expanded(
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                Text(name),
                                Small(id),
                              ])),
                        ]),
                      ),
                    );
                  },
                ),
        ),
      ]),
    );
  }
}
