import '../data/api/launcher_api.dart';

class LauncherStickersOperations {
  LauncherStickersOperations(this.api);
  final LauncherApi api;
  Future<void> saveConfig(Map<String, dynamic> patch) async {
    await api.patchConfig(patch);
  }

  Future<void> rescan() async {
    final result = await api.post('/api/stickers/rescan', <String, dynamic>{});
    if (!result.ok) throw LauncherApiException(result.error ?? '重新扫描失败');
  }

  Future<Map<String, dynamic>> testSend(String chat, String? emotion) async {
    final result = await api.post('/api/stickers/test', {
      'chat': chat,
      if (emotion != null) 'emotion': emotion,
    });
    if (!result.ok) throw LauncherApiException(result.error ?? '测试失败');
    return result.data;
  }

  Future<void> category(
      {required String action, required String label, String? newLabel}) async {
    final result = await api.post(
        '/api/stickers/category',
        {
          'action': action,
          'label': label,
          if (newLabel != null) 'newLabel': newLabel,
        },
        timeoutSeconds: 30);
    if (!result.ok) throw LauncherApiException(result.error ?? '分类操作失败');
  }

  Future<void> importPresets() async {
    final result = await api.post('/api/stickers/import-presets', const {},
        timeoutSeconds: 30);
    if (!result.ok) throw LauncherApiException(result.error ?? '导入预设失败');
  }

  Future<void> saveMeaning(
      {required String emotion,
      required String name,
      required String hash,
      required Map<String, dynamic> metadata}) async {
    final result = await api.post('/api/stickers/meaning',
        {'emotion': emotion, 'name': name, 'hash': hash, 'metadata': metadata},
        timeoutSeconds: 30);
    if (!result.ok) throw LauncherApiException(result.error ?? '保存表情含义失败');
  }

  Future<void> deleteImage(
      {required String emotion, required String name, String? hash}) async {
    final result = await api.post(
        '/api/stickers/delete',
        {
          'emotion': emotion,
          'name': name,
          if (hash != null && hash.isNotEmpty) 'hash': hash,
        },
        timeoutSeconds: 30);
    if (!result.ok) throw LauncherApiException(result.error ?? '删除图片失败');
  }

  Future<List<String>> uploadBatch(
      {required String emotion,
      required List<Map<String, String>> files}) async {
    final result = await api.post(
        '/api/stickers/upload', {'emotion': emotion, 'files': files},
        timeoutSeconds: 60);
    if (!result.ok) throw LauncherApiException(result.error ?? '添加图片失败');
    return (result.data['uploaded'] as List? ?? const [])
        .whereType<Map<Object?, Object?>>()
        .map((row) => '${row['name']}')
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> saveMeaningBatch(
      List<Map<String, dynamic>> rows) async {
    var saved = 0;
    final failures = <String>[];
    for (final row in rows) {
      try {
        await saveMeaning(
            emotion: row['emotion'] as String,
            name: row['name'] as String,
            hash: row['hash'] as String,
            metadata: Map<String, dynamic>.from(row['metadata'] as Map));
        saved++;
      } catch (error) {
        failures.add('${row['failureLabel'] ?? row['hash']}: $error');
      }
    }
    return {'saved': saved, 'failures': failures};
  }
}
