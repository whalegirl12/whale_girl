import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_announcement_inbox.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_announcements.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/announcement_dialog.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

Widget _themed(Widget child) => LauncherTheme(
      colors: LauncherColors.dark(),
      config: const LauncherUiConfig(),
      child: MaterialApp(home: Scaffold(body: child)),
    );

LauncherAnnouncement _notice(String id, {String action = 'none'}) =>
    LauncherAnnouncement(id: id, title: '标题-$id', body: '正文-$id', action: action);

void main() {
  testWidgets('公告中心显示总数/未读数与未读圆点，加载后通知全部已读', (tester) async {
    var readCalls = 0;
    final feed = LauncherAnnouncementFeed(
      items: [_notice('notice-a'), _notice('notice-b'), _notice('notice-c')],
      readIds: {'notice-b'},
    );
    await tester.pumpWidget(_themed(Builder(
        builder: (context) => LauncherButton('打开历史',
            onPressed: () => showAnnouncementCenter(
                context, load: () async => feed, onRead: () async => readCalls++)))));
    await tester.tap(find.text('打开历史'));
    await tester.pumpAndSettle();
    expect(find.text('共 3 条 · 未读 2 条'), findsOneWidget);
    expect(find.byKey(const ValueKey('announcement-unread-notice-a')), findsOneWidget);
    expect(find.byKey(const ValueKey('announcement-unread-notice-b')), findsNothing);
    expect(find.byKey(const ValueKey('announcement-unread-notice-c')), findsOneWidget);
    expect(readCalls, 1);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('标题-notice-a'), findsNothing);

    final allRead = LauncherAnnouncementFeed(
      items: [_notice('notice-a'), _notice('notice-b')],
      readIds: {'notice-a', 'notice-b'},
    );
    await tester.pumpWidget(_themed(Builder(
        builder: (context) => LauncherButton('全部已读',
            onPressed: () => showAnnouncementCenter(
                context, load: () async => allRead)))));
    await tester.tap(find.text('全部已读'));
    await tester.pumpAndSettle();
    expect(find.text('共 2 条'), findsOneWidget);
    expect(find.textContaining('未读'), findsNothing);
    expect(
        find.byKey(const ValueKey('announcement-unread-notice-a')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('启动弹窗按 config 延迟、上限顺序展示，跳过本批将其余本批未读一并记已读',
      (tester) async {
    final saved = <String, String>{};
    final inbox = LauncherAnnouncementInbox(
      loadFeed: () async => LauncherAnnouncementFeed(
        items: [
          _notice('notice-a', action: 'check_update'),
          _notice('notice-b', action: 'check_update'),
          _notice('notice-c'),
        ],
        config: const LauncherNoticeConfig(
            popupsEnabled: true, maxPopupsPerLaunch: 2, popupDelayMs: 60),
      ),
      markRead: (ids) async {
        saved.addAll({for (final id in ids) id: '2026-12-22T00:00:00.000Z'});
        return Map<String, String>.from(saved);
      },
    );
    addTearDown(inbox.dispose);
    await inbox.refresh();
    await tester.pumpWidget(_themed(Builder(
      builder: (context) => LauncherButton(
        '启动检查',
        onPressed: () => showStartupAnnouncementPopups(
          context,
          inbox,
          onCheckUpdate: () {},
        ),
      ),
    )));
    await tester.tap(find.text('启动检查'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    expect(find.text('标题-notice-a'), findsNothing, reason: 'config 延迟未到');
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(find.text('标题-notice-a'), findsOneWidget);
    expect(find.text('检查更新'), findsOneWidget);
    expect(find.text('跳过本批'), findsOneWidget);
    await tester.tap(find.text('跳过本批'));
    await tester.pumpAndSettle();
    expect(find.text('标题-notice-b'), findsNothing);
    expect(find.text('标题-notice-a'), findsNothing);
    expect(saved.keys.toSet(), {'notice-a', 'notice-b'},
        reason: '当前条与同批未弹出的 notice-b 已读，第三批外 notice-c 保持未读');
    expect(inbox.unreadIds, {'notice-c'});
    expect(inbox.unreadCount, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('启动弹窗点动作后继续下一条，最后一条关闭不标记批次外公告', (tester) async {
    var checks = 0;
    final saved = <String, String>{};
    final inbox = LauncherAnnouncementInbox(
      loadFeed: () async => LauncherAnnouncementFeed(
        items: [
          _notice('notice-a', action: 'check_update'),
          _notice('notice-b', action: 'check_update'),
          _notice('notice-c'),
        ],
        config: const LauncherNoticeConfig(
            maxPopupsPerLaunch: 2, popupDelayMs: 0),
      ),
      markRead: (ids) async {
        saved.addAll({for (final id in ids) id: '2026-12-22T00:00:00.000Z'});
        return Map<String, String>.from(saved);
      },
    );
    addTearDown(inbox.dispose);
    await inbox.refresh();
    await tester.pumpWidget(_themed(Builder(
        builder: (context) => LauncherButton('启动检查',
            onPressed: () => showStartupAnnouncementPopups(context, inbox,
                onCheckUpdate: () => checks++)))));
    await tester.tap(find.text('启动检查'));
    await tester.pumpAndSettle();
    expect(find.text('标题-notice-a'), findsOneWidget);
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(checks, 1);
    expect(find.text('标题-notice-b'), findsOneWidget);
    expect(saved.keys, ['notice-a']);
    expect(inbox.unreadIds, {'notice-b', 'notice-c'});
    // 最后一条（批内）有动作时，取消按钮文案是「知道了」，不是跳过整批。
    expect(find.text('跳过本批'), findsNothing);
    expect(find.text('知道了'), findsOneWidget);
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    expect(find.text('标题-notice-b'), findsNothing);
    expect(saved.keys.toSet(), {'notice-a', 'notice-b'});
    expect(inbox.unreadIds, {'notice-c'});
    expect(checks, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('无动作公告只有知道了；未读为空时不弹', (tester) async {
    final saved = <String, String>{};
    final inbox = LauncherAnnouncementInbox(
      loadFeed: () async => LauncherAnnouncementFeed(
        items: [_notice('notice-a')],
        config: const LauncherNoticeConfig(popupDelayMs: 0),
      ),
      markRead: (ids) async {
        saved.addAll({for (final id in ids) id: '2026-12-22T00:00:00.000Z'});
        return Map<String, String>.from(saved);
      },
    );
    addTearDown(inbox.dispose);
    await inbox.refresh();
    await tester.pumpWidget(_themed(Builder(
        builder: (context) => LauncherButton('启动检查',
            onPressed: () => showStartupAnnouncementPopups(context, inbox)))));
    await tester.tap(find.text('启动检查'));
    await tester.pumpAndSettle();
    expect(find.text('标题-notice-a'), findsOneWidget);
    expect(find.text('跳过本批'), findsNothing);
    expect(find.text('打开链接'), findsNothing);
    expect(find.text('检查更新'), findsNothing);
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    expect(saved.keys, ['notice-a']);
    expect(inbox.unreadCount, 0);

    // 全部已读后再次触发启动检查：不弹任何公告。
    var returned = false;
    await tester.pumpWidget(_themed(Builder(
        builder: (context) => LauncherButton('再次检查',
            onPressed: () async {
              returned = await showStartupAnnouncementPopups(context, inbox);
            }))));
    await tester.tap(find.text('再次检查'));
    await tester.pumpAndSettle();
    expect(returned, isFalse);
    expect(find.text('标题-notice-a'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
