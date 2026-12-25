import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/data/theme/theme_business_summary_service.dart';

InstalledPlugin _plugin(String id, {bool theme = false, bool enabled = true}) {
  final manifest = PluginManifest.parse({
    'format': 'whale-plugin/1',
    if (theme) 'kind': 'theme' else 'level': 4,
    'id': id,
    'name': 'Title $id',
    'author': 'Author',
    'version': '1.2.3',
    'minAppVersion': '4.5.0',
    'runtime': theme ? 'theme-runtime' : 'node-full',
    'entry': theme ? 'theme.json' : 'plugin.js',
    'provides': <String, Object?>{},
    'calls': <String>[],
    if (!theme) 'settingsSchema': {'token': 'private-token'},
  });
  return InstalledPlugin(
    manifest: manifest,
    bundle: PluginPackageBundle(
      archiveBytes: Uint8List(0),
      manifestBytes: Uint8List(0),
      entryBytes: Uint8List(0),
      manifest: manifest,
      packageSha256: '0' * 64,
      manifestSha256: '0' * 64,
      entrySha256: '0' * 64,
    ),
    enabled: enabled,
    installDirectory: r'C:\private-user\installed\plugin',
  );
}

TypeMatcher<LauncherApiException> _code(String code) =>
    isA<LauncherApiException>().having((error) => error.code, 'code', code);

void main() {
  test('diagnostics returns a fixed snapshot projection and bounded counters',
      () async {
    final service = ThemeBusinessSummaryService(
      readSnapshot: () => const LauncherRuntimeSnapshot(
        nodeUp: true,
        nodeReady: true,
        bridgeOnline: true,
        wechatOnline: false,
        uptimeSeconds: -1,
        bridgeUia: true,
        bridgeListener: false,
        bridgeLastSeenSeconds: -3,
        kernelPid: 456,
        port: 9999,
        verifiedWechatAccount: 'private-account',
        wechatAccountIssue: 'private-issue',
        wechatWindow: 'private-window',
        provider: 'private-provider',
        model: 'private-model',
        error: 'private-error C:/secret/path API_KEY=secret',
        gatewayStats: {
          'received': 12,
          'sent': 5,
          'failed': -2,
          'private-account': 99,
          'replied': 9007199254740999
        },
        lastUsage: {'text': 'private-message'},
      ),
      loadInstalled: () async => [],
      hasPermission: (_) => true,
      isActive: () => true,
    );
    final result = await service.diagnosticsSummary();
    expect(result, {
      'running': true,
      'ready': true,
      'bridgeConnected': true,
      'wechatConnected': false,
      'uptimeSeconds': 0,
      'hasError': true,
      'counters': {
        'received': 12,
        'replied': 9007199254740991,
        'sent': 5,
        'failed': 0
      },
      'bridge': {
        'uiaReady': true,
        'listenerReady': false,
        'lastSeenSeconds': -1
      },
    });
    expect(jsonEncode(result), isNot(contains('private')));
    expect(() => result['running'] = false, throwsUnsupportedError);
    expect(
        () => (result['counters'] as Map)['sent'] = 0, throwsUnsupportedError);
  });

  test('plugins are projected sorted and limited without changing host list',
      () async {
    final installed = [
      _plugin('z-plugin'),
      _plugin('a-theme', theme: true, enabled: false)
    ];
    final service = ThemeBusinessSummaryService(
      readSnapshot: () => const LauncherRuntimeSnapshot(),
      loadInstalled: () async => installed,
      hasPermission: (_) => true,
      isActive: () => true,
    );
    final result = await service.listPlugins();
    expect(result, [
      {
        'id': 'a-theme',
        'name': 'Title a-theme',
        'version': '1.2.3',
        'kind': 'theme',
        'enabled': false
      },
      {
        'id': 'z-plugin',
        'name': 'Title z-plugin',
        'version': '1.2.3',
        'kind': 'plugin',
        'enabled': true
      },
    ]);
    expect(installed.first.id, 'z-plugin');
    expect(await service.listPlugins(limit: 1), [result.first]);
    expect(jsonEncode(result), isNot(contains('private')));
    expect(() => result.add({}), throwsUnsupportedError);
    expect(() => result.first['id'] = 'other', throwsUnsupportedError);
  });

  test('empty diagnostics and plugin summaries have safe defaults', () async {
    final service = ThemeBusinessSummaryService(
      readSnapshot: () => const LauncherRuntimeSnapshot(),
      loadInstalled: () async => [],
      hasPermission: (_) => true,
      isActive: () => true,
    );
    final result = await service.diagnosticsSummary();
    expect(result['hasError'], false);
    expect(result['counters'],
        {'received': 0, 'replied': 0, 'sent': 0, 'failed': 0});
    expect(await service.listPlugins(), isEmpty);
  });

  test('permission and activity are checked before any host reads', () async {
    for (final active in [false, true]) {
      var reads = 0;
      final requested = <String>[];
      final service = ThemeBusinessSummaryService(
        readSnapshot: () {
          reads++;
          return const LauncherRuntimeSnapshot();
        },
        loadInstalled: () async {
          reads++;
          return [];
        },
        hasPermission: (permission) {
          requested.add(permission);
          return false;
        },
        isActive: () => active,
      );
      final code = active ? 'PERMISSION_DENIED' : 'THEME_INACTIVE';
      await expectLater(service.diagnosticsSummary(), throwsA(_code(code)));
      await expectLater(service.listPlugins(), throwsA(_code(code)));
      expect(reads, 0);
      expect(
          requested, active ? ['diagnostics.read', 'plugins.read'] : isEmpty);
    }
  });

  test('plugin limit rejects values outside 1 through 100 before reads',
      () async {
    var reads = 0;
    final service = ThemeBusinessSummaryService(
      readSnapshot: () => const LauncherRuntimeSnapshot(),
      loadInstalled: () async {
        reads++;
        return [];
      },
      hasPermission: (_) => true,
      isActive: () => true,
    );
    for (final limit in [-1, 0, 101]) {
      await expectLater(
          service.listPlugins(limit: limit), throwsA(_code('INVALID_PARAMS')));
    }
    expect(reads, 0);
  });

  test(
      'a pending read cannot return data after activity or permission revocation',
      () async {
    for (final permissionLost in [false, true]) {
      for (final diagnostics in [false, true]) {
        var active = true;
        var allowed = true;
        final snapshot = Completer<LauncherRuntimeSnapshot>();
        final plugins = Completer<List<InstalledPlugin>>();
        final service = ThemeBusinessSummaryService(
          readSnapshot: () => snapshot.future,
          loadInstalled: () => plugins.future,
          hasPermission: (_) => allowed,
          isActive: () => active,
        );
        final pending =
            diagnostics ? service.diagnosticsSummary() : service.listPlugins();
        if (permissionLost) {
          allowed = false;
        } else {
          active = false;
        }
        final expectation = expectLater(
            pending,
            throwsA(_code(
                permissionLost ? 'PERMISSION_DENIED' : 'THEME_INACTIVE')));
        if (diagnostics) {
          snapshot.complete(const LauncherRuntimeSnapshot());
        } else {
          plugins.complete([_plugin('test-plugin')]);
        }
        await expectation;
      }
    }
  });

  test('reader failures return fixed codes and never expose underlying details',
      () async {
    final service = ThemeBusinessSummaryService(
      readSnapshot: () => throw StateError('private error and token'),
      loadInstalled: () async => throw StateError('C:/private/path'),
      hasPermission: (_) => true,
      isActive: () => true,
    );
    await expectLater(
        service.diagnosticsSummary(),
        throwsA(_code('DIAGNOSTICS_OPERATION_FAILED').having(
            (error) => error.toString(),
            'message',
            isNot(contains('private')))));
    await expectLater(
        service.listPlugins(),
        throwsA(_code('PLUGINS_OPERATION_FAILED').having(
            (error) => error.toString(),
            'message',
            isNot(contains('private')))));
  });
}
