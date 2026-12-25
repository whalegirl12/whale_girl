import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/contact_picker.dart';

void main() {
  testWidgets('输入名字和微信号即时筛选并选择联系人', (tester) async {
    final colors = LauncherColors.light();
    List<Map<String, dynamic>>? picked;
    await tester.pumpWidget(MaterialApp(
        theme: buildLauncherTheme(colors),
        builder: (context, child) =>
            LauncherTheme(colors: colors, config: null, child: child!),
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () async {
                      picked = await showContactPicker(context,
                          title: '联系人',
                          contacts: [
                            {'name': '甲', 'wxid': 'a', 'wechatId': 'alpha'},
                            {'name': '乙', 'wxid': 'b', 'wechatId': 'beta'}
                          ]);
                    },
                    child: const Text('打开'))))));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), '甲');
    await tester.pumpAndSettle();
    expect(find.text('乙'), findsNothing);
    await tester.enterText(find.byType(EditableText), 'beta');
    await tester.pumpAndSettle();
    expect(find.text('甲'), findsNothing);
    expect(find.text('乙'), findsOneWidget);
    await tester.tap(find.text('乙'));
    await tester.tap(find.text('选择'));
    await tester.pumpAndSettle();
    expect(picked?.single['wxid'], 'b');
  });

  for (final remove in [false, true]) {
    testWidgets('缓存缺失的已选群可保留或取消 remove=$remove', (tester) async {
      final colors = LauncherColors.light();
      List<Map<String, dynamic>>? picked;
      await tester.pumpWidget(MaterialApp(
          builder: (context, child) =>
              LauncherTheme(colors: colors, config: null, child: child!),
          home: Scaffold(
              body: Builder(
                  builder: (context) => TextButton(
                      onPressed: () async {
                        picked = await showContactPicker(context,
                            title: '群聊',
                            contacts: [],
                            groupsOnly: true,
                            multiple: true,
                            selectedIds: {'missing@chatroom'});
                      },
                      child: const Text('打开'))))));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(find.text('missing@chatroom'), findsWidgets);
      if (remove) {
        await tester.tap(find.text('missing@chatroom').first);
      }
      await tester.tap(find.text('选择'));
      await tester.pumpAndSettle();
      expect(picked?.map((e) => e['wxid']).toList(),
          remove ? isEmpty : ['missing@chatroom']);
    });
  }
}
