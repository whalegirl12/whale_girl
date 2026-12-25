import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/plugins_page.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

import 'launcher_regressions_test.dart' show themed;

const id = 'context-notes';
const author = 'Xiaokun2233';
const host = '4.6.0';
const downloadUrl =
    'https://cdn.jsdelivr.net/gh/example/market@main/packages/context-notes-2.0.0.zip';

String digest(List<int> bytes) => sha256.convert(bytes).toString();

PluginCatalogEntry _listing(
    PluginManifest manifest, Map<String, Uint8List> packages) {
  final manifestBytes = utf8.encode(jsonEncode(manifest.raw));
  final bytes = ZipEncoder().encodeBytes(Archive()
    ..addFile(ArchiveFile.bytes('plugin.json', manifestBytes))
    ..addFile(ArchiveFile.bytes('plugin.wasm', [0, 97, 115, 109, 1, 0, 0, 0])));
  final path = 'packages/${manifest.id}-${manifest.version}.zip';
  final url = 'https://cdn.jsdelivr.net/gh/example/market@main/$path';
  packages[url] = bytes;
  return PluginCatalogEntry(
      manifest: manifest,
      manifestSha256: digest(manifestBytes),
      packagePath: path,
      downloadUrl: url,
      packageSha256: digest(bytes),
      packageBytes: bytes.length,
      updatedAt: '',
      readme: null,
      discussionIssue: 0);
}

class _TestMarket extends PluginMarketService {
  _TestMarket({required super.rootDirectory, super.client});
  final entries = <PluginCatalogEntry>[];

  @override
  Future<List<PluginCatalogEntry>> catalog({bool force = false}) async =>
      entries;
  @override
  Future<List<PersonaCatalogEntry>> personaCatalog(
          {bool force = false}) async =>
      [];
  @override
  Future<List<PersonaCatalogEntry>> installedPersonas() async => [];
  @override
  Future<Map<String, MarketFavorite>> favorites(Iterable<String> ids) async =>
      {};
  @override
  Future<Map<int, int>> feedback() async => {};
}

class _Controller extends LauncherAppController {
  _Controller(
      {required super.platform,
      required super.pluginMarket,
      super.api,
      super.initialVersion});

  @override
  Future<bool> disclaimerAcknowledged() async => true;
}

void main() {
  late Directory root;
  late Directory plugins;
  late Directory backups;
  late Directory live;
  late File oldZip;
  late Uint8List original;
  late _TestMarket service;
  late PluginCatalogEntry candidate;
  late Uint8List download;
  late Map<String, Uint8List> packages;
  late bool offline;
  late int requests;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('whale-legacy-upgrade-');
    plugins = Directory(p.join(root.path, 'data', 'plugins'))
      ..createSync(recursive: true);
    backups =
        Directory(p.join(root.path, 'data', 'backups', 'plugin-pre-protocol'));
    live = Directory(p.join(plugins.path, id))..createSync();
    oldZip = File(p.join(plugins.path, '$id.zip'));
    original = File(p.join('..', 'tests', 'fixtures', 'legacy-packages',
            'context-notes-1.2.1.zip'))
        .readAsBytesSync();
    oldZip.writeAsBytesSync(original);
    offline = false;
    requests = 0;
    packages = {};
    service = _TestMarket(
      rootDirectory: root.path,
      client: MockClient((request) async {
        requests++;
        if (offline) throw http.ClientException('offline');
        final bytes = packages[request.url.toString()];
        return bytes == null
            ? http.Response('Not found', 404)
            : http.Response.bytes(bytes, 200);
      }),
    );
    final manifest = PluginManifest.parse({
      'format': 'whale-plugin/1',
      'id': id,
      'name': 'Context notes',
      'author': author,
      'version': '2.0.0',
      'level': 1,
      'entry': 'plugin.wasm',
      'runtime': 'wasm-restricted',
      'minAppVersion': '4.3.0',
      'provides': {
        'tool.run@1': {'mode': 'tool', 'scope': 'manual'}
      },
      'calls': <String>[],
      'settingsSchema': {
        'type': 'object',
        'properties': {
          'enabled': {'type': 'boolean'},
          'count': {'type': 'integer'},
          'key': {'type': 'string', 'format': 'secret'},
          'apiToken': {'type': 'string'},
        },
      },
    });
    candidate = _listing(manifest, packages);
    download = packages[downloadUrl]!;
    service.entries.add(candidate);
  });

  tearDown(() async {
    service.close();
    await root.delete(recursive: true);
  });

  Future<LegacyPluginUpgrade> preview() async => service.previewLegacyUpgrade(
      (await service.listLegacyInstalled()).single, candidate, host);

  for (final withFailures in [false, true]) {
    testWidgets(
        'narrow installed view confirms all upgrades once (failures: $withFailures)',
        (tester) async {
      tester.view.physicalSize = const Size(390, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = _Controller(
        platform: LauncherPlatform(root.path),
        pluginMarket: service,
        initialVersion: host,
        api: LauncherApi(
            client: MockClient((_) async => http.Response(
                '{"ok":true,"features":[{"key":"plugins","value":true}]}',
                200))),
      );
      addTearDown(controller.dispose);
      final settings = File(p.join(live.path, 'settings.json'))
        ..writeAsStringSync('{"enabled":true,"count":"outdated"}');
      File addOld(String pluginId) {
        final fixture = File(p.join('..', 'tests', 'fixtures',
            'legacy-packages', '$pluginId-1.0.0.zip'));
        return fixture.copySync(p.join(plugins.path, '$pluginId.zip'));
      }

      PluginCatalogEntry addListing(String pluginId, String name) {
        final entry = _listing(
            PluginManifest.parse({
              ...candidate.manifest.raw,
              'id': pluginId,
              'name': name,
              'author': 'Banan1cee',
            }),
            packages);
        service.entries.add(entry);
        return entry;
      }

      final secondZip = addOld('text-counter');
      final secondOriginal = secondZip.readAsBytesSync();
      final second = addListing('text-counter', 'Text counter');
      final failedZip = withFailures ? addOld('daily-digest') : null;
      final failedOriginal = failedZip?.readAsBytesSync();
      if (withFailures) {
        packages.remove(addListing('daily-digest', 'Daily digest').downloadUrl);
      }
      Future<void> waitFor(Finder target) async {
        for (var attempts = 0;
            // Windows CI can keep the installed page in its refresh state for
            // over a second; wait for the action to become enabled before tapping.
            attempts < 100 && target.evaluate().isEmpty;
            attempts++) {
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)));
          await tester.pump(const Duration(milliseconds: 30));
        }
        expect(target, findsOneWidget,
            reason: tester
                .widgetList<Text>(find.byType(Text))
                .map((text) => text.data ?? text.textSpan?.toPlainText())
                .join(' | '));
        await tester.pump(const Duration(milliseconds: 220));
      }

      await tester.pumpWidget(themed(PluginsPage(controller: controller)));
      await waitFor(find.text('Context notes'));
      await tester.tap(find.text('已安装').first);
      final button = find.descendant(
        of: find.byWidgetPredicate(
            (widget) => widget is LauncherButton && widget.onPressed != null),
        matching: find.text('预览全部升级'),
      );
      await waitFor(button);
      expect(find.text('预览升级'), findsNothing);
      await tester.enterText(find.byType(TextField), id);
      await tester.pump();
      expect(find.text('text-counter'), findsNothing);
      await tester.ensureVisible(button);
      final confirm = find.text('备份并全部升级');
      Future<void> openPreview() async {
        await tester.runAsync(() async {
          await tester.tap(button);
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await waitFor(confirm);
      }

      await openPreview();
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.textContaining('本次将升级 2 个插件', findRichText: true),
          findsOneWidget);
      expect(
          find.textContaining('Text counter · Banan1cee', findRichText: true),
          findsOneWidget);
      if (withFailures) {
        expect(find.textContaining('Daily digest', findRichText: true),
            findsOneWidget);
      }
      expect(find.textContaining('将保留的设置：enabled', findRichText: true),
          findsOneWidget);
      expect(find.textContaining('需重新配置：count', findRichText: true),
          findsOneWidget);
      expect(backups.existsSync(), isFalse);
      await tester.tap(find.text('取消').last);
      await waitFor(find.text('已取消插件升级。'));
      expect(oldZip.readAsBytesSync(), original);
      expect(secondZip.readAsBytesSync(), secondOriginal);
      expect(backups.existsSync(), isFalse);

      await openPreview();
      if (withFailures) {
        settings.writeAsStringSync('{"enabled":false}');
      }
      await tester.runAsync(() async {
        await tester.tap(confirm);
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await waitFor(
          find.text(withFailures ? '已升级 1 个插件，2 个未升级。' : '已升级 2 个插件。'));
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('Text counter：已升级，等待重新授权。'), findsOneWidget);
      expect(oldZip.readAsBytesSync(), withFailures ? original : download);
      expect(secondZip.readAsBytesSync(), packages[second.downloadUrl]);
      if (withFailures) {
        expect(find.text('Context notes：旧设置已变化，请重新预览。'), findsOneWidget);
        expect(settings.readAsStringSync(), '{"enabled":false}');
        expect(failedZip!.readAsBytesSync(), failedOriginal);
      }
      expect(File(p.join(live.path, 'grant.json')).existsSync(), isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  test('recognizes historical installed archive while preserving unknown files',
      () async {
    final damaged = File(p.join(plugins.path, 'damaged.zip'))
      ..writeAsStringSync('invalid archive');
    final found = await service.listLegacyInstalled();
    expect(found.map((old) => old.id), [id, 'damaged']);
    expect(found.first.recognized, isTrue);
    expect(found.first.author, author);
    expect(found.first.version, '1.2.1');
    expect(found.last.recognized, isFalse);
    expect(
        service.legacyUpgradeCandidate(found.last, [candidate], host), isNull);
    expect(service.legacyUpgradeCandidate(found.first, [], host), isNull);
    expect(service.legacyUpgradeCandidate(found.first, [candidate], '4.2.1'),
        isNull);
    expect(
        service.legacyUpgradeCandidate(
            found.first,
            [
              _candidate(candidate, {
                ...candidate.manifest.raw,
                'maxAppVersion': '4.5.9',
              })
            ],
            host),
        isNull);
    expect(
        service.legacyUpgradeCandidate(
            found.first,
            [
              _candidate(candidate, {
                ...candidate.manifest.raw,
                'appEpoch': 2,
              })
            ],
            host),
        isNull);
    expect(
        service.legacyUpgradeCandidate(
            found.first,
            [
              _candidate(candidate, {
                ...candidate.manifest.raw,
                'appCompatibility': [
                  {'appEpoch': 1, 'minAppVersion': '4.1.2'},
                  {'appEpoch': 2, 'minAppVersion': '1.0.0'}
                ]
              })
            ],
            host),
        isNotNull);
    final other = PluginCatalogEntry(
      manifest: PluginManifest.parse(
          {...candidate.manifest.raw, 'author': 'Different'}),
      manifestSha256: candidate.manifestSha256,
      packagePath: candidate.packagePath,
      downloadUrl: downloadUrl,
      packageSha256: candidate.packageSha256,
      packageBytes: candidate.packageBytes,
      updatedAt: '',
      readme: null,
      discussionIssue: 0,
    );
    expect(service.legacyUpgradeCandidate(found.first, [other], host), isNull);
    expect(requests, 0);
    expect(damaged.readAsStringSync(), 'invalid archive');
    expect(oldZip.readAsBytesSync(), original);
  });

  test('previews and migrates only compatible settings and archives old data',
      () async {
    final savedSettings = jsonEncode({
      'enabled': true,
      'count': 'old',
      'key': 'fixture-value',
      'apiToken': 'fixture-token',
      'removed': [1]
    });
    final settings = File(p.join(plugins.path, '$id.flow-settings.json'))
      ..writeAsStringSync(savedSettings);
    File(p.join(live.path, 'grant.json')).writeAsStringSync('old grant');
    File(p.join(live.path, 'runtime-state'))
        .writeAsStringSync('old runtime data');
    final plan = await preview();
    expect(plan.importedFields, ['enabled']);
    expect(plan.manualFields, ['count', 'key', 'apiToken', 'removed']);
    expect(oldZip.readAsBytesSync(), original);
    expect(backups.existsSync(), isFalse);
    await expectLater(
        service.install(service.validatePackage(download),
            replaceExisting: true),
        throwsA(isA<PluginMarketException>()));

    await service.applyLegacyUpgrade(plan);

    expect(await service.listLegacyInstalled(), isEmpty);
    final installed = (await service.listInstalled()).single;
    expect(installed.manifest.version, '2.0.0');
    expect(installed.enabled, isFalse);
    expect(File(p.join(live.path, 'grant.json')).existsSync(), isFalse);
    expect(await service.readSettings(id), {'enabled': true});
    expect(settings.readAsStringSync(), savedSettings);
    final saved = backups.listSync().whereType<Directory>().single;
    expect(
        File(p.join(saved.path, 'old-install', 'runtime-state'))
            .readAsStringSync(),
        'old runtime data');
    final archive = ZipDecoder().decodeBytes(
        File(p.join(saved.path, 'backup.zip')).readAsBytesSync(),
        verify: true);
    expect(archive.findFile('$id.zip')!.content, original);
    expect(utf8.decode(archive.findFile('$id.flow-settings.json')!.content),
        savedSettings);
    await expectLater(service.applyLegacyUpgrade(plan),
        throwsA(isA<PluginMarketException>()));
    expect(backups.listSync().whereType<Directory>(), hasLength(1));
    expect(oldZip.readAsBytesSync(), download);
  });

  test('offline, altered download and unwritable backup leave original alone',
      () async {
    offline = true;
    await expectLater(preview(), throwsA(isA<Exception>()));
    offline = false;
    packages[downloadUrl] = Uint8List.fromList(download)..[0] = 0;
    await expectLater(preview(), throwsA(isA<PluginMarketException>()));
    packages[downloadUrl] = download;
    final plan = await preview();
    File(backups.parent.path).writeAsStringSync('blocking backup directory');
    await expectLater(service.applyLegacyUpgrade(plan),
        throwsA(isA<PluginMarketException>()));
    expect(oldZip.readAsBytesSync(), original);
    expect(live.existsSync(), isTrue);
    expect(await service.listInstalled(), isEmpty);
  });

  test('changes after preview require a new confirmation', () async {
    final plan = await preview();
    File(p.join(live.path, 'settings.json'))
        .writeAsStringSync('{"enabled":false}');
    await expectLater(service.applyLegacyUpgrade(plan),
        throwsA(isA<PluginMarketException>()));
    expect(oldZip.readAsBytesSync(), original);
    final refreshed = await preview();
    await service.applyLegacyUpgrade(refreshed);
    expect(await service.readSettings(id), {'enabled': false});
  });

  test('invalid settings stay in backup and install without imported settings',
      () async {
    File(p.join(live.path, 'settings.json')).writeAsStringSync('{ not valid');
    final plan = await preview();
    expect(plan.unreadableSettings, isTrue);
    await service.applyLegacyUpgrade(plan);
    expect(await service.readSettings(id), isEmpty);
    final saved = backups.listSync().whereType<Directory>().single;
    final archive = ZipDecoder()
        .decodeBytes(File(p.join(saved.path, 'backup.zip')).readAsBytesSync());
    expect(utf8.decode(archive.findFile('$id/settings.json')!.content),
        '{ not valid');
  });

  for (final stage in [
    'old package moved',
    'old directory moved',
    'new directory moved',
    'published'
  ]) {
    test('refresh recovers interruption after $stage', () async {
      final manifestFile = File(p.join(live.path, 'plugin.json'))
        ..writeAsStringSync('original manifest');
      final pending = Directory(p.join(backups.path, 'pending-$id'))
        ..createSync(recursive: true);
      final stageDir = Directory(p.join(pending.path, 'new-install'))
        ..createSync();
      final manifestBytes = utf8.encode(jsonEncode(candidate.manifest.raw));
      File(p.join(stageDir.path, 'plugin.json'))
          .writeAsBytesSync(manifestBytes);
      final bundle = service.validatePackage(download);
      File(p.join(stageDir.path, bundle.manifest.entry))
          .writeAsBytesSync(bundle.entryBytes);
      final stagedZip = File(p.join(pending.path, 'new.zip'))
        ..writeAsBytesSync(download);
      File(p.join(pending.path, 'receipt.json')).writeAsStringSync(jsonEncode({
        'original': digest(original),
        'package': digest(download),
        'manifest': digest(manifestBytes),
        'folder': true,
        'backup': 'upgrade-$id-test',
      }));
      oldZip.renameSync(p.join(pending.path, 'old.zip'));
      if (stage != 'old package moved') {
        live.renameSync(p.join(pending.path, 'old-install'));
      }
      if (stage == 'new directory moved' || stage == 'published') {
        stageDir.renameSync(live.path);
      }
      if (stage == 'published') stagedZip.renameSync(oldZip.path);

      final installed = await service.listInstalled();

      expect(pending.existsSync(), isFalse);
      if (stage == 'published') {
        expect(installed.single.enabled, isFalse);
        expect(oldZip.readAsBytesSync(), download);
      } else {
        expect(installed, isEmpty);
        expect(oldZip.readAsBytesSync(), original);
        expect(manifestFile.readAsStringSync(), 'original manifest');
      }
    });
  }
}

PluginCatalogEntry _candidate(
    PluginCatalogEntry original, Map<String, dynamic> manifest) {
  final bytes = utf8.encode(jsonEncode(manifest));
  return PluginCatalogEntry(
    manifest: PluginManifest.parse(manifest),
    manifestSha256: digest(bytes),
    packagePath: original.packagePath,
    downloadUrl: original.downloadUrl,
    packageSha256: original.packageSha256,
    packageBytes: original.packageBytes,
    updatedAt: '',
    readme: null,
    discussionIssue: 0,
  );
}
