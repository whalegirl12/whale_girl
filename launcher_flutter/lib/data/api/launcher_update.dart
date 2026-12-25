import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'launcher_update_policy.dart';
import 'remote_feed.dart';

class ReleasePackage {
  const ReleasePackage(this.name, this.bytes, this.sha256);
  final String name;
  final int bytes;
  final String sha256;

  static Map<String, ReleasePackage> read(Object? raw, String full) {
    if (raw is! Map) return const {};
    final slim = full.endsWith('-setup.exe')
        ? full.replaceFirst('-setup.exe', '-slim.exe')
        : full.replaceFirstMapped(
            RegExp(r'(\.tar\.gz|\.dmg|\.apk)$'), (match) => '-slim${match[0]}');
    final result = <String, ReleasePackage>{};
    for (final entry in {'full': full, 'slim': slim}.entries) {
      final item = raw[entry.key];
      if (item is! Map || item['name'] != entry.value) continue;
      final size = item['bytes'], hash = item['sha256'];
      if (size is int &&
          size > 0 &&
          hash is String &&
          RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
        result[entry.key] = ReleasePackage(entry.value, size, hash);
      }
    }
    return result;
  }
}

/// 一次更新检查的结论：既包含可选的新版本，也包含清单要求的阻断级别。
class LauncherUpdateDecision {
  const LauncherUpdateDecision({
    required this.policy,
    required this.current,
    this.release,
    this.warning = '',
    this.message = '',
  });
  final LauncherUpdatePolicy policy;
  final String current;
  final LauncherUpdate? release;

  /// 只对本清单版本生效的 `update_warning`（已 trim，可能为空）。
  final String warning;
  final String message;

  bool get hasUpdate =>
      release != null && policy != LauncherUpdatePolicy.none;

  /// force / kill 不可关闭，并且阻止内核与桥接启动。
  bool get blocking =>
      policy == LauncherUpdatePolicy.force ||
      policy == LauncherUpdatePolicy.kill;
}

class LauncherUpdate {
  const LauncherUpdate(this.version, this.epoch, this.notes,
      [this.details = '',
      this.manifestVersion = 0,
      this.runtimeId = '',
      this.platform = 'windows',
      this.asset = '',
      this.packages = const {},
      this.policySpec = const UpdatePolicySpec()]);
  final Map<String, ReleasePackage> packages;
  Future<bool> preferSlim(String root) async {
    if (!packages.containsKey('slim')) return false;
    if (platform == 'docker') return true;
    if (platform != 'linux') return false;
    final bundled = File(p.join(root, 'runtime', 'node'));
    try {
      final executable = await bundled.exists() ? bundled.path : 'node';
      final process = await Process.start(executable, ['-v']);
      final output = process.stdout.transform(utf8.decoder).join();
      final errors = process.stderr.drain<void>();
      final status = await process.exitCode.timeout(const Duration(seconds: 4),
          onTimeout: () {
        process.kill(ProcessSignal.sigkill);
        return -1;
      });
      if (status != 0) return false;
      await errors;
      final major = RegExp(r'^v(\d+)\.').firstMatch((await output).trim())?[1];
      return (int.tryParse(major ?? '') ?? 0) >= 22;
    } catch (_) {
      return false;
    }
  }

  final String runtimeId;
  final String platform;
  final String asset;
  String get releasePage => '$releases/tag/$platform-v$version';
  String get downloadUrl => '$releases/download/$platform-v$version/$asset';
  final String details;
  final String version;
  final int epoch;
  final String notes;
  final int manifestVersion;
  final UpdatePolicySpec policySpec;
  String get message => policySpec.message;
  static const releases = 'https://github.com/whalegirl12/whale_girl/releases';
  static const _sources = [
    '$releases/latest/download/release-manifest.json',
    'https://raw.githubusercontent.com/whalegirl12/whale_girl/main/release-manifest.json',
  ];
  static final _version = RegExp(r'^\d{1,9}\.\d{1,9}(?:\.\d{1,9}){0,2}$');

  static LauncherUpdate? parse(String raw) {
    final data = jsonDecode(raw);
    if (data is! Map ||
        (data['platform'] ?? 'windows') != 'windows' ||
        (data['channel'] ?? 'stable') != 'stable') {
      return null;
    }
    final version = data['brand_latest'] ?? data['latest'];
    final epoch = data['epoch'] ?? 0;
    final manifestVersion = data['manifest_version'] ?? 0;
    if (version is! String ||
        !_version.hasMatch(version) ||
        (data['target'] ?? version) != version ||
        epoch is! int ||
        epoch < 0 ||
        manifestVersion is! int ||
        manifestVersion < 0) {
      return null;
    }
    return LauncherUpdate(
        version,
        epoch,
        '${data['release_notes'] ?? ''}'.trim(),
        '${data['release_details'] ?? ''}'.trim(),
        manifestVersion,
        data['runtime_id'] is String ? data['runtime_id'] as String : '',
        'windows',
        'whale-girl-$version-setup.exe',
        ReleasePackage.read(data['packages'], 'whale-girl-$version-setup.exe'),
        UpdatePolicySpec.fromJson(data));
  }

  bool newerThan(String current, int localEpoch) {
    if (!_version.hasMatch(current)) throw const FormatException('版本号无效');
    if (localEpoch > 0 && epoch != localEpoch) {
      return epoch > localEpoch && version != current;
    }
    List<int> parts(String text) => [...text.split('.').map(int.parse), 0, 0];
    final local = parts(current), remote = parts(version);
    for (var i = 0; i < 4; i++) {
      if (remote[i] != local[i]) return remote[i] > local[i];
    }
    return false;
  }

  /// 结合本机版本与代次，按清单策略字段给出本次检查的结论。
  /// 版本号不可读或没有更新时一律返回 none，不猜测、不拦人。
  LauncherUpdateDecision evaluate(String current, int localEpoch,
      {DateTime? now}) {
    bool hasUpdate;
    try {
      hasUpdate = newerThan(current, localEpoch);
    } on FormatException {
      return LauncherUpdateDecision(
          policy: LauncherUpdatePolicy.none, current: current);
    }
    if (!hasUpdate) {
      return LauncherUpdateDecision(
          policy: LauncherUpdatePolicy.none, current: current);
    }
    final result = evaluateUpdatePolicy(
      current: current,
      latest: version,
      spec: policySpec,
      now: now ?? DateTime.now().toUtc(),
      localEpoch: localEpoch,
      remoteEpoch: epoch,
    );
    return LauncherUpdateDecision(
      policy: result.policy,
      current: current,
      release: result.policy == LauncherUpdatePolicy.none ? null : this,
      warning: result.warning,
      message: result.message,
    );
  }

  // main 上的副本可能落后于 Releases，不能按两个来源的响应速度判定最新版。
  static Future<LauncherUpdate?> fetch(
      {List<String> sources = _sources}) async {
    if (sources.isEmpty) return null;
    final primary =
        firstValidFeed([sources.first], parse, const Duration(seconds: 4));
    final backup = firstValidFeed(
        sources.skip(1).toList(), parse, const Duration(seconds: 4));
    final candidates = await Future.wait<LauncherUpdate?>([primary, backup]);
    LauncherUpdate? best;
    for (final candidate in candidates) {
      if (candidate != null &&
          (best == null || candidate.manifestVersion > best.manifestVersion)) {
        best = candidate;
      }
    }
    return best;
  }

  static String get currentPlatform {
    if (Platform.isWindows) return 'windows';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isAndroid) return 'android';
    if (Platform.isLinux) {
      return Platform.environment['WHALE_PLATFORM'] == 'docker' ||
              File('/.dockerenv').existsSync()
          ? 'docker'
          : 'linux';
    }
    throw UnsupportedError('暂不支持此系统');
  }

  static LauncherUpdate? fromFeed(String raw, String platform) {
    final data = jsonDecode(raw);
    if (data is! Map || data['platform'] != platform) return null;
    final version = data['latest'];
    if (version is! String ||
        !_version.hasMatch(version) ||
        data['tag'] != '$platform-v$version' ||
        data['files'] is! List) {
      return null;
    }
    final asset = switch (platform) {
      'windows' => 'whale-girl-$version-setup.exe',
      'linux' => 'whale-linux-desktop-$version.tar.gz',
      'docker' => 'whale-docker-$version.tar.gz',
      'macos' => 'whale-macos-$version.dmg',
      'android' => 'whale-android-$version.apk',
      _ => '',
    };
    if (asset.isEmpty || !(data['files'] as List).contains(asset)) return null;
    return LauncherUpdate(
        version,
        0,
        data['release_notes']?.toString() ?? '',
        data['release_details']?.toString() ?? '',
        0,
        '',
        platform,
        asset,
        ReleasePackage.read(data['packages'], asset),
        UpdatePolicySpec.fromJson(data));
  }

  static Future<LauncherUpdate?> _platformRelease() async {
    final platform = currentPlatform;
    final raw = await firstValidFeed([
      'https://wgirl.zyyc.cc/updates/${platform == 'linux' ? 'linux-desktop' : platform}.json'
    ], (raw) => raw, const Duration(seconds: 4));
    if (raw != null) {
      try {
        final data = jsonDecode(raw);
        if (data is Map &&
            platform != 'windows' &&
            data['platform'] == platform &&
            data.containsKey('latest') &&
            data['latest'] == null) {
          return null;
        }
        final release = fromFeed(raw, platform);
        if (release != null) {
          if (platform != 'windows') return release;
          // 官网只用于发现标签，Windows 安装策略与运行库要求仍从 GitHub 固定标签读取。
          final pinned = await firstValidFeed([
            '$releases/download/windows-v${release.version}/release-manifest.json'
          ], parse, const Duration(seconds: 5));
          if (pinned?.version == release.version) return pinned;
        }
      } on FormatException {
        // 部署期间可能收到 HTML 错误页，Windows 继续尝试旧清单。
      }
    }
    if (platform == 'windows') {
      final legacy = await fetch();
      if (legacy != null) return legacy;
    }
    throw const FormatException('无法读取当前平台更新清单');
  }

  static Future<LauncherUpdate?>? _pending;
  static LauncherUpdate? _recent;
  static final _age = Stopwatch();

  static Future<LauncherUpdate?> _load() async {
    if (_recent != null && _age.elapsed < const Duration(minutes: 1)) {
      return _recent;
    }
    try {
      final result = await (_pending ??= _platformRelease());
      if (result != null) {
        _recent = result;
        _age
          ..reset()
          ..start();
      }
      return result;
    } finally {
      _pending = null;
    }
  }

  static Future<LauncherUpdateDecision> check(String root, String current,
      {DateTime? now}) async {
    final (manifest, metadata) = await (
      _load(),
      File(p.join(root, 'package.json')).readAsString(),
    ).wait;
    if (manifest == null) {
      return LauncherUpdateDecision(
          policy: LauncherUpdatePolicy.none, current: current);
    }
    final decoded = jsonDecode(metadata);
    final rawEpoch = decoded is Map ? decoded['updateEpoch'] : null;
    final epoch = rawEpoch is int && rawEpoch > 0 ? rawEpoch : 0;
    return manifest.evaluate(current, epoch, now: now);
  }
}
