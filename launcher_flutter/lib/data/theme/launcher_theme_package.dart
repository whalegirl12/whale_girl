import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/painting.dart';
import 'package:path/path.dart' as p;

import '../../ui/tokens/launcher_tokens.dart';

class LauncherThemeException implements Exception {
  const LauncherThemeException(this.message);

  final String message;

  @override
  String toString() => message;
}

class LauncherThemePackage {
  const LauncherThemePackage({
    required this.schema,
    required this.id,
    required this.name,
    required this.author,
    required this.version,
    required this.colors,
    required this.fontFamily,
    required this.fontScale,
    required this.corner,
    required this.spacing,
    required this.dialogSurface,
    required this.dialogBorder,
    required this.dialogCorner,
    this.backgroundImage = '',
    this.backgroundHtml = '',
    this.backgroundScript = '',
    this.backgroundFit = 'cover',
    this.backgroundBlur = 0,
    this.backgroundOpacity = 1,
    this.runtime = const <String, dynamic>{},
    this.metadata = const <String, dynamic>{},
  });

  static const int schemaVersion = 1;
  static const int maxBytes = 64 * 1024;
  static const List<String> colorTokens = <String>[
    'accent',
    'background',
    'surface',
    'text',
    'muted',
    'border',
    'field',
  ];
  static const List<String> fontFamilies = <String>[
    'Microsoft YaHei UI',
    'Microsoft YaHei',
    'Segoe UI',
    'SimSun',
  ];
  static const double minScale = 0.85;
  static const double maxScale = 1.15;
  static const int minCorner = 0;
  static const int maxCorner = 24;
  static const double textContrast = 4.5;
  static const double accentContrast = 3.0;

  final Map<String, dynamic> metadata;

  final int schema;
  final String id;
  final String name;
  final String author;
  final String version;
  final Map<String, Color> colors;
  final String fontFamily;
  final double fontScale;
  final int corner;
  final double spacing;
  final Color? dialogSurface;
  final Color? dialogBorder;
  final int dialogCorner;
  final String backgroundImage;
  final String backgroundHtml;
  final String backgroundScript;
  final String backgroundFit;
  final double backgroundBlur;
  final double backgroundOpacity;
  final Map<String, dynamic> runtime;

  bool supportsHost({required String platform, required String sdkVersion}) {
    final compatibility = metadata['compatibility'];
    if (compatibility is! Map) return true;
    final platforms = compatibility['platforms'];
    if (platforms is List && !platforms.contains(platform)) return false;
    final range = compatibility['sdk'];
    if (range is! String) return true;
    List<int>? version(String value) {
      if (!RegExp(r'^\d+\.\d+\.\d+$').hasMatch(value)) return null;
      return value.split('.').map(int.parse).toList();
    }

    final actual = version(sdkVersion);
    final expected =
        version(range.startsWith('^') ? range.substring(1) : range);
    if (actual == null || expected == null) return false;
    int compare(List<int> a, List<int> b) {
      for (var i = 0; i < 3; i++) {
        if (a[i] != b[i]) return a[i].compareTo(b[i]);
      }
      return 0;
    }

    if (!range.startsWith('^')) return compare(actual, expected) == 0;
    final upper = expected[0] > 0
        ? [expected[0] + 1, 0, 0]
        : expected[1] > 0
            ? [0, expected[1] + 1, 0]
            : [0, 0, expected[2] + 1];
    return compare(actual, expected) >= 0 && compare(actual, upper) < 0;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        ...metadata,
        'schema': schema,
        'id': id,
        'name': name,
        if (author.isNotEmpty) 'author': author,
        if (version.isNotEmpty) 'version': version,
        if (colors.isNotEmpty)
          'colors': <String, dynamic>{
            for (final token in colorTokens)
              if (colors[token] case final color?) token: toHex(color),
          },
        if (fontFamily.isNotEmpty || (fontScale - 1).abs() > 0.001)
          'font': <String, dynamic>{
            if (fontFamily.isNotEmpty) 'family': fontFamily,
            if ((fontScale - 1).abs() > 0.001)
              'scale': double.parse(fontScale.toStringAsFixed(3)),
          },
        if (corner >= 0 || (spacing - 1).abs() > 0.001)
          'metrics': <String, dynamic>{
            if (corner >= 0) 'corner': corner,
            if ((spacing - 1).abs() > 0.001)
              'spacing': double.parse(spacing.toStringAsFixed(3)),
          },
        if (dialogSurface != null || dialogBorder != null || dialogCorner >= 0)
          'dialog': <String, dynamic>{
            if (dialogSurface != null) 'surface': toHex(dialogSurface!),
            if (dialogBorder != null) 'border': toHex(dialogBorder!),
            if (dialogCorner >= 0) 'corner': dialogCorner,
          },
        if (backgroundImage.isNotEmpty || backgroundHtml.isNotEmpty)
          'background': <String, dynamic>{
            if (backgroundImage.isNotEmpty) 'image': backgroundImage,
            if (backgroundHtml.isNotEmpty) 'html': backgroundHtml,
            if (backgroundScript.isNotEmpty) 'script': backgroundScript,
            if (backgroundFit != 'cover') 'fit': backgroundFit,
            if (backgroundBlur > 0) 'blur': backgroundBlur,
            if ((backgroundOpacity - 1).abs() > 0.001)
              'opacity': backgroundOpacity,
          },
        if (runtime.isNotEmpty) 'ui': runtime,
      };

  static LauncherThemePackage parse(
    List<int> bytes, {
    bool allowExecutable = false,
  }) {
    if (bytes.isEmpty) {
      throw const LauncherThemeException('主题包是空文件。');
    }
    if (bytes.length > maxBytes) {
      throw const LauncherThemeException('主题包超过 64 KiB 上限。');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw const LauncherThemeException('主题包必须是无 BOM 的 UTF-8 JSON。');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const LauncherThemeException('主题包最外层必须是 JSON 对象。');
    }
    _rejectUnknown(
      decoded,
      <String>{
        'schema',
        'type',
        'compatibility',
        'permissions',
        'settings',
        'preview',
        'id',
        'name',
        'author',
        'version',
        'colors',
        'font',
        'metrics',
        'dialog',
        if (allowExecutable) ...<String>{'background', 'ui'},
      },
      '主题包',
    );
    final schema = _integer(decoded['schema'], 'schema');
    if (schema != schemaVersion) {
      throw const LauncherThemeException('主题包 schema 必须是 1。');
    }
    final metadata = _parseMetadata(decoded);
    final id = _string(decoded['id'], 'id').trim();
    if (!RegExp(r'^[a-z][a-z0-9-]{0,47}$').hasMatch(id)) {
      throw const LauncherThemeException(
        '主题包 id 必须是 1–48 位小写字母、数字或短横线，且以字母开头。',
      );
    }
    final name = _label(decoded['name'], 'name', 40, required: true);
    final author = _label(decoded['author'], 'author', 40, required: false);
    final version = _label(decoded['version'], 'version', 20, required: false);
    if (version.isNotEmpty &&
        !RegExp(r'^\d{1,5}(?:\.\d{1,5}){0,3}$').hasMatch(version)) {
      throw const LauncherThemeException('version 只能是数字版本号。');
    }

    final colors = <String, Color>{};
    final colorsValue = decoded['colors'];
    if (colorsValue != null) {
      if (colorsValue is! Map<String, dynamic>) {
        throw const LauncherThemeException('colors 必须是对象。');
      }
      _rejectUnknown(colorsValue, colorTokens.toSet(), 'colors');
      for (final entry in colorsValue.entries) {
        colors[entry.key] = _parseHex(entry.value, 'colors.${entry.key}');
      }
    }

    var fontFamily = '';
    var fontScale = 1.0;
    final font = decoded['font'];
    if (font != null) {
      if (font is! Map<String, dynamic>) {
        throw const LauncherThemeException('font 必须是对象。');
      }
      _rejectUnknown(font, const <String>{'family', 'scale'}, 'font');
      if (font.containsKey('family')) {
        final raw = _string(font['family'], 'font.family').trim();
        final match = fontFamilies.where(
          (family) => family.toLowerCase() == raw.toLowerCase(),
        );
        if (match.isEmpty) {
          throw const LauncherThemeException(
            'font.family 不在内置字体白名单里。',
          );
        }
        fontFamily = match.first;
      }
      if (font.containsKey('scale')) {
        fontScale = _scale(font['scale'], 'font.scale');
      }
    }

    var corner = -1;
    var spacing = 1.0;
    final metrics = decoded['metrics'];
    if (metrics != null) {
      if (metrics is! Map<String, dynamic>) {
        throw const LauncherThemeException('metrics 必须是对象。');
      }
      _rejectUnknown(metrics, const <String>{'corner', 'spacing'}, 'metrics');
      if (metrics.containsKey('corner')) {
        corner = _corner(metrics['corner'], 'metrics.corner');
      }
      if (metrics.containsKey('spacing')) {
        spacing = _scale(metrics['spacing'], 'metrics.spacing');
      }
    }

    Color? dialogSurface;
    Color? dialogBorder;
    var dialogCorner = -1;
    final dialog = decoded['dialog'];
    if (dialog != null) {
      if (dialog is! Map<String, dynamic>) {
        throw const LauncherThemeException('dialog 必须是对象。');
      }
      _rejectUnknown(
        dialog,
        const <String>{'surface', 'border', 'corner'},
        'dialog',
      );
      if (dialog.containsKey('surface')) {
        dialogSurface = _parseHex(dialog['surface'], 'dialog.surface');
      }
      if (dialog.containsKey('border')) {
        dialogBorder = _parseHex(dialog['border'], 'dialog.border');
      }
      if (dialog.containsKey('corner')) {
        dialogCorner = _corner(dialog['corner'], 'dialog.corner');
      }
    }

    var backgroundImage = '';
    var backgroundHtml = '';
    var backgroundScript = '';
    var backgroundFit = 'cover';
    var backgroundBlur = 0.0;
    var backgroundOpacity = 1.0;
    if (allowExecutable && decoded['background'] != null) {
      final background = decoded['background'];
      if (background is! Map<String, dynamic>) {
        throw const LauncherThemeException('background 必须是对象。');
      }
      _rejectUnknown(
        background,
        const <String>{
          'image',
          'html',
          'script',
          'type',
          'fit',
          'blur',
          'opacity'
        },
        'background',
      );
      if (background.containsKey('image') == background.containsKey('html')) {
        throw const LauncherThemeException('background 必须且只能指定 image 或 html。');
      }
      if (background.containsKey('image')) {
        backgroundImage =
            _themeAssetPath(background['image'], 'background.image');
      } else {
        backgroundHtml = _themeAssetPath(background['html'], 'background.html');
        if (!RegExp(r'\.html?$', caseSensitive: false)
            .hasMatch(backgroundHtml)) {
          throw const LauncherThemeException('background.html 必须是 HTML 文件。');
        }
        if (background.containsKey('script')) {
          backgroundScript =
              _themeAssetPath(background['script'], 'background.script');
        }
      }
      if (background.containsKey('fit')) {
        backgroundFit = _string(background['fit'], 'background.fit');
        if (!const <String>{
          'fill',
          'cover',
          'contain',
          'stretch',
          'none',
        }.contains(backgroundFit)) {
          throw const LauncherThemeException('background.fit 无效。');
        }
      }
      if (background.containsKey('blur')) {
        backgroundBlur = _boundedNumber(
          background['blur'],
          'background.blur',
          minimum: 0,
          maximum: 40,
        );
      }
      if (background.containsKey('opacity')) {
        backgroundOpacity = _boundedNumber(
          background['opacity'],
          'background.opacity',
          minimum: 0,
          maximum: 1,
        );
      }
    }
    var runtime = const <String, dynamic>{};
    if (allowExecutable && decoded['ui'] != null) {
      final ui = decoded['ui'];
      if (ui is! Map<String, dynamic>) {
        throw const LauncherThemeException('ui 必须是对象。');
      }
      runtime = Map<String, dynamic>.unmodifiable(
        jsonDecode(jsonEncode(ui)) as Map<String, dynamic>,
      );
      _validateChrome(runtime['chrome']);
    }

    final package = LauncherThemePackage(
      schema: schema,
      metadata: metadata,
      id: id,
      name: name,
      author: author,
      version: version,
      colors: Map<String, Color>.unmodifiable(colors),
      fontFamily: fontFamily,
      fontScale: fontScale,
      corner: corner,
      spacing: spacing,
      dialogSurface: dialogSurface,
      dialogBorder: dialogBorder,
      dialogCorner: dialogCorner,
      backgroundImage: backgroundImage,
      backgroundHtml: backgroundHtml,
      backgroundScript: backgroundScript,
      backgroundFit: backgroundFit,
      backgroundBlur: backgroundBlur,
      backgroundOpacity: backgroundOpacity,
      runtime: runtime,
    );
    if (package.isEmpty) {
      throw const LauncherThemeException('主题包没有声明任何可生效的 token。');
    }
    package.validateContrast();
    return package;
  }

  static Map<String, dynamic> _parseMetadata(Map<String, dynamic> data) {
    final result = <String, dynamic>{};
    for (final key in [
      'type',
      'compatibility',
      'permissions',
      'settings',
      'preview'
    ]) {
      if (data.containsKey(key)) result[key] = data[key];
    }
    if (result.isEmpty) return const {};
    final type = result['type'];
    if (type != null && !['light', 'partial', 'full'].contains(type)) {
      throw const LauncherThemeException('type 必须是 light、partial 或 full。');
    }
    final compatibility = result['compatibility'];
    if (compatibility != null) {
      if (compatibility is! Map<String, dynamic>) {
        throw const LauncherThemeException('compatibility 必须是对象。');
      }
      _rejectUnknown(compatibility, {'sdk', 'platforms'}, 'compatibility');
      final sdk = compatibility['sdk'];
      if (sdk != null &&
          (sdk is! String || !RegExp(r'^\^?\d+\.\d+\.\d+$').hasMatch(sdk))) {
        throw const LauncherThemeException('sdk 必须是三段版本或 ^ 兼容范围。');
      }
      final platforms = compatibility['platforms'];
      if (platforms != null &&
          (platforms is! List ||
              platforms.isEmpty ||
              platforms.toSet().length != platforms.length ||
              platforms
                  .any((p) => !['windows', 'linux', 'macos'].contains(p)))) {
        throw const LauncherThemeException('platforms 包含无效或重复的平台。');
      }
    }
    final permissions = result['permissions'];
    const allowed = {
      'runtime.read',
      'runtime.control',
      'settings.read',
      'settings.write',
      'persona.read',
      'persona.write',
      'reminders.read',
      'reminders.write',
      'stickers.read',
      'stickers.write',
      'diagnostics.read',
      'plugins.read',
      'voice.read',
      'voice.write',
      'moments.read',
      'moments.write',
      'persona.content.read',
      'persona.content.write',
      'bridge.read',
      'reminders.settings.read',
      'reminders.settings.write',
      'persona.presets.read',
      'persona.presets.write',
      'bridge.control',
      'moments.content.read',
      'navigation',
      'storage',
      'window'
    };
    if (permissions != null &&
        (permissions is! List ||
            permissions.toSet().length != permissions.length ||
            permissions.any((p) => !allowed.contains(p)))) {
      throw const LauncherThemeException('permissions 包含无效或重复的权限。');
    }
    final settings = result['settings'];
    if (settings != null) {
      if (settings is! List || settings.length > 50) {
        throw const LauncherThemeException('settings 必须是最多 50 项的列表。');
      }
      final keys = <String>{};
      for (final item in settings) {
        if (item is! Map<String, dynamic>) {
          throw const LauncherThemeException('设置必须是对象。');
        }
        _rejectUnknown(item, {'key', 'type', 'label', 'default', 'min', 'max'},
            'settings');
        final key = item['key'];
        if (key is! String ||
            !RegExp(r'^[a-zA-Z][a-zA-Z0-9_]{0,47}$').hasMatch(key) ||
            !keys.add(key)) {
          throw const LauncherThemeException('设置 key 无效或重复。');
        }
        _label(item['label'], 'settings.label', 80, required: true);
        final value = item['default'];
        if (item['type'] == 'boolean') {
          if (value is! bool ||
              item.containsKey('min') ||
              item.containsKey('max')) {
            throw const LauncherThemeException('布尔设置默认值或范围无效。');
          }
        } else if (item['type'] == 'number') {
          final min = item['min'];
          final max = item['max'];
          if (value is! num ||
              !value.isFinite ||
              min is! num ||
              !min.isFinite ||
              max is! num ||
              !max.isFinite ||
              min > max ||
              value < min ||
              value > max) {
            throw const LauncherThemeException('数字设置范围或默认值无效。');
          }
        } else {
          throw const LauncherThemeException('设置类型必须是 boolean 或 number。');
        }
      }
    }
    final preview = result['preview'];
    if (preview != null &&
        (preview is! String ||
            preview.isEmpty ||
            preview.startsWith('/') ||
            preview.contains('\\') ||
            preview
                .split('/')
                .any((part) => part.isEmpty || part == '.' || part == '..') ||
            !RegExp(r'\.(?:png|jpe?g|webp|gif)$', caseSensitive: false)
                .hasMatch(preview))) {
      throw const LauncherThemeException('preview 必须是安全的包内图片相对路径。');
    }
    Object? freeze(Object? value) {
      if (value is Map<String, dynamic>) {
        return Map<String, dynamic>.unmodifiable(
            value.map((key, child) => MapEntry(key, freeze(child))));
      }
      if (value is List) return List<Object?>.unmodifiable(value.map(freeze));
      return value;
    }

    return freeze(result) as Map<String, dynamic>;
  }

  static void _validateChrome(Object? raw) {
    if (raw == null) return;
    if (raw is! Map<String, dynamic>) {
      throw const LauncherThemeException('ui.chrome 必须是对象。');
    }
    _rejectUnknown(
        raw,
        const <String>{'navigation', 'topBar', 'typography', 'controls'},
        'ui.chrome');
    void object(Object? value, String path, Set<String> keys) {
      if (value == null) return;
      if (value is! Map<String, dynamic>) {
        throw LauncherThemeException('$path 必须是对象。');
      }
      _rejectUnknown(value, keys, path);
    }

    void stringMap(Object? value, String path, Set<String> keys,
        {required int maxLength}) {
      if (value == null) return;
      if (value is! Map<String, dynamic>) {
        throw LauncherThemeException('$path 必须是对象。');
      }
      for (final entry in value.entries) {
        if (!keys.contains(entry.key)) {
          throw LauncherThemeException('$path.${entry.key} 不受支持。');
        }
        if (entry.value is! String ||
            (entry.value as String).isEmpty ||
            (entry.value as String).length > maxLength) {
          throw LauncherThemeException(
              '$path.${entry.key} 长度必须为 1–$maxLength。');
        }
      }
    }

    const pages = <String>{
      'status',
      'persona',
      'stickers',
      'voice',
      'moments',
      'reminders',
      'bridge',
      'diagnostics',
      'plugins',
      'settings'
    };
    const iconNames = <String>{
      'dashboard',
      'person',
      'stickers',
      'voice',
      'moments',
      'reminders',
      'bridge',
      'diagnostics',
      'plugins',
      'settings'
    };
    final nav = raw['navigation'];
    object(nav, 'ui.chrome.navigation', const {
      'layout',
      'itemStyle',
      'showLabels',
      'width',
      'labels',
      'icons',
      'groupLabels'
    });
    if (nav is Map<String, dynamic>) {
      if (nav['layout'] != null &&
          !const {'sidebar', 'rail', 'bottom'}.contains(nav['layout'])) {
        throw const LauncherThemeException('navigation.layout 无效。');
      }
      if (nav['itemStyle'] != null &&
          !const {'pill', 'tile', 'underline'}.contains(nav['itemStyle'])) {
        throw const LauncherThemeException('navigation.itemStyle 无效。');
      }
      if (nav['showLabels'] != null && nav['showLabels'] is! bool) {
        throw const LauncherThemeException('navigation.showLabels 必须是布尔值。');
      }
      if (nav['width'] != null) {
        _boundedNumber(nav['width'], 'navigation.width',
            minimum: 56, maximum: 280);
      }
      stringMap(nav['labels'], 'navigation.labels', pages, maxLength: 24);
      stringMap(nav['groupLabels'], 'navigation.groupLabels',
          const {'workspace', 'connection', 'system'},
          maxLength: 24);
      final icons = nav['icons'];
      if (icons != null) {
        if (icons is! Map<String, dynamic>) {
          throw const LauncherThemeException('navigation.icons 必须是对象。');
        }
        for (final entry in icons.entries) {
          if (!pages.contains(entry.key) || !iconNames.contains(entry.value)) {
            throw LauncherThemeException('navigation.icons.${entry.key} 无效。');
          }
        }
      }
    }
    const actions = <String>{
      'announcement',
      'theme',
      'settings',
      'restart',
      'power'
    };
    final top = raw['topBar'];
    object(top, 'ui.chrome.topBar', const {
      'style',
      'height',
      'brandTitle',
      'brandIcon',
      'showVersion',
      'showStatus',
      'actions'
    });
    if (top is Map<String, dynamic>) {
      if (top['style'] != null &&
          !const {'solid', 'transparent', 'floating'}.contains(top['style'])) {
        throw const LauncherThemeException('topBar.style 无效。');
      }
      if (top['height'] != null) {
        _boundedNumber(top['height'], 'topBar.height',
            minimum: 40, maximum: 100);
      }
      if (top['brandTitle'] != null &&
          (top['brandTitle'] is! String ||
              (top['brandTitle'] as String).length > 30)) {
        throw const LauncherThemeException(
            'topBar.brandTitle 必须是不超过 30 字符的文本。');
      }
      if (top['brandIcon'] != null &&
          !const {'wave', 'water', 'star', 'heart', 'sparkle', 'leaf', 'whale'}
              .contains(top['brandIcon'])) {
        throw const LauncherThemeException('topBar.brandIcon 无效。');
      }
      for (final key in const ['showVersion', 'showStatus']) {
        if (top[key] != null && top[key] is! bool) {
          throw LauncherThemeException('topBar.$key 必须是布尔值。');
        }
      }
      if (top['actions'] != null) {
        final list = top['actions'];
        if (list is! List ||
            list.any((value) => value is! String || !actions.contains(value)) ||
            list.toSet().length != list.length) {
          throw const LauncherThemeException('topBar.actions 必须是无重复的支持操作列表。');
        }
      }
    }
    final typography = raw['typography'];
    if (typography != null) {
      if (typography is! Map<String, dynamic>) {
        throw const LauncherThemeException('typography 必须是对象。');
      }
      _rejectUnknown(
          typography,
          const {
            'navigation',
            'title',
            'body',
            'control',
            'input',
            'caption',
            'label',
            'value',
            'dialog',
            'code',
            'table',
            'menu',
            'tooltip',
            'brand',
            'navigationGroup',
            'icon'
          },
          'typography');
      for (final entry in typography.entries) {
        object(entry.value, 'typography.${entry.key}',
            const {'size', 'weight', 'lineHeight', 'letterSpacing'});
        final role = entry.value as Map<String, dynamic>;
        if (role['size'] != null) {
          _boundedNumber(role['size'], 'typography.${entry.key}.size',
              minimum: 9, maximum: 40);
        }
        if (role['weight'] != null) {
          final weight =
              _integer(role['weight'], 'typography.${entry.key}.weight');
          if (weight < 100 || weight > 900 || weight % 100 != 0) {
            throw LauncherThemeException(
                'typography.${entry.key}.weight 必须是 100–900 的百位整数。');
          }
        }
        if (role['lineHeight'] != null) {
          _boundedNumber(
              role['lineHeight'], 'typography.${entry.key}.lineHeight',
              minimum: 0.8, maximum: 2.2);
        }
        if (role['letterSpacing'] != null) {
          _boundedNumber(
              role['letterSpacing'], 'typography.${entry.key}.letterSpacing',
              minimum: -2, maximum: 8);
        }
      }
    }
    final controls = raw['controls'];
    object(controls, 'ui.chrome.controls', const {
      'button',
      'input',
      'checkbox',
      'dropdown',
      'slider',
      'chip',
      'switch',
      'progress'
    });
    if (controls is Map<String, dynamic>) {
      for (final name in const ['button', 'input']) {
        final item = controls[name];
        object(item, 'controls.$name', const {'style', 'radius', 'height'});
        if (item is Map<String, dynamic>) {
          final styles = name == 'button'
              ? const {'filled', 'outline', 'ghost', 'text'}
              : const {'filled', 'outline', 'underline'};
          if (item['style'] != null && !styles.contains(item['style'])) {
            throw LauncherThemeException('controls.$name.style 无效。');
          }
          if (item['radius'] != null) {
            _boundedNumber(item['radius'], 'controls.$name.radius',
                minimum: 0, maximum: 28);
          }
          if (item['height'] != null) {
            _boundedNumber(item['height'], 'controls.$name.height',
                minimum: 28, maximum: 72);
          }
        }
      }
      final specs = <String, Map<String, List<num>>>{
        'checkbox': {
          'size': [12, 28],
          'radius': [0, 12],
          'gap': [2, 20]
        },
        'dropdown': {
          'height': [28, 72],
          'radius': [0, 28],
          'padding': [4, 24]
        },
        'slider': {
          'trackHeight': [2, 12],
          'thumbRadius': [6, 18]
        },
        'chip': {
          'height': [24, 48],
          'radius': [0, 24]
        },
        'switch': {
          'padding': [0, 16]
        },
        'progress': {
          'thickness': [1, 12],
          'radius': [0, 12]
        },
      };
      final switchControl = controls['switch'];
      object(switchControl, 'controls.switch', const {'padding', 'tapTarget'});
      if (switchControl is Map<String, dynamic> &&
          switchControl['tapTarget'] != null &&
          !const {'shrink', 'padded'}.contains(switchControl['tapTarget'])) {
        throw const LauncherThemeException('controls.switch.tapTarget 无效。');
      }
      for (final entry in specs.entries) {
        final item = controls[entry.key];
        object(
            item,
            'controls.${entry.key}',
            entry.key == 'switch'
                ? const {'padding', 'tapTarget'}
                : entry.value.keys.toSet());
        if (item is Map<String, dynamic>) {
          for (final field in entry.value.entries) {
            if (item[field.key] != null) {
              _boundedNumber(
                  item[field.key], 'controls.${entry.key}.${field.key}',
                  minimum: field.value[0].toDouble(),
                  maximum: field.value[1].toDouble());
            }
          }
        }
      }
    }
  }

  bool get isEmpty =>
      colors.isEmpty &&
      fontFamily.isEmpty &&
      corner < 0 &&
      dialogSurface == null &&
      dialogBorder == null &&
      dialogCorner < 0 &&
      (fontScale - 1).abs() < 0.001 &&
      (spacing - 1).abs() < 0.001 &&
      backgroundImage.isEmpty &&
      backgroundHtml.isEmpty &&
      runtime.isEmpty;

  void validateContrast() {
    final text = colors['text'];
    final background = colors['background'];
    final accent = colors['accent'];
    final surface = colors['surface'];
    if (text != null &&
        background != null &&
        contrastRatio(text, background) < textContrast) {
      throw const LauncherThemeException('正文色和底色对比度不足（需要 4.5 以上）。');
    }
    if (accent != null &&
        background != null &&
        contrastRatio(accent, background) < accentContrast) {
      throw const LauncherThemeException('主题色和底色对比度不足（需要 3 以上）。');
    }
    if (text != null &&
        surface != null &&
        contrastRatio(text, surface) < textContrast) {
      throw const LauncherThemeException(
        '正文色和卡片底色对比度不足（需要 4.5 以上）。',
      );
    }
    if (text != null &&
        dialogSurface != null &&
        contrastRatio(text, dialogSurface!) < textContrast) {
      throw const LauncherThemeException(
        '正文色和弹窗底色对比度不足（需要 4.5 以上）。',
      );
    }
  }

  String visualDigest() => <String>[
        for (final token in colorTokens)
          '$token=${toHexOrEmpty(colors[token])}',
        'font=$fontFamily',
        'fontScale=$fontScale',
        'corner=$corner',
        'spacing=$spacing',
        'dialog=${toHexOrEmpty(dialogSurface)}',
        'dialogBorder=${toHexOrEmpty(dialogBorder)}',
        'dialogCorner=$dialogCorner',
        'background=$backgroundImage|$backgroundHtml|$backgroundScript',
        'backgroundFit=$backgroundFit',
        'backgroundBlur=$backgroundBlur',
        'backgroundOpacity=$backgroundOpacity',
        'runtime=${jsonEncode(runtime)}',
      ].join('|');

  static String _themeAssetPath(Object? value, String field) {
    final path = _string(value, field).trim().replaceAll('\\', '/');
    if (path.isEmpty ||
        path.startsWith('/') ||
        path.startsWith('../') ||
        path.contains('/../') ||
        !RegExp(r'^[A-Za-z0-9._/-]+$').hasMatch(path)) {
      throw LauncherThemeException('$field 必须是包内安全相对路径。');
    }
    return path;
  }

  static double _boundedNumber(
    Object? value,
    String field, {
    required double minimum,
    required double maximum,
  }) {
    if (value is! num || !value.isFinite) {
      throw LauncherThemeException('$field 必须是数字。');
    }
    final number = value.toDouble();
    if (number < minimum || number > maximum) {
      throw LauncherThemeException('$field 必须在 $minimum 到 $maximum 之间。');
    }
    return number;
  }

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

  static int _integer(Object? value, String field) {
    if (value is! num || value.toInt() != value) {
      throw LauncherThemeException('$field 必须是整数。');
    }
    return value.toInt();
  }

  static String _string(Object? value, String field) {
    if (value is! String) {
      throw LauncherThemeException('$field 必须是字符串。');
    }
    return value;
  }

  static String _label(
    Object? value,
    String field,
    int max, {
    required bool required,
  }) {
    if (value == null && !required) return '';
    if (value is! String) {
      throw LauncherThemeException('$field 必须是字符串。');
    }
    final cleaned = value
        .replaceAll(
          RegExp(
            r'[\u0000-\u001f\u007f\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]',
          ),
          '',
        )
        .trim();
    if (cleaned.length > max) {
      throw LauncherThemeException('$field 太长（最多 $max 个字符）。');
    }
    if (required && cleaned.isEmpty) {
      throw LauncherThemeException('$field 不能为空。');
    }
    return cleaned;
  }

  static double _scale(Object? value, String field) {
    if (value is! num || !value.isFinite) {
      throw LauncherThemeException('$field 必须是数字。');
    }
    final number = value.toDouble();
    if (number < minScale || number > maxScale) {
      throw LauncherThemeException('$field 必须在 $minScale 到 $maxScale 之间。');
    }
    return double.parse(number.toStringAsFixed(3));
  }

  static int _corner(Object? value, String field) {
    final number = _integer(value, field);
    if (number < minCorner || number > maxCorner) {
      throw LauncherThemeException('$field 必须是 0 到 24 的整数。');
    }
    return number;
  }

  static Color _parseHex(Object? value, String field) {
    if (value is! String) {
      throw LauncherThemeException('$field 必须是颜色字符串。');
    }
    final text = value.trim().replaceFirst('#', '');
    if (text.length != 6 && text.length != 8) {
      throw LauncherThemeException('$field 必须是 #RRGGBB 或 #AARRGGBB 颜色。');
    }
    if (!RegExp(r'^[0-9a-fA-F]+$').hasMatch(text)) {
      throw LauncherThemeException('$field 必须是 #RRGGBB 或 #AARRGGBB 颜色。');
    }
    final valueInt = int.parse(text.length == 6 ? 'FF$text' : text, radix: 16);
    return Color(valueInt);
  }

  static String toHex(Color color) {
    final a = (color.a * 255).round().clamp(0, 255);
    final r = (color.r * 255).round().clamp(0, 255);
    final g = (color.g * 255).round().clamp(0, 255);
    final b = (color.b * 255).round().clamp(0, 255);
    return '#${a.toRadixString(16).padLeft(2, '0')}'
            '${r.toRadixString(16).padLeft(2, '0')}'
            '${g.toRadixString(16).padLeft(2, '0')}'
            '${b.toRadixString(16).padLeft(2, '0')}'
        .toUpperCase();
  }

  static String toHexOrEmpty(Color? color) => color == null ? '' : toHex(color);

  static double contrastRatio(Color first, Color second) {
    final one = _luminance(first);
    final two = _luminance(second);
    final light = math.max(one, two);
    final dark = math.min(one, two);
    return (light + 0.05) / (dark + 0.05);
  }

  static double _luminance(Color color) {
    double channel(double value) => value <= 0.04045
        ? value / 12.92
        : math.pow((value + 0.055) / 1.055, 2.4).toDouble();
    return 0.2126 * channel(color.r) +
        0.7152 * channel(color.g) +
        0.0722 * channel(color.b);
  }
}

class LauncherChromeTokens {
  const LauncherChromeTokens({
    this.fontFamily = 'Microsoft YaHei UI',
    this.fontScale = 1,
    this.spacingScale = 1,
    this.cornerBase = LauncherTokens.radiusCard,
    this.dialogCornerBase = LauncherTokens.radiusDialog,
    this.dialogSurface,
    this.dialogBorder,
    this.navigationLayout = 'sidebar',
    this.navigationStyle = 'pill',
    this.navigationLabels = true,
    this.navigationWidth = LauncherTokens.sidebarWidth,
    this.navigationItemLabels = const <String, String>{},
    this.navigationItemIcons = const <String, String>{},
    this.navigationGroupLabels = const <String, String>{},
    this.topBarStyle = 'solid',
    this.topBarHeight = LauncherTokens.topBarHeight,
    this.topBarBrandTitle = '鲸鲸',
    this.topBarBrandIcon = 'wave',
    this.topBarShowVersion = true,
    this.topBarShowStatus = true,
    this.topBarActions = const <String>[
      'announcement',
      'settings',
      'restart',
      'power'
    ],
    this.buttonStyle = 'filled',
    this.buttonHeight = 31,
    this.buttonRadius = LauncherTokens.radiusButton,
    this.inputStyle = 'filled',
    this.inputHeight = 40,
    this.inputRadius = LauncherTokens.radiusField,
    this.checkboxSize = 16,
    this.checkboxRadius = 4,
    this.checkboxGap = 7,
    this.dropdownHeight = 32,
    this.dropdownRadius = LauncherTokens.radiusField,
    this.dropdownPadding = 11,
    this.sliderTrackHeight = 4,
    this.sliderThumbRadius = 10,
    this.chipHeight = 30,
    this.chipRadius = LauncherTokens.radiusChip,
    this.switchPadding = -1,
    this.switchTapTarget = 'padded',
    this.progressThickness = 4,
    this.progressRadius = 0,
    this.typography = const <String, Map<String, double>>{},
  });

  final String fontFamily;
  final double fontScale;
  final double spacingScale;
  final double cornerBase;
  final double dialogCornerBase;
  final Color? dialogSurface;
  final Color? dialogBorder;
  final String navigationLayout,
      navigationStyle,
      topBarStyle,
      topBarBrandTitle,
      topBarBrandIcon,
      buttonStyle,
      inputStyle;
  final bool navigationLabels, topBarShowVersion, topBarShowStatus;
  final double navigationWidth,
      topBarHeight,
      buttonHeight,
      buttonRadius,
      inputHeight,
      inputRadius,
      checkboxSize,
      checkboxRadius,
      checkboxGap,
      dropdownHeight,
      dropdownRadius,
      dropdownPadding,
      sliderTrackHeight,
      sliderThumbRadius,
      chipHeight,
      chipRadius,
      switchPadding,
      progressThickness,
      progressRadius;
  final String switchTapTarget;
  final Map<String, String> navigationItemLabels,
      navigationItemIcons,
      navigationGroupLabels;
  final List<String> topBarActions;
  final Map<String, Map<String, double>> typography;

  double font(String role, double fallback, String property) =>
      typography[role]?[property] ?? fallback;

  FontWeight fontWeight(String role, int fallback) {
    final weight = font(role, fallback.toDouble(), 'weight').round();
    return FontWeight.values[((weight ~/ 100) - 1).clamp(0, 8)];
  }

  factory LauncherChromeTokens.fromPackage(LauncherThemePackage package) {
    return LauncherChromeTokens(
      fontFamily: _platformFont(package.fontFamily),
      fontScale: package.fontScale,
      spacingScale: package.spacing,
      cornerBase: package.corner >= 0
          ? package.corner.toDouble()
          : LauncherTokens.radiusCard,
      dialogCornerBase: package.dialogCorner >= 0
          ? package.dialogCorner.toDouble()
          : package.corner >= 0
              ? package.corner.toDouble()
              : LauncherTokens.radiusDialog,
      dialogSurface: package.dialogSurface,
      dialogBorder: package.dialogBorder,
      navigationLayout: _chrome(package, 'navigation', 'layout', 'sidebar'),
      navigationStyle: _chrome(package, 'navigation', 'itemStyle', 'pill'),
      navigationLabels: _chromeBool(package, 'navigation', 'showLabels', true),
      navigationWidth: _chromeNum(
          package, 'navigation', 'width', LauncherTokens.sidebarWidth),
      navigationItemLabels: _chromeStringMap(package, 'navigation', 'labels'),
      navigationItemIcons: _chromeStringMap(package, 'navigation', 'icons'),
      navigationGroupLabels:
          _chromeStringMap(package, 'navigation', 'groupLabels'),
      topBarBrandTitle: _chrome(package, 'topBar', 'brandTitle', '鲸鲸'),
      topBarBrandIcon: _chrome(package, 'topBar', 'brandIcon', 'wave'),
      buttonStyle: _chrome(package, 'button', 'style', 'filled'),
      buttonHeight: _chromeNum(package, 'button', 'height', 31),
      buttonRadius:
          _chromeNum(package, 'button', 'radius', LauncherTokens.radiusButton),
      inputStyle: _chrome(package, 'input', 'style', 'filled'),
      inputHeight: _chromeNum(package, 'input', 'height', 40),
      inputRadius:
          _chromeNum(package, 'input', 'radius', LauncherTokens.radiusField),
      checkboxSize: _controlNum(package, 'checkbox', 'size', 16),
      checkboxRadius: _controlNum(package, 'checkbox', 'radius', 4),
      checkboxGap: _controlNum(package, 'checkbox', 'gap', 7),
      dropdownHeight: _controlNum(package, 'dropdown', 'height', 32),
      dropdownRadius: _controlNum(
          package, 'dropdown', 'radius', LauncherTokens.radiusField),
      dropdownPadding: _controlNum(package, 'dropdown', 'padding', 11),
      sliderTrackHeight: _controlNum(package, 'slider', 'trackHeight', 4),
      sliderThumbRadius: _controlNum(package, 'slider', 'thumbRadius', 10),
      chipHeight: _controlNum(package, 'chip', 'height', 30),
      chipRadius:
          _controlNum(package, 'chip', 'radius', LauncherTokens.radiusChip),
      switchPadding: _controlNum(package, 'switch', 'padding', -1),
      switchTapTarget: _controlString(package, 'switch', 'tapTarget', 'padded'),
      progressThickness: _controlNum(package, 'progress', 'thickness', 4),
      progressRadius: _controlNum(package, 'progress', 'radius', 0),
      typography: _typography(package),
    );
  }

  static Map<String, dynamic> _chromeMap(
      LauncherThemePackage package, String group) {
    final chrome = package.runtime['chrome'];
    if (chrome is! Map) return const {};
    final value = chrome[group];
    return value is Map<String, dynamic> ? value : const {};
  }

  static Map<String, dynamic> _controlMap(
      LauncherThemePackage package, String name) {
    final controls = _chromeMap(package, 'controls');
    final value = controls[name];
    return value is Map<String, dynamic> ? value : const {};
  }

  static Map<String, dynamic> _groupMap(
          LauncherThemePackage package, String group) =>
      group == 'button' || group == 'input'
          ? _controlMap(package, group)
          : _chromeMap(package, group);

  static String _chrome(
          LauncherThemePackage p, String group, String key, String fallback) =>
      '${_groupMap(p, group)[key] ?? fallback}';
  static bool _chromeBool(
          LauncherThemePackage p, String group, String key, bool fallback) =>
      _groupMap(p, group)[key] is bool
          ? _groupMap(p, group)[key] as bool
          : fallback;
  static double _chromeNum(
          LauncherThemePackage p, String group, String key, double fallback) =>
      _groupMap(p, group)[key] is num
          ? (_groupMap(p, group)[key] as num).toDouble()
          : fallback;
  static String _controlString(
      LauncherThemePackage package, String name, String key, String fallback) {
    final value = _controlMap(package, name)[key];
    return value is String ? value : fallback;
  }

  static double _controlNum(
          LauncherThemePackage p, String name, String key, double fallback) =>
      _controlMap(p, name)[key] is num
          ? (_controlMap(p, name)[key] as num).toDouble()
          : fallback;
  static Map<String, String> _chromeStringMap(
      LauncherThemePackage p, String group, String key) {
    final source = _chromeMap(p, group)[key];
    if (source is! Map) return const <String, String>{};
    return Map<String, String>.unmodifiable({
      for (final entry in source.entries)
        if (entry.value is String) entry.key: entry.value as String,
    });
  }

  static Map<String, Map<String, double>> _typography(LauncherThemePackage p) {
    final source = _chromeMap(p, 'typography');
    return Map<String, Map<String, double>>.unmodifiable({
      for (final entry in source.entries)
        if (entry.value is Map)
          entry.key: Map<String, double>.unmodifiable({
            for (final field in (entry.value as Map).entries)
              if (field.value is num)
                field.key.toString(): (field.value as num).toDouble()
          })
    });
  }

  double radius(double fallback) {
    if ((cornerBase - LauncherTokens.radiusCard).abs() < 0.001) {
      return fallback;
    }
    return cornerBase * fallback / LauncherTokens.radiusCard;
  }

  double scaleSpacing(double value) => value * spacingScale;
  double scaleFont(double value) => value * fontScale;

  static String _platformFont(String requested) {
    if (Platform.isWindows) {
      return requested.isEmpty ? 'Microsoft YaHei UI' : requested;
    }
    return switch (requested) {
      'Microsoft YaHei UI' => 'Noto Sans CJK SC',
      'Microsoft YaHei' => 'Noto Sans CJK SC',
      _ => requested,
    };
  }
}

class LauncherThemeStore {
  LauncherThemeStore(this.dataDirectory);

  final String dataDirectory;

  String get path => p.join(dataDirectory, 'launcher-theme.json');
  String get fallbackPath {
    final local = Platform.environment['LOCALAPPDATA'];
    return p.join(
      local ?? Directory.systemTemp.path,
      'WhaleGirlLauncher',
      'launcher-theme.json',
    );
  }

  String get workspaceFallbackPath => p.join(
        Directory.current.path,
        '.runtime',
        'launcher-theme.json',
      );

  LauncherThemeSelection? loadSelection() {
    final preferred = File(path);
    File? file;
    for (final candidate in <File>[
      preferred,
      File(fallbackPath),
      File(workspaceFallbackPath),
    ]) {
      if (candidate.existsSync()) {
        file = candidate;
        break;
      }
    }
    if (file == null) return null;
    if (!file.existsSync() ||
        file.lengthSync() > LauncherThemePackage.maxBytes + 512) {
      return null;
    }
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded.keys.toSet().containsAll(<String>{'pluginId', 'theme'})) {
        final theme = decoded['theme'];
        final package = LauncherThemePackage.parse(
          utf8.encode(jsonEncode(theme)),
          allowExecutable: true,
        );
        final pluginId = decoded['pluginId'];
        if (pluginId is! String ||
            !RegExp(r'^[a-z][a-z0-9-]{0,47}$').hasMatch(pluginId) ||
            package.id != pluginId) {
          return null;
        }
        return LauncherThemeSelection(package: package, pluginId: pluginId);
      }
      return LauncherThemeSelection(
        package: LauncherThemePackage.parse(file.readAsBytesSync()),
        pluginId: '',
      );
    } catch (_) {
      return null;
    }
  }

  LauncherThemePackage? load() => loadSelection()?.package;

  Future<void> save(
    LauncherThemePackage package, {
    required String pluginId,
  }) async {
    if (!RegExp(r'^[a-z][a-z0-9-]{0,47}$').hasMatch(pluginId) ||
        package.id != pluginId) {
      throw const LauncherThemeException('主题插件 ID 无效。');
    }
    File? file;
    for (final candidate in <File>[
      File(path),
      File(fallbackPath),
      File(workspaceFallbackPath),
    ]) {
      try {
        await candidate.parent.create(recursive: true);
        file = candidate;
        break;
      } on FileSystemException {
        continue;
      }
    }
    if (file == null) {
      throw const LauncherThemeException('没有可写的主题配置目录。');
    }
    final staging =
        File('${file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
    try {
      await staging.writeAsString(
        const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
          'pluginId': pluginId,
          'theme': package.toJson(),
        }),
        flush: true,
      );
      try {
        await staging.rename(file.path);
      } on FileSystemException {
        await file.writeAsString(await staging.readAsString(), flush: true);
      }
    } finally {
      if (await staging.exists()) await staging.delete();
    }
  }

  Future<void> clear() async {
    for (final file in <File>[
      File(path),
      File(fallbackPath),
      File(workspaceFallbackPath),
    ]) {
      if (await file.exists()) await file.delete();
    }
  }
}

class LauncherThemeSelection {
  const LauncherThemeSelection({
    required this.package,
    required this.pluginId,
  });

  final LauncherThemePackage package;
  final String pluginId;
}

LauncherColors applyThemePackage(
  LauncherColors base,
  LauncherThemePackage package,
) {
  final accent = package.colors['accent'] ?? base.accent;
  final background = package.colors['background'] ?? base.bg;
  final surface = package.colors['surface'] ?? base.cardBg;
  final text = package.colors['text'] ?? base.text;
  final border = package.colors['border'] ?? base.cardBorder;
  final field = package.colors['field'] ?? base.fieldBg;
  final dark = base.bg.computeLuminance() < 0.5;
  final fade = text.computeLuminance() > 0.5
      ? const Color(0xFF000000)
      : const Color(0xFFFFFFFF);
  return LauncherColors(
    bg: _keepAlpha(background, base.bg),
    bgDeep: _keepAlpha(
      _blend(
        background,
        dark ? const Color(0xFF000000) : const Color(0xFFFFFFFF),
        0.10,
      ),
      base.bgDeep,
    ),
    bgNav: _keepAlpha(_blend(background, accent, 0.04), base.bgNav),
    bgTop: base.bgTop,
    bgFoot: base.bgFoot,
    bgContent: _keepAlpha(background, base.bgContent),
    cardBg: _keepAlpha(surface, base.cardBg),
    cardBorder: _keepAlpha(border, base.cardBorder),
    line: _keepAlpha(border, base.line),
    lineSoft: _keepAlpha(_blend(border, background, 0.50), base.lineSoft),
    text: _keepAlpha(text, base.text),
    text2: _blend(text, fade, 0.14),
    muted: package.colors['muted'] ?? _blend(text, fade, 0.30),
    dim: _blend(text, fade, 0.44),
    accent: accent,
    accentDim: _blend(background, accent, dark ? 0.10 : 0.07),
    accentSoft: _blend(background, accent, dark ? 0.16 : 0.12),
    ok: base.ok,
    warn: base.warn,
    bad: base.bad,
    idle: base.idle,
    primaryBg: base.primaryBg,
    primaryFg: base.primaryFg,
    primaryHover: base.primaryHover,
    ghostBg: _keepAlpha(_blend(surface, background, 0.25), base.ghostBg),
    ghostHover: _keepAlpha(_blend(surface, accent, 0.10), base.ghostHover),
    hover: _keepAlpha(_blend(surface, accent, 0.10), base.hover),
    fieldBg: _keepAlpha(field, base.fieldBg),
    fieldBorder: _keepAlpha(border, base.fieldBorder),
    popupBg: surface.withValues(alpha: 1),
    chipBg: _keepAlpha(_blend(surface, background, 0.35), base.chipBg),
    surface3: _keepAlpha(_blend(surface, background, 0.15), base.surface3),
    topButtonHover: base.topButtonHover,
    scrollThumb: _keepAlpha(_blend(field, background, 0.35), base.scrollThumb),
    backdropTint: base.backdropTint,
  );
}

void validateThemeAgainstPalette(LauncherThemePackage package) {
  for (final dark in <bool>[true, false]) {
    final colors = applyThemePackage(
      dark ? LauncherColors.dark() : LauncherColors.light(),
      package,
    );
    if (contrastRatio(colors.text, colors.bg) <
            LauncherThemePackage.textContrast ||
        contrastRatio(colors.text2, colors.bg) <
            LauncherThemePackage.accentContrast ||
        contrastRatio(colors.accent, colors.bg) <
            LauncherThemePackage.accentContrast ||
        contrastRatio(colors.text, colors.cardBg) <
            LauncherThemePackage.textContrast ||
        contrastRatio(
                colors.text,
                (package.dialogSurface ?? colors.popupBg)
                    .withValues(alpha: 1)) <
            LauncherThemePackage.textContrast) {
      throw LauncherThemeException(
        '${dark ? '深色' : '浅色'}下最终对比度不足，主题包未应用。',
      );
    }
  }
}

double contrastRatio(Color first, Color second) =>
    LauncherThemePackage.contrastRatio(first, second);

Color _blend(Color first, Color second, double amount) {
  final t = amount.clamp(0.0, 1.0);
  return Color.from(
    alpha: first.a + (second.a - first.a) * t,
    red: first.r + (second.r - first.r) * t,
    green: first.g + (second.g - first.g) * t,
    blue: first.b + (second.b - first.b) * t,
  );
}

Color _keepAlpha(Color color, Color alphaFrom) => Color.from(
      alpha: alphaFrom.a,
      red: color.r,
      green: color.g,
      blue: color.b,
    );
