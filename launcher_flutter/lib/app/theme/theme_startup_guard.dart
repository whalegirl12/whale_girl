import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 未完成的主题启动标记在下次启动时触发原生恢复。
class ThemeStartupGuard {
  ThemeStartupGuard(String dataDirectory)
      : _file = File(p.join(dataDirectory, 'theme-startup.json'));

  final File _file;

  static bool explicitlyRequested(
    List<String> arguments,
    Map<String, String> environment,
  ) =>
      arguments.contains('--safe-mode') ||
      environment['WHALE_LAUNCHER_SAFE_MODE'] == '1';

  bool get needsRecovery {
    if (File('${_file.path}.tmp').existsSync()) return true;
    if (!_file.existsSync()) return false;
    try {
      final value = jsonDecode(_file.readAsStringSync());
      return value is! Map || value['state'] != 'ready';
    } catch (_) {
      return true;
    }
  }

  void begin(String themeId) => _write('loading', themeId);

  void markReady(String themeId) => _write('ready', themeId);

  void markFailed(String themeId) => _write('failed', themeId);

  void _write(String state, String themeId) {
    _file.parent.createSync(recursive: true);
    // 先写临时文件，异常退出导致标记损坏时仍按恢复处理。
    final temporary = File('${_file.path}.tmp');
    temporary.writeAsStringSync(
        jsonEncode({'state': state, 'themeId': themeId}),
        flush: true);
    if (_file.existsSync()) _file.deleteSync();
    temporary.renameSync(_file.path);
  }
}
