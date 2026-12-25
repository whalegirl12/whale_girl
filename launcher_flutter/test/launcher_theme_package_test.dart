import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';

void main() {
  test('final contrast checks inherited text against custom dialog surface',
      () {
    final package = LauncherThemePackage.parse(utf8.encode(jsonEncode({
      'schema': 1,
      'id': 'dialog-only',
      'name': 'Dialog',
      'dialog': {'surface': '#FFFFFF'}
    })));
    expect(() => validateThemeAgainstPalette(package),
        throwsA(isA<LauncherThemeException>()));
  });
  test('executable theme persistence keeps background and UI resources',
      () async {
    final directory = await Directory.systemTemp.createTemp('theme-runtime-');
    try {
      final package = LauncherThemePackage.parse(
        utf8.encode(jsonEncode(<String, dynamic>{
          'schema': 1,
          'id': 'runtime-theme',
          'name': 'Runtime',
          'colors': <String, dynamic>{'accent': '#39D98A'},
          'background': <String, dynamic>{
            'image': 'background.png',
            'fit': 'contain',
            'blur': 5,
            'opacity': 0.7,
          },
          'ui': <String, dynamic>{
            'surfaces': <Object>[
              <String, dynamic>{
                'page': 'status',
                'engine': 'widget',
                'entry': 'ui/page.json',
              },
            ],
          },
        })),
        allowExecutable: true,
      );
      final store = LauncherThemeStore(directory.path);
      await store.save(package, pluginId: package.id);
      final reopened = LauncherThemeStore(directory.path).loadSelection()!;
      expect(reopened.package.backgroundImage, 'background.png');
      expect(reopened.package.backgroundFit, 'contain');
      expect(reopened.package.backgroundBlur, 5);
      expect(reopened.package.backgroundOpacity, 0.7);
      expect(reopened.package.runtime, package.runtime);
    } finally {
      await directory.delete(recursive: true);
    }
  });
  test('restart rejects a theme selection owned by another plugin', () async {
    final directory = await Directory.systemTemp.createTemp('theme-owner-');
    try {
      final store = LauncherThemeStore(directory.path);
      final theme = {
        'schema': 1,
        'id': 'actual-theme',
        'name': 'Test',
        'colors': {'accent': '#86ADFF'}
      };
      final file = File(store.path);
      await file.writeAsString(
          jsonEncode({'pluginId': 'other-theme', 'theme': theme}));
      expect(store.loadSelection(), isNull);
      await file.writeAsString(
          jsonEncode({'pluginId': 'actual-theme', 'theme': theme}));
      expect(store.loadSelection()?.pluginId, 'actual-theme');
      final package = store.loadSelection()!.package;
      await expectLater(store.save(package, pluginId: 'other-theme'),
          throwsA(isA<LauncherThemeException>()));
      expect(store.loadSelection()?.pluginId, 'actual-theme');
      await store.save(package, pluginId: 'actual-theme');
      final reopened = LauncherThemeStore(directory.path);
      expect(reopened.loadSelection()?.package.visualDigest(),
          package.visualDigest());
    } finally {
      await directory.delete(recursive: true);
    }
  });
  test('parses a theme data document (independent from plugin levels)', () {
    final bytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode(<String, dynamic>{
          'schema': 1,
          'id': 'night-glass',
          'name': '夜玻璃',
          'author': 'test',
          'version': '1.2.0',
          'colors': <String, dynamic>{
            'accent': '#86ADFF',
            'background': '#080C12',
            'surface': '#0F151E',
            'text': '#F4F7FA',
            'muted': '#98A6B8',
            'border': '#243140',
            'field': '#141C27',
          },
          'font': <String, dynamic>{
            'family': 'Microsoft YaHei UI',
            'scale': 1.05,
          },
          'metrics': <String, dynamic>{
            'corner': 16,
            'spacing': 1.03,
          },
          'dialog': <String, dynamic>{
            'surface': '#131B26',
            'border': '#243140',
            'corner': 14,
          },
        }),
      ),
    );

    final package = LauncherThemePackage.parse(bytes);
    expect(package.id, 'night-glass');
    expect(package.name, '夜玻璃');
    expect(package.colors['accent'], const Color(0xFF86ADFF));
    expect(package.fontFamily, 'Microsoft YaHei UI');
    expect(package.fontScale, 1.05);
    expect(package.corner, 16);
    expect(package.spacing, 1.03);
    expect(package.dialogCorner, 14);

    final tokens = LauncherChromeTokens.fromPackage(package);
    expect(tokens.radius(LauncherTokens.radiusCard), 16);
    expect(tokens.dialogCornerBase, 14);

    final base = LauncherColors.dark();
    final applied = applyThemePackage(base, package);
    expect(applied.accent, package.colors['accent']);
    expect(applied.ok, base.ok);
    expect(applied.warn, base.warn);
    expect(applied.bad, base.bad);
  });

  test('parses global chrome tokens for navigation, controls and typography',
      () {
    final package = LauncherThemePackage.parse(
        utf8.encode(jsonEncode({
          'schema': 1,
          'id': 'chrome-theme',
          'name': 'Chrome Theme',
          'ui': {
            'chrome': {
              'navigation': {
                'layout': 'bottom',
                'itemStyle': 'underline',
                'showLabels': false,
                'width': 92,
                'labels': {'status': '总览'},
                'icons': {'status': 'dashboard'},
                'groupLabels': {'workspace': '主菜单'}
              },
              'topBar': {
                'style': 'floating',
                'height': 72,
                'brandTitle': 'My Launcher',
                'brandIcon': 'sparkle',
                'showVersion': false,
                'showStatus': false,
                'actions': ['settings', 'theme']
              },
              'typography': {
                'navigation': {'size': 14, 'weight': 700},
                'input': {'lineHeight': 1.4, 'weight': 500},
                'icon': {'size': 23},
                'caption': {'size': 10, 'weight': 500}
              },
              'controls': {
                'button': {'style': 'outline', 'radius': 16, 'height': 44},
                'input': {'style': 'underline', 'radius': 5, 'height': 48},
                'checkbox': {'size': 22, 'radius': 7, 'gap': 12},
                'dropdown': {'height': 42, 'radius': 10, 'padding': 16},
                'slider': {'trackHeight': 7, 'thumbRadius': 13},
                'chip': {'height': 36, 'radius': 14},
                'switch': {'padding': 4, 'tapTarget': 'shrink'},
                'progress': {'thickness': 6, 'radius': 3}
              },
            },
          },
        })),
        allowExecutable: true);
    final tokens = LauncherChromeTokens.fromPackage(package);
    expect(tokens.navigationLayout, 'bottom');
    expect(tokens.navigationStyle, 'underline');
    expect(tokens.navigationLabels, isFalse);
    expect(tokens.topBarStyle, 'solid');
    expect(tokens.topBarHeight, 58);
    expect(tokens.topBarBrandTitle, 'My Launcher');
    expect(tokens.topBarBrandIcon, 'sparkle');
    expect(tokens.topBarShowVersion, isTrue);
    expect(tokens.topBarShowStatus, isTrue);
    expect(
        tokens.topBarActions, ['announcement', 'settings', 'restart', 'power']);
    expect(tokens.navigationItemLabels['status'], '总览');
    expect(tokens.navigationItemIcons['status'], 'dashboard');
    expect(tokens.navigationGroupLabels['workspace'], '主菜单');
    expect(tokens.buttonStyle, 'outline');
    expect(tokens.inputStyle, 'underline');
    expect(tokens.checkboxSize, 22);
    expect(tokens.dropdownHeight, 42);
    expect(tokens.sliderTrackHeight, 7);
    expect(tokens.chipHeight, 36);
    expect(tokens.switchPadding, 4);
    expect(tokens.switchTapTarget, 'shrink');
    expect(tokens.progressThickness, 6);
    expect(tokens.progressRadius, 3);
    expect(tokens.fontWeight('input', 400), FontWeight.w500);
    expect(tokens.font('navigation', 12, 'size'), 14);
    expect(tokens.font('caption', 12, 'size'), 10);
    expect(tokens.font('icon', 17, 'size'), 23);
    expect(tokens.fontWeight('caption', 400), FontWeight.w500);
  });

  test('rejects unsafe custom chrome values', () {
    for (final chrome in [
      {
        'navigation': {'layout': 'webview'}
      },
      {
        'controls': {
          'button': {'style': 'execute'}
        }
      },
      {
        'topBar': {'height': 300}
      },
      {
        'typography': {
          'navigation': {'size': 100}
        }
      },
      {
        'topBar': {
          'actions': ['theme', 'theme']
        }
      },
      {
        'navigation': {
          'icons': {'unknown': 'settings'}
        }
      },
      {
        'controls': {
          'slider': {'thumbRadius': 30}
        }
      },
      {
        'controls': {
          'switch': {'tapTarget': 'huge'}
        }
      },
    ]) {
      expect(
          () => LauncherThemePackage.parse(
              utf8.encode(jsonEncode({
                'schema': 1,
                'id': 'bad-chrome',
                'name': 'Bad',
                'ui': {'chrome': chrome},
              })),
              allowExecutable: true),
          throwsA(isA<LauncherThemeException>()));
    }
  });

  test('rejects unknown theme fields', () {
    final bytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode(<String, dynamic>{
          'schema': 1,
          'id': 'bad-theme',
          'name': 'Bad',
          'colors': <String, dynamic>{'accent': '#FFFFFF'},
          'dangerous': true,
        }),
      ),
    );

    expect(
      () => LauncherThemePackage.parse(bytes),
      throwsA(isA<LauncherThemeException>()),
    );
  });

  test('rejects final palettes that fail contrast', () {
    expect(
      () => LauncherThemePackage.parse(
        Uint8List.fromList(
          utf8.encode(
            jsonEncode(<String, dynamic>{
              'schema': 1,
              'id': 'low-contrast',
              'name': 'Low',
              'colors': <String, dynamic>{
                'background': '#EEEEEE',
                'surface': '#FFFFFF',
                'text': '#DDDDDD',
              },
            }),
          ),
        ),
      ),
      throwsA(isA<LauncherThemeException>()),
    );
  });
}
