import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/plugins/plugin_market_category.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';

void main() {
  late Directory directory;
  late PluginMarketService service;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'whale-plugin-service-',
    );
    service = PluginMarketService(rootDirectory: directory.path);
  });

  tearDown(() async {
    service.close();
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  test('validates and installs a whitelisted plugin package', () async {
    final bytes = _pluginZip();
    final bundle = service.validatePackage(bytes);

    expect(bundle.manifest.id, 'test-tool');
    expect(bundle.manifest.level, 1);
    expect(bundle.manifest.entry, 'plugin.wasm');

    await service.install(bundle);
    var installed = await service.listInstalled();
    expect(installed, hasLength(1));
    expect(installed.single.enabled, isFalse);

    await service.enable('test-tool');
    installed = await service.listInstalled();
    expect(installed.single.enabled, isTrue);

    await service.saveSettings('test-tool', <String, dynamic>{'value': 3});
    expect(await service.readSettings('test-tool'), <String, dynamic>{
      'value': 3,
    });

    await service.disable('test-tool');
    installed = await service.listInstalled();
    expect(installed.single.enabled, isFalse);

    await service.uninstall('test-tool');
    expect(await service.listInstalled(), isEmpty);
  });

  test('an explicit empty permission selection grants no optional capability',
      () async {
    await service.install(service.validatePackage(_pluginZip()));
    await service.enable(
      'test-tool',
      const PluginInstallPermissions(
        approvedProviders: <String>[],
        approvedCalls: <String>[],
        approvedDataAccess: <String>[],
      ),
    );
    final installed = (await service.listInstalled()).single;
    final grant = jsonDecode(
        await File('${installed.installDirectory}/grant.json')
            .readAsString()) as Map<String, dynamic>;
    expect(grant['approvedProviders'], isEmpty);
    expect(grant['approvedCalls'], isEmpty);
    expect(grant['approvedDataAccess'], isEmpty);
  });

  test('lists residual plugin data directories without installed packages',
      () async {
    final pluginsRoot = '${directory.path}/data/plugins';
    Directory('$pluginsRoot/orphan-tool/data').createSync(recursive: true);
    Directory('$pluginsRoot/readme-cache').createSync(recursive: true);
    File('$pluginsRoot/readme-cache/cache.md').writeAsStringSync('cache');

    expect(service.residualPluginDataIds(), <String>['orphan-tool']);

    await service.install(service.validatePackage(_pluginZip()));
    expect(service.residualPluginDataIds(), <String>['orphan-tool']);

    await service.uninstall('test-tool');
    expect(
      service.residualPluginDataIds(),
      <String>['orphan-tool', 'test-tool'],
    );
  });

  test('rejects archive path traversal', () {
    final archive = Archive()
      ..addFile(ArchiveFile.string('plugin.json', _manifestJson()))
      ..addFile(ArchiveFile.bytes('plugin.wasm', <int>[0, 97, 115, 109]))
      ..addFile(ArchiveFile.string('../outside.txt', 'bad'));
    final bytes = ZipEncoder().encodeBytes(archive);

    expect(
      () => service.validatePackage(Uint8List.fromList(bytes)),
      throwsA(isA<PluginMarketException>()),
    );
  });

  test('rejects symbolic links in packages', () {
    final archive = Archive()
      ..addFile(ArchiveFile.string('plugin.json', _manifestJson()))
      ..addFile(ArchiveFile.bytes('plugin.wasm', <int>[0, 97, 115, 109]))
      ..addFile(ArchiveFile.symlink('link.wasm', 'plugin.wasm'));
    final bytes = ZipEncoder().encodeBytes(archive);

    expect(
      () => service.validatePackage(Uint8List.fromList(bytes)),
      throwsA(isA<PluginMarketException>()),
    );
  });

  test('parses market catalog and ignores malformed entries', () {
    final manifest = jsonDecode(_manifestJson()) as Map<String, dynamic>;
    final catalog = jsonEncode(<Object>[
      <String, dynamic>{
        'manifest': manifest,
        'manifestSha256': '1' * 64,
        'package': <String, dynamic>{
          'path': 'packages/test-tool-1.0.0.zip',
          'download':
              'https://raw.githubusercontent.com/example/repo/main/packages/test-tool-1.0.0.zip',
          'sha256': '2' * 64,
          'bytes': 1024,
        },
        'display': <String, dynamic>{
          'updatedAt': '2026-12-10T10:00:00+08:00',
          'category': 'memory',
        },
      },
      <String, dynamic>{'manifest': <String, dynamic>{}},
    ]);

    final entries = service.parseCatalog(
      Uint8List.fromList(utf8.encode(catalog)),
    );
    expect(entries, hasLength(1));
    expect(entries.single.id, 'test-tool');
    expect(entries.single.marketCategory, PluginMarketCategory.memory);
    expect(entries.single.manifest.raw.containsKey('category'), isFalse);
    expect(entries.single.packageBytes, 1024);
  });

  test('accepts standalone theme kind without a numeric level', () {
    final bundle = service.validatePackage(_executableThemeZip());
    expect(bundle.manifest.isTheme, isTrue);
    expect(bundle.manifest.levelLabel, '主题');
    expect(bundle.manifest.raw.containsKey('level'), isFalse);
    expect(bundle.manifest.raw['kind'], 'theme');
  });

  test('rejects old and level-disguised theme manifests', () {
    for (final level in <int>[0, 1]) {
      final legacy =
          jsonDecode(_executableThemeManifestJson()) as Map<String, dynamic>
            ..remove('kind')
            ..['level'] = level;
      expect(
        () => PluginManifest.parse(legacy),
        throwsA(isA<PluginMarketException>()),
      );
    }
    final disguised = jsonDecode(_executableThemeManifestJson())
        as Map<String, dynamic>
      ..['level'] = 1;
    expect(
      () => PluginManifest.parse(disguised),
      throwsA(isA<PluginMarketException>()),
    );
    for (final field in <String>[
      'settingsSchema',
      'dataAccess',
      'agentTools',
      'compat'
    ]) {
      final privileged = jsonDecode(_executableThemeManifestJson())
          as Map<String, dynamic>
        ..[field] = field == 'settingsSchema'
            ? <String, dynamic>{'type': 'object'}
            : <String>[];
      expect(
        () => PluginManifest.parse(privileged),
        throwsA(isA<PluginMarketException>()),
        reason: 'theme manifest must reject $field',
      );
    }
    final tooOld = jsonDecode(_executableThemeManifestJson())
        as Map<String, dynamic>
      ..['minAppVersion'] = '4.4.2';
    expect(
      () => PluginManifest.parse(tooOld),
      throwsA(isA<PluginMarketException>()),
    );
    final fractional = jsonDecode(_manifestJson()) as Map<String, dynamic>
      ..['level'] = 1.5;
    expect(
      () => PluginManifest.parse(fractional),
      throwsA(isA<PluginMarketException>()),
    );
  });

  test('executable theme installs assets and survives restart lifecycle',
      () async {
    final bundle = service.validatePackage(_executableThemeZip());
    expect(bundle.manifest.level, isNull);
    expect(bundle.manifest.isExecutableTheme, isTrue);
    expect(
        bundle.files.keys,
        containsAll(<String>[
          'ui/dashboard.json',
          'ui/dashboard.html',
          'ui/dashboard.js',
          'background/backdrop.png',
        ]));

    await service.install(bundle);
    final reopened = PluginMarketService(rootDirectory: directory.path);
    try {
      final listed = await reopened.listInstalled();
      expect(listed, isNotEmpty);
      final installed = listed.single;
      expect(installed.manifest.isExecutableTheme, isTrue);
      expect(installed.manifest.level, isNull);
      expect(
        File('${installed.installDirectory}/ui/dashboard.json').existsSync(),
        isTrue,
      );
      expect(
        File('${installed.installDirectory}/background/backdrop.png')
            .existsSync(),
        isTrue,
      );
      await reopened.enable(installed.id);
      expect((await reopened.listInstalled()).single.enabled, isFalse,
          reason: 'themes are activated through the theme store, not grants');
      await reopened.disable(installed.id);
      await reopened.uninstall(installed.id);
      expect(await reopened.listInstalled(), isEmpty);
      expect(
        File('${installed.installDirectory}/ui/dashboard.json').existsSync(),
        isFalse,
      );
    } finally {
      reopened.close();
    }
  });

  test('schema 1 full HTML theme retains declared assets after restart',
      () async {
    final archive = Archive()
      ..addFile(
        ArchiveFile.string('plugin.json',
            _executableThemeManifestJson(minAppVersion: '4.9.0')),
      )
      ..addFile(ArchiveFile.string('theme.json', _fullThemeJson()))
      ..addFile(ArchiveFile.string('ui/index.html', '<!doctype html>'))
      ..addFile(ArchiveFile.string('ui/theme.css', 'body { color: white; }'))
      ..addFile(
        ArchiveFile.string('ui/theme.js', 'document.title = "sample";'),
      )
      ..addFile(ArchiveFile.bytes('ui/logo.png', _pngBytes));
    final bundle = service.validatePackage(
      Uint8List.fromList(ZipEncoder().encodeBytes(archive)),
    );
    expect(
        bundle.files.keys,
        containsAll(<String>[
          'ui/index.html',
          'ui/theme.css',
          'ui/theme.js',
          'ui/logo.png',
        ]));

    await service.install(bundle);
    final reopened = PluginMarketService(rootDirectory: directory.path);
    try {
      final installed = (await reopened.listInstalled()).single;
      final theme = jsonDecode(
        await File('${installed.installDirectory}/theme.json').readAsString(),
      ) as Map<String, dynamic>;
      expect(theme['schema'], 1);
      for (final asset in <String>[
        'ui/index.html',
        'ui/theme.css',
        'ui/theme.js',
        'ui/logo.png',
      ]) {
        expect(
            File('${installed.installDirectory}/$asset').existsSync(), isTrue,
            reason: '$asset survives install and restart');
      }
      final executable = LauncherExecutableTheme.parse(
        package: LauncherThemePackage.parse(
          installed.bundle.entryBytes,
          allowExecutable: true,
        ),
        installDirectory: installed.installDirectory,
        archiveFiles: <String>{
          'plugin.json',
          installed.manifest.entry,
          ...installed.bundle.files.keys,
        },
        checkFiles: true,
      );
      expect(executable.fullSurface?.entry, 'ui/index.html');
      expect(executable.assets,
          <String>['ui/theme.css', 'ui/theme.js', 'ui/logo.png']);
    } finally {
      reopened.close();
    }
  });

  test('documented HTML full theme example passes package validation', () {
    final paths = <String>[
      'plugin.json',
      'theme.json',
      'ui/index.html',
      'ui/style.css',
      'ui/app.js',
      'ui/whale.svg',
    ];
    final archive = Archive();
    for (final path in paths) {
      final file = File('examples/html-full-theme/$path');
      archive.addFile(
          ArchiveFile(path, file.lengthSync(), file.readAsBytesSync()));
    }
    final bundle = service.validatePackage(
      Uint8List.fromList(ZipEncoder().encodeBytes(archive)),
    );
    expect(bundle.manifest.id, 'html-full-example');
    expect(bundle.manifest.isExecutableTheme, isTrue);
    expect(bundle.files.keys, containsAll(paths.skip(2)));
  });

  test('full HTML theme requires a 4.9.0 minimum host version', () {
    for (final minimum in ['4.5.0', '4.8.99', '4.9.0']) {
      final archive = Archive()
        ..addFile(ArchiveFile.string('plugin.json',
            _executableThemeManifestJson(minAppVersion: minimum)))
        ..addFile(ArchiveFile.string('theme.json', _fullThemeJson()))
        ..addFile(ArchiveFile.string('ui/index.html', '<html></html>'))
        ..addFile(ArchiveFile.string('ui/theme.css', 'body {}'))
        ..addFile(ArchiveFile.string('ui/theme.js', 'document.title="sample";'))
        ..addFile(ArchiveFile.bytes('ui/logo.png', _pngBytes));
      final bytes = Uint8List.fromList(ZipEncoder().encodeBytes(archive));
      if (minimum == '4.9.0') {
        expect(service.validatePackage(bytes).manifest.minAppVersion, minimum);
      } else {
        expect(
            () => service.validatePackage(bytes),
            throwsA(isA<PluginMarketException>().having(
                (error) => error.message, 'message', contains('4.9.0'))));
      }
    }
  });

  test('schema 1 full theme rejects missing and invalid declared assets', () {
    for (final archive in <Archive>[
      Archive()
        ..addFile(ArchiveFile.string('plugin.json',
            _executableThemeManifestJson(minAppVersion: '4.9.0')))
        ..addFile(ArchiveFile.string('theme.json', _fullThemeJson()))
        ..addFile(ArchiveFile.string('ui/index.html', '<html></html>'))
        ..addFile(ArchiveFile.string('ui/theme.css', 'body {}')),
      Archive()
        ..addFile(ArchiveFile.string('plugin.json',
            _executableThemeManifestJson(minAppVersion: '4.9.0')))
        ..addFile(ArchiveFile.string('theme.json', _fullThemeJson()))
        ..addFile(ArchiveFile.string('ui/index.html', '<html></html>'))
        ..addFile(ArchiveFile.bytes('ui/theme.css', <int>[0xff, 0xfe]))
        ..addFile(ArchiveFile.string('ui/theme.js', 'document.title="sample";'))
        ..addFile(ArchiveFile.bytes('ui/logo.png', _pngBytes)),
    ]) {
      expect(
        () => service.validatePackage(
          Uint8List.fromList(ZipEncoder().encodeBytes(archive)),
        ),
        throwsA(isA<PluginMarketException>()),
      );
    }
  });

  test('executable theme rejects undeclared archive files', () {
    final archive = Archive()
      ..addFile(
        ArchiveFile.string('plugin.json', _executableThemeManifestJson()),
      )
      ..addFile(ArchiveFile.string('theme.json', _executableThemeJson()))
      ..addFile(ArchiveFile.string('ui/dashboard.json', _widgetDocument()))
      ..addFile(ArchiveFile.string('ui/dashboard.html', '<html></html>'))
      ..addFile(ArchiveFile.string('ui/dashboard.js', 'document.title="x";'))
      ..addFile(ArchiveFile.bytes('background/backdrop.png', _pngBytes))
      ..addFile(ArchiveFile.string('ui/smuggled.js', 'alert(1)'));
    final bytes = Uint8List.fromList(ZipEncoder().encodeBytes(archive));
    expect(
      () => service.validatePackage(bytes),
      throwsA(isA<PluginMarketException>()),
    );
  });
}

Uint8List _pluginZip() {
  final archive = Archive()
    ..addFile(ArchiveFile.string('plugin.json', _manifestJson()))
    ..addFile(ArchiveFile.bytes('plugin.wasm', <int>[0, 97, 115, 109, 1, 0]));
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}

String _manifestJson() => const JsonEncoder.withIndent('  ').convert(
      <String, dynamic>{
        'format': 'whale-plugin/1',
        'level': 1,
        'id': 'test-tool',
        'name': '测试工具',
        'author': 'Codex',
        'version': '1.0.0',
        'minAppVersion': '4.3.0',
        'description': '测试插件包。',
        'entry': 'plugin.wasm',
        'runtime': 'wasm-restricted',
        'provides': <String, dynamic>{
          'tool.run@1': <String, dynamic>{
            'mode': 'tool',
            'scope': 'manual',
          },
        },
        'calls': <String>[],
      },
    );

Uint8List _executableThemeZip() {
  final archive = Archive()
    ..addFile(
      ArchiveFile.string('plugin.json', _executableThemeManifestJson()),
    )
    ..addFile(ArchiveFile.string('theme.json', _executableThemeJson()))
    ..addFile(ArchiveFile.string('ui/dashboard.json', _widgetDocument()))
    ..addFile(ArchiveFile.string('ui/dashboard.html', '<html></html>'))
    ..addFile(ArchiveFile.string('ui/dashboard.js', 'document.title="x";'))
    ..addFile(ArchiveFile.bytes('background/backdrop.png', _pngBytes));
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}

String _executableThemeManifestJson({String minAppVersion = '4.5.0'}) =>
    jsonEncode(<String, dynamic>{
      'format': 'whale-plugin/1',
      'kind': 'theme',
      'id': 'test-exec-theme',
      'name': '测试可执行主题',
      'author': 'Codex',
      'version': '1.0.0',
      'minAppVersion': minAppVersion,
      'description': '测试可执行主题。',
      'entry': 'theme.json',
      'runtime': 'theme-runtime',
      'provides': <String, dynamic>{},
      'calls': <String>[],
    });

String _executableThemeJson() => jsonEncode(<String, dynamic>{
      'schema': 1,
      'id': 'test-exec-theme',
      'name': '测试可执行主题',
      'colors': <String, dynamic>{
        'accent': '#86ADFF',
        'background': '#080C12',
        'surface': '#0F151E',
        'text': '#F4F7FA',
      },
      'background': <String, dynamic>{
        'image': 'background/backdrop.png',
        'fit': 'cover',
        'blur': 8,
        'opacity': 0.9,
      },
      'ui': <String, dynamic>{
        'surfaces': <Object>[
          <String, dynamic>{
            'pages': <String>['status', 'settings'],
            'engine': 'widget',
            'entry': 'ui/dashboard.json',
            'mode': 'replace',
          },
          <String, dynamic>{
            'page': 'diagnostics',
            'engine': 'html',
            'entry': 'ui/dashboard.html',
            'script': 'ui/dashboard.js',
            'mode': 'replace',
          },
        ],
      },
    });

String _fullThemeJson() => jsonEncode(<String, dynamic>{
      'schema': 1,
      'id': 'test-exec-theme',
      'name': 'Full HTML Theme',
      'ui': <String, dynamic>{
        'layout': 'full',
        'engine': 'html',
        'entry': 'ui/index.html',
        'fallback': 'native',
        'assets': <String>[
          'ui/theme.css',
          'ui/theme.js',
          'ui/logo.png',
        ],
      },
    });

String _widgetDocument() => jsonEncode(<String, dynamic>{
      'type': 'column',
      'children': <Object>[
        <String, dynamic>{'type': 'text', 'text': 'Custom theme'},
        <String, dynamic>{
          'type': 'button',
          'text': 'Settings',
          'page': 'settings',
        },
      ],
    });

final Uint8List _pngBytes = Uint8List.fromList(base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Wl2nQAAAABJRU5ErkJggg==',
));
