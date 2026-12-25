import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// 一条通过公告契约过滤后的公告；字段含义与 website/content/announcements.json 一致。
class LauncherAnnouncement {
  const LauncherAnnouncement({
    this.id = '',
    required this.title,
    required this.body,
    this.level = 'info',
    this.action = 'none',
    this.url = '',
    this.publishedAt = '',
    this.priority = 0,
  });

  final String id;
  final String title;
  final String body;
  final String level;
  final String action;
  final String url;
  final String publishedAt;
  final int priority;

  bool get canOpenUrl =>
      action == 'open_url' && LauncherAnnouncements.isAllowedUrl(url);
  bool get canCheckUpdate => action == 'check_update';

  /// 本地日期（yyyy-MM-dd）；未提供或不可解析时为空。
  String get publishedDate {
    final time = DateTime.tryParse(publishedAt);
    if (time == null) return '';
    final local = time.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)}';
  }
}

typedef AnnouncementFetcher = Future<String?> Function(
    Uri uri, Duration timeout);

/// 公告弹窗节奏，与旧 WPF `NoticeConfig` 同口径。远端可以调这三个值，
/// 但客户端仍会再钳一次；写错或超界时不能让启动被无限弹窗拖住。
class LauncherNoticeConfig {
  const LauncherNoticeConfig({
    this.popupsEnabled = true,
    this.maxPopupsPerLaunch = defaultMaxPopups,
    this.popupDelayMs = defaultDelayMs,
  });

  static const int defaultMaxPopups = 3;
  static const int maxPopupsLimit = 20;
  static const int defaultDelayMs = 1200;
  static const int maxDelayMs = 10000;

  final bool popupsEnabled;
  final int maxPopupsPerLaunch;
  final int popupDelayMs;

  Duration get popupDelay => Duration(milliseconds: popupDelayMs);

  factory LauncherNoticeConfig.fromJson(Object? raw) {
    if (raw is! Map) return const LauncherNoticeConfig();
    final enabled = raw['popups_enabled'];
    int number(Object? value, int fallback, int min, int max) {
      if (value is! int) return fallback;
      return value < min ? min : (value > max ? max : value);
    }

    return LauncherNoticeConfig(
      popupsEnabled: enabled is bool ? enabled : true,
      maxPopupsPerLaunch: number(raw['max_popups_per_launch'],
          defaultMaxPopups, 0, maxPopupsLimit),
      popupDelayMs: number(raw['popup_delay_ms'], defaultDelayMs, 0, maxDelayMs),
    );
  }
}

/// 一次成功读取的公告视图：过滤排序后的公告、生效弹窗节奏和已读集合。
class LauncherAnnouncementFeed {
  LauncherAnnouncementFeed({
    required List<LauncherAnnouncement> items,
    this.config = const LauncherNoticeConfig(),
    Set<String> readIds = const <String>{},
  })  : items = List<LauncherAnnouncement>.unmodifiable(items),
        readIds = Set<String>.unmodifiable(readIds);

  final List<LauncherAnnouncement> items;
  final LauncherNoticeConfig config;
  final Set<String> readIds;

  Iterable<LauncherAnnouncement> get unread =>
      items.where((item) => !readIds.contains(item.id));
  int get unreadCount => unread.length;
}

class _FeedCandidate {
  const _FeedCandidate(this.index, this.version, this.raw);
  final int index;
  final int version;
  final String raw;
}

/// 静态公告源：本机覆盖 → 多源并发拉取（按 manifest_version 仲裁）→ 离线缓存。
/// 永远不依赖内核；网络/解析失败只降级为缓存，缓存也没有时由 UI 提示获取失败。
class LauncherAnnouncements {
  LauncherAnnouncements(
    this.dataDirectory, {
    this.rootDirectory,
    String? version,
    int? epoch,
    List<String>? sources,
    AnnouncementFetcher? fetcher,
  })  : _version = version,
        _epoch = epoch,
        _sources = sources ?? defaultSources,
        _fetcher = fetcher;

  final String dataDirectory;
  final String? rootDirectory;
  final String? _version;
  final int? _epoch;
  final List<String> _sources;
  final AnnouncementFetcher? _fetcher;

  static const List<String> defaultSources = <String>[
    'https://raw.githubusercontent.com/whalegirl12/whale_girl/main/website/content/announcements.json',
    'https://cdn.jsdelivr.net/gh/whalegirl12/whale_girl@main/website/content/announcements.json',
    'https://wgirl.zyyc.cc/content/announcements.json',
  ];

  /// 公告里唯一有副作用的动作是打开链接，只能跳这些站（含子域）。
  static const List<String> allowedUrlHosts = <String>[
    'github.com',
    'raw.githubusercontent.com',
    'wgirl.zyyc.cc',
    'afdian.com',
  ];

  static const int maxTitle = 60;
  static const int maxBody = 400;
  static const int maxResponseBytes = 512 * 1024;
  static const String stateFileName = 'announcements-state.json';
  static const int maxReadEntries = 500;

  static final Map<String, Future<void>> _stateLocks = <String, Future<void>>{};

  static final RegExp _idPattern = RegExp(r'^[a-z0-9][a-z0-9._-]{0,63}$');
  static final RegExp _versionPattern =
      RegExp(r'^[vV]?\d+(?:\.\d+){1,3}$');
  static final RegExp _titleControl = RegExp(
      r'[\u0000-\u001F\u007F-\u009F\u061C\u200E\u200F\u202A-\u202E\u2066-\u2069]');
  static final RegExp _bodyControl = RegExp(
      r'[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F-\u009F\u061C\u200E\u200F\u202A-\u202E\u2066-\u2069]');

  /// 只允许 https + 白名单域名的 443 端口，并挡掉 userinfo 花招。
  static bool isAllowedUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null) return false;
    if (uri.scheme.toLowerCase() != 'https') return false;
    if (uri.userInfo.isNotEmpty) return false;
    if (uri.hasPort && uri.port != 443) return false;
    final host = uri.host.toLowerCase();
    if (host.isEmpty) return false;
    return allowedUrlHosts
        .any((allowed) => host == allowed || host.endsWith('.$allowed'));
  }

  /// 数字版本比较（2～4 段，可带 v 前缀）；任一侧不合法返回 0。
  static int compareVersions(String a, String b) {
    final left = _versionParts(a);
    final right = _versionParts(b);
    if (left == null || right == null) return 0;
    for (var i = 0; i < 4; i++) {
      if (left[i] != right[i]) return left[i].compareTo(right[i]);
    }
    return 0;
  }

  static List<int>? _versionParts(String value) {
    final text = value.trim();
    if (!_versionPattern.hasMatch(text)) return null;
    final digits =
        text.startsWith('v') || text.startsWith('V') ? text.substring(1) : text;
    final parts = <int>[];
    for (final part in digits.split('.')) {
      final number = int.tryParse(part);
      if (number == null) return null;
      parts.add(number);
    }
    while (parts.length < 4) {
      parts.add(0);
    }
    return parts;
  }

  static String _cleanTitle(Object? raw) {
    if (raw is! String) return '';
    final text = raw
        .replaceAll(_titleControl, ' ')
        .replaceAll(RegExp(r'[ \t]+'), ' ')
        .trim();
    return _truncate(text, maxTitle);
  }

  static String _cleanBody(Object? raw) {
    if (raw is! String) return '';
    return _truncate(raw.replaceAll(_bodyControl, '').trim(), maxBody);
  }

  static String _truncate(String value, int max) {
    if (value.length <= max) return value;
    var end = max;
    final last = value.codeUnitAt(end - 1);
    if (last >= 0xD800 && last <= 0xDBFF) end -= 1;
    return value.substring(0, end);
  }

  static int _intOr(Object? value, int fallback) =>
      value is int ? value : fallback;

  static int _clamp(int value, int min, int max) =>
      value < min ? min : (value > max ? max : value);

  static String _versionText(Object? value) =>
      value is String && _versionPattern.hasMatch(value.trim())
          ? value.trim()
          : '';

  static int _manifestVersionOf(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return 0;
      final version = decoded['manifest_version'];
      if (version is! int || version <= 0) return 0;
      if (decoded['announcements'] is! List) return 0;
      return version;
    } catch (_) {
      return 0;
    }
  }

  String get statePath => p.join(dataDirectory, stateFileName);

  Future<List<LauncherAnnouncement>> load({
    Duration timeout = const Duration(seconds: 4),
  }) async =>
      (await loadFeed(timeout: timeout)).items;

  Future<LauncherAnnouncementFeed> loadFeed({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    var version = _version ?? '';
    var epoch = _epoch;
    if (rootDirectory != null && (version.isEmpty || epoch == null)) {
      final metadata = await _readMetadata(rootDirectory!);
      if (version.isEmpty) version = metadata.version;
      epoch ??= metadata.epoch;
    }
    final localEpoch = epoch ?? 0;
    final readIds = await _loadReadIds();
    final cacheFile = File(p.join(dataDirectory, 'announcements-cache.json'));
    final localFile = File(p.join(dataDirectory, 'announcements.json'));

    // 本机覆盖优先：存在且带正整数序号时离线使用，不联网，也不写远端缓存。
    try {
      if (await localFile.exists()) {
        final raw = await localFile.readAsString();
        if (_manifestVersionOf(raw) > 0) {
          return _parse(raw, version, localEpoch, readIds);
        }
      }
    } catch (_) {
      // 本地文件读不了或写坏时继续尝试远端。
    }

    // 缓存只作离线兜底和序号下限；在线源比缓存旧（CDN 回源慢）时继续用缓存。
    String? cachedRaw;
    var cachedVersion = 0;
    try {
      if (await cacheFile.exists()) {
        final raw = await cacheFile.readAsString();
        final version = _manifestVersionOf(raw);
        if (version > 0) {
          cachedRaw = raw;
          cachedVersion = version;
        }
      }
    } catch (_) {
      // 损坏的缓存当作不存在。
    }

    final best = await _fetchBest(timeout);
    if (best == null || best.version < cachedVersion) {
      if (cachedRaw != null) {
        return _parse(cachedRaw, version, localEpoch, readIds);
      }
      throw const HttpException('无法获取公告');
    }
    try {
      await cacheFile.parent.create(recursive: true);
      await cacheFile.writeAsString(best.raw, flush: true);
    } catch (_) {
      // 缓存目录只读时仍应展示已经获取的公告。
    }
    return _parse(best.raw, version, localEpoch, readIds);
  }

  /// 并发请求全部源；整体超时后按已返回的结果仲裁，不因快源先到就采用旧内容。
  Future<_FeedCandidate?> _fetchBest(Duration timeout) async {
    if (_sources.isEmpty) return null;
    final fetcher = _fetcher ?? _download;
    final results = <_FeedCandidate>[];
    var remaining = _sources.length;
    final done = Completer<void>();
    for (var i = 0; i < _sources.length; i++) {
      final index = i;
      final url = _sources[i];
      unawaited(Future<void>(() async {
        try {
          final raw = await fetcher(Uri.parse(url), timeout);
          if (raw != null) {
            final version = _manifestVersionOf(raw);
            if (version > 0) results.add(_FeedCandidate(index, version, raw));
          }
        } catch (_) {
          // 单源失败不影响其它源。
        } finally {
          remaining -= 1;
          if (remaining == 0 && !done.isCompleted) done.complete();
        }
      }));
    }
    await done.future.timeout(timeout, onTimeout: () {});
    if (results.isEmpty) return null;
    results.sort((a, b) {
      final byVersion = b.version.compareTo(a.version);
      return byVersion != 0 ? byVersion : a.index.compareTo(b.index);
    });
    return results.first;
  }

  Future<String?> _download(Uri uri, Duration timeout) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(uri).timeout(timeout);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close().timeout(timeout);
      if (response.statusCode != 200) return null;
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(timeout)) {
        if (bytes.length + chunk.length > maxResponseBytes) return null;
        bytes.add(chunk);
      }
      return utf8.decode(bytes.takeBytes());
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static Future<({String version, int epoch})> _readMetadata(
      String rootDirectory) async {
    try {
      final decoded =
          jsonDecode(await File(p.join(rootDirectory, 'package.json')).readAsString());
      if (decoded is! Map) return (version: '', epoch: 0);
      final rawVersion = decoded['version'];
      final version = rawVersion is String &&
              _versionPattern.hasMatch(rawVersion.trim())
          ? rawVersion.trim()
          : '';
      final rawEpoch = decoded['updateEpoch'];
      return (
        version: version,
        epoch: rawEpoch is int && rawEpoch > 0 ? rawEpoch : 0,
      );
    } catch (_) {
      return (version: '', epoch: 0);
    }
  }

  static bool _validId(Object? value) =>
      value is String && _idPattern.hasMatch(value);

  Future<Map<String, String>> _readReadMap() async {
    try {
      final file = File(statePath);
      if (!await file.exists()) return <String, String>{};
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map || decoded['read'] is! Map) {
        return <String, String>{};
      }
      final read = <String, String>{};
      for (final entry in (decoded['read'] as Map).entries) {
        if (_validId(entry.key) && entry.value is String) {
          read[entry.key as String] = entry.value as String;
        }
      }
      return read;
    } catch (_) {
      // 状态文件损坏或读不到就当没用过；下次成功读取仍能恢复功能。
      return <String, String>{};
    }
  }

  Future<Set<String>> _loadReadIds() async =>
      (await _readReadMap()).keys.toSet();

  static Map<String, String> _prunedReads(Map<String, String> read) {
    if (read.length <= maxReadEntries) return read;
    final entries = read.entries.toList(growable: false)
      ..sort((a, b) => b.value.compareTo(a.value));
    return <String, String>{
      for (final entry in entries.take(maxReadEntries))
        entry.key: entry.value,
    };
  }

  /// 把指定公告记为已读并原子落盘；只接受合法公告 id，最多保留最近 500 条。
  /// 写盘失败不阻断当前使用（WPF 同样吞掉状态写错），下次启动仍会重试写入。
  Future<Map<String, String>> markRead(Iterable<String> ids,
      {DateTime? now}) async {
    final valid = <String>{
      for (final id in ids)
        if (_validId(id)) id,
    };
    if (valid.isEmpty) return _readReadMap();
    final file = statePath;
    final prior = _stateLocks[file] ?? Future<void>.value();
    final completer = Completer<void>();
    final gate = completer.future;
    _stateLocks[file] = gate;
    await prior;
    Map<String, String> saved = <String, String>{};
    try {
      final read = await _readReadMap();
      final stamp = (now ?? DateTime.now()).toUtc().toIso8601String();
      for (final id in valid) {
        read[id] = stamp;
      }
      saved = _prunedReads(read);
      final target = File(file);
      final temporary = File('$file.$pid.tmp');
      try {
        await target.parent.create(recursive: true);
        await temporary.writeAsString(
            jsonEncode(<String, Object?>{'read': saved}),
            flush: true);
        await temporary.rename(file);
      } catch (_) {
        try {
          if (await temporary.exists()) await temporary.delete();
        } catch (_) {
          // 临时文件也无法删除时保留原件，不能影响本次已读状态。
        }
      }
    } catch (_) {
      // 状态读取失败时仍返回本次尝试写入的集合由调用方内存兜底。
      final stamp = (now ?? DateTime.now()).toUtc().toIso8601String();
      saved = _prunedReads(<String, String>{
        for (final id in valid) id: stamp,
      });
    } finally {
      completer.complete();
      if (identical(_stateLocks[file], gate)) _stateLocks.remove(file);
    }
    return saved;
  }

  LauncherAnnouncementFeed _parse(
      String raw, String localVersion, int localEpoch, Set<String> readIds) {
    final empty = LauncherAnnouncementFeed(items: <LauncherAnnouncement>[]);
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return empty;
      final config = LauncherNoticeConfig.fromJson(decoded['config']);
      if (decoded['kill'] == true) {
        return LauncherAnnouncementFeed(
            items: const <LauncherAnnouncement>[],
            config: config,
            readIds: readIds);
      }
      final list = decoded['announcements'];
      if (list is! List) {
        return LauncherAnnouncementFeed(
            items: const <LauncherAnnouncement>[],
            config: config,
            readIds: readIds);
      }

      final entries = <({int index, LauncherAnnouncement item})>[];
      for (var i = 0; i < list.length; i++) {
        final item = _parseItem(list[i], localVersion, localEpoch);
        if (item != null) entries.add((index: i, item: item));
      }
      entries.sort((a, b) {
        final byPriority = b.item.priority.compareTo(a.item.priority);
        if (byPriority != 0) return byPriority;
        final byTime = _sortTime(b.item.publishedAt)
            .compareTo(_sortTime(a.item.publishedAt));
        if (byTime != 0) return byTime;
        return a.index.compareTo(b.index);
      });
      return LauncherAnnouncementFeed(
        items: entries.map((entry) => entry.item).toList(growable: false),
        config: config,
        readIds: readIds,
      );
    } catch (_) {
      return empty;
    }
  }

  static int _sortTime(String value) {
    final time = DateTime.tryParse(value);
    return time?.toUtc().millisecondsSinceEpoch ?? -8640000000000000;
  }

  static LauncherAnnouncement? _parseItem(
      Object? raw, String localVersion, int localEpoch) {
    if (raw is! Map) return null;

    final rawId = raw['id'];
    final id = rawId is String ? rawId.trim() : '';
    if (!_idPattern.hasMatch(id)) return null;

    final title = _cleanTitle(raw['title']);
    final body = _cleanBody(raw['body']);
    if (title.isEmpty || body.isEmpty) return null;

    var level = raw['level'] is String
        ? (raw['level'] as String).trim().toLowerCase()
        : 'info';
    if (!const ['info', 'warn', 'critical'].contains(level)) level = 'info';

    var action = raw['action'] is String
        ? (raw['action'] as String).trim().toLowerCase()
        : 'none';
    if (!const ['none', 'open_url', 'check_update'].contains(action)) {
      action = 'none';
    }
    var url = raw['url'] is String ? (raw['url'] as String).trim() : '';
    // 链接不合格时退化成纯文本，不能借公告把人带到任意站点。
    if (action == 'open_url' && !isAllowedUrl(url)) action = 'none';
    if (action != 'open_url') url = '';

    final localParts = _versionParts(localVersion);
    if (localParts != null) {
      final minVersion = _versionText(raw['min_version']);
      final maxVersion = _versionText(raw['max_version']);
      final minParts = minVersion.isEmpty ? null : _versionParts(minVersion);
      if (minParts != null && _compareParts(localParts, minParts) < 0) {
        return null;
      }
      final maxParts = maxVersion.isEmpty ? null : _versionParts(maxVersion);
      if (maxParts != null && _compareParts(localParts, maxParts) > 0) {
        return null;
      }
    }

    final itemEpoch = raw['epoch'] is int && (raw['epoch'] as int) > 0
        ? raw['epoch'] as int
        : 0;
    if (itemEpoch > 0 && localEpoch > 0 && itemEpoch != localEpoch) return null;

    var publishedAt =
        raw['published_at'] is String ? (raw['published_at'] as String).trim() : '';
    if (publishedAt.isNotEmpty && DateTime.tryParse(publishedAt) == null) {
      publishedAt = '';
    }

    return LauncherAnnouncement(
      id: id,
      title: title,
      body: body,
      level: level,
      action: action,
      url: url,
      publishedAt: publishedAt,
      priority: _clamp(_intOr(raw['priority'], 0), -1000, 1000),
    );
  }

  static int _compareParts(List<int> left, List<int> right) {
    for (var i = 0; i < 4; i++) {
      if (left[i] != right[i]) return left[i].compareTo(right[i]);
    }
    return 0;
  }
}
