import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/persona_preset_picker.dart';

void main() {
  for (final dark in [true, false]) {
    testWidgets('人设菜单保留完整名称、标记选中项且可取消 dark=$dark', (tester) async {
      final colors = dark ? LauncherColors.dark() : LauncherColors.light();
      const names = [
        '鲸鲸标准版：像群友一样聊天（低攻击力）',
        '群友版：鲸鲸有性子版（人味规则 + 贴吧老哥模式）（高攻击力）',
        '我的预设（自定义）'
      ];
      String? picked;
      await tester.pumpWidget(MaterialApp(
        theme: buildLauncherTheme(colors),
        home: LauncherTheme(
            colors: colors,
            config: null,
            child: Scaffold(
              body: Center(
                  child: SizedBox(
                      width: dark ? 608 : 250,
                      child: PersonaPresetPicker(
                          value: names.first,
                          items: names,
                          onChanged: (v) => picked = v))),
            )),
      ));
      await tester.tap(find.text(names.first));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      expect(find.text(names.last), findsOneWidget);
      final option = tester.element(find.text(names.last));
      expect(DefaultTextStyle.of(option).style.fontFamily,
          LauncherTheme.of(option).tokens.fontFamily);
      expect(tester.getTopRight(find.text('低攻击力')).dx,
          tester.getTopRight(find.text('高攻击力')).dx);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(picked, isNull);
      await tester.tap(find.text(names.first));
      await tester.pumpAndSettle();
      await tester.tap(find.text('高攻击力'));
      await tester.pumpAndSettle();
      expect(picked, names[1]);
      expect(find.text('高攻击力'), findsNothing);
    });
  }
}
