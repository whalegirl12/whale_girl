import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/theme/theme_declared_settings.dart';
import 'package:whale_launcher/data/theme/theme_storage.dart';

void main() {
  test('declared settings use theme storage defaults and persist atomically',
      () async {
    final directory = await Directory.systemTemp.createTemp('theme-declared-');
    final storage = ThemeStorage(directory.path, 'declared-theme');
    final service = ThemeDeclaredSettings(
      storage: storage,
      definitions: [
        {
          'key': 'compact',
          'type': 'boolean',
          'label': '紧凑布局',
          'default': false,
        },
        {
          'key': 'density',
          'type': 'number',
          'label': '密度',
          'default': 1,
          'min': 0.7,
          'max': 1.3,
        },
      ],
    );
    addTearDown(() => directory.delete(recursive: true));

    expect(await service.load(), {'compact': false, 'density': 1});
    expect(await service.save({'compact': true, 'density': 1.2}), isTrue);
    expect(await service.load(), {'compact': true, 'density': 1.2});
    expect(await service.save({'compact': true, 'density': 1.2}), isFalse);
    await expectLater(
        service.save({'compact': false, 'density': 3}), throwsFormatException);
    expect(await service.load(), {'compact': true, 'density': 1.2});

    await expectLater(
        service.save({'compact': false, 'density': 3}), throwsFormatException);
    expect(await storage.get('compact'), isTrue,
        reason: 'invalid forms must not persist any earlier valid field');
  });
}
