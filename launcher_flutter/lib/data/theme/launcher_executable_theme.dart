import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'launcher_theme_package.dart';
import 'theme_top_bar.dart';

enum LauncherThemeSurfaceEngine { dart, html, widget }

class LauncherThemeSurface {
  const LauncherThemeSurface({
    required this.pages,
    required this.engine,
    required this.entry,
    required this.script,
    required this.className,
    required this.mode,
  });

  final Set<String> pages;
  final LauncherThemeSurfaceEngine engine;
  final String entry;
  final String script;
  final String className;
  final String mode;

  bool targets(String page) => pages.contains('*') || pages.contains(page);
}

/// Executable theme resources are resolved only after the plugin package has
/// passed ZIP path and size validation. Paths remain relative in storage.
class LauncherExecutableTheme {
  const LauncherExecutableTheme({
    required this.package,
    required this.installDirectory,
    required this.surfaces,
    this.topBar = const ThemeTopBar(),
    this.assets = const <String>[],
  });

  static const int maxSurfaceBytes = 2 * 1024 * 1024;
  static const int maxWidgetBytes = 512 * 1024;
  static const int maxBackgroundBytes = 5 * 1024 * 1024;
  static const Set<String> pageNames = <String>{
    'status',
    'persona',
    'stickers',
    'voice',
    'moments',
    'reminders',
    'bridge',
    'diagnostics',
    'plugins',
    'settings',
  };

  final LauncherThemePackage package;
  final String installDirectory;
  final List<LauncherThemeSurface> surfaces;
  final ThemeTopBar topBar;
  final List<String> assets;

  LauncherThemeSurface? get fullSurface =>
      package.runtime['layout'] == 'full' ? surfaces.single : null;

  String? get backgroundPath => package.backgroundImage.isEmpty
      ? null
      : p.join(installDirectory, package.backgroundImage);

  String? get backgroundHtmlPath => package.backgroundHtml.isEmpty
      ? null
      : p.join(installDirectory, package.backgroundHtml);

  String? get backgroundScriptPath => package.backgroundScript.isEmpty
      ? null
      : p.join(installDirectory, package.backgroundScript);

  LauncherThemeSurface? surfaceFor(String page) {
    if (fullSurface != null) return null;
    for (final surface in surfaces) {
      if (surface.targets(page)) return surface;
    }
    return null;
  }

  String absolutePath(String relative) => p.join(installDirectory, relative);

  static LauncherExecutableTheme parse({
    required LauncherThemePackage package,
    required String installDirectory,
    required Set<String> archiveFiles,
    bool checkFiles = false,
  }) {
    final hasBackground =
        package.backgroundImage.isNotEmpty || package.backgroundHtml.isNotEmpty;
    final hasChrome = package.runtime['chrome'] is Map &&
        (package.runtime['chrome'] as Map).isNotEmpty;
    if (package.runtime.isEmpty && !hasBackground) {
      throw const LauncherThemeException('主题必须声明全局壁纸或至少一个页面界面。');
    }
    final ui = package.runtime;
    final full = ui['layout'] == 'full';
    _rejectUnknown(
        ui,
        full
            ? const <String>{
                'layout',
                'engine',
                'entry',
                'script',
                'fallback',
                'assets'
              }
            : const <String>{'surfaces', 'chrome'},
        'ui');
    if (full &&
        (ui['engine'] != 'html' ||
            ui['fallback'] != 'native' ||
            ui['entry'] is! String ||
            !(ui['entry'] as String).toLowerCase().endsWith('.html') ||
            (ui['script'] != null &&
                (ui['script'] is! String ||
                    !(ui['script'] as String)
                        .toLowerCase()
                        .endsWith('.js'))))) {
      throw const LauncherThemeException(
          '完整主题要求 HTML 入口、JavaScript 脚本及 native 回退。');
    }
    final assets = <String>[];
    final rawAssets = ui['assets'] ?? const <Object?>[];
    if (rawAssets is! List || rawAssets.length > 50) {
      throw const LauncherThemeException('ui.assets 必须是最多 50 项的资源路径数组。');
    }
    for (final raw in rawAssets) {
      final asset = _asset(raw, 'ui.assets');
      if (!RegExp(r'\.(?:css|js|png|jpg|jpeg|webp|gif|svg|woff|woff2|ttf)$',
                  caseSensitive: false)
              .hasMatch(asset) ||
          assets.contains(asset) ||
          !archiveFiles.contains(asset)) {
        throw const LauncherThemeException('主题附加资源重复、缺失或类型不支持。');
      }
      if (checkFiles) _checkFileSize(installDirectory, asset, maxSurfaceBytes);
      assets.add(asset);
    }
    final rawSurfaces = full
        ? <Object?>[
            <String, dynamic>{
              'pages': ['*'],
              'engine': 'html',
              'entry': ui['entry'],
              if (ui['script'] != null) 'script': ui['script'],
            }
          ]
        : ui['surfaces'] ?? const <Object?>[];
    if (rawSurfaces is! List ||
        rawSurfaces.length > 12 ||
        (rawSurfaces.isEmpty && !hasBackground && !hasChrome)) {
      throw const LauncherThemeException('ui.surfaces 必须包含 1–12 个界面，除非主题声明壁纸。');
    }
    final seenPages = <String>{};
    final surfaces = <LauncherThemeSurface>[];
    for (var index = 0; index < rawSurfaces.length; index++) {
      final raw = rawSurfaces[index];
      if (raw is! Map<String, dynamic>) {
        throw LauncherThemeException('ui.surfaces[$index] 必须是对象。');
      }
      _rejectUnknown(
        raw,
        const <String>{
          'page',
          'pages',
          'engine',
          'entry',
          'script',
          'class',
          'mode',
        },
        'ui.surfaces[$index]',
      );
      final pages = <String>{};
      if (raw['page'] != null) {
        pages.add(_page(raw['page'], 'ui.surfaces[$index].page'));
      }
      if (raw['pages'] != null) {
        final values = raw['pages'];
        if (values is! List || values.isEmpty) {
          throw LauncherThemeException(
            'ui.surfaces[$index].pages 必须是非空数组。',
          );
        }
        for (final value in values) {
          pages.add(_page(value, 'ui.surfaces[$index].pages'));
        }
      }
      if (pages.isEmpty) {
        throw LauncherThemeException('ui.surfaces[$index] 未指定 page/pages。');
      }
      final engineName = _text(raw['engine'] ?? 'widget');
      final engine = switch (engineName) {
        'dart' => LauncherThemeSurfaceEngine.dart,
        'html' => LauncherThemeSurfaceEngine.html,
        'widget' => LauncherThemeSurfaceEngine.widget,
        _ => throw LauncherThemeException(
            'ui.surfaces[$index].engine 只支持 dart/html/widget。',
          ),
      };
      final entry = _asset(raw['entry'], 'ui.surfaces[$index].entry');
      final script = raw['script'] == null
          ? ''
          : _asset(raw['script'], 'ui.surfaces[$index].script');
      final className =
          raw['class'] == null ? 'ThemePage' : _text(raw['class']);
      if (engine == LauncherThemeSurfaceEngine.dart &&
          !RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(className)) {
        throw const LauncherThemeException('Dart 主题 class 名无效。');
      }
      final mode = _text(raw['mode'] ?? 'replace');
      if (mode != 'replace' && mode != 'overlay') {
        throw const LauncherThemeException('主题界面 mode 只支持 replace/overlay。');
      }
      for (final page in pages) {
        if (!seenPages.add(page)) {
          throw LauncherThemeException('同一页面只能声明一个主题界面：$page');
        }
      }
      if (!archiveFiles.contains(entry)) {
        throw LauncherThemeException('主题包缺少界面资源：$entry');
      }
      if (script.isNotEmpty && !archiveFiles.contains(script)) {
        throw LauncherThemeException('主题包缺少脚本资源：$script');
      }
      final entryLimit = engine == LauncherThemeSurfaceEngine.widget
          ? maxWidgetBytes
          : maxSurfaceBytes;
      if (checkFiles) _checkFileSize(installDirectory, entry, entryLimit);
      if (script.isNotEmpty) {
        if (checkFiles) {
          _checkFileSize(installDirectory, script, maxSurfaceBytes);
        }
      }
      if (checkFiles && engine == LauncherThemeSurfaceEngine.widget) {
        _validateWidgetDocument(p.join(installDirectory, entry));
      }
      surfaces.add(
        LauncherThemeSurface(
          pages: Set<String>.unmodifiable(pages),
          engine: engine,
          entry: entry,
          script: script,
          className: className,
          mode: mode,
        ),
      );
    }
    if (package.backgroundImage.isNotEmpty) {
      if (!archiveFiles.contains(package.backgroundImage)) {
        throw LauncherThemeException(
          '主题包缺少背景图片：${package.backgroundImage}',
        );
      }
      if (!RegExp(r'\.(?:png|jpe?g|webp|gif)$', caseSensitive: false)
          .hasMatch(package.backgroundImage)) {
        throw const LauncherThemeException('主题背景只支持 PNG/JPEG/WebP/GIF。');
      }
      if (checkFiles) {
        _checkFileSize(
          installDirectory,
          package.backgroundImage,
          maxBackgroundBytes,
        );
      }
    }
    if (package.backgroundHtml.isNotEmpty) {
      if (!archiveFiles.contains(package.backgroundHtml)) {
        throw LauncherThemeException('主题包缺少 HTML 壁纸：${package.backgroundHtml}');
      }
      if (checkFiles) {
        _checkFileSize(
            installDirectory, package.backgroundHtml, maxSurfaceBytes);
      }
      if (package.backgroundScript.isNotEmpty) {
        if (!archiveFiles.contains(package.backgroundScript)) {
          throw LauncherThemeException('主题包缺少壁纸脚本：${package.backgroundScript}');
        }
        if (checkFiles) {
          _checkFileSize(
              installDirectory, package.backgroundScript, maxSurfaceBytes);
        }
      }
    }
    final previewPath = package.metadata['preview'];
    if (previewPath != null) {
      final declared = <String>{
        ...assets,
        package.backgroundImage,
      };
      if (previewPath is! String ||
          !declared.contains(previewPath) ||
          !archiveFiles.contains(previewPath)) {
        throw const LauncherThemeException('主题预览图片必须是已声明且存在的图片资源。');
      }
      if (checkFiles) {
        _checkFileSize(installDirectory, previewPath, maxBackgroundBytes);
      }
    }
    if (surfaces.isEmpty && !hasBackground && !hasChrome) {
      throw const LauncherThemeException('主题必须声明全局壁纸或页面界面。');
    }
    // 仅在安装路径和大小检查通过后读取，避免每次状态刷新都解析文档。
    var topBar = const ThemeTopBar();
    if (checkFiles) {
      for (final surface in surfaces) {
        if (surface.engine != LauncherThemeSurfaceEngine.html) continue;
        final file = File(p.join(installDirectory, surface.entry));
        topBar = ThemeTopBar.parse(
            utf8.decode(file.readAsBytesSync(), allowMalformed: true));
        if (topBar.slots.isNotEmpty) break;
      }
    }
    return LauncherExecutableTheme(
      topBar: topBar,
      package: package,
      installDirectory: installDirectory,
      surfaces: List<LauncherThemeSurface>.unmodifiable(surfaces),
      assets: List<String>.unmodifiable(assets),
    );
  }

  static void _validateWidgetDocument(String path) {
    final decoded = jsonDecode(File(path).readAsStringSync());
    if (decoded is! Map<String, dynamic> ||
        decoded['type'] is! String ||
        decoded['type'] == '') {
      throw const LauncherThemeException('Widget 主题根节点必须包含 type。');
    }
    _walkWidget(decoded, 0);
  }

  static void _walkWidget(Object? value, int depth) {
    if (value == null) return;
    if (depth > 32) {
      throw const LauncherThemeException('Widget 主题层级超过 32。');
    }
    if (value is List) {
      if (value.length > 256) {
        throw const LauncherThemeException('Widget 主题节点超过 256 个。');
      }
      for (final child in value) {
        _walkWidget(child, depth + 1);
      }
      return;
    }
    if (value is! Map<String, dynamic>) {
      throw const LauncherThemeException('Widget 主题节点必须是对象或数组。');
    }
    if (value['type'] is! String || (value['type'] as String).isEmpty) {
      throw const LauncherThemeException('Widget 主题节点缺少 type。');
    }
    _walkWidget(value['children'], depth + 1);
  }

  static void _checkFileSize(String root, String relative, int limit) {
    final file = File(p.join(root, relative));
    if (!file.existsSync() ||
        file.lengthSync() <= 0 ||
        file.lengthSync() > limit) {
      throw LauncherThemeException('主题资源大小无效：$relative');
    }
  }

  static String _page(Object? value, String field) {
    final page = _text(value);
    if (page != '*' && !pageNames.contains(page)) {
      throw LauncherThemeException('$field 不是已知页面：$page');
    }
    return page;
  }

  static String _asset(Object? value, String field) {
    final path = _text(value).replaceAll('\\', '/');
    if (path.isEmpty ||
        path.startsWith('/') ||
        path.startsWith('../') ||
        path.contains('/../') ||
        !RegExp(r'^[A-Za-z0-9._/-]+$').hasMatch(path)) {
      throw LauncherThemeException('$field 必须是包内安全相对路径。');
    }
    return path;
  }

  static String _text(Object? value) => value is String ? value.trim() : '';

  static void _rejectUnknown(
    Map<String, dynamic> value,
    Set<String> allowed,
    String where,
  ) {
    for (final key in value.keys) {
      if (!allowed.contains(key)) {
        throw LauncherThemeException('$where 含不支持的字段：$key');
      }
    }
  }
}
