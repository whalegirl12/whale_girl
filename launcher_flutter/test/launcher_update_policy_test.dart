import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_update.dart';
import 'package:whale_launcher/data/api/launcher_update_policy.dart';

UpdatePolicySpec spec(Map<String, Object?> json) => UpdatePolicySpec.fromJson(json);

LauncherUpdatePolicy decide(String current, Map<String, Object?> json,
        {String latest = '4.1.8',
        DateTime? now,
        int localEpoch = 0,
        int remoteEpoch = 0}) =>
    evaluateUpdatePolicy(
            current: current,
            latest: latest,
            spec: spec(json),
            now: now ?? DateTime.utc(2026, 12, 22),
            localEpoch: localEpoch,
            remoteEpoch: remoteEpoch)
        .policy;

void main() {
  final now = DateTime.utc(2026, 12, 22);

  test('force_versions 精确命中，空名单、坏名单和未命中都不回落旧协议', () {
    final exact = {
      'force': true,
      'force_from': '4.1.6',
      'force_versions': ['4.1.6'],
    };
    expect(decide('4.1.6', exact, now: now), LauncherUpdatePolicy.force);
    expect(decide('4.1.6.0', exact, now: now), LauncherUpdatePolicy.force);
    expect(decide('4.1.6.1', exact, now: now), LauncherUpdatePolicy.notify);
    expect(decide('4.1.7', exact, now: now), LauncherUpdatePolicy.notify);
    expect(decide('4.1.5', exact, now: now), LauncherUpdatePolicy.notify);
    expect(decide('4.1.8', exact, now: now), LauncherUpdatePolicy.none);

    final multi = {'force_versions': ['v4.1.2', '4.1.6']};
    expect(decide('4.1.2', multi, now: now), LauncherUpdatePolicy.force);
    expect(decide('4.1.5', multi, now: now), LauncherUpdatePolicy.notify);

    for (final bad in [
      <Object?>[],
      null,
      true,
      '4.1.6',
      ['bad'],
      ['4.1.6', null],
      ['4.1.6', '4.1'],
      ['4.1.6', '4.2147483648.0'],
      List<Object?>.filled(257, '4.1.6'),
    ]) {
      expect(
          decide('4.1.6', {
            'force': true,
            'force_from': '4.1.6',
            'released_at': '2020-01-01T00:00:00Z',
            'force_after_hours': 0,
            'force_versions': bad,
          }),
          isNot(LauncherUpdatePolicy.force),
          reason: '错误或空名单不能激活旧强制: $bad');
    }
  });

  test('缺失 force_versions 才兼容旧 force/force_from/时间闸', () {
    final legacy = {'force': true, 'force_from': '4.1.6'};
    expect(decide('4.1.6', legacy), LauncherUpdatePolicy.force);
    expect(decide('4.1.7', legacy), LauncherUpdatePolicy.force);
    expect(decide('4.1.5', legacy), LauncherUpdatePolicy.notify);
    expect(decide('4.1.7', {'force': false}), LauncherUpdatePolicy.notify);

    final timer = {
      'released_at': '2026-12-21T06:00:00Z',
      'force_after_hours': 24,
    };
    expect(decide('4.1.6', timer, now: now),
        LauncherUpdatePolicy.notify); // 24h 尚未到
    expect(decide('4.1.6', timer, now: now.add(const Duration(hours: 24))),
        LauncherUpdatePolicy.force);
    expect(decide('4.1.6', {...timer, 'force_after_hours': -1}, now: now),
        LauncherUpdatePolicy.force);
    expect(decide('4.1.6', {'released_at': 'not-a-date'}), LauncherUpdatePolicy.notify);
    expect(decide('4.1.6', {'force': 'yes'}),
        LauncherUpdatePolicy.notify,
        reason: '非法布尔不当作 true');
  });

  test('kill_below 优先且 force=false/空名单撤销不了', () {
    final killed = {
      'kill_below': '4.1.7',
      'force': false,
      'force_versions': <String>[],
    };
    expect(decide('4.1.6', killed), LauncherUpdatePolicy.kill);
    expect(decide('4.1.7', killed), LauncherUpdatePolicy.notify);
    expect(decide('4.1.6', {'kill_below': '4.1.7', 'force_versions': ['4.1.6']}),
        LauncherUpdatePolicy.kill);
    expect(decide('4.1.8', {'kill_below': '4.1.7'}), LauncherUpdatePolicy.none,
        reason: '已经到达推荐版本就不再判断熔断');
  });

  test('update_warning 只对绑定的当前推荐版本显示一次', () {
    final data = {
      'force': false,
      'update_warning': '桥接正常的用户不要更新。',
      'update_warning_version': '4.1.8',
    };
    expect(decide('4.1.7', data), LauncherUpdatePolicy.warn);
    final result = evaluateUpdatePolicy(
        current: '4.1.7',
        latest: '4.1.8',
        spec: spec(data),
        now: now);
    expect(result.warning, '桥接正常的用户不要更新。');
    expect(
        evaluateUpdatePolicy(
                current: '4.1.7',
                latest: '4.1.9',
                spec: spec(data),
                now: now)
            .policy,
        LauncherUpdatePolicy.notify);
    expect(releaseUpdateWarning(latest: '4.1.9', updateWarning: '旧', updateWarningVersion: '4.1.8'), isEmpty);
    expect(releaseUpdateWarning(latest: '4.1.8', updateWarning: '旧', updateWarningVersion: ''), isEmpty);
  });

  test('跨代允许数字版本下降，但旧代熔断/名单不能套用到新代', () {
    final cross = {
      'force': true,
      'force_from': '0.0.0',
      'kill_below': '99.0.0',
      'force_versions': ['0.0.0', '4.1.6'],
    };
    expect(decide('4.1.6', cross, latest: '1.0.0', localEpoch: 1, remoteEpoch: 2),
        LauncherUpdatePolicy.notify);
    expect(decide('1.0.0', cross, latest: '1.0.0', localEpoch: 2, remoteEpoch: 2),
        LauncherUpdatePolicy.none);
    expect(decide('1.0.0', cross, latest: '4.1.6', localEpoch: 2, remoteEpoch: 1),
        LauncherUpdatePolicy.none);
    expect(decide('0.9.0', cross, latest: '1.0.0', localEpoch: 2, remoteEpoch: 2),
        LauncherUpdatePolicy.kill, reason: '同代熔断正常生效');
    expect(decide('0.9.0', {'force_versions': ['v0.9.0']},
            latest: '1.0.0', localEpoch: 2, remoteEpoch: 2),
        LauncherUpdatePolicy.force);
    expect(decide('1.0.1', cross, latest: '1.0.0', localEpoch: 2, remoteEpoch: 2),
        LauncherUpdatePolicy.none);
  });

  test('清单解析与决策入口：强制/熔断阻断，可选更新可关闭', () {
    final forced = LauncherUpdate.parse(
        '{"latest":"4.1.8","epoch":1,"force_versions":["4.1.6"],"release_notes":"修复"}')!;
    final decision = forced.evaluate('4.1.6', 1, now: now);
    expect(decision.policy, LauncherUpdatePolicy.force);
    expect(decision.blocking, isTrue);
    expect(decision.release, same(forced));
    expect(decision.hasUpdate, isTrue);
    final current = forced.evaluate('4.1.8', 1, now: now);
    expect(current.policy, LauncherUpdatePolicy.none);
    expect(current.blocking, isFalse);
    final invalidVersion = forced.evaluate('not-version', 1, now: now);
    expect(invalidVersion.policy, LauncherUpdatePolicy.none);
    final optional = LauncherUpdate.parse(
        '{"latest":"4.1.8","force":false,"update_warning":"慎用","update_warning_version":"4.1.8"}')!;
    final warn = optional.evaluate('4.1.6', 0, now: now);
    expect(warn.policy, LauncherUpdatePolicy.warn);
    expect(warn.blocking, isFalse);
    expect(warn.warning, '慎用');
    final killed = LauncherUpdate.parse(
        '{"latest":"4.2.0","kill_below":"4.1.7","force":false}')!;
    expect(killed.evaluate('4.1.6', 0, now: now).policy, LauncherUpdatePolicy.kill);
    expect(killed.evaluate('4.1.6', 0, now: now).blocking, isTrue);
  });
}
