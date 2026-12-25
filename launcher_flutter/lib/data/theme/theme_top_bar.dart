import 'dart:ui';

import 'package:html/parser.dart' as html;

/// HTML 只提供绘制参数。顺序、事件和尺寸始终由宿主决定。
class ThemeTopBar {
  const ThemeTopBar([this.slots = const {}]);
  final Map<String, TopBarPaint> slots;
  TopBarPaint operator [](String name) => slots[name] ?? const TopBarPaint();

  static ThemeTopBar parse(String source) {
    if (!source.contains('whale-topbar')) return const ThemeTopBar();
    final root = html.parse(source).querySelector('template#whale-topbar');
    if (root == null) return const ThemeTopBar();
    final paints = {'bar': TopBarPaint.parse(root.attributes['style'])};
    for (final node in root.children) {
      final slot = node.attributes['data-slot'];
      if (!const {
        'logo',
        'brand',
        'version',
        'status',
        'announcement',
        'settings',
        'restart',
        'power',
        'stop'
      }.contains(slot)) {
        continue;
      }
      final label = node.text.trim();
      paints[slot!] = TopBarPaint.parse(
          node.attributes['style'],
          label.isEmpty ||
                  label.length > 30 ||
                  RegExp(r'[\x00-\x1f\u200b-\u200f\u202a-\u202e\u2060-\u206f]')
                      .hasMatch(label)
              ? null
              : label);
    }
    return ThemeTopBar(Map.unmodifiable(paints));
  }
}

class TopBarPaint {
  const TopBarPaint({this.background, this.color, this.radius, this.label});
  final Color? background, color;
  final double? radius;
  final String? label;

  factory TopBarPaint.parse(String? style, [String? label]) {
    final values = <String, String>{};
    for (final pair in (style ?? '').split(';')) {
      final parts = pair.split(':');
      if (parts.length == 2) {
        values[parts.first.trim().toLowerCase()] = parts.last.trim();
      }
    }
    Color? color(String? value) =>
        value != null && RegExp(r'^#[a-fA-F0-9]{6}$').hasMatch(value)
            ? Color(0xff000000 | int.parse(value.substring(1), radix: 16))
            : null;
    final radius =
        RegExp(r'^(\d{1,2})px$').firstMatch(values['border-radius'] ?? '');
    return TopBarPaint(
        background: color(values['background-color'] ?? values['background']),
        color: color(values['color']),
        label: label,
        radius: radius == null
            ? null
            : double.parse(radius[1]!).clamp(0, 18).toDouble());
  }
}
