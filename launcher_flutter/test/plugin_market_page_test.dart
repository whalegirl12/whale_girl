import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/data/plugins/plugin_market_category.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/plugins_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/plugin_market_layout.dart';
import 'support/market_fixtures.dart';

class PageMarket extends PluginMarketService {
  PageMarket(String root) : super(rootDirectory: root);
  final entries = [
    marketEntry('first', name: '自动消息整理', category: PluginMarketCategory.memory),
    marketEntry('second', name: '会话工具箱'),
    marketEntry('third', name: '这是用于测试超长标题也不会挤压官方与等级标识的插件'),
    marketEntry('future', name: '新版本功能', minimum: '99.0.0')
  ];
  Completer<List<PluginCatalogEntry>>? pending;
  final personas = <PersonaCatalogEntry>[];
  int forcedRefreshes = 0;
  int saves = 0;
  bool installedEmpty = false;
  @override
  Future<List<PluginCatalogEntry>> catalog({bool force = false}) async {
    if (force) forcedRefreshes++;
    return pending == null ? entries : pending!.future;
  }

  @override
  Future<List<PersonaCatalogEntry>> personaCatalog(
          {bool force = false}) async =>
      personas;
  @override
  Future<List<PersonaCatalogEntry>> installedPersonas() async => [];
  @override
  Future<List<InstalledPlugin>> listInstalled() async =>
      installedEmpty ? <InstalledPlugin>[] : [installedEntry(entries[0])];
  @override
  Future<List<LegacyInstalledPlugin>> listLegacyInstalled() async => [];
  @override
  Future<Map<String, MarketFavorite>> favorites(Iterable<String> ids) async =>
      {for (final id in ids) id: const MarketFavorite(12, false)};
  @override
  Future<Map<int, int>> feedback() async => {12: 8};
  @override
  Future<Uint8List> fetchReadme(PluginCatalogEntry entry,
          {int limit = pluginSettingsLimit}) async =>
      Uint8List.fromList(utf8.encode(
          '# 使用说明\n\n本插件提供消息整理与查询功能。\n\n## 快速开始\n\n1. 安装插件\n2. 在设置中确认权限\n\n| 配置 | 默认 |\n| --- | --- |\n| 查询 | 关闭 |\n\n```json\n{"enabled": false}\n```'));
  @override
  Future<Map<String, dynamic>> readSettings(String id) async =>
      {'enabled': false};
  @override
  Future<void> saveSettings(String id, Map<String, dynamic> settings) async {
    saves++;
  }
}

void main() {
  late Directory root;
  late PageMarket market;
  late LauncherAppController controller;
  final screenshotKey = GlobalKey();
  setUp(() async {
    root = await Directory.systemTemp.createTemp('market-page-');
    await Directory('${root.path}/docs').create();
    await File('${root.path}/docs/插件免责声明.md').writeAsString('test disclaimer');
    market = PageMarket(root.path);
    controller = LauncherAppController(
        platform: LauncherPlatform(root.path),
        initialVersion: '4.4.0',
        pluginMarket: market,
        api: LauncherApi(
            client: MockClient((request) async => http.Response(
                jsonEncode(request.url.path == '/api/config'
                    ? {
                        'ok': true,
                        'config': {
                          'plugins': {
                            'disclaimer': {
                              'acknowledged': true,
                              'documentHash': sha256
                                  .convert(utf8.encode('test disclaimer'))
                                  .toString()
                            }
                          }
                        }
                      }
                    : {
                        'ok': true,
                        'features': [
                          {'key': 'plugins', 'value': true}
                        ]
                      }),
                200))));
  });
  tearDown(() async {
    controller.dispose();
    await root.delete(recursive: true);
  });

  Future<void> pumpPage(WidgetTester tester, Size size,
      {bool light = false}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    final colors = light ? LauncherColors.light() : LauncherColors.dark();
    await tester.pumpWidget(LauncherTheme(
        colors: colors,
        config: const LauncherUiConfig(),
        child: MaterialApp(
            theme: buildLauncherTheme(colors),
            home: Scaffold(
                body: RepaintBoundary(
                    key: screenshotKey,
                    child: ColoredBox(
                        color: colors.bg,
                        child: PluginsPage(controller: controller)))))));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> capture(WidgetTester tester, String name) async {
    if (Platform.environment['MARKET_SCREENSHOTS'] != '1') return;
    await tester.pump();
    await tester.runAsync(() async {
      final boundary = screenshotKey.currentContext!.findRenderObject()
          as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        final output = Directory('../artifacts/market-parity');
        await output.create(recursive: true);
        await File('${output.path}/$name.png')
            .writeAsBytes(data!.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  }

  testWidgets(
      'market separates admitted formats and keeps purpose on installed plugins',
      (tester) async {
    market.entries.add(marketEntry('sample-theme',
        name: '自定义主题', minimum: '4.5.0', theme: true));
    market.personas.add(const PersonaCatalogEntry(raw: {
      'Id': 'sample-persona',
      'Name': '鲸鲸人设预设',
      'Version': '1.0.0',
      'Author': '示例作者',
    }));
    await pumpPage(tester, const Size(620, 760));
    Future<void> choose(String label) async {
      final text = find.text(label);
      await tester.tap(text.hitTestable().first);
      await tester.pumpAndSettle();
    }

    await choose('启动器主题');
    expect(find.text('自定义主题'), findsOneWidget);
    expect(find.text('鲸鲸人设预设'), findsNothing);
    expect(find.text('自动消息整理'), findsNothing);
    await choose('人设包');
    expect(find.text('鲸鲸人设预设'), findsOneWidget);
    expect(find.text('自定义主题'), findsNothing);

    await choose('功能插件');
    Finder withinCard(String id, String label) => find.descendant(
        of: find.byKey(ValueKey(id)), matching: find.text(label));
    expect(withinCard('market-first', '记忆与记录'), findsOneWidget);
    expect(withinCard('market-first', 'LV.1'), findsOneWidget);
    expect(withinCard('market-second', '实用工具'), findsOneWidget);
    final search = find.byType(TextField);
    await tester.enterText(search, '记忆与记录');
    await tester.pump();
    expect(find.byKey(const ValueKey('market-second')), findsNothing);
    await tester.enterText(search, '');
    await tester.pump();
    await choose('全部用途');
    await choose('记忆与记录');
    expect(find.text('自动消息整理'), findsOneWidget);
    expect(find.text('会话工具箱'), findsNothing);
    await capture(tester, 'category-620');
    await choose('已安装');
    expect(find.byKey(const ValueKey('installed-first')), findsOneWidget);
    expect(withinCard('installed-first', '记忆与记录'), findsOneWidget);
    await choose('记忆与记录');
    await choose('实用工具');
    expect(find.byKey(const ValueKey('installed-first')), findsNothing);
    expect(find.text('没有符合条件的已安装内容'), findsOneWidget);
    await choose('发现');
    expect(find.text('会话工具箱'), findsOneWidget);
  });

  testWidgets(
      'market keeps secondary actions together and refreshes from the menu',
      (tester) async {
    await pumpPage(tester, const Size(390, 680));
    expect(find.text('从本地安装…'), findsNothing);
    expect(find.text('暂停插件、人设与主题'), findsNothing);
    await tester.tap(find.text('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('从本地安装…'), findsOneWidget);
    expect(find.text('暂停插件、人设与主题'), findsOneWidget);
    expect(find.text('插件下载指南'), findsOneWidget);
    await tester.tap(find.text('刷新目录'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 40));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)));
    }
    await tester.pumpAndSettle();
    expect(market.forcedRefreshes, 1);
    expect(tester.takeException(), isNull);
    await capture(tester, 'overview-390');
  });

  testWidgets('empty installed view explains residual plugin data',
      (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    market.installedEmpty = true;
    Directory('${root.path}/data/plugins/old-plugin/data')
        .createSync(recursive: true);
    await pumpPage(tester, const Size(960, 800));
    await tester.tap(find.text('已安装').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('old-plugin'), findsOneWidget);
    expect(find.textContaining('重新安装同名插件时会复用这些数据'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  setUpAll(() async {
    if (Platform.isWindows &&
        Platform.environment['MARKET_SCREENSHOTS'] == '1') {
      final font = FontLoader('Microsoft YaHei UI');
      font.addFont(File(r'C:\Windows\Fonts\msyh.ttc')
          .readAsBytes()
          .then((value) => ByteData.sublistView(value)));
      await font.load();
      for (final item in [
        ['Consolas', r'C:\Windows\Fonts\consola.ttf'],
        ['Segoe UI Symbol', r'C:\Windows\Fonts\seguisym.ttf'],
        [
          'MaterialIcons',
          r'D:\yg\knowcamp\tools\FVM\default\bin\cache\artifacts\material_fonts\MaterialIcons-Regular.otf'
        ],
      ]) {
        if (!await File(item[1]).exists()) continue;
        final loader = FontLoader(item[0])
          ..addFont(File(item[1])
              .readAsBytes()
              .then((value) => ByteData.sublistView(value)));
        await loader.load();
      }
    }
  });

  for (final width in [580.0, 960.0, 1240.0]) {
    testWidgets('market layout and actions at width $width', (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await pumpPage(tester, Size(width, 800));
      expect(find.byType(PluginMarketCard), findsNWidgets(4));
      expect(tester.takeException(), isNull);
      final cards = find.byType(PluginMarketCard);
      expect(tester.getSize(cards.first).height, 174);
      await capture(tester, 'discover-$width');
      await tester.tap(find.text('自动消息整理').first);
      await tester.pumpAndSettle();
      expect(find.text('← 返回插件市场'), findsOneWidget);
      expect(find.text('README'), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('清单声明'), findsNothing);
      await capture(tester, 'detail-$width');
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      expect(find.text('保存设置'), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      await capture(tester, 'settings-$width');
      await tester.tap(find.text('保存设置'));
      await tester.pumpAndSettle();
      expect(market.saves, 1);
      expect(find.text('README'), findsOneWidget);
      await tester.tap(find.text('← 返回插件市场'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('已安装').first);
      await tester.pumpAndSettle();
      expect(find.byType(PluginMarketCard), findsOneWidget);
      expect(find.text('设置'), findsNothing);
      await capture(tester, 'installed-$width');
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets(
      'local installed content is usable while remote catalog is pending',
      (tester) async {
    market.pending = Completer<List<PluginCatalogEntry>>();
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpPage(tester, const Size(960, 800));
    await tester.tap(find.text('已安装').first);
    await tester.pump();
    expect(find.byType(PluginMarketCard), findsOneWidget);
    await tester.tap(find.text('自动消息整理').first);
    await tester.pump();
    expect(find.text('← 返回插件市场'), findsOneWidget);
    market.pending!.complete(market.entries);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
  testWidgets('light theme preserves the same grid and metadata structure',
      (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpPage(tester, const Size(960, 800), light: true);
    expect(tester.takeException(), isNull);
    await capture(tester, 'discover-light');
  });
}
