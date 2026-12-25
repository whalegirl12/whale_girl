import '../data/api/launcher_api.dart';

class LauncherMomentsOperations {
  LauncherMomentsOperations(this.api);
  final LauncherApi api;
  Future<Map<String, dynamic>> loadPublishSettings() async {
    final result = await api.get('/api/moments/publish-settings');
    if (!result.ok) throw LauncherApiException(result.error ?? '读取发表设置失败');
    return result.data;
  }

  Future<void> savePublishSettings(Map<String, dynamic> fields) async {
    final result = await api.post('/api/moments/publish-settings', fields);
    if (!result.ok) throw LauncherApiException(result.error ?? '保存发表设置失败');
  }

  Future<void> publishTest(Map<String, dynamic> fields) async {
    final result = await api.post('/api/moments/publish-test', fields);
    if (!result.ok) throw LauncherApiException(result.error ?? '发表失败');
  }

  Future<Map<String, dynamic>> publishFolder(String emotion) async {
    final result =
        await api.post('/api/moments/publish-folder', {'emotion': emotion});
    if (!result.ok) throw LauncherApiException(result.error ?? '打开失败');
    return result.data;
  }

  Future<Map<String, dynamic>> loadAutomationSettings() async {
    final result = await api.get('/api/moments/settings');
    if (!result.ok) throw LauncherApiException(result.error ?? '读取自动策略失败');
    return result.data;
  }

  Future<void> saveAutomationSettings(Map<String, dynamic> fields) async {
    final result = await api.post('/api/moments/settings', fields);
    if (!result.ok) throw LauncherApiException(result.error ?? '保存自动策略失败');
  }

  Future<Map<String, dynamic>> loadAutoComment() async {
    final result = await api.get('/api/moments/auto-comment');
    if (!result.ok) {
      throw LauncherApiException(result.error ?? '读取主动评论设置失败');
    }
    return result.data;
  }

  Future<void> saveAutoComment(Map<String, dynamic> fields) async {
    final result = await api.post('/api/moments/settings', fields);
    if (!result.ok) {
      throw LauncherApiException(result.error ?? '保存主动评论设置失败');
    }
  }

  Future<List<Map<String, dynamic>>> contacts() async => (await api.contacts())
      .map((item) => Map<String, dynamic>.from(item))
      .toList();

  Future<Map<String, dynamic>> loadCommentSnapshot() async {
    final result = await api.get('/api/moments/comments/snapshot');
    if (!result.ok) throw LauncherApiException(result.error ?? '读取评论助手状态失败');
    return Map<String, dynamic>.from(result.data);
  }

  Future<void> commentAction(String action,
      {required String account, String? id, String? content}) async {
    if (!{'check', 'reply', 'generate', 'ignore'}.contains(action) ||
        account.trim().isEmpty) {
      throw const LauncherApiException('评论助手参数无效');
    }
    final path = action == 'check'
        ? '/api/moments/comments/check'
        : '/api/moments/comments/$action';
    final body = <String, dynamic>{'account': account};
    if (action != 'check') {
      if (id == null || id.trim().isEmpty) {
        throw const LauncherApiException('评论助手缺少动态 ID');
      }
      body['id'] = id;
      if (content != null) body['content'] = content;
    }
    final result = await api.post(path, body);
    if (!result.ok) throw LauncherApiException(result.error ?? '操作提交失败');
  }

  Future<void> saveCommentSettings(
      {required String account,
      required int revision,
      required Map<String, dynamic> settings}) async {
    if (account.trim().isEmpty) {
      throw const LauncherApiException('评论助手缺少账号');
    }
    final result = await api.post('/api/moments/comments/settings', {
      'account': account,
      'revision': revision,
      'settings': settings,
    });
    if (!result.ok) {
      throw LauncherApiException(result.error ?? '保存评论助手设置失败');
    }
  }

  Future<Map<String, dynamic>> previewAutoComment() async {
    final result =
        await api.post('/api/moments/auto-comment/preview', const {});
    if (!result.ok) throw LauncherApiException(result.error ?? '试写失败');
    return result.data;
  }

  Future<Map<String, dynamic>?> loadLatest() async {
    final result = await api.get('/api/moments/latest');
    if (!result.ok) return null;
    final snapshot = result.data['snapshot'];
    return snapshot is Map<String, dynamic>
        ? Map<String, dynamic>.from(snapshot)
        : null;
  }

  Future<Map<String, dynamic>> read({
    required int limit,
    required String keyword,
    required String username,
    required bool own,
    bool Function()? isActive,
  }) async {
    final request = await api.post('/api/moments/read', {
      'limit': limit,
      'keyword': keyword,
      'username': username,
      'own': own,
    });
    if (!request.ok) throw LauncherApiException(request.error ?? '读取请求失败');
    final id = request.data['id'];
    if (id == null) throw const LauncherApiException('读取请求未返回任务 ID');
    return waitResult('$id', isActive: isActive);
  }

  Future<Map<String, dynamic>> interact({
    required String action,
    required String publisher,
    required String keyword,
    required String content,
    required String replyTo,
    bool Function()? isActive,
  }) async {
    final request = await api.post('/api/moments/action', {
      'action': action,
      'publisher': publisher,
      'keyword': keyword,
      'content': content,
      'replyTo': replyTo,
    });
    if (!request.ok) throw LauncherApiException(request.error ?? '互动请求失败');
    final id = request.data['id'];
    if (id == null) throw const LauncherApiException('互动请求未返回任务 ID');
    return waitResult('$id', isActive: isActive);
  }

  Future<Map<String, dynamic>> waitResult(String id,
      {bool Function()? isActive}) async {
    for (var attempt = 0; attempt < 240; attempt++) {
      if (isActive != null && !isActive()) {
        throw const LauncherApiException('页面已关闭');
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final result =
          await api.get('/api/moments/result?id=${Uri.encodeComponent(id)}');
      if (!result.ok) throw LauncherApiException(result.error ?? '读取失败');
      final status = result.data['status'];
      if (status == 'unconfirmed') {
        // 内核已把「界面操作可能执行了但结果没核验」标成终态：立即把原话交给用户，
        // 不能继续轮询到超时再误报「桥接不在线」，否则用户可能重复点赞/评论。
        final error = result.data['error'];
        throw LauncherApiException(error is String && error.trim().isNotEmpty
            ? error.trim()
            : '操作结果待确认，请在微信中核实，不要重复操作');
      }
      if (const ['error', 'failed', 'cancelled'].contains(status)) {
        throw LauncherApiException('${result.data['error']}');
      }
      if (status == 'done' || result.data['snapshot'] is Map) {
        return result.data['snapshot'] is Map
            ? Map<String, dynamic>.from(result.data['snapshot'] as Map)
            : Map<String, dynamic>.from(result.data);
      }
    }
    throw const LauncherApiException('操作超时，请确认桥接在线');
  }
}
