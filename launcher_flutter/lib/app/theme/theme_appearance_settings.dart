import '../../data/config/launcher_ui_config.dart';

/// 主题仅获得界面选项，背景文件路径和业务配置不进入桥接。
class ThemeAppearanceSettings {
  static Map<String, Object?> read(LauncherUiConfig config) => {
        'theme': config.theme,
        'monet': config.monet,
        'textHalo': config.textHalo,
        'backdropOpacity': config.backdropOpacity,
        'surfaceOpacity': config.surfaceOpacity,
      };

  static LauncherUiConfig patch(
      LauncherUiConfig current, Map<Object?, Object?> patch) {
    const keys = {
      'theme',
      'monet',
      'textHalo',
      'backdropOpacity',
      'surfaceOpacity'
    };
    if (patch.isEmpty || patch.keys.any((key) => !keys.contains(key))) {
      throw const FormatException('Unsupported appearance setting');
    }
    for (final entry in patch.entries) {
      final value = entry.value;
      if (entry.key == 'theme') {
        if (value != 'dark' && value != 'light') {
          throw const FormatException('Invalid theme');
        }
      } else if (entry.key == 'monet' || entry.key == 'textHalo') {
        if (value is! bool) throw const FormatException('Invalid boolean');
      } else if (value is! num || !value.isFinite || value < 0 || value > 1) {
        throw const FormatException('Invalid opacity');
      }
    }
    return current.copyWith(
      theme: patch['theme'] as String?,
      monet: patch['monet'] as bool?,
      textHalo: patch['textHalo'] as bool?,
      backdropOpacity: (patch['backdropOpacity'] as num?)?.toDouble(),
      surfaceOpacity: (patch['surfaceOpacity'] as num?)?.toDouble(),
    );
  }
}
