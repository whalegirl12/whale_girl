import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whale_launcher/data/theme/theme_storage.dart';

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('theme-storage-'));
  tearDown(() => root.deleteSync(recursive: true));

  test('theme storage persists JSON and isolates identities', () async {
    final a = ThemeStorage(root.path, 'theme-a');
    final b = ThemeStorage(root.path, 'theme-b');
    await a.set('appearance', {'color': 'blue', 'enabled': true});
    expect(await ThemeStorage(root.path, 'theme-a').get('appearance'),
        {'color': 'blue', 'enabled': true});
    expect(await b.get('appearance'), isNull);
    await a.remove('appearance');
    expect(await a.get('appearance'), isNull);
    await a.set('x', 1);
    await a.clear();
    expect(await a.get('x'), isNull);
  });

  test('writes report only real value changes', () async {
    final storage = ThemeStorage(root.path, 'theme-a');
    expect(await storage.set('density', 'compact'), isTrue);
    expect(await storage.set('density', 'compact'), isFalse);
    expect(await storage.setAll({'density': 'wide', 'labels': true}), isTrue);
    expect(await storage.setAll({'density': 'wide', 'labels': true}), isFalse);
    expect(await storage.remove('absent'), isFalse);
    expect(await storage.remove('labels'), isTrue);
    expect(await storage.clear(), isTrue);
    expect(await storage.clear(), isFalse);
  });

  test('quota and invalid JSON preserve last committed state', () async {
    final storage = ThemeStorage(root.path, 'theme-a');
    await storage.set('saved', 'keep');
    await expectLater(storage.set('large', '中' * 30000), throwsFormatException);
    await expectLater(storage.set('invalid', double.nan),
        throwsA(isA<JsonUnsupportedObjectError>()));
    expect(await storage.get('saved'), 'keep');
    expect(await storage.get('large'), isNull);
  });

  test('unsafe identities and keys cannot escape storage', () async {
    for (final id in ['../escape', '/absolute', 'a/b', 'a\\b', '']) {
      expect(() => ThemeStorage(root.path, id), throwsFormatException);
    }
    final storage = ThemeStorage(root.path, 'theme-a');
    await expectLater(storage.set('../escape', true), throwsFormatException);
  });

  test('concurrent writes serialize and interrupted replacement reads backup',
      () async {
    final storage = ThemeStorage(root.path, 'theme-a');
    await Future.wait([
      for (var i = 0; i < 10; i++)
        ThemeStorage(root.path, 'theme-a').set('key$i', i)
    ]);
    for (var i = 0; i < 10; i++) {
      expect(await storage.get('key$i'), i);
    }
    final file = File(p.join(root.path, 'theme-storage', 'theme-a.json'));
    file.renameSync('${file.path}.bak');
    expect(await ThemeStorage(root.path, 'theme-a').get('key9'), 9);
  });
}
