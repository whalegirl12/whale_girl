import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/data/theme/theme_storage.dart';

Uint8List themePackage(String version) {
  final manifest = {
    'format': 'whale-plugin/1',
    'kind': 'theme',
    'id': 'download-theme',
    'name': 'Download theme',
    'author': 'Tests',
    'version': version,
    'minAppVersion': '4.9.0',
    'description': 'Download regression',
    'entry': 'theme.json',
    'runtime': 'theme-runtime'
  };
  final theme = {
    'schema': 1,
    'id': 'download-theme',
    'name': 'Download theme',
    'version': version,
    'permissions': ['storage'],
    'ui': {
      'layout': 'full',
      'engine': 'html',
      'entry': 'ui/index.html',
      'fallback': 'native',
      'assets': ['ui/style.css']
    }
  };
  final zip = Archive()
    ..addFile(ArchiveFile.string('plugin.json', jsonEncode(manifest)))
    ..addFile(ArchiveFile.string('theme.json', jsonEncode(theme)))
    ..addFile(ArchiveFile.string(
        'ui/index.html', '<html><body>$version</body></html>'))
    ..addFile(ArchiveFile.string('ui/style.css', 'body{}'));
  return Uint8List.fromList(ZipEncoder().encodeBytes(zip));
}

void main() {
  test('catalog transport upgrade failure preserves HTML theme and preferences',
      () async {
    final root = Directory.systemTemp.createTempSync('theme-market-download-');
    addTearDown(() => root.deleteSync(recursive: true));
    var version = '1.0.0';
    var corruptDownload = false;
    final requests = <String>[];
    final packages = {
      for (final value in ['1.0.0', '2.0.0']) value: themePackage(value),
    };
    late PluginMarketService service;
    final client = MockClient((request) async {
      requests.add(request.url.path);
      final bytes = packages[version]!;
      if (request.url.path.endsWith('/index-v5.json')) {
        final bundle = service.validatePackage(bytes);
        return http.Response(
            jsonEncode([
              {
                'manifest': bundle.manifest.raw,
                'package': {
                  'path': 'packages/download-theme-$version.zip',
                  'download':
                      'https://raw.githubusercontent.com/example/themes/main/packages/download-theme-$version.zip',
                  'sha256': sha256.convert(bytes).toString(),
                  'bytes': bytes.length
                },
              }
            ]),
            200);
      }
      return http.Response.bytes(
          corruptDownload ? List.filled(bytes.length, 0) : bytes, 200);
    });
    service = PluginMarketService(
        rootDirectory: root.path,
        client: client,
        catalogUrl:
            'https://raw.githubusercontent.com/example/themes/main/index-v5.json');
    addTearDown(service.close);
    final firstEntry = (await service.catalog(force: true)).single;
    final first =
        await service.install(await service.downloadPackage(firstEntry));
    expect(first.bundle.manifest.version, '1.0.0');
    final preferences = ThemeStorage(root.path, 'download-theme');
    await preferences.set('compact', true);
    version = '2.0.0';
    final updateEntry = (await service.catalog(force: true)).single;
    corruptDownload = true;
    await expectLater(service.downloadPackage(updateEntry),
        throwsA(isA<PluginMarketException>()));
    expect((await service.listInstalled()).single.bundle.manifest.version,
        '1.0.0');
    expect(await preferences.get('compact'), true);
    corruptDownload = false;
    final updated = await service.install(
        await service.downloadPackage(updateEntry),
        replaceExisting: true);
    expect(updated.bundle.manifest.version, '2.0.0');
    expect(await preferences.get('compact'), true);
    final restored = await service.rollbackTheme('download-theme');
    expect(restored.bundle.manifest.version, '1.0.0');
    expect(await preferences.get('compact'), true);
    expect(requests.where((path) => path.endsWith('/index-v5.json')),
        hasLength(2));
    expect(requests.any((path) => path.endsWith('download-theme-2.0.0.zip')),
        true);
  });
}
