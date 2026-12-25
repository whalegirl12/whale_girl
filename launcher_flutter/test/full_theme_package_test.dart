import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';

void main() {
  LauncherThemePackage package({int schema = 1, Map<String, Object?>? ui}) =>
      LauncherThemePackage.parse(
          utf8.encode(jsonEncode({
            'schema': schema,
            'id': 'full-theme',
            'name': 'Full Theme',
            'ui': ui ??
                {
                  'layout': 'full',
                  'engine': 'html',
                  'entry': 'ui/index.html',
                  'fallback': 'native',
                  'assets': ['ui/style.css', 'ui/app.js']
                },
          })),
          allowExecutable: true);
  LauncherExecutableTheme executable(LauncherThemePackage value,
          {Set<String> files = const {
            'ui/index.html',
            'ui/style.css',
            'ui/app.js'
          }}) =>
      LauncherExecutableTheme.parse(
          package: value, installDirectory: '', archiveFiles: files);

  test('schema 1 full document retains schema and asset declarations on save',
      () {
    final value = package();
    expect(value.toJson()['schema'], 1);
    final restored = LauncherThemePackage.parse(
        utf8.encode(jsonEncode(value.toJson())),
        allowExecutable: true);
    final full = executable(restored);
    expect(full.fullSurface?.entry, 'ui/index.html');
    expect(full.fullSurface?.engine, LauncherThemeSurfaceEngine.html);
    expect(full.surfaceFor('settings'), isNull);
    expect(full.assets, ['ui/style.css', 'ui/app.js']);
  });
  test('unsupported schema is rejected before loading a full layout', () {
    expect(() => executable(package(schema: 2)),
        throwsA(isA<LauncherThemeException>()));
  });
  test(
      'full layouts reject alternate engines, missing fallback and mixed modes',
      () {
    final base = <String, Object?>{
      'layout': 'full',
      'engine': 'html',
      'entry': 'ui/index.html',
      'fallback': 'native'
    };
    for (final ui in [
      {...base, 'engine': 'dart'},
      {...base, 'fallback': 'none'},
      {...base, 'entry': 'ui/index.txt'},
      {...base, 'script': 'ui/app.html'},
      {...base, 'surfaces': <Object?>[]}
    ]) {
      expect(() => executable(package(ui: ui)),
          throwsA(isA<LauncherThemeException>()));
    }
  });
  test(
      'assets reject traversal, duplicates, unsupported types and missing files',
      () {
    for (final paths in [
      ['../secret.css'],
      ['ui/style.css', 'ui/style.css'],
      ['ui/tool.exe'],
      ['ui/missing.css']
    ]) {
      expect(
          () => executable(package(ui: {
                'layout': 'full',
                'engine': 'html',
                'entry': 'ui/index.html',
                'fallback': 'native',
                'assets': paths
              })),
          throwsA(isA<LauncherThemeException>()));
    }
  });
}
