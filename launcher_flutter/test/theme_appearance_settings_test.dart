import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/theme/theme_appearance_settings.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';

void main() {
  test('appearance projection excludes paths and preserves unrelated values',
      () {
    const config =
        LauncherUiConfig(backdrop: 'private/file.jpg', accentColor: '#123456');
    expect(ThemeAppearanceSettings.read(config).containsKey('backdrop'), false);
    final updated = ThemeAppearanceSettings.patch(
        config, {'theme': 'light', 'monet': false, 'surfaceOpacity': 0.8});
    expect(updated.theme, 'light');
    expect(updated.monet, false);
    expect(updated.backdrop, config.backdrop);
    expect(updated.accentColor, config.accentColor);
  });
  test('appearance rejects unknown fields invalid types and unsafe ranges', () {
    for (final patch in <Map<String, Object?>>[
      {'backdrop': '/private'},
      {'theme': 'auto'},
      {'monet': 'false'},
      {'backdropOpacity': -0.1},
      {'surfaceOpacity': 1.1},
      {'surfaceOpacity': double.nan},
      {}
    ]) {
      expect(
          () => ThemeAppearanceSettings.patch(const LauncherUiConfig(), patch),
          throwsFormatException);
    }
  });
}
