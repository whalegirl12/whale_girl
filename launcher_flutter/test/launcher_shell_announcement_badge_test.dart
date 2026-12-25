import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_announcement_inbox.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_announcements.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/shell/launcher_shell.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';

LauncherAnnouncement _notice(String id) =>
    LauncherAnnouncement(id: id, title: '标题-$id', body: '正文-$id');

void main() {
  testWidgets('顶栏显示未读角标，打开公告历史后清除并持久记已读',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final directory =
        Directory.systemTemp.createTempSync('whale-announcement-badge-');
    final saved = <String, String>{};
    final inbox = LauncherAnnouncementInbox(
      loadFeed: () async => LauncherAnnouncementFeed(
        items: [
          _notice('notice-a'),
          _notice('notice-b'),
          _notice('notice-c'),
        ],
        readIds: {'notice-b'},
      ),
      markRead: (ids) async {
        saved.addAll({for (final id in ids) id: '2026-12-22T00:00:00.000Z'});
        return Map<String, String>.from(saved);
      },
    );
    await inbox.refresh();
    final colors = LauncherColors.dark();
    final controller = LauncherAppController(
      platform: LauncherPlatform(directory.path),
      api: LauncherApi(
        client: MockClient(
            (_) async => http.Response('{"ok":false,"error":"offline"}', 200)),
        localRead: (_) async => <String, dynamic>{'ok': false},
      ),
      initialVersion: '4.4.0',
    );
    addTearDown(() {
      controller.dispose();
      inbox.dispose();
      directory.deleteSync(recursive: true);
    });
    await tester.pumpWidget(LauncherTheme(
      colors: colors,
      config: const LauncherUiConfig(),
      child: MaterialApp(
        theme: buildLauncherTheme(colors),
        home: LauncherShell(controller: controller, announcementInbox: inbox),
      ),
    ));
    await tester.pump();
    expect(inbox.unreadCount, 2);
    expect(find.byKey(const ValueKey('announcement-badge')), findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('announcement-badge')),
            matching: find.text('2')),
        findsOneWidget);
    expect(find.byTooltip('通知（2 条未读）'), findsOneWidget);

    await tester.tap(find.byTooltip('通知（2 条未读）'));
    await tester.pumpAndSettle();
    expect(find.text('共 3 条 · 未读 2 条'), findsOneWidget);
    expect(find.byKey(const ValueKey('announcement-unread-notice-a')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('announcement-unread-notice-b')),
        findsNothing);
    expect(find.byKey(const ValueKey('announcement-unread-notice-c')),
        findsOneWidget);
    expect(saved.keys.toSet(), {'notice-a', 'notice-c'});
    expect(inbox.unreadCount, 0);
    expect(find.byKey(const ValueKey('announcement-badge')), findsNothing);
    expect(find.byTooltip('通知'), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('标题-notice-a'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
