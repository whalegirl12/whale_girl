import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/data/theme/theme_storage.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/themes_page.dart';
import 'package:whale_launcher/ui/pages/theme_application_flow.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

Widget _fixture(Widget child) => LauncherTheme(
      colors: LauncherColors.dark(),
      config: const LauncherUiConfig(),
      child: MaterialApp(home: Scaffold(body: child)),
    );

Future<void> _settleStorage(WidgetTester tester) async {
  await tester.pumpAndSettle();
}

class _MemoryThemeStorage extends ThemeStorage {
  _MemoryThemeStorage(super.dataDirectory, super.themeId);
  final values = <String, Object?>{};

  @override
  Future<Object?> get(String key) async => values[key];

  @override
  Future<bool> setAll(Map<String, Object?> next) async {
    values.addAll(next);
    return true;
  }
}

class _TestController extends LauncherAppController {
  _TestController(String root)
      : super(
          platform: LauncherPlatform(root),
          pluginMarket: PluginMarketService(rootDirectory: root),
        );
  final stores = <String, ThemeStorage>{};

  @override
  ThemeStorage storageForTheme(String id) =>
      stores.putIfAbsent(id, () => _MemoryThemeStorage('', id));
}

InstalledPlugin _theme(
  String id,
  String name, {
  List<Map<String, Object?>> settings = const [],
  List<int>? preview,
  String version = '1.0.0',
}) {
  final manifest = PluginManifest.parse({
    'format': 'whale-plugin/1',
    'kind': 'theme',
    'id': id,
    'name': 'manifest $name',
    'author': 'Test',
    'version': version,
    'minAppVersion': '4.9.0',
    'runtime': 'theme-runtime',
    'entry': 'theme.json',
    'provides': <String, Object?>{},
    'calls': <String>[],
  });
  final entry = Uint8List.fromList(utf8.encode(jsonEncode({
    'schema': 1,
    'id': id,
    'name': name,
    'version': version,
    'settings': settings,
    if (preview != null) 'preview': 'ui/preview.png',
    'ui': {
      'layout': 'full',
      'engine': 'html',
      'entry': 'ui/index.html',
      'fallback': 'native',
      'assets': <String>[if (preview != null) 'ui/preview.png'],
    },
  })));
  final bundle = PluginPackageBundle(
    archiveBytes: Uint8List(0),
    manifestBytes: Uint8List(0),
    entryBytes: entry,
    manifest: manifest,
    packageSha256: '0' * 64,
    manifestSha256: '0' * 64,
    entrySha256: sha256.convert(entry).toString(),
    files: {if (preview != null) 'ui/preview.png': Uint8List.fromList(preview)},
  );
  return InstalledPlugin(
    manifest: manifest,
    bundle: bundle,
    enabled: true,
    installDirectory: '',
  );
}

({Directory root, LauncherAppController controller}) _controller() {
  final root = Directory.systemTemp.createTempSync('themes-page-');
  final controller = _TestController(root.path);
  return (root: root, controller: controller);
}

void main() {
  testWidgets('revisiting cached manager shows newly imported theme',
      (tester) async {
    final harness = _controller();
    addTearDown(() {
      harness.controller.dispose();
      harness.root.deleteSync(recursive: true);
    });
    final items = <InstalledPlugin>[];
    harness.controller.selectPage(LauncherPage.themes);
    await tester.pumpWidget(_fixture(ThemesPage(
        controller: harness.controller,
        loadInstalledThemes: () async => items)));
    await tester.pumpAndSettle();
    harness.controller.selectPage(LauncherPage.plugins);
    await tester.pump();
    items.add(_theme('fresh-theme', 'Fresh'));
    harness.controller.selectPage(LauncherPage.themes);
    await tester.pumpAndSettle();
    expect(find.text('Fresh'), findsOneWidget);
  });
  testWidgets('installed themes sort by theme title regardless of input order',
      (tester) async {
    final harness = _controller();
    addTearDown(() async {
      harness.controller.dispose();
      harness.controller.pluginMarket.close();
      harness.root.deleteSync(recursive: true);
    });
    final items = [_theme('z-theme', 'Zebra'), _theme('a-theme', 'Alpha')];
    await tester.pumpWidget(_fixture(ThemesPage(
      controller: harness.controller,
      loadInstalledThemes: () async => items,
    )));
    await tester.pump(const Duration(milliseconds: 100));

    final alphaTop = tester.getTopLeft(find.text('Alpha')).dy;
    final zebraTop = tester.getTopLeft(find.text('Zebra')).dy;
    expect(alphaTop, lessThan(zebraTop));
  });

  testWidgets('theme list read failure offers retry and recovers',
      (tester) async {
    final harness = _controller();
    addTearDown(() async {
      harness.controller.dispose();
      harness.controller.pluginMarket.close();
      harness.root.deleteSync(recursive: true);
    });
    var reads = 0;
    await tester.pumpWidget(_fixture(ThemesPage(
      controller: harness.controller,
      loadInstalledThemes: () async {
        if (++reads == 1) throw StateError('temporary read failure');
        return const [];
      },
    )));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('读取已安装主题失败'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(reads, 2);
    expect(find.textContaining('还没有安装主题'), findsOneWidget);
  });

  testWidgets('refresh replaces same id theme and reloads changed settings',
      (tester) async {
    final harness = _controller();
    addTearDown(() async {
      harness.controller.dispose();
      harness.controller.pluginMarket.close();
      harness.root.deleteSync(recursive: true);
    });
    var item = _theme('updated-theme', 'Before', settings: [
      {'key': 'effect', 'label': '动画', 'type': 'boolean', 'default': true},
    ]);
    await tester.pumpWidget(_fixture(ThemesPage(
      controller: harness.controller,
      loadInstalledThemes: () async => [item],
    )));
    await _settleStorage(tester);
    expect(find.byType(SwitchListTile), findsOneWidget);
    item = _theme('updated-theme', 'After', version: '1.1.0', settings: [
      {
        'key': 'effect',
        'label': '动画强度',
        'type': 'number',
        'default': 0.5,
        'min': 0,
        'max': 1,
      },
    ]);
    await tester.tap(find.byTooltip('刷新已安装主题'));
    await _settleStorage(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Before'), findsNothing);
    expect(find.text('After'), findsOneWidget);
    expect(find.text('updated-theme · v1.1.0'), findsOneWidget);
    expect(find.text('动画强度 · 0.50'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(find.byType(Slider), findsOneWidget);
  });

  testWidgets('refresh reorders themes and keeps settings with their theme',
      (tester) async {
    final harness = _controller();
    addTearDown(() async {
      harness.controller.dispose();
      harness.controller.pluginMarket.close();
      harness.root.deleteSync(recursive: true);
    });
    final zebra = _theme('z-theme', 'Zebra', settings: [
      {
        'key': 'enabled',
        'label': 'Zebra effect',
        'type': 'boolean',
        'default': true
      },
    ]);
    var items = [zebra];
    final refreshed = Completer<List<InstalledPlugin>>();
    var reads = 0;
    await tester.pumpWidget(_fixture(ThemesPage(
      controller: harness.controller,
      loadInstalledThemes: () async => ++reads == 1 ? items : refreshed.future,
    )));
    await _settleStorage(tester);
    await tester.tap(find.byType(SwitchListTile));
    await _settleStorage(tester);
    items = [zebra, _theme('a-theme', 'Alpha')];
    await tester.tap(find.byTooltip('刷新已安装主题'));
    await tester.pump();
    expect(find.text('Zebra'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse,
        reason: 'a refresh in progress must retain the editor');
    refreshed.complete(items);
    await _settleStorage(tester);
    expect(tester.getTopLeft(find.text('Alpha')).dy,
        lessThan(tester.getTopLeft(find.text('Zebra')).dy));
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse,
        reason: 'reordering must preserve an unsaved settings draft');
  });

  testWidgets('manager supplies declared preview bytes to theme cards',
      (tester) async {
    final harness = _controller();
    addTearDown(() async {
      harness.controller.dispose();
      harness.controller.pluginMarket.close();
      harness.root.deleteSync(recursive: true);
    });
    await tester.pumpWidget(_fixture(ThemesPage(
      controller: harness.controller,
      loadInstalledThemes: () async => [
        _theme('preview-theme', 'Preview', preview: [1, 2, 3]),
      ],
    )));
    await tester.pumpAndSettle();
    expect(find.text('主题预览图片无法显示'), findsOneWidget);
    expect(find.text('Preview'), findsOneWidget);
    expect(find.text('应用主题'), findsOneWidget);
  });

  testWidgets('built-in appearance action calls the restore operation',
      (tester) async {
    final harness = _controller();
    addTearDown(() async {
      harness.controller.dispose();
      harness.controller.pluginMarket.close();
      harness.root.deleteSync(recursive: true);
    });
    var restored = 0;
    harness.controller.activeThemePluginId = 'active-theme';
    await tester.pumpWidget(_fixture(ThemesPage(
      controller: harness.controller,
      loadInstalledThemes: () async => const [],
      restoreBuiltIn: () async => restored++,
    )));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('恢复内置'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(restored, 1);
  });

  testWidgets('failed theme application can be retried from its card',
      (tester) async {
    final harness = _controller();
    addTearDown(() async {
      harness.controller.dispose();
      harness.controller.pluginMarket.close();
      harness.root.deleteSync(recursive: true);
    });
    var saveAttempts = 0;
    var applied = 0;
    await tester.pumpWidget(_fixture(AutoSaveForm(
      save: () async {
        if (++saveAttempts == 1) throw StateError('temporary save failure');
      },
      child: Builder(
          builder: (context) => Column(children: [
                TextButton(
                  onPressed: () => AutoSaveForm.of(context)?.changed(),
                  child: const Text('编辑待保存内容'),
                ),
                Expanded(
                    child: ThemesPage(
                  controller: harness.controller,
                  loadInstalledThemes: () async =>
                      [_theme('retry-theme', 'Retry theme')],
                  applyInstalledTheme: (_) async {
                    await runThemeApplicationFlow(
                      requiresConfirmation: false,
                      confirm: () async => true,
                      flushForms: AutoSaveForm.flushAll,
                      apply: () async => applied++,
                    );
                  },
                )),
              ])),
    )));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('编辑待保存内容'));
    await tester.tap(find.text('应用主题'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(saveAttempts, 1);
    expect(applied, 0);
    expect(find.text('应用主题'), findsOneWidget,
        reason: 'the action must be enabled after a failed save');
    await tester.tap(find.text('应用主题'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(saveAttempts, 2);
    expect(applied, 1);
  });

  testWidgets('failed built-in restore reports failure and enables retry',
      (tester) async {
    final harness = _controller();
    addTearDown(() async {
      harness.controller.dispose();
      harness.controller.pluginMarket.close();
      harness.root.deleteSync(recursive: true);
    });
    var attempts = 0;
    harness.controller.activeThemePluginId = 'active-theme';
    await tester.pumpWidget(_fixture(ThemesPage(
      controller: harness.controller,
      loadInstalledThemes: () async => const [],
      restoreBuiltIn: () async {
        if (++attempts == 1) throw StateError('temporary restore failure');
      },
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复内置'));
    await tester.pumpAndSettle();
    expect(find.text('无法恢复内置外观'), findsOneWidget);
    expect(harness.controller.activeThemePluginId, 'active-theme');
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复内置'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('无法恢复内置外观'), findsNothing);
  });
}
