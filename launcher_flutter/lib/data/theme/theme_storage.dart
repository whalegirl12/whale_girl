import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

class ThemeStorage {
  ThemeStorage(String dataDirectory, String themeId) {
    if (!RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}$').hasMatch(themeId)) {
      throw const FormatException('Invalid theme storage identity');
    }
    _file = File(p.normalize(
        p.absolute(p.join(dataDirectory, 'theme-storage', '$themeId.json'))));
  }

  static const maxBytes = 64 * 1024;
  late final File _file;
  static final Map<String, Future<void>> _queues = {};

  Future<T> _queue<T>(Future<T> Function() operation) {
    final key = Platform.isWindows ? _file.path.toLowerCase() : _file.path;
    final previous = _queues[key] ?? Future<void>.value();
    final result = previous.then((_) => operation());
    final tail =
        result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    _queues[key] = tail;
    tail.then((_) {
      if (identical(_queues[key], tail)) _queues.remove(key);
    });
    return result;
  }

  void _validateKey(String key) {
    if (key.isEmpty ||
        key.length > 128 ||
        key.contains(RegExp(r'[/\\]')) ||
        key == '..') {
      throw const FormatException('Invalid theme storage key');
    }
  }

  Future<Map<String, Object?>> _read() async {
    final backup = File('${_file.path}.bak');
    final source = await _file.exists() ? _file : backup;
    if (!await source.exists()) return <String, Object?>{};
    if (await source.length() > maxBytes) {
      throw const FormatException('Theme storage exceeds quota');
    }
    final value = jsonDecode(await source.readAsString());
    if (value is! Map<String, dynamic>) {
      throw const FormatException('Invalid theme storage data');
    }
    return Map<String, Object?>.from(value);
  }

  Future<void> _write(Map<String, Object?> value) async {
    final bytes = utf8.encode(jsonEncode(value));
    if (bytes.length > maxBytes) {
      throw const FormatException('Theme storage exceeds 64 KiB quota');
    }
    await _file.parent.create(recursive: true);
    final temporary = File('${_file.path}.tmp');
    final backup = File('${_file.path}.bak');
    await temporary.writeAsBytes(bytes, flush: true);
    if (await _file.exists()) {
      if (await backup.exists()) await backup.delete();
      await _file.rename(backup.path);
    }
    try {
      await temporary.rename(_file.path);
    } catch (_) {
      if (!await _file.exists() && await backup.exists()) {
        await backup.rename(_file.path);
      }
      rethrow;
    }
    if (await backup.exists()) await backup.delete();
  }

  Future<Object?> get(String key) => _queue(() async {
        _validateKey(key);
        return (await _read())[key];
      });

  Future<bool> set(String key, Object? value) => _queue(() async {
        _validateKey(key);
        final data = await _read();
        if (data.containsKey(key) &&
            jsonEncode(data[key]) == jsonEncode(value)) {
          return false;
        }
        data[key] = value;
        await _write(data);
        return true;
      });

  Future<bool> setAll(Map<String, Object?> values) => _queue(() async {
        for (final key in values.keys) {
          _validateKey(key);
        }
        final data = await _read();
        final changed = values.entries.any((entry) =>
            !data.containsKey(entry.key) ||
            jsonEncode(data[entry.key]) != jsonEncode(entry.value));
        if (!changed) return false;
        data.addAll(values);
        await _write(data);
        return true;
      });

  Future<bool> remove(String key) => _queue(() async {
        _validateKey(key);
        final data = await _read();
        if (!data.containsKey(key)) return false;
        data.remove(key);
        await _write(data);
        return true;
      });

  Future<bool> clear() => _queue(() async {
        if ((await _read()).isEmpty) return false;
        await _write(<String, Object?>{});
        return true;
      });
}
