import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_announcement_inbox.dart';
import 'package:whale_launcher/data/api/launcher_announcements.dart';

LauncherAnnouncement _notice(String id, {String action = 'none'}) =>
    LauncherAnnouncement(id: id, title: id, body: '$id 正文', action: action);

void main() {
  test('启动弹窗批次遵守 config 开关、上限、列表顺序和已读过滤', () async {
    final items = [
      for (var i = 1; i <= 5; i++) _notice('notice-$i'),
    ];
    LauncherAnnouncementFeed make(LauncherNoticeConfig config) =>
        LauncherAnnouncementFeed(
            items: items, config: config, readIds: {'notice-2'});

    var config = const LauncherNoticeConfig(maxPopupsPerLaunch: 2);
    late LauncherAnnouncementInbox inbox;
    inbox = LauncherAnnouncementInbox(
      loadFeed: () async => make(config),
      markRead: (_) async => const <String, String>{},
    );
    addTearDown(inbox.dispose);
    await inbox.refresh();
    expect(inbox.unreadCount, 4);
    expect(inbox.startupPopupBatch.map((item) => item.id),
        ['notice-1', 'notice-3']);
    expect(inbox.startupPopupBatch.map((item) => item.id),
        isNot(contains('notice-2')), reason: '已读公告不再自动弹');

    config = const LauncherNoticeConfig(maxPopupsPerLaunch: 10);
    await inbox.refresh();
    expect(inbox.startupPopupBatch.map((item) => item.id),
        ['notice-1', 'notice-3', 'notice-4', 'notice-5']);

    config = const LauncherNoticeConfig(popupsEnabled: false);
    await inbox.refresh();
    expect(inbox.startupPopupBatch, isEmpty);
    expect(inbox.unreadCount, 4, reason: '关闭弹窗仍保留未读角标');

    config = const LauncherNoticeConfig(maxPopupsPerLaunch: 0);
    await inbox.refresh();
    expect(inbox.startupPopupBatch, isEmpty);
  });

  test('记已读立即清角标，写盘合并已读并防止在途旧快照重新点亮', () async {
    final saved = <String, String>{};
    final pending = Completer<LauncherAnnouncementFeed>();
    var first = true;
    final inbox = LauncherAnnouncementInbox(
      loadFeed: () {
        if (first) {
          first = false;
          return pending.future;
        }
        return Future.value(LauncherAnnouncementFeed(
          items: [_notice('notice-a'), _notice('notice-b')],
          readIds: saved.keys.toSet(),
        ));
      },
      markRead: (ids) async {
        saved.addAll({for (final id in ids) id: '2026-12-22T00:00:00.000Z'});
        return Map<String, String>.from(saved);
      },
    );
    addTearDown(inbox.dispose);
    final refreshing = inbox.refresh();
    await inbox.markRead(['notice-a']);
    expect(inbox.unreadCount, 0, reason: '在首份 feed 未到前也先按用户操作消角标');
    pending.complete(LauncherAnnouncementFeed(
      items: [_notice('notice-a'), _notice('notice-b')],
      readIds: const <String>{},
    ));
    await refreshing;
    expect(inbox.unreadIds, {'notice-b'},
        reason: '在途读取的旧磁盘快照不能把刚点的 notice-a 重新变成未读');
    expect(inbox.feed!.readIds, contains('notice-a'));

    await inbox.markAllRead();
    expect(inbox.unreadCount, 0);
    expect(saved.keys.toSet(), {'notice-a', 'notice-b'});
    expect(inbox.feed!.readIds, containsAll(['notice-a', 'notice-b']));

    await inbox.refresh();
    expect(inbox.unreadCount, 0, reason: '重新加载只包含已读记录，不再提醒');
  });

  test('刷新失败保留上次成功公告与角标；周期检查静默更新缓存', () async {
    var fail = false;
    var loads = 0;
    final inbox = LauncherAnnouncementInbox(
      refreshInterval: const Duration(milliseconds: 30),
      loadFeed: () async {
        loads++;
        if (fail) throw Exception('offline');
        return LauncherAnnouncementFeed(items: [_notice('notice-a')]);
      },
      markRead: (_) async => const <String, String>{},
    );
    addTearDown(inbox.dispose);
    expect(await inbox.refresh(), isNotNull);
    expect(inbox.unreadCount, 1);
    fail = true;
    expect(await inbox.refresh(), isNull);
    expect(inbox.items.single.id, 'notice-a');
    expect(inbox.unreadCount, 1, reason: '离线刷新失败不能清空已有角标');

    fail = false;
    inbox.startPeriodicRefresh();
    await Future<void>.delayed(const Duration(milliseconds: 180));
    expect(loads, greaterThanOrEqualTo(3));
    expect(inbox.unreadCount, 1);
    inbox.dispose();
    final afterDispose = loads;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(loads, afterDispose, reason: '关闭启动器后周期检查必须停止');
  });
}
