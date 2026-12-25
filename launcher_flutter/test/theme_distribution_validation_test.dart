import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/data/theme/theme_storage.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';

Uint8List _package(String id, String layout, [String version = '1.0.0']) {
  final manifest = <String, dynamic>{
    'format': 'whale-plugin/1',
    'kind': 'theme',
    'id': id,
    'name': id,
    'author': 'Tests',
    'version': version,
    'minAppVersion': layout == 'full' ? '4.9.0' : '4.5.0',
    'description': 'Distribution validation',
    'entry': 'theme.json',
    'runtime': 'theme-runtime',
  };
  final ui = layout == 'full'
      ? <String, dynamic>{
          'layout': 'full',
          'engine': 'html',
          'entry': 'ui/full.html',
          'script': 'ui/app.js',
          'fallback': 'native',
          'assets': <String>[],
        }
      : layout == 'partial'
          ? <String, dynamic>{
              'surfaces': [
                {
                  'pages': ['settings'],
                  'engine': 'html',
                  'entry': 'ui/$layout.html',
                  'script': 'ui/app.js',
                  'mode': layout == 'light' ? 'overlay' : 'replace',
                }
              ],
            }
          : <String, dynamic>{};
  final theme = <String, dynamic>{
    'schema': 1,
    'id': id,
    'name': id,
    'version': version,
    'type': layout,
    'colors': {
      'accent': '#2456B8',
      'background': '#F4F6F8',
      'surface': '#FFFFFF',
      'text': '#19242F',
      'muted': '#536171',
      'border': '#CDD4DD',
      'field': '#FFFFFF',
    },
    'permissions': layout == 'light' ? <String>[] : ['storage'],
    'ui': ui,
  };
  final zip = Archive()
    ..addFile(ArchiveFile.string('plugin.json', jsonEncode(manifest)))
    ..addFile(ArchiveFile.string('theme.json', jsonEncode(theme)));
  if (layout != 'light') {
    zip
      ..addFile(ArchiveFile.string(
          'ui/$layout.html', '<html><body>$layout</body></html>'))
      ..addFile(ArchiveFile.string('ui/app.js', 'window.ready = true;'));
  }
  return Uint8List.fromList(ZipEncoder().encodeBytes(zip));
}

class _MappedHttpsClient extends http.BaseClient {
  _MappedHttpsClient(this.server);
  final HttpServer server;
  final http.Client inner = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final local = request.url.replace(
      scheme: 'http',
      host: '127.0.0.1',
      port: server.port,
    );
    final mapped = http.Request(request.method, local)
      ..followRedirects = request.followRedirects
      ..maxRedirects = request.maxRedirects
      ..persistentConnection = request.persistentConnection
      ..headers.addAll(request.headers);
    if (request is http.Request) mapped.bodyBytes = request.bodyBytes;
    return inner.send(mapped);
  }

  @override
  void close() => inner.close();
}

void main() {
  test(
      'trusted HTTPS catalog and package can be transported by a local HTTP server',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var version = '1.0.0';
    var corrupt = false;
    final packages = {
      '1.0.0': _package('local-http-theme', 'full', '1.0.0'),
      '2.0.0': _package('local-http-theme', 'full', '2.0.0'),
    };
    String catalog() {
      final bytes = packages[version]!;
      return jsonEncode([
        {
          'manifest': {
            'format': 'whale-plugin/1',
            'kind': 'theme',
            'id': 'local-http-theme',
            'name': 'local-http-theme',
            'author': 'Tests',
            'version': version,
            'minAppVersion': '4.9.0',
            'description': 'Distribution validation',
            'entry': 'theme.json',
            'runtime': 'theme-runtime',
          },
          'package': {
            'path': 'packages/local-http-theme-$version.zip',
            'download':
                'https://raw.githubusercontent.com/example/themes/main/packages/local-http-theme-$version.zip',
            'sha256': sha256.convert(bytes).toString(),
            'bytes': bytes.length,
          }
        }
      ]);
    }

    server.listen((request) async {
      if (request.uri.path.endsWith('/index-v5.json')) {
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(catalog());
      } else if (request.uri.path.endsWith('.zip')) {
        final bytes = packages[version]!;
        final responseBytes = corrupt ? Uint8List(bytes.length) : bytes;
        request.response
          ..statusCode = 200
          ..headers.contentLength = responseBytes.length
          ..add(responseBytes);
      } else {
        request.response.statusCode = 404;
      }
      await request.response.close();
    });
    final root = await Directory.systemTemp.createTemp('theme-http-');
    final client = _MappedHttpsClient(server);
    final service = PluginMarketService(
      rootDirectory: root.path,
      client: client,
      catalogUrl:
          'https://raw.githubusercontent.com/example/themes/main/index-v5.json',
    );
    try {
      final entry = (await service.catalog(force: true)).single;
      final installed =
          await service.install(await service.downloadPackage(entry));
      expect(installed.id, 'local-http-theme');
      expect(installed.bundle.manifest.version, '1.0.0');
      expect((await service.listInstalled()).single.id, 'local-http-theme');
      final prefs = ThemeStorage(root.path, 'local-http-theme');
      await prefs.set('compact', true);
      version = '2.0.0';
      final update = (await service.catalog(force: true)).single;
      corrupt = true;
      await expectLater(service.downloadPackage(update),
          throwsA(isA<PluginMarketException>()));
      expect((await service.listInstalled()).single.bundle.manifest.version,
          '1.0.0');
      expect(await prefs.get('compact'), true);
      corrupt = false;
      await service.install(await service.downloadPackage(update),
          replaceExisting: true);
      expect((await service.listInstalled()).single.bundle.manifest.version,
          '2.0.0');
      expect(await prefs.get('compact'), true);
      await service.rollbackTheme('local-http-theme');
      expect((await service.listInstalled()).single.bundle.manifest.version,
          '1.0.0');
      expect(await prefs.get('compact'), true);
    } finally {
      service.close();
      await server.close(force: true);
      await root.delete(recursive: true);
    }
  });

  test('light, partial and full layouts install, reopen, parse, and uninstall',
      () async {
    final root = await Directory.systemTemp.createTemp('theme-layouts-');
    final service = PluginMarketService(rootDirectory: root.path);
    PluginMarketService? reopened;
    try {
      final light = LauncherThemePackage.parse(
          utf8.encode(jsonEncode({
            'schema': 1,
            'id': 'layout-light-theme',
            'name': 'layout-light-theme',
            'type': 'light',
            'colors': {'accent': '#2456B8'},
          })),
          allowExecutable: true);
      expect(light.runtime, isEmpty);
      for (final layout in ['light', 'partial', 'full']) {
        if (layout == 'light') continue;
        final id = 'layout-$layout-theme';
        final bundle = service.validatePackage(_package(id, layout));
        await service.install(bundle);
      }
      reopened = PluginMarketService(rootDirectory: root.path);
      final installed = await reopened.listInstalled();
      expect(
          installed.map((item) => item.id),
          containsAll([
            'layout-partial-theme',
            'layout-full-theme',
          ]));
      for (final item in installed) {
        final package = LauncherThemePackage.parse(item.bundle.entryBytes,
            allowExecutable: true);
        final executable = LauncherExecutableTheme.parse(
          package: package,
          installDirectory: item.installDirectory,
          archiveFiles: {
            'plugin.json',
            item.manifest.entry,
            ...item.bundle.files.keys,
          },
          checkFiles: true,
        );
        expect(executable.surfaces, isNotEmpty, reason: item.id);
        if (item.id.endsWith('full-theme')) {
          expect(executable.fullSurface, isNotNull);
        } else {
          expect(executable.fullSurface, isNull);
        }
      }
      for (final item in installed) {
        await reopened.uninstall(item.id);
      }
      expect(await reopened.listInstalled(), isEmpty);
    } finally {
      reopened?.close();
      service.close();
      await root.delete(recursive: true);
    }
  });

  test('theme switching changes launcher state without lifecycle restart calls',
      () async {
    final root =
        await Directory.systemTemp.createTemp('theme-switch-lifecycle-');
    final controller =
        LauncherAppController(platform: LauncherPlatform(root.path));
    try {
      final market = controller.pluginMarket;
      final bundle =
          market.validatePackage(_package('light-switch', 'partial'));
      final installed = await market.install(bundle);
      await controller.applyThemePackage(
          'light-switch', installed.bundle.entryBytes,
          installDirectory: installed.installDirectory);
      expect(controller.activeThemePluginId, 'light-switch');
      expect(controller.starting, isFalse);
      expect(controller.shuttingDown, isFalse);
    } finally {
      controller.dispose();
      await root.delete(recursive: true);
    }
  });
}
