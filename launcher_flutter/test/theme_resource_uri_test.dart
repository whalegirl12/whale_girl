import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/theme/theme_resource_uri.dart';

void main() {
  test('Windows nested document resolves sibling CSS with escaped Unicode', () {
    final base = themeDocumentBaseUri(
      r'C:\主题目录\ui\index.html',
      windows: true,
    );
    expect(base.resolve('style.css').toFilePath(windows: true),
        r'C:\主题目录\ui\style.css');
  });
  test('Linux and macOS resolve sibling scripts beside nested document', () {
    for (final root in ['/home/user/themes', '/Users/user/themes']) {
      final base =
          themeDocumentBaseUri('$root/ocean/ui/index.html', windows: false);
      expect(base.resolve('js/app.js').path, '$root/ocean/ui/js/app.js');
      expect(base.resolve('../assets/icon.svg').path,
          '$root/ocean/assets/icon.svg');
    }
  });
}
