import 'package:material_ui/material_ui.dart';
import 'dart:typed_data';

import '../../data/theme/launcher_theme_package.dart';

/// Returns only the image explicitly declared by the theme package. Keeping
/// this lookup shared ensures the local manager and market details preview the
/// same verified ZIP member.
List<int>? themePreviewBytes(
  LauncherThemePackage theme,
  Map<String, List<int>> packageFiles,
) {
  final path = theme.metadata['preview'];
  if (path is! String || path.isEmpty) return null;
  return packageFiles[path];
}

String themePermissionSummary(LauncherThemePackage theme) {
  final permissions = theme.metadata['permissions'];
  return permissions is List && permissions.isNotEmpty
      ? '声明权限：${permissions.join('、')}'
      : '未声明额外权限，使用宿主提供的基础接口。';
}

class ThemePackagePreview extends StatelessWidget {
  const ThemePackagePreview({
    super.key,
    required this.theme,
    this.previewBytes,
  });
  final LauncherThemePackage theme;
  final List<int>? previewBytes;

  @override
  Widget build(BuildContext context) {
    final compatibility = theme.metadata['compatibility'];
    final platforms = compatibility is Map ? compatibility['platforms'] : null;
    final sdk = compatibility is Map ? compatibility['sdk'] : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (previewBytes != null && previewBytes!.isNotEmpty) ...[
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.memory(
              Uint8List.fromList(previewBytes!),
              height: 120,
              width: double.infinity,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => const SizedBox(
                  height: 48, child: Center(child: Text('主题预览图片无法显示'))),
            ),
          ),
          const SizedBox(height: 8),
        ],
        const Text('主题配色预览'),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final entry in theme.colors.entries)
            Tooltip(
              message: entry.key,
              child: Semantics(
                label: '${entry.key} 配色',
                child: Container(width: 32, height: 32, color: entry.value),
              ),
            ),
        ]),
        const SizedBox(height: 8),
        const Text('此处展示包内配色，实际界面布局以应用后为准。'),
        Text('平台声明：${platforms is List ? platforms.join('、') : '未限制'}'),
        Text('SDK 要求：${sdk ?? '未限制'}'),
        Text(themePermissionSummary(theme)),
      ]),
    );
  }
}
