import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/launcher_controller.dart';
import '../../app/launcher_theme.dart';
import '../../data/config/launcher_ui_config.dart';
import '../tokens/launcher_tokens.dart';
import '../widgets/launcher_widgets.dart';

class BuiltInAppearanceEditor extends StatefulWidget {
  const BuiltInAppearanceEditor({super.key, required this.controller});
  final LauncherAppController controller;
  @override
  State<BuiltInAppearanceEditor> createState() =>
      _BuiltInAppearanceEditorState();
}

class _BuiltInAppearanceEditorState extends State<BuiltInAppearanceEditor> {
  LauncherAppController get c => widget.controller;
  static const String _appearanceDraftScope = 'launcher/settings/appearance';

  final TextEditingController _accentColor = TextEditingController();
  final TextEditingController _tintColor = TextEditingController();
  final TextEditingController _textColor = TextEditingController();
  Future<void> _saveTail = Future<void>.value();

  Future<void> _enqueueSave(Future<void> Function() action) {
    final result = _saveTail.then((_) => action());
    _saveTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  LauncherUiConfig _appearance = const LauncherUiConfig();
  void _fill(TextEditingController controller, String value) {
    if (controller.text != value) controller.text = value;
  }

  @override
  void initState() {
    super.initState();
    c.themeSettingsDrafts.open(
        _appearanceDraftScope, Map<String, Object?>.from(c.config.toJson()));
    _restoreAppearanceDraft();
  }

  @override
  void dispose() {
    _accentColor.dispose();
    _tintColor.dispose();
    _textColor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AutoSaveForm(
      save: _saveAppearance,
      child: _appearanceCard(LauncherTheme.of(context).colors));
  void _restoreAppearanceDraft() {
    _appearance = LauncherUiConfig.fromJson(Map<String, dynamic>.from(
        c.themeSettingsDrafts.read(_appearanceDraftScope)));
    _fill(_accentColor, _appearance.accentColor);
    _fill(_tintColor, _appearance.tintColor);
    _fill(_textColor, _appearance.textColor);
  }

  void _stageAppearanceDraft() {
    _appearance = _appearance.copyWith(
      accentColor: _accentColor.text.trim(),
      tintColor: _tintColor.text.trim(),
      textColor: _textColor.text.trim(),
    );
    c.themeSettingsDrafts.update(
      _appearanceDraftScope,
      Map<String, Object?>.from(_appearance.toJson()),
    );
  }

  Future<void> _saveAppearance() async {
    _stageAppearanceDraft();
    final appearance = _appearance;
    final controller = c;
    await _enqueueSave(
        () => controller.updateConfig(appearance, message: '外观设置已保存'));
    if (identical(appearance, _appearance)) {
      controller.themeSettingsDrafts.commit(_appearanceDraftScope,
          Map<String, Object?>.from(appearance.toJson()));
    }
  }

  Future<void> _pickBackdrop() async {
    const typeGroup = XTypeGroup(
      label: '背景图片',
      extensions: <String>['png', 'jpg', 'jpeg', 'bmp'],
    );
    final file = await openFile(
      acceptedTypeGroups: const <XTypeGroup>[typeGroup],
    );
    if (file == null || !mounted) return;
    setState(() {
      _appearance = _appearance.copyWith(backdrop: file.path);
      _stageAppearanceDraft();
    });
    await _saveAppearance();
  }

  Widget _appearanceCard(LauncherColors colors) {
    return LauncherCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          LauncherCheckbox(
            value: _appearance.isDark,
            onChanged: (value) => setState(() {
              _appearance = _appearance.copyWith(
                theme: value ? 'dark' : 'light',
              );
              _stageAppearanceDraft();
            }),
            label: '深色模式（关闭后使用浅色）',
          ),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (context, constraints) {
              final hasBackdrop = _appearance.backdrop.isNotEmpty &&
                  File(_appearance.backdrop).existsSync();
              final preview = Container(
                width: 216,
                height: 116,
                decoration: BoxDecoration(
                  color: colors.surface3,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: colors.cardBorder),
                ),
                clipBehavior: Clip.antiAlias,
                child: hasBackdrop
                    ? Image.file(
                        File(_appearance.backdrop),
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Center(
                            child:
                                Small('背景图无法读取', textAlign: TextAlign.center)),
                      )
                    : const Center(child: Small('未设置背景图')),
              );
              final details = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Small(
                    _appearance.backdrop.isEmpty
                        ? '支持 PNG、JPG、JPEG、BMP。'
                        : _appearance.backdrop,
                    maxLines: 2,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      LauncherButton(
                        '选择图片…',
                        icon: Icons.image_outlined,
                        onPressed: _pickBackdrop,
                      ),
                      LauncherButton(
                        '清除背景',
                        icon: Icons.hide_image_outlined,
                        onPressed: _appearance.backdrop.isEmpty
                            ? null
                            : () => setState(() {
                                  _appearance =
                                      _appearance.copyWith(backdrop: '');
                                  _stageAppearanceDraft();
                                }),
                      ),
                    ],
                  ),
                ],
              );
              if (constraints.maxWidth < 560) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    preview,
                    const SizedBox(height: 10),
                    details,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  preview,
                  const SizedBox(width: 14),
                  Expanded(child: details),
                ],
              );
            },
          ),
          const SizedBox(height: 10),
          FieldRow(
            label: '背景填充',
            child: LauncherCombo(
              value: switch (_appearance.backdropFit) {
                'uniform' => '等比完整（留边）',
                'stretch' => '拉伸铺满',
                _ => '等比裁剪（铺满）',
              },
              items: const <String>[
                '等比裁剪（铺满）',
                '拉伸铺满',
                '等比完整（留边）',
              ],
              onChanged: (value) {
                final fit = switch (value) {
                  '等比裁剪（铺满）' => 'fill',
                  '等比完整（留边）' => 'uniform',
                  '拉伸铺满' => 'stretch',
                  _ => 'fill',
                };
                setState(() {
                  _appearance = _appearance.copyWith(backdropFit: fit);
                  _stageAppearanceDraft();
                });
              },
            ),
          ),
          const SizedBox(height: 10),
          _sliderRow(
            colors,
            label: '背景模糊',
            value: _appearance.backdropBlur,
            min: 0,
            max: 60,
            text: '${_appearance.backdropBlur.round()} px',
            onChanged: (value) => setState(() {
              _appearance = _appearance.copyWith(backdropBlur: value);
              _stageAppearanceDraft();
            }),
          ),
          _sliderRow(
            colors,
            label: '背景透明度',
            value: (1 - _appearance.backdropOpacity) * 100,
            min: 0,
            max: 100,
            text: '${((1 - _appearance.backdropOpacity) * 100).round()}%',
            onChanged: (value) => setState(() {
              _appearance = _appearance.copyWith(
                backdropOpacity: 1 - value / 100,
              );
              _stageAppearanceDraft();
            }),
          ),
          _sliderRow(
            colors,
            label: '面板不透明度',
            value: _appearance.surfaceOpacity * 100,
            min: 0,
            max: 100,
            text: '${(_appearance.surfaceOpacity * 100).round()}%',
            onChanged: (value) => setState(() {
              _appearance = _appearance.copyWith(surfaceOpacity: value / 100);
              _stageAppearanceDraft();
            }),
          ),
          const SizedBox(height: 4),
          LauncherCheckbox(
            value: _appearance.monet,
            onChanged: (value) => setState(() {
              _appearance = _appearance.copyWith(monet: value);
              _stageAppearanceDraft();
            }),
            label: '从背景图自动取色（莫奈）',
          ),
          LauncherCheckbox(
            value: _appearance.textHalo,
            onChanged: (value) => setState(() {
              _appearance = _appearance.copyWith(textHalo: value);
              _stageAppearanceDraft();
            }),
            label: '文字描边（有背景图时提高可读性）',
          ),
          const SizedBox(height: 8),
          _colorRow('主题色', _accentColor, colors.accent),
          _colorRow('遮罩色', _tintColor, colors.backdropTint),
          _colorRow('文字色', _textColor, colors.text),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: LauncherButton(
              '保存外观',
              icon: Icons.palette_outlined,
              onPressed: _saveAppearance,
            ),
          ),
        ],
      ),
    );
  }

  Widget _colorRow(
    String label,
    TextEditingController controller,
    Color fallback,
  ) {
    final color = launcherColorFromHex(controller.text, fallback: fallback);
    return Padding(
      padding: const EdgeInsets.only(top: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: <Widget>[
          SizedBox(width: 118, child: Label(label)),
          Container(
            width: 38,
            height: 32,
            margin: const EdgeInsets.only(right: 8),
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(7),
              border: Border.all(
                color: LauncherTheme.of(context).colors.cardBorder,
              ),
            ),
          ),
          Expanded(
            child: LauncherField(
              controller: controller,
              hint: '#RRGGBB',
              onChanged: (_) => setState(_stageAppearanceDraft),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sliderRow(
    LauncherColors colors, {
    required String label,
    required double value,
    required double min,
    required double max,
    required String text,
    required ValueChanged<double> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: <Widget>[
          SizedBox(width: 118, child: Label(label)),
          Expanded(
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              activeColor: colors.accent,
              inactiveColor: colors.surface3,
              onChanged: onChanged,
              onChangeEnd: (_) => unawaited(_saveAppearance()),
            ),
          ),
          SizedBox(
            width: 52,
            child: Small(text, textAlign: TextAlign.right),
          ),
        ],
      ),
    );
  }
}
