import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';

void main() {
  test('minimal full official example parses and validates resources', () {
    final source = Directory('examples/html-minimal-theme').absolute;
    final theme =
        jsonDecode(File('${source.path}/theme.json').readAsStringSync())
            as Map<String, dynamic>;
    final package = LauncherThemePackage.parse(utf8.encode(jsonEncode(theme)),
        allowExecutable: true);
    final executable = LauncherExecutableTheme.parse(
        package: package,
        installDirectory: source.path,
        archiveFiles: {
          'plugin.json',
          'theme.json',
          'ui/index.html',
          'ui/app.js',
          'ui/style.css'
        },
        checkFiles: true);
    expect(executable.fullSurface?.entry, 'ui/index.html');
  });

  test('color official example remains a token-only theme', () {
    final source = Directory('examples/color-theme').absolute;
    final theme =
        jsonDecode(File('${source.path}/theme.json').readAsStringSync())
            as Map<String, dynamic>;
    final package = LauncherThemePackage.parse(utf8.encode(jsonEncode(theme)),
        allowExecutable: true);
    expect(package.colors, isNotEmpty);
    expect(package.runtime, isEmpty);
  });

  test('partial official example exposes only declared HTML surfaces', () {
    final source = Directory('examples/html-partial-theme').absolute;
    final theme =
        jsonDecode(File('${source.path}/theme.json').readAsStringSync())
            as Map<String, dynamic>;
    final package = LauncherThemePackage.parse(utf8.encode(jsonEncode(theme)),
        allowExecutable: true);
    final executable = LauncherExecutableTheme.parse(
        package: package,
        installDirectory: source.path,
        archiveFiles: {
          'plugin.json',
          'theme.json',
          'ui/status.html',
          'ui/settings.html',
          'ui/app.js'
        },
        checkFiles: true);
    expect(executable.fullSurface, isNull);
    expect(executable.surfaceFor('status')?.entry, 'ui/status.html');
    expect(executable.surfaceFor('settings')?.mode, 'replace');
    expect(executable.surfaceFor('persona'), isNull);
  });
}
