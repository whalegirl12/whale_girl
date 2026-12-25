import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';

Uint8List themeZip(String version) {
  final manifest = {
    'format': 'whale-plugin/1',
    'kind': 'theme',
    'id': 'rollback-theme',
    'name': 'Rollback',
    'author': 'Test',
    'version': version,
    'minAppVersion': '4.9.0',
    'description': 'Theme',
    'entry': 'theme.json',
    'runtime': 'theme-runtime',
    'provides': <String, dynamic>{},
    'calls': <String>[]
  };
  final theme = {
    'schema': 1,
    'id': 'rollback-theme',
    'name': 'Rollback',
    'version': version,
    'ui': {
      'layout': 'full',
      'engine': 'html',
      'entry': 'ui/index.html',
      'fallback': 'native',
      'assets': ['ui/style.css']
    }
  };
  final archive = Archive()
    ..addFile(ArchiveFile.string('plugin.json', jsonEncode(manifest)))
    ..addFile(ArchiveFile.string('theme.json', jsonEncode(theme)))
    ..addFile(ArchiveFile.string(
        'ui/index.html', '<html><body>$version</body></html>'))
    ..addFile(ArchiveFile.string('ui/style.css', '/* $version */'));
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}

void main() {
  late Directory root;
  late PluginMarketService service;
  setUp(() {
    root = Directory.systemTemp.createTempSync('theme-rollback-');
    service = PluginMarketService(rootDirectory: root.path);
  });
  tearDown(() {
    service.close();
    root.deleteSync(recursive: true);
  });

  test('updates keep old WebView resources and rollback survives restart',
      () async {
    final first =
        await service.install(service.validatePackage(themeZip('1.0.0')));
    final second = await service.install(
        service.validatePackage(themeZip('2.0.0')),
        replaceExisting: true);
    expect(first.installDirectory, isNot(second.installDirectory));
    expect(
        File(p.join(first.installDirectory, 'ui/index.html'))
            .readAsStringSync(),
        contains('1.0.0'));
    final reopened = PluginMarketService(rootDirectory: root.path);
    addTearDown(reopened.close);
    expect((await reopened.listInstalled()).single.installDirectory,
        second.installDirectory);
    final rollback = await reopened.rollbackTheme('rollback-theme');
    expect(rollback.manifest.version, '1.0.0');
    expect(rollback.installDirectory, first.installDirectory);
    expect((await reopened.rollbackTheme('rollback-theme')).manifest.version,
        '2.0.0');
  });

  test('failed ZIP commit preserves current package and resources', () async {
    final first =
        await service.install(service.validatePackage(themeZip('1.0.0')));
    Directory(p.join(service.pluginsRoot, 'rollback-theme.zip.theme-pending'))
        .createSync();
    await expectLater(
        service.install(service.validatePackage(themeZip('2.0.0')),
            replaceExisting: true),
        throwsA(isA<FileSystemException>()));
    expect((await service.listInstalled()).single.manifest.version, '1.0.0');
    expect(
        File(p.join(first.installDirectory, 'ui/index.html'))
            .readAsStringSync(),
        contains('1.0.0'));
  });

  test('interrupted pointer rename recovers previous committed ZIP', () async {
    await service.install(service.validatePackage(themeZip('1.0.0')));
    final zip = File(p.join(service.pluginsRoot, 'rollback-theme.zip'));
    zip.renameSync('${zip.path}.theme-backup');
    expect((await service.listInstalled()).single.manifest.version, '1.0.0');
    expect(zip.existsSync(), isTrue);
  });

  test('corrupt stored version is rejected instead of silently reused',
      () async {
    final first =
        await service.install(service.validatePackage(themeZip('1.0.0')));
    await service.install(service.validatePackage(themeZip('2.0.0')),
        replaceExisting: true);
    File(p.join(first.installDirectory, 'ui/style.css'))
        .writeAsStringSync('tampered');
    await expectLater(service.rollbackTheme('rollback-theme'),
        throwsA(isA<PluginMarketException>()));
    expect((await service.listInstalled()).single.manifest.version, '2.0.0');
  });

  test('legacy flat layout remains readable and update preserves its resources',
      () async {
    final bundle = service.validatePackage(themeZip('1.0.0'));
    final directory = Directory(p.join(service.pluginsRoot, 'rollback-theme'))
      ..createSync(recursive: true);
    File(p.join(service.pluginsRoot, 'rollback-theme.zip'))
        .writeAsBytesSync(bundle.archiveBytes);
    final files = {
      'plugin.json': bundle.manifestBytes,
      'theme.json': bundle.entryBytes,
      ...bundle.files
    };
    for (final entry in files.entries) {
      final file = File(p.join(directory.path, entry.key));
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(entry.value);
    }
    expect((await service.listInstalled()).single.installDirectory,
        directory.path);
    await service.install(service.validatePackage(themeZip('2.0.0')),
        replaceExisting: true);
    expect(File(p.join(directory.path, 'ui/index.html')).readAsStringSync(),
        contains('1.0.0'));
    await service.rollbackTheme('rollback-theme');
    expect((await service.listInstalled()).single.manifest.version, '1.0.0');
  });
  test(
      'uninstall clears version resources and preserves separate theme storage',
      () async {
    final storage =
        File(p.join(root.path, 'data', 'theme-storage', 'rollback-theme.json'));
    storage.parent.createSync(recursive: true);
    storage.writeAsStringSync('{"accent":"blue"}');
    final first =
        await service.install(service.validatePackage(themeZip('1.0.0')));
    await service.install(service.validatePackage(themeZip('2.0.0')),
        replaceExisting: true);
    await service.uninstall('rollback-theme');
    expect(await service.listInstalled(), isEmpty);
    expect(Directory(first.installDirectory).existsSync(), isFalse);
    expect(
        File(p.join(service.pluginsRoot, 'rollback-theme.previous.zip'))
            .existsSync(),
        isFalse);
    expect(storage.readAsStringSync(), contains('blue'));
  });

  test('first install has no rollback and remains installed after refusal',
      () async {
    await service.install(service.validatePackage(themeZip('1.0.0')));
    await expectLater(service.rollbackTheme('rollback-theme'),
        throwsA(isA<PluginMarketException>()));
    expect((await service.listInstalled()).single.manifest.version, '1.0.0');
  });
}
