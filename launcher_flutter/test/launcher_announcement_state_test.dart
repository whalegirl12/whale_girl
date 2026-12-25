import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_announcements.dart';

Map<String, Object?> _notice(String id, String title, {int priority = 0}) =>
    <String, Object?>{
      'id': id,
      'title': title,
      'body': '$title 正文',
      'priority': priority,
    };

String _feed(List<Map<String, Object?>> items,
        {Map<String, Object?>? config, bool kill = false}) =>
    jsonEncode(<String, Object?>{
      'schema': 1,
      'manifest_version': 2,
      'updated_at': '2026-12-22T00:00:00Z',
      'kill': kill,
      if (config != null) 'config': config,
      'announcements': items,
    });

void main() {
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('launcher-announcement-state-');
  });
  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<File> writeLocal(String raw) =>
      File('${dir.path}/announcements.json').writeAsString(raw);

  test('config 缺省、错误类型回退默认值，数值超界按本地上限钳制', () async {
    await writeLocal(_feed([_notice('one', '公告一')], config: {
      'popups_enabled': false,
      'max_popups_per_launch': 500,
      'popup_delay_ms': 99999,
    }));
    final limited = (await LauncherAnnouncements(dir.path).loadFeed()).config;
    expect(limited.popupsEnabled, isFalse);
    expect(limited.maxPopupsPerLaunch, 20);
    expect(limited.popupDelayMs, 10000);

    await writeLocal(_feed([_notice('two', '公告二')], config: {
      'popups_enabled': 'no',
      'max_popups_per_launch': -5,
      'popup_delay_ms': -1,
    }));
    final clamped = (await LauncherAnnouncements(dir.path).loadFeed()).config;
    expect(clamped.popupsEnabled, isTrue);
    expect(clamped.maxPopupsPerLaunch, 0);
    expect(clamped.popupDelayMs, 0);

    await writeLocal(_feed([_notice('three', '公告三')], config: {
      'popups_enabled': true,
      'max_popups_per_launch': '8',
      'popup_delay_ms': 1.5,
    }));
    final fallback = (await LauncherAnnouncements(dir.path).loadFeed()).config;
    expect(fallback.maxPopupsPerLaunch, LauncherNoticeConfig.defaultMaxPopups);
    expect(fallback.popupDelayMs, LauncherNoticeConfig.defaultDelayMs);

    await writeLocal(_feed([_notice('four', '公告四')]));
    final absent = (await LauncherAnnouncements(dir.path).loadFeed()).config;
    expect(absent.popupsEnabled, isTrue);
    expect(absent.maxPopupsPerLaunch, 3);
    expect(absent.popupDelayMs, 1200);
  });

  test('已读记录原子持久化，新实例读取同一结果且保留可见公告顺序与未读数量', () async {
    await writeLocal(_feed([
      _notice('notice-a', 'A', priority: 2),
      _notice('notice-b', 'B', priority: 1),
      _notice('notice-c', 'C'),
    ]));
    final first = LauncherAnnouncements(dir.path);
    final before = await first.loadFeed();
    expect(before.items.map((item) => item.id), ['notice-a', 'notice-b', 'notice-c']);
    expect(before.unread.map((item) => item.id), ['notice-a', 'notice-b', 'notice-c']);
    expect(before.unreadCount, 3);

    final saved = await first.markRead(
        ['notice-b', 'notice-a', 'bad id', '../escape'],
        now: DateTime.utc(2026, 12, 22, 10));
    expect(saved.keys.toSet(), {'notice-a', 'notice-b'});
    final stateFile = File('${dir.path}/announcements-state.json');
    final raw = jsonDecode(await stateFile.readAsString()) as Map;
    expect((raw['read'] as Map).keys.toSet(), {'notice-a', 'notice-b'});
    expect(raw['read']['notice-a'], '2026-12-22T10:00:00.000Z');

    final restarted = LauncherAnnouncements(dir.path);
    final after = await restarted.loadFeed();
    expect(after.items.length, 3, reason: '已读不隐藏历史公告');
    expect(after.items.map((item) => item.id), ['notice-a', 'notice-b', 'notice-c']);
    expect(after.unread.map((item) => item.id), ['notice-c']);
    expect(after.unreadCount, 1);

    await restarted.markRead(['notice-c']);
    expect((await LauncherAnnouncements(dir.path).loadFeed()).unreadCount, 0);
  });

  test('损坏的状态文件不丢公告，下一次已读写入覆盖为有效 JSON', () async {
    await writeLocal(_feed([_notice('notice-ok', '仍可显示')]));
    await File('${dir.path}/announcements-state.json').writeAsString('{broken');
    final client = LauncherAnnouncements(dir.path);
    final feed = await client.loadFeed();
    expect(feed.items.single.id, 'notice-ok');
    expect(feed.unreadCount, 1);
    await client.markRead(['notice-ok']);
    final decoded = jsonDecode(
        await File('${dir.path}/announcements-state.json').readAsString()) as Map;
    expect((decoded['read'] as Map).keys, ['notice-ok']);
  });

  test('已读记录只保留最近 500 条，按时间淘汰最旧记录', () async {
    final read = <String, Object?>{};
    for (var i = 0; i < 505; i++) {
      read['notice-${i.toString().padLeft(3, '0')}'] =
          '2026-01-01T00:00:00.${i.toString().padLeft(3, '0')}Z';
    }
    await File('${dir.path}/announcements-state.json')
        .writeAsString(jsonEncode({'read': read}));
    final client = LauncherAnnouncements(dir.path);
    final saved = await client.markRead(['notice-new'],
        now: DateTime.utc(2026, 12, 22));
    expect(saved.length, LauncherAnnouncements.maxReadEntries);
    expect(saved.containsKey('notice-new'), isTrue);
    expect(saved.containsKey('notice-000'), isFalse);
    expect(saved.containsKey('notice-001'), isFalse);
    expect(saved.containsKey('notice-005'), isFalse);
    expect(saved.containsKey('notice-006'), isTrue);
  });

  test('kill 撤下全部公告但保留生效 config 与已读记录', () async {
    await writeLocal(_feed([_notice('notice-k', '撤下')], config: {
      'popups_enabled': false,
      'max_popups_per_launch': 7,
      'popup_delay_ms': 0,
    }));
    final client = LauncherAnnouncements(dir.path);
    await client.markRead(['notice-k']);
    await writeLocal(_feed([_notice('notice-k', '撤下')],
        config: {
          'popups_enabled': false,
          'max_popups_per_launch': 7,
          'popup_delay_ms': 0,
        },
        kill: true));
    final feed = await client.loadFeed();
    expect(feed.items, isEmpty);
    expect(feed.unreadCount, 0);
    expect(feed.config.popupsEnabled, isFalse);
    expect(feed.config.maxPopupsPerLaunch, 7);
    final saved = jsonDecode(
        await File('${dir.path}/announcements-state.json').readAsString()) as Map;
    expect((saved['read'] as Map).containsKey('notice-k'), isTrue);
  });
}
