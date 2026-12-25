/// 更新清单里的强制更新 / 熔断契约。
///
/// 这里刻意不访问网络或磁盘：字段解析和判定顺序必须与旧 WPF
/// `launcher/UpdateManifest.cs` 及 `scripts/manifest-policy.js` 保持一致，
/// 抽成纯函数才能把决策矩阵完整锁进单测。
///
/// 容易踩坑的两条规则：
/// - `force_versions`「字段缺失」是旧协议（回退 `force` / `force_from` / 时间闸）；
///   字段存在但为空数组、或任意一项写错，都表示新协议明确不强制，不能回落。
/// - `kill_below` 是独立熔断线，优先于名单与旧布尔，`force: false` 也撤不掉它。
library;

/// 客户端最终要执行的动作。
///
/// [none] 无更新/不满足更新条件；[notify] 可关闭的可选更新；[warn] 带本版本
/// 专用警告文案的可选更新（仍可关闭）；[force] 必须更新；[kill] 主版本已停用。
enum LauncherUpdatePolicy { none, notify, warn, force, kill }

/// 清单中的策略字段。`forceVersions == null` 表示字段缺失（旧协议），
/// 空列表表示字段存在但没有任何版本命中。
class UpdatePolicySpec {
  const UpdatePolicySpec({
    this.releasedAt,
    this.forceAfterHours = 24,
    this.force,
    this.forceFrom = '',
    this.forceVersions,
    this.killBelow = '',
    this.message = '',
    this.updateWarning = '',
    this.updateWarningVersion = '',
  });

  final DateTime? releasedAt;
  final double forceAfterHours;

  /// true 立即强制，false 只提示，null（缺失或错误值）走时间闸。
  final bool? force;
  final String forceFrom;
  final List<String>? forceVersions;
  final String killBelow;
  final String message;
  final String updateWarning;
  final String updateWarningVersion;

  /// 与旧 WPF `Parse` 同语义：字段缺失才是旧协议，字段存在一律当作新协议。
  factory UpdatePolicySpec.fromJson(Map<dynamic, dynamic> data) {
    var hours = 24.0;
    final rawHours = data['force_after_hours'];
    if (rawHours is num) {
      hours = rawHours.toDouble();
    } else if (rawHours is String) {
      final parsed = double.tryParse(rawHours.trim());
      if (parsed != null) hours = parsed;
    }
    final rawForce = data['force'];
    final force = rawForce == true ? true : (rawForce == false ? false : null);
    return UpdatePolicySpec(
      releasedAt: parseReleasedAt(data['released_at']),
      forceAfterHours: hours,
      force: force,
      forceFrom: _string(data['force_from']),
      forceVersions: data.containsKey('force_versions')
          ? parseForceVersions(data['force_versions'])
          : null,
      killBelow: _string(data['kill_below']),
      message: _string(data['message']),
      updateWarning: _string(data['update_warning']),
      updateWarningVersion: _string(data['update_warning_version']),
    );
  }

  static String _string(Object? value) => value is String ? value : '';
}

/// 纯函数判定结果，不含清单对象本身。
class PolicyEvaluation {
  const PolicyEvaluation(this.policy,
      {this.warning = '', this.message = ''});
  final LauncherUpdatePolicy policy;
  final String warning;
  final String message;
}

final RegExp _policyVersionPattern =
    RegExp(r'^[vV]?[0-9]+\.[0-9]+\.[0-9]+(?:\.[0-9]+)?$');
final RegExp _leadingVersionChar = RegExp(r'^[vV]+');
const int _maxPolicyPart = 2147483647;

/// 精确名单与 `force_from` / `kill_below` 只接受三段或四段纯数字版本。
/// 两段阈值（例如把 `4.17` 当成 `4.1.7`）必须拒绝。
bool isPolicyVersion(String? value) {
  if (value == null || !_policyVersionPattern.hasMatch(value)) return false;
  final body = value.replaceFirst(RegExp(r'^[vV]'), '');
  for (final part in body.split('.')) {
    final number = int.tryParse(part);
    if (number == null || number > _maxPolicyPart) return false;
  }
  return true;
}

/// 解析 `force_versions`。非数组、超过 256 项、任意一项不是合法版本字符串，
/// 都整体降级为空名单：宁可少强制，也不能忽略坏项后误用旧全员强制。
List<String> parseForceVersions(Object? raw) {
  if (raw is! List || raw.length > 256) return const <String>[];
  final versions = <String>[];
  for (final item in raw) {
    if (item is! String || !isPolicyVersion(item)) return const <String>[];
    final normalized = item.replaceFirst(RegExp(r'^[vV]'), '');
    if (!versions.contains(normalized)) versions.add(normalized);
  }
  return versions;
}

/// `released_at` 未带时区时按 UTC 解释（对齐 WPF 的 AssumeUniversal）。
/// 解析不出来返回 null，判定时当作「时间闸还没到点」，只提示不强制。
DateTime? parseReleasedAt(Object? raw) {
  if (raw is! String) return null;
  final text = raw.trim();
  if (text.isEmpty) return null;
  final hasZone = RegExp(r'(?:[zZ]|[+-]\d{2}:?\d{2})$').hasMatch(text);
  return DateTime.tryParse(hasZone ? text : '${text}Z')?.toUtc();
}

List<int> _versionParts(String value) {
  final parts = List<int>.filled(4, 0);
  final text = value.trim();
  if (text.isEmpty) return parts;
  final body = text.replaceFirst(_leadingVersionChar, '');
  var index = 0;
  for (final piece
      in body.split(RegExp(r'[.\-+_ ]')).where((item) => item.isNotEmpty)) {
    if (index >= 4) break;
    final match = RegExp(r'^\d+').firstMatch(piece);
    if (match == null) continue;
    final number = int.tryParse(match[0]!);
    if (number == null || number > _maxPolicyPart) continue;
    parts[index++] = number;
  }
  return parts;
}

/// 逐段数值比较，`3.9 < 3.64`，`4.1.6 == 4.1.6.0`。
int compareUpdateVersions(String a, String b) {
  final x = _versionParts(a);
  final y = _versionParts(b);
  for (var i = 0; i < 4; i++) {
    if (x[i] > y[i]) return 1;
    if (x[i] < y[i]) return -1;
  }
  return 0;
}

/// `update_warning` 只属于清单当前推荐的那个版本；下一版继承旧清单时不能
/// 继续显示上一版的专用警告。
String releaseUpdateWarning({
  required String latest,
  required String updateWarning,
  required String updateWarningVersion,
}) {
  if (updateWarningVersion.trim().isEmpty || latest != updateWarningVersion) {
    return '';
  }
  return updateWarning.trim();
}

/// 判定本机是否需要更新以及阻断级别。
///
/// [current] 是 `package.json` 里的本机版本，[latest] 是清单选中的安装版本
/// （Windows 下为 `brand_latest`，缺省 `latest`）。[localEpoch] / [remoteEpoch]
/// 用于跨代判断：旧代客户端升到新代时数字版本可能降低，且旧代的名单、熔断线、
/// `force_from` 都不能套到新代；同代则照常比较。
PolicyEvaluation evaluateUpdatePolicy({
  required String current,
  required String latest,
  required UpdatePolicySpec spec,
  required DateTime now,
  int localEpoch = 0,
  int remoteEpoch = 0,
}) {
  final local = current.trim();
  final target = latest.trim();
  if (local.isEmpty || target.isEmpty) {
    return const PolicyEvaluation(LauncherUpdatePolicy.none);
  }

  // 是否算「有更新」：代次优先于数字版本，跨代允许数字版本降低。
  bool hasUpdate;
  if (localEpoch > 0 && remoteEpoch < localEpoch) {
    hasUpdate = false;
  } else if (localEpoch > 0 && remoteEpoch > localEpoch) {
    hasUpdate = target != local;
  } else {
    hasUpdate = compareUpdateVersions(local, target) < 0;
  }
  if (!hasUpdate) return const PolicyEvaluation(LauncherUpdatePolicy.none);

  final warning = releaseUpdateWarning(
    latest: target,
    updateWarning: spec.updateWarning,
    updateWarningVersion: spec.updateWarningVersion,
  );

  // 跨代时先清空旧代阈值与名单，但保留「名单字段存在」的事实：
  // 显式名单的新协议客户端跨代只提示，不能借机恢复旧布尔强制。
  var policyVersion = local;
  var killBelow = spec.killBelow;
  var forceFrom = spec.forceFrom;
  var forceVersions = spec.forceVersions;
  if (localEpoch > 0 && remoteEpoch > localEpoch) {
    policyVersion = '0.0.0';
    killBelow = '';
    forceFrom = '';
    if (forceVersions != null) forceVersions = const <String>[];
  }

  if (compareUpdateVersions(policyVersion, target) >= 0) {
    return const PolicyEvaluation(LauncherUpdatePolicy.none);
  }

  PolicyEvaluation optional() => PolicyEvaluation(
      warning.isEmpty ? LauncherUpdatePolicy.notify : LauncherUpdatePolicy.warn,
      warning: warning,
      message: spec.message);

  // 熔断线独立于新名单与旧布尔，永远最先判定。
  if (killBelow.trim().isNotEmpty &&
      compareUpdateVersions(policyVersion, killBelow) < 0) {
    return PolicyEvaluation(LauncherUpdatePolicy.kill,
        warning: warning, message: spec.message);
  }

  LauncherUpdatePolicy verdict;
  if (forceVersions != null) {
    // 精确名单存在时完整接管：未命中、空名单、坏名单都到此结束，不回落旧协议。
    final hit = isPolicyVersion(policyVersion) &&
        forceVersions.any((item) =>
            isPolicyVersion(item) &&
            compareUpdateVersions(policyVersion, item) == 0);
    verdict = hit ? LauncherUpdatePolicy.force : LauncherUpdatePolicy.notify;
  } else if (spec.force == true) {
    // 仅兼容旧清单：实际范围是 [force_from, latest)，不是精确的上一版本。
    final belowFrom = forceFrom.trim().isNotEmpty &&
        compareUpdateVersions(policyVersion, forceFrom) < 0;
    verdict = belowFrom ? LauncherUpdatePolicy.notify : LauncherUpdatePolicy.force;
  } else if (spec.force == false) {
    verdict = LauncherUpdatePolicy.notify;
  } else {
    verdict = _decideByTimer(policyVersion, target, spec, now)
        ? LauncherUpdatePolicy.force
        : LauncherUpdatePolicy.notify;
  }
  if (verdict == LauncherUpdatePolicy.force) {
    return PolicyEvaluation(LauncherUpdatePolicy.force,
        warning: warning, message: spec.message);
  }
  return optional();
}

bool _decideByTimer(String local, String latest, UpdatePolicySpec spec, DateTime now) {
  final released = spec.releasedAt;
  // released_at 解析不出来或小时数不合法 → 当成「还没到点」，只提示。
  if (released == null || !spec.forceAfterHours.isFinite) return false;
  final hours = spec.forceAfterHours < 0 ? 0.0 : spec.forceAfterHours;
  final micros = hours * Duration.microsecondsPerHour;
  if (!micros.isFinite || micros > 8.64e18) return false;
  try {
    final due = released.add(Duration(microseconds: micros.round()));
    return !now.toUtc().isBefore(due);
  } catch (_) {
    // 时间超出 DateTime 可表示范围时视为尚未到期，不能误把所有人拦下。
    return false;
  }
}
