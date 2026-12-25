import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whale_launcher/app/theme/theme_startup_guard.dart';

void main() {
  test('explicit safe mode accepts command line and environment', () {
    expect(ThemeStartupGuard.explicitlyRequested(['--safe-mode'], {}), isTrue);
    expect(
        ThemeStartupGuard.explicitlyRequested(
            [], {'WHALE_LAUNCHER_SAFE_MODE': '1'}),
        isTrue);
    expect(ThemeStartupGuard.explicitlyRequested([], {}), isFalse);
  });

  test('unfinished and failed starts recover until successful activation', () {
    final directory = Directory.systemTemp.createTempSync('theme-startup-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final guard = ThemeStartupGuard(directory.path);
    expect(guard.needsRecovery, isFalse);
    guard.begin('example');
    expect(ThemeStartupGuard(directory.path).needsRecovery, isTrue);
    guard.markReady('example');
    expect(ThemeStartupGuard(directory.path).needsRecovery, isFalse);
    guard.markFailed('example');
    expect(ThemeStartupGuard(directory.path).needsRecovery, isTrue);
  });

  test('corrupt marker recovers without deleting saved theme selection', () {
    final directory = Directory.systemTemp.createTempSync('theme-startup-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final selection = File(p.join(directory.path, 'launcher-theme.json'))
      ..writeAsStringSync('saved');
    File(p.join(directory.path, 'theme-startup.json')).writeAsStringSync('{');
    expect(ThemeStartupGuard(directory.path).needsRecovery, isTrue);
    expect(selection.readAsStringSync(), 'saved');
  });
}
