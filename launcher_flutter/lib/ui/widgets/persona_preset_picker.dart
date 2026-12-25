import 'package:material_ui/material_ui.dart';

import '../../app/launcher_theme.dart';
import '../tokens/launcher_tokens.dart';
import 'launcher_widgets.dart';

class PersonaPresetPicker extends StatelessWidget {
  const PersonaPresetPicker({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final String value;
  final List<String> items;
  final ValueChanged<String> onChanged;

  static final _level = RegExp(r'（((?:极低|很低|低|中低|中|中高|高|很高|极高)攻击力)）$');

  @override
  Widget build(BuildContext context) {
    final theme = LauncherTheme.of(context);
    final c = theme.colors;
    return LauncherCombo(
      value: value,
      items: items,
      onChanged: (next) {
        if (next != null) onChanged(next);
      },
      optionBuilder: (item, selected) {
        final level = _level.firstMatch(item);
        if (level == null) return Text(item);
        return Row(children: [
          Expanded(child: Text(item.substring(0, level.start))),
          const SizedBox(width: 8),
          DecoratedBox(
            decoration: BoxDecoration(
                color: selected ? c.popupBg : c.chipBg,
                borderRadius: BorderRadius.circular(6)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              child: Text(level[1]!,
                  style: TextStyle(
                      color: c.text2,
                      fontSize: theme.tokens
                              .font('menu', LauncherTokens.body, 'size') -
                          1)),
            ),
          ),
        ]);
      },
    );
  }
}
