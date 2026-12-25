import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_announcements.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/announcement_dialog.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

Widget themed(Widget child) => LauncherTheme(
    colors: LauncherColors.dark(),
    config: const LauncherUiConfig(),
    child: MaterialApp(home: Scaffold(body: child)));

void main() {
  testWidgets('announcement dialog renders title, body, date and actions',
      (tester) async {
    var checkedUpdate = false;
    final items = <LauncherAnnouncement>[
      const LauncherAnnouncement(
        id: 'link',
        title: '最新提醒',
        body: '第一行\n第二行',
        level: 'critical',
        action: 'open_url',
        url: 'https://github.com/whalegirl12/whale_girl/releases',
        publishedAt: '2026-11-25T12:00:00Z',
        priority: 10,
      ),
      const LauncherAnnouncement(
        id: 'update',
        title: '有新版本',
        body: '请检查更新',
        action: 'check_update',
        publishedAt: '2026-11-24T12:00:00Z',
        priority: 5,
      ),
    ];
    await tester.pumpWidget(themed(Builder(
        builder: (context) => LauncherButton('打开公告',
            onPressed: () => showAnnouncementDialog(
                  context,
                  load: () async => items,
                  onCheckUpdate: () => checkedUpdate = true,
                )))));
    await tester.tap(find.text('打开公告'));
    await tester.pumpAndSettle();

    expect(find.text('公告'), findsOneWidget);
    expect(find.text('最新提醒'), findsOneWidget);
    expect(find.text('第一行\n第二行'), findsOneWidget);
    expect(find.text('有新版本'), findsOneWidget);
    expect(find.text('请检查更新'), findsOneWidget);
    expect(find.text(items.first.publishedDate), findsOneWidget);
    expect(find.text('打开链接'), findsOneWidget);
    expect(find.text('检查更新'), findsOneWidget);
    expect(find.text('关闭'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(checkedUpdate, isTrue);
    expect(find.text('最新提醒'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('announcement dialog shows empty, loading and failure states',
      (tester) async {
    await tester.pumpWidget(themed(Builder(
        builder: (context) => Column(children: [
              LauncherButton('空列表',
                  onPressed: () => showAnnouncementDialog(context,
                      load: () async => const <LauncherAnnouncement>[])),
              LauncherButton('失败',
                  onPressed: () => showAnnouncementDialog(context,
                      load: () async => throw Exception('offline'))),
              LauncherButton('加载中',
                  onPressed: () => showAnnouncementDialog(context,
                      load: () => Completer<List<LauncherAnnouncement>>()
                          .future)),
            ]))));

    await tester.tap(find.text('空列表'));
    await tester.pumpAndSettle();
    expect(find.text('暂时没有公告。'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('失败'));
    await tester.pumpAndSettle();
    expect(find.text('获取失败，请检查网络后重试。'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('加载中'));
    await tester.pump();
    expect(find.text('正在获取，请稍候…'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('untrusted open_url or check_update without handler has no button',
      (tester) async {
    final items = <LauncherAnnouncement>[
      const LauncherAnnouncement(
        id: 'evil',
        title: '坏链接',
        body: '不应出现打开按钮',
        action: 'open_url',
        url: 'https://evil.example/x',
      ),
      const LauncherAnnouncement(
        id: 'update',
        title: '更新',
        body: '没有更新回调时不显示按钮',
        action: 'check_update',
      ),
    ];
    await tester.pumpWidget(themed(Builder(
        builder: (context) => LauncherButton('打开公告',
            onPressed: () =>
                showAnnouncementDialog(context, load: () async => items)))));
    await tester.tap(find.text('打开公告'));
    await tester.pumpAndSettle();
    expect(find.text('坏链接'), findsOneWidget);
    expect(find.text('更新'), findsOneWidget);
    expect(find.text('打开链接'), findsNothing);
    expect(find.text('检查更新'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
