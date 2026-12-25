import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';

Map<String, dynamic> baseManifest() => <String, dynamic>{
      'format': 'whale-plugin/1',
      'id': 'compat-test',
      'name': '兼容性测试',
      'author': 'Test',
      'version': '1.0.0',
      'minAppVersion': '4.3.0',
      'level': 1,
      'runtime': 'wasm-restricted',
      'entry': 'plugin.wasm',
      'provides': <String, dynamic>{},
      'calls': <String>[],
      'description': '测试版本与代次校验。',
    };

Uint8List archiveFor(Map<String, dynamic> manifest) {
  final archive = Archive()
    ..addFile(ArchiveFile.string('plugin.json', jsonEncode(manifest)));
  if (manifest['runtime'] == 'node-full') {
    archive.addFile(ArchiveFile.string('plugin.js', 'exports.providers = {};'));
  } else {
    archive.addFile(ArchiveFile.bytes('plugin.wasm', <int>[0, 97, 115, 109]));
  }
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}

void main() {
  test('清单解析拒绝非代次、非法版本、倒挂范围和代次下限', () {
    PluginManifest parse(Map<String, dynamic> changes) =>
        PluginManifest.parse({...baseManifest(), ...changes});
    Matcher invalid([String? code]) => throwsA(predicate<Object>((error) {
          if (error is! PluginMarketException) return false;
          return code == null || error.code == code;
        }, 'PluginMarketException(${code ?? 'any'})'));

    expect(parse(const {}).appEpoch, 1);
    expect(parse({'minAppVersion': '4.1.2'}).isHostCompatible('4.1.2'), isTrue);
    expect(() => parse({'minAppVersion': '4.1.1'}), invalid('manifest_version_invalid'));
    expect(() => parse({'maxAppVersion': '4.2.9'}), invalid('manifest_app_range_invalid'));
    expect(() => parse({'maxAppVersion': '4.3'}), invalid('manifest_version_invalid'));
    expect(() => parse({'maxAppVersion': 43}), invalid('manifest_version_invalid'));
    for (final epoch in <Object?>[0, 3, '1', 1.5, null]) {
      expect(() => parse({'appEpoch': epoch}), invalid('manifest_app_epoch_invalid'));
    }
    expect(parse({'appEpoch': 2, 'minAppVersion': '1.0.0'}).appEpoch, 2);
    expect(() => parse({'appEpoch': 2, 'minAppVersion': '4.3.0'}).hostCompatibilityError('4.3.0'), returnsNormally);
    expect(parse({'appEpoch': 2, 'minAppVersion': '4.3.0'}).isHostCompatible('4.3.0'), isFalse);
    expect(() => parse({'appEpoch': 2, 'minAppVersion': '4.3.0', 'appCompatibility': [{'appEpoch': 2, 'minAppVersion': '0.9.9'}]}), invalid('manifest_app_compatibility_invalid'));
    expect(() => parse({'appEpoch': 2, 'minAppVersion': '4.3.0', 'appCompatibility': <Object?>[]}), invalid('manifest_app_compatibility_invalid'));
    expect(() => parse({'appEpoch': 2, 'minAppVersion': '4.3.0', 'appCompatibility': [{'appEpoch': 2, 'minAppVersion': '1.0.0'}, {'appEpoch': 2, 'minAppVersion': '1.0.1'}]}), invalid('manifest_app_compatibility_invalid'));
    expect(() => parse({'appEpoch': 2, 'minAppVersion': '4.3.0', 'appCompatibility': [{'appEpoch': 2, 'minAppVersion': '1.0.0', 'extra': true}]}), invalid('manifest_app_compatibility_invalid'));
    expect(() => parse({'appEpoch': 2, 'minAppVersion': '4.3.0', 'appCompatibility': [{'appEpoch': 2, 'minAppVersion': '1.0.0', 'maxAppVersion': '0.9.9'}]}), invalid('manifest_app_compatibility_invalid'));
    expect(() => parse({'appEpoch': 2, 'minAppVersion': '4.3.0', 'appCompatibility': [{'appEpoch': 1, 'minAppVersion': '4.2.0'}, {'appEpoch': 2, 'minAppVersion': '1.0.0'}, {'appEpoch': 2, 'minAppVersion': '1.0.1'}]}), invalid('manifest_app_compatibility_invalid'));
  });

  test('宿主版本范围与多代兼容区间按内核规则判定', () {
    final ranged = PluginManifest.parse({
      ...baseManifest(),
      'minAppVersion': '4.3.0',
      'maxAppVersion': '4.5.0',
    });
    expect(ranged.hostCompatibilityError('4.2.9'), contains('过低'));
    expect(ranged.hostCompatibilityError('4.3.0'), isNull);
    expect(ranged.hostCompatibilityError('4.5.0'), isNull);
    expect(ranged.hostCompatibilityError('4.5.0.1'), contains('过高'));
    expect(ranged.hostCompatibilityError(''), contains('无法确定'));
    expect(ranged.hostCompatibilityError('bad'), contains('无法确定'));
    expect(ranged.hostCompatibilityError('4.4.0', appEpoch: 2), contains('代次 1'));

    final multi = PluginManifest.parse({
      ...baseManifest(),
      'appEpoch': 2,
      'minAppVersion': '4.3.0',
      'appCompatibility': [
        {'appEpoch': 1, 'minAppVersion': '4.2.0', 'maxAppVersion': '4.6.0'},
        {'appEpoch': 2, 'minAppVersion': '1.0.0', 'maxAppVersion': '1.2.0'},
      ],
    });
    expect(multi.isHostCompatible('4.2.0', appEpoch: 1), isTrue);
    expect(multi.isHostCompatible('4.2.0.1', appEpoch: 1), isTrue);
    expect(multi.isHostCompatible('4.1.9.9', appEpoch: 1), isFalse);
    expect(multi.isHostCompatible('4.6.0', appEpoch: 1), isTrue);
    expect(multi.isHostCompatible('4.6.1', appEpoch: 1), isFalse);
    expect(multi.isHostCompatible('1.2.0', appEpoch: 2), isTrue);
    expect(multi.isHostCompatible('1.2.1', appEpoch: 2), isFalse);
    expect(multi.isHostCompatible('1.0.0', appEpoch: 1), isFalse);
    expect(multi.isHostCompatible('4.5.0', appEpoch: 2), isFalse);
  });

  test('本地包、安装与启用入口都按当前宿主版本拒绝不兼容插件', () async {
    final root = await Directory.systemTemp.createTemp('whale-plugin-compat-');
    final service = PluginMarketService(rootDirectory: root.path);
    final package = archiveFor({
      ...baseManifest(),
      'minAppVersion': '4.3.0',
      'maxAppVersion': '4.3.5',
    });
    try {
      final file = File('${root.path}/compat-test.zip')
        ..writeAsBytesSync(package);
      expect(
          service.validatePackageFile(file.path, hostVersion: '4.3.0').manifest.id,
          'compat-test');
      expect(
          () => service.validatePackageFile(file.path, hostVersion: '4.3.6'),
          throwsA(isA<PluginMarketException>()
              .having((e) => e.code, 'code', 'app_version_incompatible')
              .having((e) => e.message, 'message', contains('过高'))));
      expect(
          () => service.validatePackageFile(file.path, hostVersion: '4.2.0'),
          throwsA(isA<PluginMarketException>()
              .having((e) => e.code, 'code', 'app_version_incompatible')));
    } finally {
      service.close();
      root.deleteSync(recursive: true);
    }
    final root2 = await Directory.systemTemp.createTemp('whale-plugin-install-');
    final market = PluginMarketService(
        rootDirectory: root2.path, hostVersion: '4.3.6');
    try {
      final bundle = market.validatePackage(package);
      await expectLater(
          market.install(bundle),
          throwsA(isA<PluginMarketException>()
              .having((e) => e.code, 'code', 'app_version_incompatible')));
      expect(await market.listInstalled(), isEmpty);
      await market.install(bundle, hostVersion: '4.3.0');
      await expectLater(
          market.enableForHost('compat-test', '4.3.6'),
          throwsA(isA<PluginMarketException>()
              .having((e) => e.code, 'code', 'app_version_incompatible')));
      final installed = (await market.listInstalled()).single;
      expect(installed.enabled, isFalse);
      expect(File('${installed.installDirectory}/grant.json').existsSync(),
          isFalse);
      await market.enableForHost('compat-test', '4.3.0');
      expect((await market.listInstalled()).single.enabled, isTrue);
    } finally {
      market.close();
      root2.deleteSync(recursive: true);
    }
  });

  test('发图与封面默认不授权，显式勾选后才进入 grant.approvedCalls', () async {
    final root = await Directory.systemTemp.createTemp('whale-plugin-grant-');
    final service = PluginMarketService(
        rootDirectory: root.path, hostVersion: '4.3.0');
    try {
      final manifest = {
        ...baseManifest(),
        'id': 'send-tools',
        'name': '发送权限测试',
        'level': 4,
        'runtime': 'node-full',
        'entry': 'plugin.js',
        'calls': [
          'message.send@1',
          'message.sendImage@1',
          'message.sendCover@1',
        ],
      };
      await service.install(service.validatePackage(archiveFor(manifest)));
      Future<List<dynamic>> grant() async {
        final installed = (await service.listInstalled()).single;
        return (jsonDecode(File('${installed.installDirectory}/grant.json')
                .readAsStringSync()) as Map<String, dynamic>)['approvedCalls']
            as List<dynamic>;
      }

      await service.enableForHost(
          'send-tools',
          '4.3.0',
          const PluginInstallPermissions(fullAccessApproved: true));
      expect(await grant(), ['message.send@1'],
          reason: '未显式选择时不能自动授予发图或语音封面');

      await service.enableForHost(
          'send-tools',
          '4.3.0',
          const PluginInstallPermissions(
            fullAccessApproved: true,
            approvedCalls: ['message.send@1', 'message.sendImage@1'],
          ));
      expect(await grant(), ['message.send@1', 'message.sendImage@1']);

      await service.enableForHost(
          'send-tools',
          '4.3.0',
          const PluginInstallPermissions(
            fullAccessApproved: true,
            approvedCalls: [
              'message.send@1',
              'message.sendImage@1',
              'message.sendCover@1',
            ],
          ));
      expect(await grant(),
          containsAll(['message.sendImage@1', 'message.sendCover@1']));

      await expectLater(
          service.enableForHost(
              'send-tools',
              '4.3.0',
              const PluginInstallPermissions(
                fullAccessApproved: true,
                approvedCalls: ['message.sendImage@1', 'messages.unknown@1'],
              )),
          throwsA(isA<PluginMarketException>()));
      expect(await service.listInstalled(), hasLength(1));
    } finally {
      service.close();
      root.deleteSync(recursive: true);
    }
  });
}
