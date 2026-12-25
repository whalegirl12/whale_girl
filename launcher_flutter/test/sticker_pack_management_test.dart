import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/stickers_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

typedef _Json = Map<String, dynamic>;

const _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
    '/x8AAusB9Y9Z1N8AAAAASUVORK5CYII=';

_Json _manifest({
  String id = 'demo-pack',
  String name = '示例表情包',
  int imageCount = 1,
  int animatedCount = 0,
}) =>
    <String, dynamic>{
      'format': 'whale-sticker-pack/1',
      'id': id,
      'name': name,
      'author': '测试作者',
      'version': '1.0.0',
      'category': '日常',
      'description': '用于组件测试的表情包',
      'license': '自制，分享注明作者',
      'imageCount': imageCount,
      'animatedCount': animatedCount,
      'vectorVersion': 1,
      'dictionaryVersion': 1,
    };

_Json _packImage(
  String id,
  String summary,
  String hash, {
  String name = '001.png',
}) =>
    <String, dynamic>{
      'id': id,
      'name': name,
      'hash': hash * 64,
      'metadata': <String, dynamic>{
        'summary': summary,
        'meaning': '$summary的具体含义',
        'enabled': true,
        'source': 'pack',
      },
    };

class _PackHarness {
  _PackHarness({
    required this.status,
    this.installed = const <_Json>[],
    this.catalog = const <_Json>[],
    this.onRequest,
  });

  final _Json status;
  final List<_Json> installed;
  final List<_Json> catalog;
  final Future<_Json> Function(String path, _Json body)? onRequest;
  final List<(String, String, _Json)> calls = <(String, String, _Json)>[];
  int catalogCalls = 0;

  Future<void> mount(
    WidgetTester tester, {
    Future<XFile?> Function()? pickPackFile,
    Future<String?> Function(String suggestedName)? choosePackSavePath,
    double width = 1440,
  }) async {
    tester.view.physicalSize = Size(width, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = LauncherApi(
      client: MockClient((request) async {
        final path = request.url.path;
        final body = request.body.isEmpty
            ? <String, dynamic>{}
            : Map<String, dynamic>.from(jsonDecode(request.body) as Map);
        calls.add((request.method, path, body));
        _Json response;
        if (request.method == 'GET' && path == '/api/stickers/status') {
          response = status;
        } else if (path == '/api/stickers/packs/list') {
          response = <String, dynamic>{'ok': true, 'items': installed};
        } else if (path == '/api/stickers/packs/catalog') {
          catalogCalls++;
          response = <String, dynamic>{'ok': true, 'items': catalog};
        } else if (path == '/api/config') {
          response = <String, dynamic>{'ok': true};
        } else if (onRequest != null) {
          response = await onRequest!(path, body);
        } else {
          response = <String, dynamic>{
            'ok': false,
            'error': 'unexpected $path',
          };
        }
        return http.Response(
          jsonEncode(response),
          200,
          headers: const <String, String>{
            'content-type': 'application/json; charset=utf-8',
          },
        );
      }),
    );
    final controller = LauncherAppController(
      platform: LauncherPlatform(Directory.systemTemp.path),
      api: api,
    )..snapshot = const LauncherRuntimeSnapshot(
        nodeUp: true,
        nodeReady: true,
      );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      LauncherTheme(
        colors: LauncherColors.dark(),
        config: const LauncherUiConfig(),
        child: MaterialApp(
          home: Scaffold(
            body: StickersPage(
              controller: controller,
              pickPackFile: pickPackFile,
              choosePackSavePath: choosePackSavePath,
            ),
          ),
        ),
      ),
    );
    await settleIo(tester);
  }

  List<_Json> bodiesFor(String path) => <_Json>[
        for (final call in calls)
          if (call.$2 == path) call.$3,
      ];
}

Future<void> settleIo(WidgetTester tester) async {
  for (var index = 0; index < 10; index++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pumpAndSettle();
}

Future<void> tapAndSettle(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await settleIo(tester);
}

Finder button(String label) => find.widgetWithText(LauncherButton, label);

void main() {
  testWidgets(
      'pack categories keep pack thumbnails addressable and protect their images',
      (tester) async {
    final meaningCalls = <_Json>[];
    final harness = _PackHarness(
      status: <String, dynamic>{
        'ok': true,
        'enabled': true,
        'mode': 'smart',
        'fallback': true,
        'ensureSend': true,
        'dir': '',
        'emotions': <_Json>[
          <String, dynamic>{
            'key': 'pack:pack-one',
            'packId': 'pack-one',
            'enabled': true,
            'label': '市场测试包',
            'items': <_Json>[
              _packImage(
                'pack:pack-one/images/001.png',
                '包内拍手',
                'c',
              ),
            ],
          },
          <String, dynamic>{
            'key': 'pack:disabled',
            'packId': 'disabled',
            'enabled': false,
            'label': '停用资源包',
            'items': <_Json>[
              _packImage(
                'pack:disabled/images/001.png',
                '禁包秘密',
                'd',
              ),
            ],
          },
        ],
      },
      installed: <_Json>[
        <String, dynamic>{
          ..._manifest(id: 'pack-one', name: '本地可爱包'),
          'enabled': true,
          'animatedCount': 0,
        },
        <String, dynamic>{
          'id': 'broken',
          'name': 'broken',
          'version': '',
          'enabled': false,
          'damaged': true,
          'imageCount': 0,
          'animatedCount': 0,
        },
      ],
      onRequest: (path, body) async {
        if (path == '/api/stickers/meaning') {
          meaningCalls.add(body);
          return <String, dynamic>{'ok': true, 'metadata': body['metadata']};
        }
        return <String, dynamic>{'ok': false, 'error': 'unexpected $path'};
      },
    );
    await harness.mount(tester, width: 1500);

    expect(harness.catalogCalls, 0);
    expect(find.text('本地可爱包'), findsOneWidget);
    expect(find.text('broken'), findsWidgets);

    final brokenRow =
        find.byKey(const ValueKey<String>('installed-pack-broken'));
    expect(
      find.descendant(of: brokenRow, matching: find.text('卸载')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: brokenRow, matching: find.text('启用')),
      findsNothing,
    );
    expect(
      find.descendant(of: brokenRow, matching: find.text('重建')),
      findsNothing,
    );

    final search = find.byWidgetPredicate(
      (widget) =>
          widget is TextField && widget.decoration?.hintText == '搜索含义、动作或图中文字',
    );
    await tester.enterText(search, '禁包秘密');
    await tester.pumpAndSettle();
    expect(find.text('禁包秘密的具体含义'), findsNothing);
    await tester.enterText(search, '');
    await tester.pumpAndSettle();

    await tapAndSettle(tester, find.text('市场测试包').first);
    expect(find.text('包内拍手'), findsOneWidget);
    expect(find.byTooltip('删除图片'), findsNothing);
    final addButtons = tester.widgetList<LauncherButton>(
      button('添加图片'),
    );
    expect(addButtons, isNotEmpty);
    expect(addButtons.every((item) => item.onPressed == null), isTrue);

    final networkImages = tester
        .widgetList<Image>(find.byType(Image))
        .map((image) => image.image)
        .map(
          (provider) =>
              provider is ResizeImage ? provider.imageProvider : provider,
        )
        .whereType<NetworkImage>()
        .map((provider) => provider.url)
        .toList(growable: false);
    expect(
      networkImages.any(
        (url) => url.contains(
          'emotion=pack%3Apack-one&name=pack%3Apack-one%2Fimages%2F001.png',
        ),
      ),
      isTrue,
    );

    final toggle = find.byType(Switch).first;
    await tapAndSettle(tester, toggle);
    expect(meaningCalls, hasLength(1));
    expect(meaningCalls.single['hash'], 'c' * 64);
    expect(meaningCalls.single['emotion'], 'pack:pack-one');
    expect(
      meaningCalls.single['name'],
      'pack:pack-one/images/001.png',
    );
    expect(meaningCalls.single['metadata']['source'], 'pack');
    expect(meaningCalls.single['metadata']['enabled'], false);

    await tapAndSettle(tester, find.byTooltip('编辑含义').first);
    final meaningField = find.descendant(
      of: find.widgetWithText(LauncherField, '具体含义'),
      matching: find.byType(TextField),
    );
    await tester.enterText(meaningField, '修改后的包内含义');
    await tapAndSettle(tester, button('保存标注'));
    expect(meaningCalls, hasLength(2));
    expect(meaningCalls.last['metadata']['meaning'], '修改后的包内含义');
    expect(meaningCalls.last['hash'], 'c' * 64);
  });

  testWidgets(
      'market loads only on request and preview sha256 is sent to install',
      (tester) async {
    const previewSha = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    final harness = _PackHarness(
      status: <String, dynamic>{
        'ok': true,
        'enabled': true,
        'mode': 'smart',
        'dir': '',
        'emotions': const <Object>[],
      },
      catalog: <_Json>[
        <String, dynamic>{
          ..._manifest(),
          'animatedCount': 0,
          'preview': 'data:image/png;base64,$_pngBase64',
          'package': <String, dynamic>{
            'path': 'sticker-packs/demo-pack-1.0.0.zip',
            'bytes': 1024,
            'sha256': 'b' * 64,
          },
        },
      ],
      onRequest: (path, body) async {
        if (path == '/api/stickers/packs/preview') {
          return <String, dynamic>{
            'ok': true,
            'manifest': _manifest(),
            'images': <_Json>[
              <String, dynamic>{
                'data': _pngBase64,
                'mime': 'image/png',
                'summary': '海豹拍手',
                'meaning': '夸奖你',
              },
            ],
            'rebuilt': 1,
            'sha256': previewSha,
          };
        }
        if (path == '/api/stickers/packs/install') {
          return <String, dynamic>{
            'ok': true,
            'manifest': _manifest(),
            'rebuilt': 1,
          };
        }
        return <String, dynamic>{'ok': false, 'error': 'unexpected $path'};
      },
    );
    await harness.mount(tester);
    expect(harness.catalogCalls, 0,
        reason: 'opening the local library must not fetch the market');
    expect(find.text('示例表情包'), findsNothing);

    await tapAndSettle(tester, button('浏览市场'));
    expect(harness.catalogCalls, 1);
    expect(find.text('示例表情包'), findsOneWidget);
    expect(harness.bodiesFor('/api/stickers/packs/catalog'), <_Json>[
      <String, dynamic>{},
    ]);

    await tapAndSettle(tester, button('预览安装'));
    expect(harness.bodiesFor('/api/stickers/packs/preview'), <_Json>[
      <String, dynamic>{'id': 'demo-pack', 'version': '1.0.0'},
    ]);
    expect(harness.bodiesFor('/api/stickers/packs/install'), isEmpty);
    expect(find.text('海豹拍手'), findsOneWidget);
    expect(find.text('夸奖你'), findsOneWidget);
    expect(find.textContaining(previewSha), findsOneWidget);

    await tapAndSettle(tester, button('确认安装'));
    expect(harness.bodiesFor('/api/stickers/packs/install'), <_Json>[
      <String, dynamic>{
        'id': 'demo-pack',
        'version': '1.0.0',
        'confirm': true,
        'sha256': previewSha,
      },
    ]);
    expect(harness.catalogCalls, 1);
    expect(find.textContaining('已安装「示例表情包」'), findsOneWidget);
  });

  testWidgets(
      'local ZIP import previews and confirms without requesting the market',
      (tester) async {
    final temp = Directory.systemTemp.createTempSync('sticker-pack-test-');
    addTearDown(() => temp.delete(recursive: true));
    final file = File('${temp.path}/local.zip')
      ..writeAsBytesSync(<int>[80, 75, 3, 4, 1, 2, 3]);
    final encoded = base64Encode(file.readAsBytesSync());
    const previewSha = 'cccccccccccccccccccccccccccccccc'
        'cccccccccccccccccccccccccccccccc';
    final harness = _PackHarness(
      status: <String, dynamic>{
        'ok': true,
        'enabled': true,
        'mode': 'smart',
        'dir': '',
        'emotions': const <Object>[],
      },
      onRequest: (path, body) async {
        if (path == '/api/stickers/packs/preview') {
          return <String, dynamic>{
            'ok': true,
            'manifest': _manifest(id: 'local-demo', name: '本地导入包'),
            'images': <_Json>[
              <String, dynamic>{
                'data': _pngBase64,
                'mime': 'image/png',
                'summary': '本地图片',
                'meaning': '本地含义',
              },
            ],
            'rebuilt': 1,
            'sha256': previewSha,
          };
        }
        if (path == '/api/stickers/packs/install') {
          return <String, dynamic>{
            'ok': true,
            'manifest': _manifest(id: 'local-demo', name: '本地导入包'),
            'rebuilt': 1,
          };
        }
        return <String, dynamic>{'ok': false, 'error': 'unexpected $path'};
      },
    );
    await harness.mount(
      tester,
      pickPackFile: () async => XFile(file.path),
    );
    expect(harness.catalogCalls, 0);

    await tapAndSettle(tester, button('导入本地ZIP'));
    expect(harness.catalogCalls, 0,
        reason: 'local import must remain fully local to list/preview/install');
    expect(harness.bodiesFor('/api/stickers/packs/preview'), <_Json>[
      <String, dynamic>{'data': encoded},
    ]);
    expect(find.text('本地图片'), findsOneWidget);
    expect(find.text('确认安装'), findsOneWidget);

    await tapAndSettle(tester, button('确认安装'));
    expect(harness.bodiesFor('/api/stickers/packs/install'), <_Json>[
      <String, dynamic>{
        'data': encoded,
        'confirm': true,
        'sha256': previewSha,
      },
    ]);
    expect(harness.catalogCalls, 0);
    expect(find.textContaining('已安装「本地导入包」'), findsOneWidget);
  });

  testWidgets(
      'whole category and multi-select both produce export requests and ZIP files',
      (tester) async {
    final tempDirs = <Directory>[];
    addTearDown(() async {
      for (final temp in tempDirs) {
        if (await temp.exists()) await temp.delete(recursive: true);
      }
    });
    final exported = <int>[80, 75, 3, 4, 9, 8, 7];
    final requestedPaths = <String>[];
    var saveIndex = 0;
    final harness = _PackHarness(
      status: <String, dynamic>{
        'ok': true,
        'enabled': true,
        'mode': 'smart',
        'dir': '',
        'emotions': <_Json>[
          <String, dynamic>{
            'key': 'happy',
            'label': '开心',
            'items': <_Json>[
              <String, dynamic>{
                'id': 'happy/001.png',
                'name': '001.png',
                'hash': 'a' * 64,
                'metadata': <String, dynamic>{
                  'summary': '第一张',
                  'meaning': '第一张含义',
                  'enabled': true,
                  'source': 'manual',
                },
              },
              <String, dynamic>{
                'id': 'happy/002.png',
                'name': '002.png',
                'hash': 'b' * 64,
                'metadata': <String, dynamic>{
                  'summary': '第二张',
                  'meaning': '第二张含义',
                  'enabled': true,
                  'source': 'manual',
                },
              },
            ],
          },
        ],
      },
      onRequest: (path, body) async {
        if (path == '/api/stickers/packs/export') {
          final id = '${body['id']}';
          final version = '${body['version']}';
          return <String, dynamic>{
            'ok': true,
            'data': base64Encode(exported),
            'filename': '$id-$version.zip',
            'manifest': <String, dynamic>{
              ..._manifest(id: id, name: '${body['name']}'),
              'version': version,
              'author': body['author'],
              'category': body['category'],
              'description': body['description'],
              'license': body['license'],
              'imageCount': (body['items'] as List).length,
            },
          };
        }
        return <String, dynamic>{'ok': false, 'error': 'unexpected $path'};
      },
    );
    await harness.mount(
      tester,
      choosePackSavePath: (suggestedName) async {
        requestedPaths.add(suggestedName);
        final temp =
            Directory.systemTemp.createTempSync('sticker-export-test-');
        tempDirs.add(temp);
        final path = '${temp.path}/export-${saveIndex++}.zip';
        return path;
      },
    );
    expect(harness.catalogCalls, 0);

    await tapAndSettle(tester, find.text('开心').first);
    await tapAndSettle(tester, button('制作分享').first);
    var fields = find.descendant(
      of: find.byType(LauncherDialog),
      matching: find.byType(TextField),
    );
    expect(fields, findsNWidgets(7));
    await tester.enterText(fields.at(4), '../bad');
    await tester.enterText(fields.at(5), '自制，分享注明作者');
    await tapAndSettle(tester, button('导出ZIP'));
    expect(harness.bodiesFor('/api/stickers/packs/export'), isEmpty);
    expect(find.textContaining('分类以汉字'), findsOneWidget);
    await tester.enterText(fields.at(4), '开心');
    await tapAndSettle(tester, button('导出ZIP'));

    final firstExport = harness.bodiesFor('/api/stickers/packs/export').single;
    expect(firstExport['id'], 'local-pack');
    expect(firstExport['version'], '1.0.0');
    expect(firstExport['author'], '匿名');
    expect(firstExport['category'], '开心');
    expect(firstExport['license'], '自制，分享注明作者');
    expect(
      (firstExport['items'] as List).map((item) => item['id']).toList(),
      <String>['happy/001.png', 'happy/002.png'],
    );
    expect(
        File('${tempDirs[0].path}/export-0.zip').readAsBytesSync(), exported);
    expect(requestedPaths, <String>['local-pack-1.0.0.zip']);
    expect(find.textContaining('表情包已导出到'), findsOneWidget);

    await tapAndSettle(tester, button('批量选择'));
    await tapAndSettle(tester, find.text('第一张').first);
    expect(find.text('已选 1 张'), findsOneWidget);
    final selectionBar = find.ancestor(
      of: find.text('已选 1 张'),
      matching: find.byType(LauncherCard),
    );
    final selectionShare = find.descendant(
      of: selectionBar,
      matching: button('制作分享'),
    );
    await tapAndSettle(tester, selectionShare);
    fields = find.descendant(
      of: find.byType(LauncherDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(fields.at(5), '仅分享所选图片');
    await tapAndSettle(tester, button('导出ZIP'));

    final exports = harness.bodiesFor('/api/stickers/packs/export');
    expect(exports, hasLength(2));
    expect((exports.last['items'] as List), hasLength(1));
    expect(exports.last['items'][0]['id'], 'happy/001.png');
    expect(find.textContaining('表情包已导出到'), findsOneWidget);
    expect(
        File('${tempDirs[1].path}/export-1.zip').readAsBytesSync(), exported);
    expect(harness.catalogCalls, 0);
  });

  testWidgets(
      'installed packs toggle, rebuild, uninstall, and damaged packs only uninstall',
      (tester) async {
    final harness = _PackHarness(
      status: <String, dynamic>{
        'ok': true,
        'enabled': true,
        'mode': 'smart',
        'dir': '',
        'emotions': const <Object>[],
      },
      installed: <_Json>[
        <String, dynamic>{
          ..._manifest(id: 'healthy', name: '健康表情包', imageCount: 4),
          'enabled': true,
          'animatedCount': 0,
        },
        <String, dynamic>{
          'id': 'broken',
          'name': 'broken',
          'version': '',
          'enabled': false,
          'damaged': true,
          'imageCount': 0,
          'animatedCount': 0,
        },
      ],
      onRequest: (path, body) async {
        if (path == '/api/stickers/packs/enable') {
          return <String, dynamic>{'ok': true};
        }
        if (path == '/api/stickers/packs/rebuild') {
          return <String, dynamic>{
            'ok': true,
            'manifest': _manifest(
              id: 'healthy',
              name: '健康表情包',
              imageCount: 4,
            ),
            'rebuilt': 4,
          };
        }
        if (path == '/api/stickers/packs/uninstall') {
          return <String, dynamic>{'ok': true};
        }
        return <String, dynamic>{'ok': false, 'error': 'unexpected $path'};
      },
    );
    await harness.mount(tester);
    expect(harness.catalogCalls, 0);

    final healthy =
        find.byKey(const ValueKey<String>('installed-pack-healthy'));
    await tapAndSettle(
      tester,
      find.descendant(of: healthy, matching: find.text('停用')),
    );
    expect(harness.bodiesFor('/api/stickers/packs/enable'), <_Json>[
      <String, dynamic>{'id': 'healthy', 'enabled': false},
    ]);

    await tapAndSettle(
      tester,
      find.descendant(of: healthy, matching: find.text('重建')),
    );
    expect(harness.bodiesFor('/api/stickers/packs/rebuild'), <_Json>[
      <String, dynamic>{'id': 'healthy'},
    ]);
    expect(find.textContaining('已校验并重建「健康表情包」的 4 条语义向量'), findsOneWidget);

    await tapAndSettle(
      tester,
      find.descendant(of: healthy, matching: find.text('卸载')),
    );
    await tapAndSettle(tester, button('确认卸载'));
    expect(harness.bodiesFor('/api/stickers/packs/uninstall'), <_Json>[
      <String, dynamic>{'id': 'healthy', 'confirm': true},
    ]);

    final broken = find.byKey(const ValueKey<String>('installed-pack-broken'));
    expect(
      find.descendant(of: broken, matching: button('启用')),
      findsNothing,
    );
    expect(
      find.descendant(of: broken, matching: button('重建')),
      findsNothing,
    );
    await tapAndSettle(
      tester,
      find.descendant(of: broken, matching: button('卸载')),
    );
    await tapAndSettle(tester, button('确认卸载'));
    expect(harness.bodiesFor('/api/stickers/packs/uninstall'), hasLength(2));
    expect(harness.bodiesFor('/api/stickers/packs/uninstall').last,
        <String, dynamic>{'id': 'broken', 'confirm': true});
    expect(harness.catalogCalls, 0);
  });
}
