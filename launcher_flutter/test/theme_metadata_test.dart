import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';

void main() {
  LauncherThemePackage parse(Map<String, Object?> fields, {int schema = 1}) =>
      LauncherThemePackage.parse(utf8.encode(jsonEncode({
        'schema': schema,
        'id': 'metadata-test',
        'name': 'Metadata',
        'metrics': {'corner': 8},
        ...fields
      })));
  test('metadata survives roundtrip and requires schema 1', () {
    final fields = <String, Object?>{
      'type': 'full',
      'compatibility': {
        'sdk': '^1.0.0',
        'platforms': ['windows', 'linux', 'macos']
      },
      'permissions': ['runtime.read', 'stickers.read', 'stickers.write', 'diagnostics.read', 'plugins.read'],
      'settings': [
        {
          'key': 'blur',
          'type': 'number',
          'label': 'Blur',
          'min': 0,
          'max': 30,
          'default': 12
        }
      ]
    };
    expect(parse(parse(fields).toJson()).metadata, fields);
    expect(
        () => parse(fields, schema: 2), throwsA(isA<LauncherThemeException>()));
  });
  test('compatibility checks platform and caret SDK boundaries', () {
    final theme = parse({
      'compatibility': {
        'sdk': '^1.2.0',
        'platforms': ['linux']
      }
    });
    expect(theme.supportsHost(platform: 'linux', sdkVersion: '1.3.0'), true);
    expect(theme.supportsHost(platform: 'windows', sdkVersion: '1.3.0'), false);
    expect(theme.supportsHost(platform: 'linux', sdkVersion: '1.1.9'), false);
    expect(theme.supportsHost(platform: 'linux', sdkVersion: '2.0.0'), false);
    expect(() => (theme.metadata['compatibility'] as Map)['sdk'] = '2.0.0',
        throwsUnsupportedError);
  });
  test('invalid declarations rejected', () {
    for (final fields in <Map<String, Object?>>[
      {
        'compatibility': {'sdk': 'latest'}
      },
      {
        'compatibility': {
          'platforms': ['android']
        }
      },
      {
        'permissions': ['filesystem.all']
      },
      {
        'permissions': ['navigation', 'navigation']
      },
      {
        'settings': [
          {
            'key': 'blur',
            'type': 'number',
            'label': 'Blur',
            'min': 0,
            'max': 10,
            'default': 20
          }
        ]
      },
      {
        'settings': [
          {
            'key': 'toggle',
            'type': 'boolean',
            'label': 'Toggle',
            'default': 'true'
          }
        ]
      }
    ]) {
      expect(() => parse(fields), throwsA(isA<LauncherThemeException>()));
    }
  });
}
