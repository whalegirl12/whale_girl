part of 'launcher_controller.dart';

int comparePluginVersions(String left, String right) {
  final strict = comparePluginVersionsStrict(left.trim(), right.trim());
  if (strict != null) return strict;
  final leftParts = left.split(RegExp(r'[.+-]'));
  final rightParts = right.split(RegExp(r'[.+-]'));
  final length = leftParts.length > rightParts.length
      ? leftParts.length
      : rightParts.length;
  for (var index = 0; index < length; index++) {
    final a =
        index < leftParts.length ? int.tryParse(leftParts[index]) ?? 0 : 0;
    final b =
        index < rightParts.length ? int.tryParse(rightParts[index]) ?? 0 : 0;
    if (a != b) return a.compareTo(b);
  }
  return 0;
}

class _PhoneFeatures {
  _PhoneFeatures(this.c);
  final LauncherAppController c;
  bool _testing = false;
  String _testMessage = '';
  bool _writing = false;
  static const actions = {
    'voice-read',
    'voice-toggle',
    'voice-save',
    'voice-check-key',
    'voice-catalog',
    'voice-test',
    'voice-test-status',
    'voice-install-driver',
    'sticker-open',
    'sticker-open-collected',
    'moments-open-pictures',
    'appearance-read',
    'appearance-save',
    'market-read',
    'market-install',
    'market-enabled',
    'market-remove',
  };

  Map<String, dynamic> get _testStatus =>
      {'ok': true, 'running': _testing, 'message': _testMessage};
  Future<void> _testVoice() async {
    try {
      final result = await c.platform.voiceHost.call('test');
      _testMessage = '${result['message'] ?? "请查看文件传输助手"}';
    } catch (_) {
      _testMessage = '语音测试未完成，请在电脑检查桥接和文件传输助手。';
    } finally {
      _testing = false;
    }
  }

  Future<Map<String, dynamic>> dispatch(
      String action, Map<String, dynamic> body) async {
    final writing = const {
      'voice-toggle',
      'voice-save',
      'voice-test',
      'voice-install-driver',
      'appearance-save',
      'market-install',
      'market-enabled',
      'market-remove'
    }.contains(action);
    if (writing && _writing) return {'ok': false, 'error': '另一项设置正在处理，请稍后再试'};
    if (writing) _writing = true;
    try {
      if (action.startsWith('voice-')) {
        final voice = c.platform.voiceHost;
        if (action == 'voice-test-status') return _testStatus;
        if (action == 'voice-install-driver') {
          if (body['confirm'] != true) {
            throw const FormatException('请先确认打开驱动安装程序');
          }
          await c.platform.openVoiceDriver();
          return {'ok': true, 'message': '请在电脑上确认驱动安装。'};
        }
        if (action == 'voice-test') {
          if (body['confirm'] != true) throw const FormatException('请先确认发送语音');
          if (_testing) throw const FormatException('已有语音测试正在进行');
          if (!c.snapshot.bridgeOnline) throw const FormatException('请先启动桥接');
          await voice.call('voice-save', body);
          _testing = true;
          _testMessage = '';
          unawaited(_testVoice());
          return {'ok': true, 'message': '已提交语音测试，请稍后查询结果。'};
        }
        final result = await voice.call(action, body);
        return {...result, if (action == 'voice-read') 'test': _testStatus};
      }
      if (action.startsWith('market-')) return await _market(action, body);
      if (action == 'appearance-read') {
        return {
          'ok': true,
          'dark': c.config.isDark,
          'monet': c.config.monet,
          'halo': c.config.textHalo
        };
      }
      if (action == 'appearance-save') {
        final enabled = body['enabled'];
        if (enabled is! bool) throw const FormatException('开关状态无效');
        final next = switch (body['setting']) {
          'dark' => c.config.copyWith(theme: enabled ? 'dark' : 'light'),
          'monet' => c.config.copyWith(monet: enabled),
          'halo' => c.config.copyWith(textHalo: enabled),
          _ => throw const FormatException('外观设置无效')
        };
        await c.updateConfig(next);
        return {'ok': true, 'message': '电脑外观已更新。'};
      }
      await _openFolder(action, body);
      return {'ok': true, 'message': '已请求在电脑上打开文件夹。'};
    } on FormatException catch (e) {
      return {'ok': false, 'error': e.message};
    } on StateError catch (e) {
      return {'ok': false, 'error': e.message};
    } catch (_) {
      return {'ok': false, 'error': '未能完成操作，请在电脑上检查设置和连接'};
    } finally {
      if (writing) _writing = false;
    }
  }

  Future<void> _openFolder(String action, Map<String, dynamic> body) async {
    final emotion = body['emotion'] ?? '';
    final moments = action == 'moments-open-pictures';
    if (emotion is! String ||
        emotion.length > 80 ||
        (moments && !{'happy', 'angry', 'cute'}.contains(emotion))) {
      throw const FormatException('图片分类无效');
    }
    String path;
    if (action == 'sticker-open-collected' ||
        (action == 'sticker-open' &&
            !c.snapshot.nodeReady &&
            emotion.isEmpty)) {
      path = p.join(c.platform.dataDirectory,
          action == 'sticker-open-collected' ? '收集的表情包' : 'stickers');
      await Directory(path).create(recursive: true);
    } else {
      final result = await c.api.post(
          moments ? '/api/moments/publish-folder' : '/api/stickers/open-folder',
          {'emotion': emotion, 'open': false});
      path = result.string('dir');
      if (!result.ok ||
          !p.isAbsolute(path) ||
          !await Directory(path).exists()) {
        throw const FormatException('请在电脑上检查内核和图片目录');
      }
    }
    await c.platform.openPath(path);
  }

  bool _needsDesktop(PluginManifest manifest) =>
      manifest.requiresChatAccess ||
      manifest.requiresFullAccess ||
      manifest.isExecutableTheme ||
      manifest.dataAccess.isNotEmpty ||
      manifest.calls.isNotEmpty ||
      manifest.provides.isNotEmpty;

  bool _installable(PluginCatalogEntry? listing, InstalledPlugin? old) =>
      listing != null &&
      listing.manifest.isHostCompatible(c.version,
          appEpoch: pluginHostAppEpoch) &&
      (old == null ||
          (listing.author.trim().toLowerCase() ==
                  old.manifest.author.trim().toLowerCase() &&
              comparePluginVersions(listing.version, old.manifest.version) >
                  0));

  Future<Map<String, dynamic>> _market(
      String action, Map<String, dynamic> body) async {
    final service = c.pluginMarket;
    final installed = {
      for (final item in await service.listInstalled()) item.id: item
    };
    final catalog = <String, PluginCatalogEntry>{};
    if (action == 'market-read' || action == 'market-install') {
      try {
        for (final item
            in await service.catalog().timeout(const Duration(seconds: 12))) {
          catalog[item.id] = item;
        }
      } catch (_) {
        if (action == 'market-install') {
          throw const FormatException('无法读取插件市场，请稍后重试');
        }
      }
    }
    if (action == 'market-read') {
      final items = <Map<String, dynamic>>[];
      for (final id in {...installed.keys, ...catalog.keys}) {
        final old = installed[id];
        final manifest = old?.manifest ?? catalog[id]!.manifest;
        items.add({
          'id': id,
          'label': manifest.name,
          'description': manifest.description,
          'author': manifest.author,
          'version': manifest.version,
          'kind': manifest.isTheme
              ? 'theme'
              : manifest.requiresChatAccess
                  ? 'message'
                  : 'tool',
          'installed': old != null,
          'enabled': manifest.isTheme
              ? c.activeThemePluginId == id
              : old?.enabled == true,
          'canInstall': _installable(catalog[id], old),
          'fullAccess': _needsDesktop(manifest),
        });
      }
      return {'ok': true, 'online': catalog.isNotEmpty, 'items': items};
    }
    final id = body['id'];
    if (id is! String || id.isEmpty) throw const FormatException('插件编号无效');
    final item = installed[id];
    if (action == 'market-install' ||
        (action == 'market-enabled' && body['enabled'] == true)) {
      final features = (await c.api.get('/api/features')).data['features'];
      if (features is! List ||
          !features.any(
              (f) => f is Map && f['key'] == 'plugins' && f['value'] == true)) {
        throw const FormatException('请先打开插件总开关');
      }
      if (!await c.disclaimerAcknowledged()) {
        throw const FormatException('请先在电脑端阅读并确认插件免责声明');
      }
    }
    if (action == 'market-install') {
      final listing = catalog[id];
      if (listing != null) {
        final incompatibility = listing.manifest
            .hostCompatibilityError(c.version, appEpoch: pluginHostAppEpoch);
        if (incompatibility != null) throw FormatException(incompatibility);
      }
      if (listing == null || !_installable(listing, item)) {
        throw const FormatException('未找到可安装的兼容版本');
      }
      if (item != null && (item.enabled || c.activeThemePluginId == id)) {
        throw const FormatException('请先停用此插件再更新');
      }
      await service.install(
        await service.downloadPackage(listing, hostVersion: c.version),
        replaceExisting: item != null,
        hostVersion: c.version,
      );
      return {'ok': true, 'message': '插件已安装，请按需确认权限。'};
    }
    if (item == null) throw const FormatException('电脑上未找到这个插件');
    if (action == 'market-remove' || body['enabled'] == false) {
      if (c.activeThemePluginId == id) await c.clearThemePackage();
      if (action == 'market-remove') {
        await service.uninstall(id);
      } else {
        await service.disable(id);
      }
    } else if (body['enabled'] == true) {
      if (_needsDesktop(item.manifest)) {
        throw const FormatException('请在电脑插件市场确认权限并启用');
      }
      final incompatibility = item.manifest.hostCompatibilityError(c.version,
          appEpoch: pluginHostAppEpoch);
      if (incompatibility != null) throw FormatException(incompatibility);
      if (item.manifest.isTheme) {
        await c.applyThemePackage(id, item.bundle.entryBytes,
            installDirectory: item.installDirectory);
      } else {
        await service.enableForHost(id, c.version);
      }
    } else {
      throw const FormatException('插件开关状态无效');
    }
    return {'ok': true, 'message': '插件状态已更新。'};
  }
}
