import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/ui/widgets/theme_package_preview.dart';

void main() {
  testWidgets('preview shows declared compatibility permissions and colors',
      (tester) async {
    final theme = LauncherThemePackage.parse(utf8.encode(jsonEncode({
      'schema': 1,
      'id': 'preview-theme',
      'name': 'Preview',
      'compatibility': {
        'platforms': ['windows', 'linux'],
        'sdk': '^1.0.0'
      },
      'permissions': ['runtime.read'],
      'colors': {'accent': '#75E0C1'},
    })));
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: ThemePackagePreview(theme: theme))));
    expect(find.text('平台声明：windows、linux'), findsOneWidget);
    expect(find.text('SDK 要求：^1.0.0'), findsOneWidget);
    expect(find.text('声明权限：runtime.read'), findsOneWidget);
    expect(find.text('主题配色预览'), findsOneWidget);
  });

  testWidgets('preview renders supplied image bytes', (tester) async {
    final theme = LauncherThemePackage.parse(
        utf8.encode(jsonEncode({
          'schema': 1,
          'id': 'preview-image-theme',
          'name': 'Preview Image',
          'ui': {
            'layout': 'full',
            'engine': 'html',
            'entry': 'ui/index.html',
            'fallback': 'native',
            'assets': ['ui/preview.png'],
          },
          'preview': 'ui/preview.png',
        })),
        allowExecutable: true);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ThemePackagePreview(
                theme: theme,
                previewBytes: Uint8List.fromList(base64Decode(
                    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9ZzSAAAAAASUVORK5CYII='))))));
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('broken preview image falls back to theme metadata',
      (tester) async {
    final theme = LauncherThemePackage.parse(utf8.encode(jsonEncode({
      'schema': 1,
      'id': 'broken-preview-theme',
      'name': 'Broken Preview',
      'colors': {'accent': '#75E0C1'},
    })));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ThemePackagePreview(
          theme: theme,
          previewBytes: Uint8List.fromList([1, 2, 3]),
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('主题配色预览'), findsOneWidget);
    expect(find.text('主题预览图片无法显示'), findsOneWidget);
  });

  test('package preview lookup uses only the declared image member', () {
    final theme = LauncherThemePackage.parse(
        utf8.encode(jsonEncode({
          'schema': 1,
          'id': 'preview-image-theme',
          'name': 'Preview Image',
          'ui': {
            'layout': 'full',
            'engine': 'html',
            'entry': 'ui/index.html',
            'fallback': 'native',
            'assets': ['ui/preview.png', 'ui/other.png'],
          },
          'preview': 'ui/preview.png',
        })),
        allowExecutable: true);
    final expected = Uint8List.fromList([137, 80, 78, 71]);
    expect(
      themePreviewBytes(theme, {
        'ui/preview.png': expected,
        'ui/other.png': Uint8List.fromList([1, 2, 3]),
      }),
      same(expected),
    );
    expect(themePreviewBytes(theme, const {}), isNull);
  });

  test('preview path must be a safe image path and declared package asset', () {
    LauncherThemePackage parse(Map<String, Object?> fields) =>
        LauncherThemePackage.parse(
            utf8.encode(jsonEncode({
              'schema': 1,
              'id': 'preview-image-theme',
              'name': 'Preview Image',
              'ui': {
                'layout': 'full',
                'engine': 'html',
                'entry': 'ui/index.html',
                'fallback': 'native',
                'assets': ['ui/preview.png'],
              },
              ...fields,
            })),
            allowExecutable: true);
    for (final preview in [
      '../outside.png',
      '/outside.png',
      'ui\\preview.png',
      'ui/preview.txt',
    ]) {
      expect(() => parse({'preview': preview}),
          throwsA(isA<LauncherThemeException>()));
    }

    final theme = parse({'preview': 'ui/preview.png'});
    expect(
        () => LauncherExecutableTheme.parse(
            package: theme,
            installDirectory: '',
            archiveFiles: {'ui/index.html'}),
        throwsA(isA<LauncherThemeException>()));
    final executable = LauncherExecutableTheme.parse(
        package: theme,
        installDirectory: '',
        archiveFiles: {'ui/index.html', 'ui/preview.png'});
    expect(executable.assets, ['ui/preview.png']);
  });

  test('legacy themes do not invent declared permissions', () {
    final theme = LauncherThemePackage.parse(utf8.encode(jsonEncode({
      'schema': 1,
      'id': 'legacy-theme',
      'name': 'Legacy',
      'colors': {'accent': '#75E0C1'},
    })));
    expect(themePermissionSummary(theme), '未声明额外权限，使用宿主提供的基础接口。');
  });
}
