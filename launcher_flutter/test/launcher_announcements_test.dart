import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_announcements.dart';

String feedJson(List<Map<String, Object?>> items,
        {int manifestVersion = 1, bool kill = false}) =>
    jsonEncode(<String, Object?>{
      'schema': 1,
      'manifest_version': manifestVersion,
      'updated_at': '2026-11-25T12:00:00Z',
      'kill': kill,
      'config': <String, Object?>{'popups_enabled': true},
      'announcements': items,
    });

Map<String, Object?> item(String id, String title,
        {String body = '正文',
        int? priority,
        String? publishedAt,
        String? level,
        String? minVersion,
        String? maxVersion,
        int? epoch,
        String? action,
        String? url}) =>
    <String, Object?>{
      'id': id,
      'title': title,
      'body': body,
      if (priority != null) 'priority': priority,
      if (publishedAt != null) 'published_at': publishedAt,
      if (level != null) 'level': level,
      if (minVersion != null) 'min_version': minVersion,
      if (maxVersion != null) 'max_version': maxVersion,
      if (epoch != null) 'epoch': epoch,
      if (action != null) 'action': action,
      if (url != null) 'url': url,
    };

void main() {
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('launcher-notices-');
  });
  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<File> writeLocal(String raw) =>
      File('${dir.path}/announcements.json').writeAsString(raw);
  Future<File> writeCache(String raw, {DateTime? modified}) async {
    final file = File('${dir.path}/announcements-cache.json');
    await file.writeAsString(raw);
    if (modified != null) await file.setLastModified(modified);
    return file;
  }

  test('announcement local override loads without kernel or network', () async {
    await writeLocal('''
      {"schema":1,"manifest_version":1,"announcements":[
        {"id":"offline","title":"离线公告","body":"内核关闭时也可以读取"}
      ]}
    ''');
    final notices = await LauncherAnnouncements(dir.path).load();
    expect(notices, hasLength(1));
    expect(notices.single.title, '离线公告');
    expect(notices.single.body, '内核关闭时也可以读取');
    expect(notices.single.id, 'offline');
    expect(notices.single.level, 'info');
    expect(notices.single.action, 'none');
  });

  test('local override applies the full contract, filters bad items and sorts',
      () async {
    await writeLocal(feedJson([
      item('low', '低优先级', priority: 1, publishedAt: '2026-11-24T00:00:00Z'),
      item('high-old', '高优先级较旧',
          priority: 10, publishedAt: '2026-11-23T00:00:00Z'),
      item('high-new', '高优先级较新',
          priority: 10,
          publishedAt: '2026-11-25T00:00:00Z',
          level: 'critical'),
      item('warn', '提醒', priority: 5, level: 'warn', publishedAt: 'not-a-date'),
      item('bad-url', '坏链接',
          priority: 3,
          action: 'open_url',
          url: 'https://evil.example/phish'),
      item('good-url', '好链接',
          priority: 4,
          action: 'open_url',
          url: 'https://github.com/whalegirl12/whale_girl/releases'),
      item('update', '更新', priority: 2, action: 'check_update'),
      <String, Object?>{'title': '缺 id', 'body': '跳过'},
      item('UPPER', '非法 id'),
      item('empty-title', '   '),
      item('empty-body', '标题', body: ' \n '),
    ]));
    final notices = await LauncherAnnouncements(dir.path).load();
    expect(notices.map((n) => n.id).toList(),
        ['high-new', 'high-old', 'warn', 'good-url', 'bad-url', 'update', 'low']);
    expect(notices.first.level, 'critical');
    expect(notices[2].level, 'warn');
    expect(notices[3].canOpenUrl, isTrue);
    expect(notices[3].url, 'https://github.com/whalegirl12/whale_girl/releases');
    expect(notices[4].action, 'none');
    expect(notices[4].url, '');
    expect(notices[4].canOpenUrl, isFalse);
    expect(notices[5].canCheckUpdate, isTrue);
    expect(notices[2].publishedAt, '', reason: '不可解析的日期按未提供处理');
  });

  test('text is cleaned and bounded like the published contract', () async {
    await writeLocal(feedJson([
      item('clean', '  标题\u202E\n第二行  ',
          body: '第一行\u202E\n第二行', publishedAt: '2026-11-25T12:00:00Z'),
      item('long', '字' * 80, body: '字' * 500, priority: -1),
      item('unknown', '未知字段',
          level: 'danger',
          action: 'run_command',
          url: 'https://github.com/x',
          priority: 5000),
      item('negative', '负优先级', priority: -5000),
    ]));
    final notices = await LauncherAnnouncements(dir.path).load();
    final clean = notices.firstWhere((n) => n.id == 'clean');
    expect(clean.title, '标题 第二行');
    expect(clean.body, '第一行\n第二行');
    expect(clean.publishedDate, isNotEmpty);
    final long = notices.firstWhere((n) => n.id == 'long');
    expect(long.title.length, 60);
    expect(long.body.length, 400);
    final unknown = notices.firstWhere((n) => n.id == 'unknown');
    expect(unknown.level, 'info');
    expect(unknown.action, 'none');
    expect(unknown.url, '');
    expect(unknown.priority, 1000);
    final negative = notices.firstWhere((n) => n.id == 'negative');
    expect(negative.priority, -1000);
    // priority 高的在前：unknown(1000) > clean(0) > long(-1) > negative(-1000)
    expect(notices.map((n) => n.id).toList(),
        ['unknown', 'clean', 'long', 'negative']);
  });

  test('kill=true hides every announcement, including history', () async {
    await writeLocal(feedJson(
      [item('still-here', '不应显示')],
      kill: true,
    ));
    expect(await LauncherAnnouncements(dir.path).load(), isEmpty);
  });

  test('min/max_version and epoch filter items when local metadata is known',
      () async {
    final raw = feedJson([
      item('min-ok', '最低版本满足', minVersion: '4.2.0'),
      item('too-new', '要求更高版本', minVersion: '5.0.0'),
      item('too-old', '超出最高版本', maxVersion: '4.8.2'),
      item('epoch-ok', '同代次', epoch: 1),
      item('epoch-other', '其他代次', epoch: 2),
      item('v-prefix', '带 v 前缀', minVersion: 'v4.9', maxVersion: 'v4.9.0'),
      item('bad-range', '无效区间不隐藏', minVersion: '4', maxVersion: 'x'),
    ]);
    await writeLocal(raw);
    final filtered = await LauncherAnnouncements(dir.path,
        version: '4.9.0', epoch: 1).load();
    expect(filtered.map((n) => n.id).toList(),
        ['min-ok', 'epoch-ok', 'v-prefix', 'bad-range']);

    // 本机版本/代次未知时不启用过滤，避免把所有公告误藏。
    final unfiltered = await LauncherAnnouncements(dir.path).load();
    expect(unfiltered.map((n) => n.id).toSet(), {
      'min-ok',
      'too-new',
      'too-old',
      'epoch-ok',
      'epoch-other',
      'v-prefix',
      'bad-range',
    });
  });

  test('reads version and updateEpoch from the launcher package.json', () async {
    final root = Directory('${dir.path}/root');
    await root.create();
    await Directory('${root.path}/data').create();
    await File('${root.path}/package.json').writeAsString(jsonEncode({
      'version': '4.9.0',
      'updateEpoch': 2,
    }));
    await File('${root.path}/data/announcements.json').writeAsString(feedJson([
      item('epoch-1', '旧代次', epoch: 1),
      item('epoch-2', '当前代次', epoch: 2, minVersion: '4.9.0'),
      item('future', '未来版本', minVersion: '4.9.1'),
    ]));
    final notices = await LauncherAnnouncements('${root.path}/data',
        rootDirectory: root.path).load();
    expect(notices.map((n) => n.id).toList(), ['epoch-2']);
  });

  test('version comparison pads segments and accepts v prefixes', () {
    expect(LauncherAnnouncements.compareVersions('4.9.0', '4.9'), 0);
    expect(LauncherAnnouncements.compareVersions('v4.9.0.1', '4.9.0'), 1);
    expect(LauncherAnnouncements.compareVersions('4.8.9', '4.9.0'), -1);
    expect(LauncherAnnouncements.compareVersions('4.9.0', 'bad'), 0);
  });

  test('URL whitelist only allows https on approved hosts and port 443', () {
    expect(LauncherAnnouncements.isAllowedUrl(
        'https://github.com/whalegirl12/whale_girl/releases'), isTrue);
    expect(LauncherAnnouncements.isAllowedUrl(
        'https://raw.githubusercontent.com/whalegirl12/whale_girl/main/x.json'),
        isTrue);
    expect(LauncherAnnouncements.isAllowedUrl('https://wgirl.zyyc.cc/guide/'),
        isTrue);
    expect(LauncherAnnouncements.isAllowedUrl('https://afdian.com/a/Banan1ce'),
        isTrue);
    expect(LauncherAnnouncements.isAllowedUrl('https://github.com:443/x'), isTrue);
    for (final bad in <String>[
      'http://github.com/x',
      'https://github.com:8443/x',
      'https://evil.example/x',
      'https://github.com.evil.example/x',
      'https://github.com@evil.example/x',
      'https://user:pass@github.com/x',
      'javascript:alert(1)',
      '',
    ]) {
      expect(LauncherAnnouncements.isAllowedUrl(bad), isFalse, reason: bad);
    }
  });

  group('multi-source arbitration', () {
    LauncherAnnouncements client(
      Map<String, Future<String?> Function()> responses, {
      List<String>? sources,
      int? epoch,
      String? version,
      Directory? data,
    }) {
      final urls = sources ?? responses.keys.toList();
      return LauncherAnnouncements(data?.path ?? dir.path,
          version: version ?? '',
          epoch: epoch ?? 0,
          sources: urls,
          fetcher: (uri, timeout) {
            final handler = responses[uri.toString()];
            if (handler == null) return Future<String?>.value(null);
            return handler();
          });
    }

    test('picks the highest manifest_version, not the first response',
        () async {
      const a = 'https://a.test/announcements.json';
      const b = 'https://b.test/announcements.json';
      const c = 'https://c.test/announcements.json';
      final notices = await client({
        a: () async => feedJson([item('old', '旧清单')], manifestVersion: 3),
        b: () async {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          return feedJson([item('newest', '最新清单')], manifestVersion: 9);
        },
        c: () async => feedJson([item('mid', '中间清单')], manifestVersion: 5),
      }).load();
      expect(notices.single.id, 'newest');
      final cached = jsonDecode(
          await File('${dir.path}/announcements-cache.json').readAsString());
      expect(cached['manifest_version'], 9);
    });

    test('same manifest_version keeps source order regardless of timing',
        () async {
      const a = 'https://a.test/announcements.json';
      const b = 'https://b.test/announcements.json';
      final notices = await client({
        a: () async {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          return feedJson([item('first-source', '第一源')], manifestVersion: 4);
        },
        b: () async =>
            feedJson([item('second-source', '第二源')], manifestVersion: 4),
      }).load();
      expect(notices.single.id, 'first-source');
    });

    test('newest kill feed clears announcements and overwrites cache', () async {
      await writeCache(feedJson([item('old', '旧公告')], manifestVersion: 2));
      const a = 'https://a.test/announcements.json';
      const b = 'https://b.test/announcements.json';
      final notices = await client({
        a: () async => feedJson([item('old', '旧公告')], manifestVersion: 2),
        b: () async => feedJson([item('gone', '被撤下')],
            manifestVersion: 7, kill: true),
      }).load();
      expect(notices, isEmpty);
      final cached = jsonDecode(
          await File('${dir.path}/announcements-cache.json').readAsString());
      expect(cached['kill'], isTrue);
      expect(cached['manifest_version'], 7);
    });

    test('keeps a newer cache when every online mirror is stale', () async {
      final cachedRaw = feedJson([item('cached', '缓存里的较新公告')],
          manifestVersion: 10);
      await writeCache(cachedRaw);
      const a = 'https://a.test/announcements.json';
      const b = 'https://b.test/announcements.json';
      final notices = await client({
        a: () async => feedJson([item('stale', '过期')], manifestVersion: 8),
        b: () async => feedJson([item('stale2', '也过期')], manifestVersion: 9),
      }).load();
      expect(notices.single.id, 'cached');
      expect(await File('${dir.path}/announcements-cache.json').readAsString(),
          cachedRaw);
    });

    test('falls back to a valid cache when every source fails', () async {
      await writeCache(feedJson([item('cached', '离线缓存')], manifestVersion: 2));
      const a = 'https://a.test/announcements.json';
      final notices = await client({
        a: () async => throw const SocketException('offline'),
      }).load();
      expect(notices.single.id, 'cached');
    });

    test('throws HttpException when neither source nor cache is available',
        () async {
      const a = 'https://a.test/announcements.json';
      await expectLater(
          client({a: () async => null}).load(), throwsA(isA<HttpException>()));
    });

    test('local override wins over network and cache', () async {
      await writeLocal(feedJson([item('local', '本机覆盖')], manifestVersion: 1));
      await writeCache(feedJson([item('cache', '缓存')], manifestVersion: 99));
      var fetched = false;
      final notices = await client({
        'https://a.test/announcements.json': () async {
          fetched = true;
          return feedJson([item('remote', '远端')], manifestVersion: 100);
        },
      }).load();
      expect(notices.single.id, 'local');
      expect(fetched, isFalse);
      expect(await File('${dir.path}/announcements-cache.json').readAsString(),
          contains('cache'));
    });

    test('an invalid local override falls through to the remote feed',
        () async {
      await writeLocal('{broken json');
      const a = 'https://a.test/announcements.json';
      final notices = await client({
        a: () async => feedJson([item('remote', '远端可用')], manifestVersion: 3),
      }).load();
      expect(notices.single.id, 'remote');
    });

    test('overall timeout returns the best feed received so far', () async {
      const slow = 'https://slow.test/announcements.json';
      const fast = 'https://fast.test/announcements.json';
      final slowResponse = Completer<String?>();
      final notices = await client({
        slow: () => slowResponse.future,
        fast: () async =>
            feedJson([item('fast', '快源')], manifestVersion: 2),
      }).load(timeout: const Duration(milliseconds: 30));
      expect(notices.single.id, 'fast');
      slowResponse.complete(
          feedJson([item('slow', '迟到的更高序号')], manifestVersion: 99));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(await File('${dir.path}/announcements-cache.json').readAsString(),
          contains('fast'));
    });
  });
}
