import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:archive/archive.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../app/launcher_controller.dart';
import '../../app/theme/theme_settings_drafts.dart';
import '../../app/launcher_theme.dart';
import '../../data/api/launcher_api.dart';
import '../../data/plugins/plugin_market_category.dart';
import '../../data/plugins/plugin_market_service.dart';
import '../../data/theme/launcher_theme_package.dart';
import 'theme_application_flow.dart';
import '../../ui/widgets/theme_package_preview.dart';
import '../../ui/tokens/launcher_tokens.dart';
import '../../ui/widgets/launcher_widgets.dart';
import '../../ui/widgets/plugin_settings_form.dart';
import '../../ui/widgets/plugin_readme_view.dart';
import '../../ui/widgets/plugin_market_layout.dart';
import '../widgets/launcher_markdown.dart';
import '../../data/plugins/plugin_settings_validation.dart';

part 'sticker_pack_market.dart';

enum _MarketSection {
  overview('概览'),
  plugins('功能插件'),
  themes('启动器主题'),
  personas('人设包'),
  stickers('表情包');

  const _MarketSection(this.label);
  final String label;
}

enum _MarketAction { refresh, installLocal, togglePlugins, document }

extension on PluginMarketCategory {
  String get label => switch (this) {
        PluginMarketCategory.chat => '聊天与群聊',
        PluginMarketCategory.models => '模型与检索',
        PluginMarketCategory.memory => '记忆与记录',
        PluginMarketCategory.media => '语音与娱乐',
        PluginMarketCategory.automation => '自动化',
        PluginMarketCategory.utilities => '实用工具',
      };
}

class PluginsPage extends StatefulWidget {
  const PluginsPage({super.key, required this.controller});

  final LauncherAppController controller;

  @override
  State<PluginsPage> createState() => _PluginsPageState();
}

class _PluginsPageState extends State<PluginsPage> {
  final TextEditingController _search = TextEditingController();
  List<PluginCatalogEntry> _catalog = const <PluginCatalogEntry>[];
  List<InstalledPlugin> _installed = const <InstalledPlugin>[];
  List<String> _pluginResidualIds = const <String>[];
  List<LegacyInstalledPlugin> _legacyInstalled = const [];
  List<String> _legacyUpgradeResults = const [];
  bool _pluginCatalogUnavailable = false;
  List<PersonaCatalogEntry> _personas = [];
  List<_StickerPackCatalogEntry> _stickerCatalog =
      const <_StickerPackCatalogEntry>[];
  List<_InstalledStickerPack> _stickerInstalled =
      const <_InstalledStickerPack>[];
  Map<String, MarketFavorite> _favorites = {};
  Map<int, int> _comments = {};
  final Set<String> _savingFavorites = {};
  PluginCatalogEntry? _detailEntry;
  bool _installedView = false;
  _MarketSection _section = _MarketSection.overview;
  PluginMarketCategory? _pluginCategory;
  InstalledPlugin? _settingsItem;
  Map<String, dynamic> _settingsValue = {};
  final _listScroll = ScrollController();
  final _detailScroll = ScrollController();
  final _settingsKey = GlobalKey<PluginSettingsEditorState>();
  PersonaCatalogEntry? _detailPersona;
  _StickerPackManifest? _detailStickerPack;
  _StickerPackPreview? _stickerPreview;
  String? _detailStickerPackData;
  String? _documentTitle;
  String _documentText = '';
  bool _refreshing = false;
  String? _busyId;
  String? _stickerBusyId;
  int _stickerPreviewRequest = 0;
  bool _loading = true;
  bool _disclaimerAccepted = false;
  bool _disclaimerReadComplete = false;
  bool _pluginsEnabled = false;
  bool _featuresLoaded = false;
  bool _stickersEnabled = false;
  bool _stickerLoading = false;
  bool _stickerCatalogLoaded = false;
  bool _stickerInstalledLoaded = false;
  String? _stickerCatalogError;
  String? _stickerInstalledError;
  bool _stickerPreviewLoading = false;
  String? _stickerPreviewError;
  bool _accepting = false;
  String _status = '正在读取市场目录…';
  String _stickerStatus = '';

  LauncherAppController get c => widget.controller;
  PluginMarketService get market => c.pluginMarket;

  @override
  void initState() {
    super.initState();
    _detailScroll.addListener(_updateDisclaimerReadState);
    _refresh();
  }

  @override
  void dispose() {
    _search.dispose();
    _listScroll.dispose();
    _detailScroll.removeListener(_updateDisclaimerReadState);
    _detailScroll.dispose();
    super.dispose();
  }

  Future<void> _refresh({bool forceCatalog = false}) async {
    if (_refreshing) return;
    _refreshing = true;
    setState(() {
      _loading = true;
      _status = '正在刷新市场与已安装插件…';
    });
    final errors = <String>[];
    Future<void> load<T>(String label, Future<T> task, void Function(T) apply,
        {void Function(Object error)? onError}) async {
      try {
        final value = await task;
        if (mounted) setState(() => apply(value));
      } catch (error) {
        errors.add('$label：$error');
        if (mounted && onError != null) setState(() => onError(error));
      }
    }

    try {
      await Future.wait([
        load('市场目录', market.catalog(force: forceCatalog), (value) {
          _catalog = value;
          _pluginCatalogUnavailable = false;
          _loadActivity();
        }, onError: (_) => _pluginCatalogUnavailable = true),
        load('人设目录', market.personaCatalog(force: forceCatalog), (value) {
          _personas = [
            ...value,
            ..._personas
                .where((local) => !value.any((entry) => entry.id == local.id))
          ];
        }),
        load('本地插件', market.listInstalled(), (value) {
          _installed = value;
          _pluginResidualIds = market.residualPluginDataIds();
        }),
        load('旧版插件', market.listLegacyInstalled(),
            (value) => _legacyInstalled = value),
        load('本地人设', market.installedPersonas(), (value) {
          _personas = [
            ..._personas,
            ...value.where(
                (local) => !_personas.any((entry) => entry.id == local.id))
          ];
        }),
        load('免责声明', _loadDisclaimerAcknowledgement(),
            (value) => _disclaimerAccepted = value),
        load('总开关', c.api.get('/api/features'), (value) {
          if (!value.ok) throw StateError(value.error ?? '无法读取总开关');
          final features = value.data['features'];
          bool featureEnabled(String key) =>
              features is List &&
              features.any(
                  (f) => f is Map && f['key'] == key && f['value'] == true);
          _pluginsEnabled = featureEnabled('plugins');
          _stickersEnabled = featureEnabled('stickers');
          _featuresLoaded = true;
        }),
      ]);
      if (mounted) {
        setState(() => _status = errors.isEmpty
            ? ''
            : '${errors.join('；')}。已有内容仍可使用，可通过「更多操作」菜单刷新。');
      }
    } finally {
      _refreshing = false;
      if (mounted) setState(() => _loading = false);
    }
    if (mounted &&
        _showStickerPacks &&
        _stickersEnabled &&
        (forceCatalog ||
            !_stickerCatalogLoaded ||
            !_stickerInstalledLoaded ||
            _stickerCatalogError != null ||
            _stickerInstalledError != null)) {
      _loadStickerMarket();
    }
  }

  Future<void> _loadStickerMarket() async {
    if (_stickerLoading || _loading || !_stickersEnabled) return;
    setState(() {
      _stickerLoading = true;
      _stickerStatus = '正在读取表情包市场…';
    });
    final errors = <String>[];
    Future<void> loadCatalog() async {
      try {
        final catalog = await _fetchStickerPackCatalog();
        if (mounted) {
          setState(() {
            _stickerCatalog = catalog;
            _stickerCatalogLoaded = true;
            _stickerCatalogError = null;
          });
        }
      } catch (error) {
        errors.add('表情包目录：${_stickerErrorText(error)}');
        if (mounted) {
          setState(() => _stickerCatalogError = _stickerErrorText(error));
        }
      }
    }

    Future<void> loadInstalled() async {
      try {
        final installed = await _fetchInstalledStickerPacks();
        if (mounted) {
          setState(() {
            _stickerInstalled = installed;
            _stickerInstalledLoaded = true;
            _stickerInstalledError = null;
          });
        }
      } catch (error) {
        errors.add('已安装表情包：${_stickerErrorText(error)}');
        if (mounted) {
          setState(() => _stickerInstalledError = _stickerErrorText(error));
        }
      }
    }

    await Future.wait(<Future<void>>[loadCatalog(), loadInstalled()]);
    if (!mounted) return;
    setState(() {
      _stickerLoading = false;
      _stickerStatus =
          errors.isEmpty ? '' : '${errors.join('；')}。已有内容仍可使用，可通过「更多操作」菜单刷新。';
    });
  }

  void _resetListScroll() {
    if (_listScroll.hasClients) _listScroll.jumpTo(0);
  }

  void _selectMarketSection(_MarketSection section) {
    if (_section == section) return;
    _resetListScroll();
    setState(() => _section = section);
    if (_showStickerPacks &&
        !_loading &&
        _stickersEnabled &&
        (!_stickerCatalogLoaded ||
            !_stickerInstalledLoaded ||
            _stickerCatalogError != null ||
            _stickerInstalledError != null)) {
      _loadStickerMarket();
    }
  }

  Future<LauncherApiResult> _postStickerPack(
    String action,
    Map<String, dynamic> body, {
    int timeoutSeconds = 20,
  }) =>
      c.api.post(
        '/api/stickers/packs/$action',
        body,
        timeoutSeconds: timeoutSeconds,
      );

  void _requireStickerPackOk(LauncherApiResult result, String action) {
    if (result.ok) return;
    throw _StickerPackException(result.error ?? '表情包$action失败，请稍后重试。');
  }

  Future<List<_StickerPackCatalogEntry>> _fetchStickerPackCatalog() async {
    final result = await _postStickerPack(
      'catalog',
      const <String, dynamic>{},
    );
    _requireStickerPackOk(result, '目录读取');
    final rawItems = result.data['items'];
    if (rawItems == null) return const <_StickerPackCatalogEntry>[];
    if (rawItems is! List) {
      throw const _StickerPackException('表情包目录返回格式无效。');
    }
    return rawItems
        .whereType<Map<dynamic, dynamic>>()
        .map((raw) =>
            _StickerPackCatalogEntry.tryParse(Map<String, dynamic>.from(raw)))
        .whereType<_StickerPackCatalogEntry>()
        .toList(growable: false);
  }

  Future<List<_InstalledStickerPack>> _fetchInstalledStickerPacks() async {
    final result = await _postStickerPack(
      'list',
      const <String, dynamic>{},
    );
    _requireStickerPackOk(result, '已安装列表读取');
    final rawItems = result.data['items'];
    if (rawItems == null) return const <_InstalledStickerPack>[];
    if (rawItems is! List) {
      throw const _StickerPackException('已安装表情包列表返回格式无效。');
    }
    return rawItems
        .whereType<Map<dynamic, dynamic>>()
        .map((raw) =>
            _InstalledStickerPack.tryParse(Map<String, dynamic>.from(raw)))
        .whereType<_InstalledStickerPack>()
        .toList(growable: false);
  }

  Future<_StickerPackPreview> _fetchStickerPackPreview(
    Map<String, dynamic> body,
  ) async {
    final result = await _postStickerPack(
      'preview',
      body,
      timeoutSeconds: 40,
    );
    _requireStickerPackOk(result, '预览');
    final preview = _StickerPackPreview.tryParse(result.data);
    if (preview == null) {
      throw const _StickerPackException('预览返回的数据不完整。');
    }
    return preview;
  }

  Future<List<String>> _reloadStickerPacks() async {
    try {
      final installed = await _fetchInstalledStickerPacks();
      if (mounted) {
        setState(() {
          _stickerInstalled = installed;
          _stickerInstalledLoaded = true;
          _stickerInstalledError = null;
        });
      }
      return const <String>[];
    } catch (error) {
      final message = _stickerErrorText(error);
      if (mounted) {
        setState(() => _stickerInstalledError = message);
      }
      return <String>['已安装表情包：$message'];
    }
  }

  _StickerPackCatalogEntry? _stickerCatalogFor(String id) =>
      _stickerCatalog.where((entry) => entry.manifest.id == id).firstOrNull;

  _InstalledStickerPack? _installedStickerFor(String id) =>
      _stickerInstalled.where((item) => item.manifest.id == id).firstOrNull;

  _StickerPackPreview? _previewFor(_StickerPackManifest manifest) {
    final preview = _stickerPreview;
    if (preview == null) return null;
    if (preview.manifest.id != manifest.id ||
        preview.manifest.version != manifest.version) {
      return null;
    }
    return preview;
  }

  Future<void> _showStickerPackError(
    String title,
    Object error, {
    String recovery = '请确认表情包总开关已开启、内核正在运行，然后重试。',
  }) async {
    final message = _stickerErrorText(error);
    if (mounted) setState(() => _stickerStatus = '$title：$message');
    if (!mounted) return;
    await showAppDialog(
      context,
      title: title,
      body: '$message\n\n$recovery',
      confirm: '知道了',
      cancel: '关闭',
      danger: true,
    );
  }

  Future<void> _openStickerPackDetail(
    _StickerPackManifest manifest, {
    String? localData,
  }) async {
    if (_detailScroll.hasClients) _detailScroll.jumpTo(0);
    final request = ++_stickerPreviewRequest;
    setState(() {
      _detailEntry = null;
      _detailPersona = null;
      _documentTitle = null;
      _detailStickerPack = manifest;
      _detailStickerPackData = localData;
      _stickerPreview = null;
      _stickerPreviewError = null;
      _stickerPreviewLoading = _stickersEnabled;
    });
    if (_stickersEnabled) {
      await _loadStickerPackPreview(request, manifest, localData: localData);
    }
  }

  Future<void> _loadStickerPackPreview(
    int request,
    _StickerPackManifest manifest, {
    String? localData,
  }) async {
    try {
      final preview = await _fetchStickerPackPreview(
        localData == null
            ? <String, dynamic>{
                'id': manifest.id,
                'version': manifest.version,
              }
            : <String, dynamic>{'data': localData},
      );
      if (!mounted || request != _stickerPreviewRequest) return;
      setState(() {
        _detailStickerPack = preview.manifest;
        _stickerPreview = preview;
        _stickerPreviewError = null;
        _stickerPreviewLoading = false;
      });
    } catch (error) {
      if (!mounted || request != _stickerPreviewRequest) return;
      setState(() {
        _stickerPreviewError = _stickerErrorText(error);
        _stickerPreviewLoading = false;
      });
    }
  }

  Future<void> _retryStickerPackPreview() async {
    final manifest = _detailStickerPack;
    if (manifest == null || _stickerPreviewLoading || !_stickersEnabled) {
      return;
    }
    final request = ++_stickerPreviewRequest;
    setState(() {
      _stickerPreviewError = null;
      _stickerPreviewLoading = true;
    });
    await _loadStickerPackPreview(
      request,
      manifest,
      localData: _detailStickerPackData,
    );
  }

  Future<void> _installStickerPack(
    _StickerPackManifest requested, {
    String? localData,
  }) async {
    if (!_stickersEnabled) {
      setState(() => _stickerStatus = '请先在「表情包」页开启表情包总开关，再安装或启用表情包。');
      return;
    }
    if (_stickerBusyId != null) return;
    if (_stickerLoading ||
        !_stickerInstalledLoaded ||
        _stickerInstalledError != null) {
      await _showStickerPackError(
        '无法安装表情包',
        const _StickerPackException('尚未成功读取已安装表情包列表。'),
        recovery: '请先刷新表情包市场，再决定安装或更新，避免覆盖已损坏或不一致的包。',
      );
      return;
    }
    final initialInstalled = _installedStickerFor(requested.id);
    if (initialInstalled?.damaged == true) {
      await _showStickerPackError(
        '无法安装表情包',
        const _StickerPackException('当前已安装的表情包已损坏，只能先卸载。'),
        recovery: '请卸载已损坏的版本，再从目录重新安装。',
      );
      return;
    }

    var manifest = requested;
    var preview = _previewFor(manifest);
    if (preview == null) {
      final busy = 'pack:${manifest.id}';
      setState(() {
        _stickerBusyId = busy;
        _stickerStatus = '正在核对 ${manifest.name}…';
      });
      try {
        preview = await _fetchStickerPackPreview(
          localData == null
              ? <String, dynamic>{
                  'id': manifest.id,
                  'version': manifest.version,
                }
              : <String, dynamic>{'data': localData},
        );
        manifest = preview.manifest;
        if (mounted) {
          setState(() {
            _stickerPreview = preview;
            _stickerPreviewError = null;
            _stickerPreviewLoading = false;
            if (_detailStickerPack?.id == manifest.id) {
              _detailStickerPack = manifest;
            }
          });
        }
      } catch (error) {
        if (mounted) setState(() => _stickerBusyId = null);
        await _showStickerPackError('安装表情包失败', error);
        return;
      }
      if (mounted) setState(() => _stickerBusyId = null);
      if (!mounted) return;
    }

    final installed = _installedStickerFor(manifest.id);
    if (installed?.damaged == true) {
      await _showStickerPackError(
        '无法安装表情包',
        const _StickerPackException('当前已安装的表情包已损坏，只能先卸载。'),
        recovery: '请卸载已损坏的版本，再从目录重新安装。',
      );
      return;
    }
    if (installed != null && installed.manifest.author != manifest.author) {
      await _showStickerPackError(
        '无法更新表情包',
        const _StickerPackException('作者信息与已安装版本不一致。'),
        recovery: '请先卸载现有版本，再安装这个表情包。',
      );
      return;
    }
    if (installed != null &&
        _compareVersions(manifest.version, installed.manifest.version) <= 0) {
      setState(() => _stickerStatus = '${manifest.name} 已安装，无需更新。');
      return;
    }

    final updating = installed != null;
    final summary = manifest.description.trim().isEmpty
        ? '作者未提供简介。'
        : manifest.description.trim();
    final confirmed = await showAppDialog(
      context,
      title: updating ? '更新表情包' : '安装表情包',
      body: '${manifest.name} · v${manifest.version}\n'
          '${manifest.author} · ${manifest.category.isEmpty ? '未分类' : manifest.category}\n'
          '${manifest.imageCount} 张图片'
          '${manifest.animatedCount > 0 ? '（含 ${manifest.animatedCount} 张动态图）' : ''}\n\n'
          '$summary\n\n'
          '许可：${manifest.license}\n\n'
          '表情包是纯数据 ZIP，不会执行代码。安装时会校验包体、图片和 JSON。',
      confirm: updating ? '下载并更新' : '下载并安装',
      cancel: '取消',
    );
    if (!confirmed || !mounted) return;

    final body = <String, dynamic>{
      if (localData == null) ...<String, dynamic>{
        'id': manifest.id,
        'version': manifest.version,
      } else
        'data': localData,
      'confirm': true,
      if (preview.sha256.isNotEmpty) 'sha256': preview.sha256,
    };
    setState(() {
      _stickerBusyId = 'pack:${manifest.id}';
      _stickerStatus =
          updating ? '正在更新 ${manifest.name}…' : '正在下载、校验并安装 ${manifest.name}…';
    });
    try {
      final result = await _postStickerPack(
        'install',
        body,
        timeoutSeconds: 90,
      );
      _requireStickerPackOk(result, updating ? '更新' : '安装');
      final rebuilt = _stickerPackInt(result.data['rebuilt']);
      final reloadErrors = await _reloadStickerPacks();
      if (!mounted) return;
      setState(() {
        _detailStickerPackData = null;
        final rebuiltText = rebuilt > 0 ? '，已重建 $rebuilt 张图片的检索向量' : '';
        final reloadText =
            reloadErrors.isEmpty ? '' : '；列表刷新失败：${reloadErrors.join('；')}';
        _stickerStatus =
            '${updating ? '已更新' : '已安装'} ${manifest.name}$rebuiltText$reloadText。';
      });
    } catch (error) {
      if (mounted) setState(() => _stickerBusyId = null);
      await _showStickerPackError(
        updating ? '更新表情包失败' : '安装表情包失败',
        error,
      );
    } finally {
      if (mounted && _stickerBusyId == 'pack:${manifest.id}') {
        setState(() => _stickerBusyId = null);
      }
    }
  }

  Future<void> _setStickerPackEnabled(
    _InstalledStickerPack item,
    bool enabled,
  ) async {
    if (item.damaged) {
      setState(() => _stickerStatus = '表情包已损坏，只能卸载后重新安装。');
      return;
    }
    if (enabled && !_stickersEnabled) {
      setState(() => _stickerStatus = '请先在「表情包」页开启表情包总开关，再启用表情包。');
      return;
    }
    if (_stickerBusyId != null) return;
    setState(() {
      _stickerBusyId = 'pack:${item.manifest.id}';
      _stickerStatus = '${enabled ? '正在启用' : '正在停用'} ${item.manifest.name}…';
    });
    try {
      final result = await _postStickerPack(
        'enable',
        <String, dynamic>{
          'id': item.manifest.id,
          'enabled': enabled,
        },
      );
      _requireStickerPackOk(result, enabled ? '启用' : '停用');
      final reloadErrors = await _reloadStickerPacks();
      if (!mounted) return;
      final suffix =
          reloadErrors.isEmpty ? '' : '；列表刷新失败：${reloadErrors.join('；')}';
      setState(() {
        _stickerStatus =
            '${enabled ? '已启用' : '已停用'} ${item.manifest.name}$suffix。';
      });
    } catch (error) {
      if (mounted) setState(() => _stickerBusyId = null);
      await _showStickerPackError(
        enabled ? '启用表情包失败' : '停用表情包失败',
        error,
      );
    } finally {
      if (mounted && _stickerBusyId == 'pack:${item.manifest.id}') {
        setState(() => _stickerBusyId = null);
      }
    }
  }

  Future<void> _rebuildStickerPack(_InstalledStickerPack item) async {
    if (item.damaged) {
      setState(() => _stickerStatus = '表情包已损坏，只能卸载后重新安装。');
      return;
    }
    if (!_stickersEnabled) {
      setState(() => _stickerStatus = '请先在「表情包」页开启表情包总开关，再重建向量。');
      return;
    }
    if (_stickerBusyId != null) return;
    final confirmed = await showAppDialog(
      context,
      title: '重建检索向量',
      body: '重新扫描 ${item.manifest.name} 的图片并生成检索向量？\n\n'
          '图片与已有含义不会被修改，图片较多时可能需要一些时间。',
      confirm: '开始重建',
      cancel: '取消',
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _stickerBusyId = 'pack:${item.manifest.id}';
      _stickerStatus = '正在重建 ${item.manifest.name} 的检索向量…';
    });
    try {
      final result = await _postStickerPack(
        'rebuild',
        <String, dynamic>{'id': item.manifest.id},
        timeoutSeconds: 120,
      );
      _requireStickerPackOk(result, '向量重建');
      final rebuilt = _stickerPackInt(result.data['rebuilt']);
      await _reloadStickerPacks();
      if (mounted) {
        setState(() => _stickerStatus =
            '已重建 ${item.manifest.name}${rebuilt > 0 ? ' 的 $rebuilt 张图片向量' : ' 的检索向量'}。');
      }
    } catch (error) {
      if (mounted) setState(() => _stickerBusyId = null);
      await _showStickerPackError('重建向量失败', error);
    } finally {
      if (mounted && _stickerBusyId == 'pack:${item.manifest.id}') {
        setState(() => _stickerBusyId = null);
      }
    }
  }

  Future<void> _uninstallStickerPack(_InstalledStickerPack item) async {
    if (_stickerBusyId != null) return;
    final confirmed = await showAppDialog(
      context,
      title: '卸载表情包',
      body: '卸载 ${item.manifest.name}？\n\n'
          '${item.manifest.id} · v${item.manifest.version}\n\n'
          '图片、含义和检索向量会从本机图库移除。此操作不会删除本地原始 ZIP。',
      confirm: '卸载',
      cancel: '取消',
      danger: true,
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _stickerBusyId = 'pack:${item.manifest.id}';
      _stickerStatus = '正在卸载 ${item.manifest.name}…';
    });
    try {
      final result = await _postStickerPack(
        'uninstall',
        <String, dynamic>{
          'id': item.manifest.id,
          'confirm': true,
        },
      );
      _requireStickerPackOk(result, '卸载');
      final reloadErrors = await _reloadStickerPacks();
      if (!mounted) return;
      final suffix =
          reloadErrors.isEmpty ? '' : '；列表刷新失败：${reloadErrors.join('；')}';
      setState(() {
        if (_detailStickerPack?.id == item.manifest.id) {
          _stickerPreviewRequest++;
          _detailStickerPack = null;
          _detailStickerPackData = null;
          _stickerPreview = null;
          _stickerPreviewError = null;
          _stickerPreviewLoading = false;
        }
        _stickerStatus = '已卸载 ${item.manifest.name}$suffix。';
      });
    } catch (error) {
      if (mounted) setState(() => _stickerBusyId = null);
      await _showStickerPackError('卸载表情包失败', error);
    } finally {
      if (mounted && _stickerBusyId == 'pack:${item.manifest.id}') {
        setState(() => _stickerBusyId = null);
      }
    }
  }

  Future<void> _loadActivity() async {
    await Future.wait([
      market.favorites(_catalog.map((entry) => entry.id)).then((states) {
        if (mounted) setState(() => _favorites = states);
      }).catchError((Object _) {}),
      market.feedback().then((states) {
        if (mounted) setState(() => _comments = states);
      }).catchError((Object _) {}),
    ]);
  }

  Future<void> _favorite(PluginCatalogEntry entry) async {
    if (!_savingFavorites.add(entry.id)) return;
    setState(() {});
    try {
      final state = await market.setFavorite(
          entry.id, !(_favorites[entry.id]?.favorited ?? false));
      if (mounted) setState(() => _favorites[entry.id] = state);
    } catch (error) {
      if (mounted) setState(() => _status = '收藏失败：$error');
    } finally {
      _savingFavorites.remove(entry.id);
      if (mounted) setState(() {});
    }
  }

  Future<void> _comment(PluginCatalogEntry entry) async {
    try {
      if (!await launchUrl(
          Uri.parse(
              'https://github.com/Muzi0336/WG-plugins/issues/${entry.discussionIssue}'),
          mode: LaunchMode.externalApplication)) {
        throw StateError('无法打开浏览器');
      }
    } catch (error) {
      if (mounted) setState(() => _status = '评论打开失败：$error');
    }
  }

  static String _count(int? value) {
    if (value == null) return '—';
    if (value < 10000) return '$value';
    return '${(value / 10000).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '')}万';
  }

  Widget _activity(PluginCatalogEntry entry) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        if (entry.discussionIssue > 0) ...[
          MarketAction('评论 ${_count(_comments[entry.discussionIssue])}',
              onPressed: () => _comment(entry)),
          const SizedBox(width: 6),
        ],
        MarketAction(
            '${_favorites[entry.id]?.favorited == true ? '♥ 已收藏' : '♡ 收藏'} ${_count(_favorites[entry.id]?.count)}',
            onPressed: _savingFavorites.contains(entry.id)
                ? null
                : () => _favorite(entry)),
      ]);

  Future<String> _disclaimerHash() => c.disclaimerHash();
  Future<bool> _loadDisclaimerAcknowledgement() => c.disclaimerAcknowledged();

  Future<void> _acceptDisclaimer() async {
    if (_accepting) return;
    setState(() => _accepting = true);
    try {
      final hash = await _disclaimerHash();
      await c.api.patchConfig({
        'plugins.disclaimer.acknowledged': true,
        'plugins.disclaimer.documentHash': hash
      });
      if (!await _loadDisclaimerAcknowledgement()) {
        throw StateError('保存后确认状态不一致，请重试');
      }
      if (mounted) {
        setState(() {
          _disclaimerAccepted = true;
          _documentTitle = null;
        });
      }
    } catch (error) {
      if (mounted) {
        await showAppDialog(context,
            title: '免责声明确认失败', body: '$error', confirm: '知道了');
      }
    } finally {
      if (mounted) setState(() => _accepting = false);
    }
  }

  Future<void> _togglePlugins() async {
    if (_busyId != null || !_featuresLoaded) return;
    final target = !_pluginsEnabled;
    if (!target && !await AutoSaveForm.flushAll()) return;
    setState(() => _busyId = 'feature-switch');
    try {
      final result = await c.api
          .post('/api/features', {'key': 'plugins', 'value': target});
      if (!result.ok) throw StateError(result.error ?? '保存失败');
      if (!target) await c.clearThemePackage();
      if (mounted) {
        setState(() {
          _pluginsEnabled = target;
          _status = target ? '总开关已开，仍需逐个确认权限。' : '已关闭插件、人设与主题总开关。';
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = '插件总开关保存失败：$error');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  PluginMarketCategory? _categoryFor(
      PluginManifest manifest, PluginMarketCategory? declared) {
    if (manifest.isTheme) return null;
    return declared ?? PluginMarketCategory.infer(manifest.provides.keys);
  }

  PluginCatalogEntry? _catalogForInstalled(InstalledPlugin item) => _catalog
      .where((entry) =>
          entry.id == item.id &&
          entry.manifest.isTheme == item.manifest.isTheme &&
          entry.author.trim().toLowerCase() ==
              item.manifest.author.trim().toLowerCase())
      .firstOrNull;

  bool _includesPlugin(
      PluginManifest manifest, PluginMarketCategory? category) {
    return switch (_section) {
      _MarketSection.overview => true,
      _MarketSection.plugins => category != null &&
          (_pluginCategory == null || _pluginCategory == category),
      _MarketSection.themes => manifest.isTheme,
      _MarketSection.personas || _MarketSection.stickers => false,
    };
  }

  List<PluginCatalogEntry> get _visibleCatalog {
    final query = _search.text.trim().toLowerCase();
    final result = _catalog.where((entry) {
      final category = _categoryFor(entry.manifest, entry.marketCategory);
      if (!_includesPlugin(entry.manifest, category)) return false;
      if (query.isEmpty) return true;
      return <String>[
        entry.manifest.name,
        entry.manifest.id,
        entry.manifest.author,
        entry.manifest.description,
        if (category != null) category.label,
      ].join(' ').toLowerCase().contains(query);
    }).toList(growable: false);
    if (_section == _MarketSection.overview) {
      return [
        ...result.where((entry) => entry.isOfficial),
        ...result.where((entry) => !entry.isOfficial),
      ];
    }
    return result;
  }

  List<InstalledPlugin> get _visibleInstalled {
    final query = _search.text.trim().toLowerCase();
    final result = _installed.where((item) {
      final category = _categoryFor(
          item.manifest, _catalogForInstalled(item)?.marketCategory);
      if (!_includesPlugin(item.manifest, category)) return false;
      if (query.isEmpty) return true;
      return <String>[
        item.manifest.name,
        item.manifest.id,
        item.manifest.author,
        item.manifest.description,
        if (category != null) category.label,
      ].join(' ').toLowerCase().contains(query);
    }).toList(growable: false);
    result.sort((a, b) => a.manifest.name.compareTo(b.manifest.name));
    return result;
  }

  bool get _showStickerPacks => _section == _MarketSection.stickers;

  List<_StickerPackCatalogEntry> get _visibleStickerCatalog {
    if (!_showStickerPacks) return const <_StickerPackCatalogEntry>[];
    final query = _search.text.trim().toLowerCase();
    final result = _stickerCatalog.where((entry) {
      if (query.isEmpty) return true;
      final manifest = entry.manifest;
      return <String>[
        manifest.name,
        manifest.id,
        manifest.author,
        manifest.category,
        manifest.description,
        manifest.license,
      ].join(' ').toLowerCase().contains(query);
    }).toList(growable: false);
    result.sort((a, b) => a.manifest.name.compareTo(b.manifest.name));
    return result;
  }

  List<_InstalledStickerPack> get _visibleStickerInstalled {
    if (!_showStickerPacks) return const <_InstalledStickerPack>[];
    final query = _search.text.trim().toLowerCase();
    final result = _stickerInstalled.where((item) {
      if (query.isEmpty) return true;
      final manifest = item.manifest;
      return <String>[
        manifest.name,
        manifest.id,
        manifest.author,
        manifest.category,
        manifest.description,
        manifest.license,
      ].join(' ').toLowerCase().contains(query);
    }).toList(growable: false);
    result.sort((a, b) => a.manifest.name.compareTo(b.manifest.name));
    return result;
  }

  InstalledPlugin? _installedFor(String id) {
    for (final item in _installed) {
      if (item.id == id) return item;
    }
    return null;
  }

  bool _effectiveEnabled(InstalledPlugin item) =>
      item.manifest.isTheme ? c.activeThemePluginId == item.id : item.enabled;

  static const _documents = <String>[
    '插件下载指南',
    '插件免责声明',
    '插件作者入门',
    '插件市场规范',
    '插件安全检测',
  ];

  Future<void> _showDocument(String name) async {
    try {
      final text =
          await File(p.join(c.platform.rootDirectory, 'docs', '$name.md'))
              .readAsString();
      if (mounted) {
        setState(() {
          _documentTitle = name;
          _documentText = text;
          if (name == '插件免责声明') _disclaimerReadComplete = false;
        });
        if (_detailScroll.hasClients) _detailScroll.jumpTo(0);
        if (name == '插件免责声明') {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _updateDisclaimerReadState();
          });
        }
      }
    } catch (error) {
      if (mounted) setState(() => _status = '文档读取失败：$error');
    }
  }

  void _updateDisclaimerReadState() {
    if (!mounted ||
        _documentTitle != '插件免责声明' ||
        _disclaimerReadComplete ||
        !_detailScroll.hasClients) {
      return;
    }
    final position = _detailScroll.position;
    if (position.maxScrollExtent <= 0 ||
        position.pixels >= position.maxScrollExtent - 2) {
      setState(() => _disclaimerReadComplete = true);
    }
  }

  Future<void> _pickLocalPackage() async {
    if (!_pluginsEnabled && !_stickersEnabled) {
      if (mounted) {
        setState(() => _status = '请先开启插件、人设与主题总开关，或开启表情包总开关。');
      }
      return;
    }
    if (!_disclaimerAccepted) {
      await _showDisclaimerGate();
      if (!_disclaimerAccepted) return;
    }
    const typeGroup = XTypeGroup(
      label: '鲸鲸插件安装包',
      extensions: <String>['zip'],
    );
    final file = await openFile(
      acceptedTypeGroups: const <XTypeGroup>[typeGroup],
    );
    if (!mounted || file == null) return;
    try {
      final bytes = await file.readAsBytes();
      if (bytes.length > 16 * 1024 * 1024) {
        throw const _StickerPackException('安装包超过 16 MiB 限制。');
      }
      if (_isStickerPackArchive(bytes)) {
        if (!_stickersEnabled) {
          await _showStickerPackError(
            '无法安装本地表情包',
            const _StickerPackException('表情包总开关尚未开启。'),
            recovery: '请先到「表情包」页开启表情包总开关，再重新选择这个 ZIP。',
          );
          return;
        }
        final encoded = base64Encode(bytes);
        setState(() {
          _stickerBusyId = 'local';
          _stickerStatus = '正在预览本地表情包…';
        });
        try {
          final preview = await _fetchStickerPackPreview(
              <String, dynamic>{'data': encoded});
          var installed = _stickerInstalled;
          var installedLoaded = _stickerInstalledLoaded;
          String? installedError;
          try {
            installed = await _fetchInstalledStickerPacks();
            installedLoaded = true;
          } catch (error) {
            installedLoaded = false;
            installedError = _stickerErrorText(error);
          }
          if (!mounted) return;
          _stickerPreviewRequest++;
          setState(() {
            _detailEntry = null;
            _detailPersona = null;
            _documentTitle = null;
            _detailStickerPack = preview.manifest;
            _detailStickerPackData = encoded;
            _stickerPreview = preview;
            _stickerPreviewError = null;
            _stickerPreviewLoading = false;
            _stickerInstalled = installed;
            _stickerInstalledLoaded = installedLoaded;
            _stickerInstalledError = installedError;
            _stickerStatus = '已读取本地表情包预览。';
          });
          if (_detailScroll.hasClients) _detailScroll.jumpTo(0);
        } catch (error) {
          if (mounted) setState(() => _stickerBusyId = null);
          await _showStickerPackError('本地表情包预览失败', error);
        }
        return;
      }
      if (!_pluginsEnabled) {
        if (mounted) {
          setState(() => _status = '请先启用插件、人设与主题总开关，再安装本地插件。');
        }
        return;
      }
      setState(() {
        _busyId = 'local';
        _status = '正在校验本地插件包…';
      });
      final persona = market.localPersona(bytes);
      if (persona != null) {
        if (!mounted ||
            !await showAppDialog(context,
                title: '安装本地人设',
                body:
                    '${persona.name} · ${persona.author} · v${persona.version}',
                confirm: '安装')) {
          return;
        }
        await market.installPersonaBytes(persona, bytes);
        await _refresh();
        return;
      }
      if (!mounted) return;
      final bundle = market.validatePackageFile(file.path, hostVersion: c.version);
      final existing = _installedFor(bundle.manifest.id);
      final confirmed = await showAppDialog(
        context,
        title: existing == null ? '安装本地插件' : '更新本地插件',
        body: '${bundle.manifest.name} · v${bundle.manifest.version}\n'
            '${bundle.manifest.id} · ${bundle.manifest.levelLabel}\n\n'
            '${bundle.manifest.description.isEmpty ? '作者未提供简介。' : bundle.manifest.description}\n\n'
            '安装不会自动授予运行权限。',
        confirm: existing == null ? '安装' : '更新',
        cancel: '取消',
      );
      if (!confirmed) return;
      final installed = await market.install(bundle,
          replaceExisting: existing != null, hostVersion: c.version);
      if (!mounted) return;
      if (installed.manifest.isTheme) {
        // 本地包已通过校验，确认应用无需等待在线目录。
        setState(() {
          _installed = [
            ..._installed.where((item) => item.id != installed.id),
            installed
          ];
          _installedView = true;
          _section = _MarketSection.themes;
          _status = '已安装 ${installed.manifest.name}。可在「外观与主题」中切换。';
        });
        await _enablePlugin(installed);
        return;
      }
      await _refresh();
      if (!mounted) return;
      setState(() => _status = '已安装 ${bundle.manifest.name}。');
    } catch (error) {
      if (!mounted) return;
      setState(() => _status = '本地安装失败：$error');
      await showAppDialog(
        context,
        title: '本地安装失败',
        body: '$error',
        confirm: '知道了',
        cancel: '关闭',
        danger: true,
      );
    } finally {
      if (mounted) {
        setState(() {
          if (_busyId == 'local') _busyId = null;
          if (_stickerBusyId == 'local') _stickerBusyId = null;
        });
      }
    }
  }

  Future<void> _showDisclaimerGate() async {
    final accepted = await showAppDialog(
      context,
      title: '插件免责声明',
      body: '插件由第三方作者提供，拥有其清单声明的能力。'
          '4 级插件以当前用户权限运行，不是沙箱；声明的 calls 只约束宿主 SDK，'
          '不限制代码本身。请只安装你信任的插件。\n\n'
          '继续使用表示你已阅读并理解上述风险。',
      confirm: '我已了解',
      cancel: '取消',
      danger: true,
    );
    if (accepted) await _acceptDisclaimer();
  }

  Future<void> _installCatalogEntry(PluginCatalogEntry entry) async {
    if (!_pluginsEnabled) {
      if (mounted) setState(() => _status = '请先启用插件、人设与主题总开关。');
      return;
    }
    if (!_disclaimerAccepted) {
      await _showDisclaimerGate();
      if (!_disclaimerAccepted) return;
    }
    final incompatibility = _incompatibility(entry.manifest);
    if (incompatibility != null) {
      setState(() => _status = incompatibility);
      return;
    }
    final existing = _installedFor(entry.id);
    if (existing != null &&
        existing.manifest.author.trim().toLowerCase() !=
            entry.author.trim().toLowerCase()) {
      setState(() => _status = '作者不一致，请先卸载');
      return;
    }
    if (existing != null &&
        _compareVersions(entry.version, existing.manifest.version) <= 0) {
      if (!mounted) return;
      setState(() => _status = '${entry.name} 已安装，无需更新。');
      return;
    }
    if (!mounted) return;
    final confirmed = await showAppDialog(
      context,
      title: existing == null ? '安装插件' : '更新插件',
      body: '${entry.name} · v${entry.version}\n'
          '${entry.id} · ${entry.manifest.levelLabel} · ${entry.author}\n\n'
          '${entry.manifest.description.isEmpty ? '作者未提供简介。' : entry.manifest.description}\n\n'
          '下载后会校验大小、SHA-256 和插件清单。安装完成不会自动授予运行权限。',
      confirm: existing == null ? '下载并安装' : '下载并更新',
      cancel: '取消',
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _busyId = entry.id;
      _status = '正在下载并校验 ${entry.name}…';
    });
    try {
      final bundle =
          await market.downloadPackage(entry, hostVersion: c.version);
      if (!mounted) return;
      await market.install(bundle,
          replaceExisting: existing != null, hostVersion: c.version);
      await _refresh();
      if (!mounted) return;
      setState(() => _status = '已安装 ${entry.name}，当前未启用。');
      final enable = await showAppDialog(
        context,
        title: '安装完成',
        body: '${entry.name} 已通过校验并安装。\n\n现在启用它吗？'
            '${entry.manifest.level == 4 ? '\n\n这是 4 级 Node 插件，会以当前用户权限运行。' : ''}',
        confirm: '启用',
        cancel: '稍后',
        danger: entry.manifest.level == 4,
      );
      if (enable) {
        final installed = _installedFor(entry.id);
        if (installed != null) await _enablePlugin(installed);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _status = '安装失败：$error');
      await showAppDialog(
        context,
        title: '安装失败',
        body: '$error',
        confirm: '知道了',
        cancel: '关闭',
        danger: true,
      );
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  int _compareVersions(String left, String right) =>
      comparePluginVersions(left, right);

  Future<PluginInstallPermissions?> _choosePluginPermissions(
      InstalledPlugin item) async {
    final manifest = item.manifest;
    final providers = manifest.provides.keys.toSet();
    // 普通宿主调用默认勾选；发图与语音封面会触达微信外部副作用，必须由用户单独勾选。
    // 不勾选时不会出现在 approvedCalls 中，非 UI 调用默认也不授予它们。
    final calls = manifest.calls
        .where((call) => !pluginIndependentlyApprovedCalls.contains(call))
        .toSet();
    final dataAccess = manifest.dataAccess.toSet();
    final hasIndependentCalls =
        manifest.calls.any(pluginIndependentlyApprovedCalls.contains);
    var fullAccess = false;
    var chatAccess = false;
    return showDialog<PluginInstallPermissions>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => LauncherDialog(
          width: 620,
          danger: manifest.requiresFullAccess || manifest.requiresChatAccess,
          title: H2('${item.enabled ? '更新权限' : '启用'} ${manifest.name}'),
          actions: [
            LauncherButton('取消', onPressed: () => Navigator.pop(dialogContext)),
            LauncherButton('保存选择并启用',
                kind: LauncherButtonKind.primary,
                onPressed: (!manifest.requiresFullAccess || fullAccess) &&
                        (!manifest.requiresChatAccess || chatAccess)
                    ? () {
                        Navigator.pop(
                            dialogContext,
                            PluginInstallPermissions(
                              fullAccessApproved: fullAccess,
                              chatAccessApproved: chatAccess,
                              approvedProviders:
                                  providers.toList(growable: false),
                              approvedCalls: calls.toList(growable: false),
                              approvedDataAccess:
                                  dataAccess.toList(growable: false),
                            ));
                      }
                    : null),
          ],
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Small(manifest.requiresFullAccess
                ? '4 级 Node 插件会以当前用户权限运行，可访问文件、网络和启动进程；下方选择只限制宿主能力，不能撤销系统权限。'
                : '默认勾选清单声明的权限。取消单项后，宿主将拒绝对应调用或数据访问。'),
            if (hasIndependentCalls) ...[
              const SizedBox(height: 6),
              const Small(
                  'message.sendImage@1（排队发送图片）与 message.sendCover@1（排队发送语音封面）属于独立授权：默认不勾选，只有你明确勾选后才会授权；排队不等于已送达，可能产生外部副作用。'),
            ],
            if (manifest.requiresFullAccess)
              LauncherCheckbox(
                value: fullAccess,
                label: '我确认授予完整系统权限',
                onChanged: (value) => update(() => fullAccess = value),
              ),
            if (manifest.requiresChatAccess)
              LauncherCheckbox(
                value: chatAccess,
                label: '我确认允许访问聊天数据',
                onChanged: (value) => update(() => chatAccess = value),
              ),
            if (providers.isNotEmpty) ...[
              const SizedBox(height: 8),
              const H2('扩展点'),
              for (final key in manifest.provides.keys)
                LauncherCheckbox(
                  value: providers.contains(key),
                  label: key,
                  onChanged: (value) => update(
                      () => value ? providers.add(key) : providers.remove(key)),
                ),
            ],
            if (manifest.calls.isNotEmpty) ...[
              const SizedBox(height: 8),
              const H2('宿主调用'),
              for (final key in manifest.calls)
                LauncherCheckbox(
                  value: calls.contains(key),
                  label: switch (key) {
                    'message.sendCover@1' =>
                      '$key（独立授权：向微信排队发送语音封面，需手动勾选）',
                    'message.sendImage@1' =>
                      '$key（独立授权：向微信排队发送图片，需手动勾选）',
                    _ => key,
                  },
                  onChanged: (value) =>
                      update(() => value ? calls.add(key) : calls.remove(key)),
                ),
            ],
            if (dataAccess.isNotEmpty) ...[
              const SizedBox(height: 8),
              const H2('额外数据访问'),
              for (final key in manifest.dataAccess)
                LauncherCheckbox(
                  value: dataAccess.contains(key),
                  label: key,
                  onChanged: (value) => update(() =>
                      value ? dataAccess.add(key) : dataAccess.remove(key)),
                ),
            ],
          ]),
        ),
      ),
    );
  }

  Future<void> _enablePlugin(InstalledPlugin item) async {
    if (!_pluginsEnabled) {
      if (mounted) setState(() => _status = '请先启用插件、人设与主题总开关。');
      return;
    }
    final manifest = item.manifest;
    if (manifest.isTheme) {
      setState(() => _busyId = item.id);
      try {
        final applied = await applyInstalledThemeFromUi(
          context: context,
          controller: c,
          item: item,
        );
        if (!applied || !mounted) return;
        await _refresh();
        if (mounted) setState(() => _status = '已选中主题 ${manifest.name}。');
      } catch (error) {
        if (mounted) setState(() => _status = '应用主题失败：$error');
      } finally {
        if (mounted) setState(() => _busyId = null);
      }
      return;
    }
    final permissions = await _choosePluginPermissions(item);
    if (permissions == null || !mounted) return;
    setState(() => _busyId = item.id);
    try {
      await market.enableForHost(item.id, c.version, permissions);
      await _refresh();
      if (mounted) setState(() => _status = '已启用 ${manifest.name}。');
    } catch (error) {
      if (!mounted) return;
      setState(() => _status = '启用失败：$error');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _rollbackTheme(InstalledPlugin item) async {
    final confirmed = await showAppDialog(
      context,
      title: '恢复上一版主题',
      body: '恢复 ${item.manifest.name} 的上一版？主题偏好数据会保留。'
          '恢复后可点击应用重新确认权限并显示界面。',
      confirm: '恢复上一版',
      cancel: '取消',
    );
    if (!confirmed || !mounted) return;
    if (c.activeThemePluginId == item.id && !await AutoSaveForm.flushAll()) {
      return;
    }
    if (!mounted) return;
    setState(() => _busyId = item.id);
    try {
      final restored = await market.rollbackTheme(item.id);
      if (c.activeThemePluginId == item.id) {
        await c.clearThemePackage();
      }
      await _refresh();
      if (mounted) {
        setState(() => _status =
            '已恢复 ${item.manifest.name} v${restored.manifest.version}，点击启用后应用。');
      }
    } catch (error) {
      if (mounted) setState(() => _status = '恢复上一版失败：$error');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _disablePlugin(InstalledPlugin item) async {
    if (item.manifest.isTheme &&
        c.activeThemePluginId == item.id &&
        !await AutoSaveForm.flushAll()) {
      return;
    }
    setState(() => _busyId = item.id);
    try {
      await market.disable(item.id);
      if (item.manifest.isTheme && c.activeThemePluginId == item.id) {
        await c.clearThemePackage();
      }
      await _refresh();
      if (mounted) setState(() => _status = '已停用 ${item.manifest.name}。');
    } catch (error) {
      if (mounted) setState(() => _status = '停用失败：$error');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _uninstallPlugin(InstalledPlugin item) async {
    final confirmed = await showAppDialog(
      context,
      title: '卸载插件',
      body: '卸载 ${item.manifest.name}？\n\n'
          '插件包、清单、入口、设置与授权会被移除；插件自己的 data 目录会保留。',
      confirm: '卸载',
      cancel: '取消',
      danger: true,
    );
    if (!confirmed) return;
    if (item.manifest.isTheme &&
        c.activeThemePluginId == item.id &&
        !await AutoSaveForm.flushAll()) {
      return;
    }
    setState(() => _busyId = item.id);
    try {
      if (item.manifest.isTheme && c.activeThemePluginId == item.id) {
        await c.clearThemePackage();
      }
      await market.uninstall(item.id);
      await _refresh();
      if (mounted) {
        setState(() {
          _status = '已卸载 ${item.manifest.name}。';
          _detailEntry = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = '卸载失败：$error');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _openSettings(InstalledPlugin item) async {
    try {
      final current = await market.readSettings(item.id);
      if (mounted) {
        setState(() {
          _settingsItem = item;
          _settingsValue = current;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = '设置读取失败：$error');
    }
  }

  Future<void> _openDetail(PluginCatalogEntry entry,
      {InstalledPlugin? installed}) async {
    if (_detailScroll.hasClients) _detailScroll.jumpTo(0);
    setState(() {
      _detailEntry = entry;
      _detailStickerPack = null;
      _detailStickerPackData = null;
    });
  }

  Widget _secondary(Widget content, {VoidCallback? onBack}) => Padding(
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Align(
            alignment: Alignment.centerLeft,
            child: LauncherButton('← 返回插件市场',
                onPressed: onBack ??
                    () => setState(() {
                          _detailEntry = null;
                          _detailPersona = null;
                          _detailStickerPack = null;
                          _detailStickerPackData = null;
                          _stickerPreview = null;
                          _stickerPreviewError = null;
                          _stickerPreviewLoading = false;
                          _stickerPreviewRequest++;
                          _documentTitle = null;
                        }))),
        const SizedBox(height: 10),
        Expanded(
            child: Scrollbar(
                controller: _detailScroll,
                child: SingleChildScrollView(
                    controller: _detailScroll,
                    padding: const EdgeInsets.fromLTRB(12, 12, 22, 12),
                    child: content))),
      ]));

  Widget _detailTitle(String title, {bool official = false}) => Row(children: [
        Expanded(child: H1(title, maxLines: 1)),
        if (official) const OfficialPluginBadge(),
      ]);

  Widget _metadata(
          {required String version,
          required String author,
          required String updated,
          required String description,
          String? current,
          String? category,
          bool newer = false}) =>
      Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 12),
          child: LauncherCard(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 92),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Small(
                            '版本：v$version（当前版本：${current == null ? '未安装' : 'v$current'}）${newer ? ' · 可更新' : ''}'),
                        Small('作者：$author'),
                        if (category != null) Small('分类：$category'),
                        Small('上次更新：${updated.isEmpty ? '暂未提供' : updated}'),
                        const SizedBox(height: 10),
                        Small(description),
                      ]))));

  Widget _detailPage(PluginCatalogEntry entry) {
    final installed = _installedFor(entry.id);
    final theme = installed != null && installed.manifest.isTheme
        ? LauncherThemePackage.parse(installed.bundle.entryBytes,
            allowExecutable: installed.manifest.isExecutableTheme)
        : null;
    final compatible = _compatible(entry.manifest);
    final incompatibility = _incompatibility(entry.manifest);
    final enabled = installed != null && _effectiveEnabled(installed);
    return _secondary(
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _detailTitle(entry.name,
          official: installed == null
              ? entry.isOfficial
              : market.isOfficialPackage(installed)),
      _metadata(
          version: entry.version,
          author: entry.author,
          updated: entry.updatedAt,
          description: entry.manifest.description,
          category: _categoryFor(entry.manifest, entry.marketCategory)?.label ??
              _MarketSection.themes.label,
          current: installed?.manifest.version,
          newer: installed != null &&
              _compareVersions(entry.version, installed.manifest.version) > 0),
      if (installed != null && theme != null)
        ThemePackagePreview(
          theme: theme,
          previewBytes: themePreviewBytes(theme, installed.bundle.files),
        ),
      Wrap(spacing: 8, runSpacing: 8, children: [
        _marketPrimary(entry),
        LauncherButton('设置',
            onPressed: installed == null ||
                    !compatible ||
                    entry.manifest.isTheme ||
                    _busyId != null
                ? null
                : () => _openSettings(installed)),
        LauncherButton(enabled ? '停用' : '启用',
            onPressed: installed == null ||
                    !compatible ||
                    _busyId != null ||
                    (!enabled && !_pluginsEnabled)
                ? null
                : () => enabled
                    ? _disablePlugin(installed)
                    : _enablePlugin(installed)),
        if (installed != null && installed.manifest.isTheme)
          LauncherButton('恢复上一版',
              onPressed:
                  _busyId != null ? null : () => _rollbackTheme(installed)),
        LauncherButton('卸载',
            onPressed: installed == null || _busyId != null
                ? null
                : () => _uninstallPlugin(installed)),
      ]),
      if (incompatibility != null) ...[
        const SizedBox(height: 8),
        Small(incompatibility),
      ],
      const SizedBox(height: 12),
      const H2('README'),
      const SizedBox(height: 2),
      if (entry.readme == null)
        const Small('暂无图文介绍')
      else
        PluginReadmeView(
            key: ValueKey('${entry.id}-${entry.version}'),
            entry: entry,
            market: market),
      if (_status.contains('失败'))
        Padding(padding: const EdgeInsets.only(top: 12), child: Small(_status)),
    ]));
  }

  Widget _personaDetail(PersonaCatalogEntry entry) => _secondary(
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _detailTitle(entry.name),
        _metadata(
            version: entry.version,
            author: entry.author,
            updated: '',
            description: entry.description,
            current: market.personaInstalled(entry.id) ? entry.version : null),
        Wrap(spacing: 8, children: [
          LauncherButton(market.personaInstalled(entry.id) ? '卸载' : '安装',
              onPressed: _busyId != null ? null : () => _managePersona(entry))
        ]),
        const SizedBox(height: 12),
        const Small('人设预设 · 纯数据，不执行代码。安装后可在人设页应用。'),
      ]));

  Widget _stickerPackDetail(_StickerPackManifest stored) {
    final preview = _previewFor(stored);
    final manifest = preview?.manifest ?? stored;
    final installed = _installedStickerFor(manifest.id);
    final catalog = _stickerCatalogFor(manifest.id);
    final damaged = installed?.damaged == true;
    final authorMismatch =
        installed != null && installed.manifest.author != manifest.author;
    final busy = _stickerBusyId != null;
    final installStateReady = !_stickerLoading &&
        _stickerInstalledLoaded &&
        _stickerInstalledError == null;
    final hasUpdate = installed != null &&
        _compareVersions(manifest.version, installed.manifest.version) > 0;
    final animatedCount = catalog?.animatedCount ??
        installed?.animatedCount ??
        manifest.animatedCount;
    final actions = <Widget>[];
    if (installed == null) {
      actions.add(LauncherButton(
        _detailStickerPackData == null ? '安装' : '安装本地表情包',
        kind: LauncherButtonKind.primary,
        onPressed: !_stickersEnabled || busy || !installStateReady
            ? null
            : () => _installStickerPack(
                  manifest,
                  localData: _detailStickerPackData,
                ),
      ));
    } else if (hasUpdate && !damaged && !authorMismatch) {
      actions.add(LauncherButton(
        '更新',
        kind: LauncherButtonKind.primary,
        onPressed: !_stickersEnabled || busy || !installStateReady
            ? null
            : () => _installStickerPack(manifest),
      ));
    }
    if (installed != null && !damaged) {
      actions.add(LauncherButton(
        installed.enabled ? '停用' : '启用',
        onPressed: busy || (!installed.enabled && !_stickersEnabled)
            ? null
            : () => _setStickerPackEnabled(
                  installed,
                  !installed.enabled,
                ),
      ));
      actions.add(LauncherButton(
        '重建向量',
        onPressed: busy || !_stickersEnabled
            ? null
            : () => _rebuildStickerPack(installed),
      ));
    }
    if (installed != null) {
      actions.add(LauncherButton(
        '卸载',
        danger: true,
        onPressed: busy ? null : () => _uninstallStickerPack(installed),
      ));
    }
    return _secondary(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _detailTitle(manifest.name),
          _StickerPackMetadataCard(
            manifest: manifest,
            installed: installed,
            animatedCount: animatedCount,
          ),
          if (damaged)
            const _StickerPackNotice(
              message: '此已安装表情包已损坏或校验失败，当前只能卸载后重新安装。',
              danger: true,
            )
          else if (authorMismatch)
            const _StickerPackNotice(
              message: '市场中的作者信息与已安装版本不完全一致，已禁用更新。请先卸载后再安装。',
              danger: true,
            )
          else if (!_stickersEnabled)
            _StickerPackNotice(
              message: '表情包总开关尚未开启。开启后才能安装、启用或重建检索向量。',
              actionLabel: '前往表情包',
              onAction: () => c.selectPage(LauncherPage.stickers),
            )
          else if (!installStateReady)
            const _StickerPackNotice(
              message: '尚未成功读取已安装表情包列表，当前不能安装或更新。请返回表情包市场刷新后重试。',
              danger: true,
            ),
          if (actions.isNotEmpty)
            Wrap(spacing: 8, runSpacing: 8, children: actions),
          const SizedBox(height: 16),
          const H2('图片预览'),
          const SizedBox(height: 8),
          _StickerPackPreviewGallery(
            preview: preview,
            loading: _stickerPreviewLoading,
            error: _stickerPreviewError,
            onRetry: _retryStickerPackPreview,
          ),
          if (_stickerStatus.contains('失败'))
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Small(
                _stickerStatus,
                color: LauncherTheme.of(context).colors.bad,
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _openInstalledDetail(InstalledPlugin item) async {
    final entry = _catalogForInstalled(item);
    await _openDetail(
        entry ??
            PluginCatalogEntry(
                manifest: item.manifest,
                manifestSha256: item.bundle.manifestSha256,
                packagePath: '',
                downloadUrl: '',
                packageSha256: item.bundle.packageSha256,
                packageBytes: item.bundle.archiveBytes.length,
                updatedAt: '',
                readme: null,
                discussionIssue: 0),
        installed: item);
  }

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    final packView = _showStickerPacks;
    final visibleStatus = packView ? _stickerStatus : _status;
    final showProgress = packView
        ? (_loading || _stickerLoading || _stickerBusyId != null)
        : (_loading || _busyId != null);
    final secondary = _settingsItem != null ||
        _detailEntry != null ||
        _detailPersona != null ||
        _detailStickerPack != null ||
        _documentTitle != null;
    return Stack(fit: StackFit.expand, children: [
      Offstage(
          offstage: secondary,
          child: Padding(
              padding: const EdgeInsets.fromLTRB(28, 24, 28, 20),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    PageHeader(title: '插件市场', actions: [_marketMenu()]),
                    const SizedBox(height: 12),
                    LayoutBuilder(builder: (context, box) {
                      final tabs = Wrap(spacing: 8, runSpacing: 6, children: [
                        _viewButton('发现', installed: false),
                        _viewButton('已安装', installed: true),
                      ]);
                      if (box.maxWidth < 470) {
                        return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              tabs,
                              const SizedBox(height: 8),
                              _searchField(colors),
                            ]);
                      }
                      return Row(children: [
                        Expanded(child: tabs),
                        const SizedBox(width: 12),
                        SizedBox(width: 240, child: _searchField(colors)),
                      ]);
                    }),
                    const SizedBox(height: 12),
                    Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          for (final section in _MarketSection.values)
                            Semantics(
                              selected: _section == section,
                              child: LauncherButton(
                                section.label,
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 6),
                                kind: _section == section
                                    ? LauncherButtonKind.ghost
                                    : LauncherButtonKind.top,
                                onPressed: () => _selectMarketSection(section),
                              ),
                            ),
                          if (_section == _MarketSection.plugins)
                            _pluginCategoryMenu(),
                        ]),
                    const SizedBox(height: 6),
                    Divider(height: 1, color: colors.line),
                    const SizedBox(height: 10),
                    if (!packView && _featuresLoaded && !_pluginsEnabled)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _StickerPackNotice(
                          message: '插件、人设与启动器主题已暂停。',
                          actionLabel: '启用插件、人设与主题',
                          onAction: _busyId == null ? _togglePlugins : null,
                        ),
                      ),
                    if (visibleStatus.isNotEmpty || showProgress)
                      Padding(
                          padding: const EdgeInsets.only(top: 6, bottom: 8),
                          child: Row(children: [
                            Expanded(child: Small(visibleStatus)),
                            if (showProgress)
                              const SizedBox(
                                  width: 12,
                                  height: 12,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 1.5))
                          ])),
                    Expanded(
                        child: Scrollbar(
                            controller: _listScroll,
                            child: SingleChildScrollView(
                                controller: _listScroll,
                                child: !_installedView
                                    ? _catalogGrid()
                                    : Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          if (_showLegacyPlugins)
                                            _legacyUpgradeNotice(),
                                          _installedGrid(),
                                        ],
                                      )))),
                  ]))),
      if (_settingsItem != null)
        Positioned.fill(
            child: _secondary(
                PluginSettingsEditor(
                    key: _settingsKey,
                    item: _settingsItem!,
                    current: _settingsValue,
                    drafts: c.themeSettingsDrafts,
                    save: (settings) =>
                        market.saveSettings(_settingsItem!.id, settings),
                    onClose: () {
                      _settingsKey.currentState?.discardDraft();
                      setState(() => _settingsItem = null);
                    },
                    onSaved: () => setState(() {
                          _status = '设置已保存';
                          _settingsItem = null;
                        })), onBack: () {
          if (_settingsKey.currentState?._busy != true) {
            setState(() => _settingsItem = null);
          }
        })),
      if (_settingsItem == null && _documentTitle != null)
        Positioned.fill(
            child: _secondary(Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
              H1(_documentTitle!),
              const SizedBox(height: 12),
              LauncherMarkdown(
                  data: _documentText,
                  imageBuilder: (uri, title, alt) => Small(alt ?? '图片'),
                  onTapLink: (text, href, title) async {
                    try {
                      await openPluginReadmeLink(href);
                    } catch (_) {
                      if (mounted) setState(() => _status = '链接打开失败');
                    }
                  }),
              if (_documentTitle == '插件免责声明' && !_disclaimerAccepted) ...[
                const SizedBox(height: 18),
                Small(
                    _disclaimerReadComplete ? '已阅读到底部，可以确认。' : '请向下滚动到免责声明底部。'),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: LauncherButton(
                    '我已阅读并理解',
                    kind: LauncherButtonKind.primary,
                    onPressed: _disclaimerReadComplete && !_accepting
                        ? _acceptDisclaimer
                        : null,
                  ),
                ),
              ],
            ]))),
      if (_settingsItem == null &&
          _documentTitle == null &&
          _detailEntry != null)
        Positioned.fill(child: _detailPage(_detailEntry!)),
      if (_settingsItem == null &&
          _documentTitle == null &&
          _detailEntry == null &&
          _detailPersona != null)
        Positioned.fill(child: _personaDetail(_detailPersona!)),
      if (_settingsItem == null &&
          _documentTitle == null &&
          _detailEntry == null &&
          _detailPersona == null &&
          _detailStickerPack != null)
        Positioned.fill(child: _stickerPackDetail(_detailStickerPack!)),
      if (!_disclaimerAccepted && _documentTitle == null) ...[
        const Positioned.fill(
            child: ModalBarrier(dismissible: false, color: Color(0x99000000))),
        Positioned.fill(
            child: Center(
                child: SingleChildScrollView(
                    child: Padding(
          padding: const EdgeInsets.all(16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: LauncherCard(
                color: (LauncherTheme.of(context).tokens.dialogSurface ??
                        LauncherTheme.of(context).colors.popupBg)
                    .withValues(alpha: 1),
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const H2('插件免责声明'),
                      const SizedBox(height: 12),
                      const Small(
                          '插件由第三方作者提供。检测通过不代表代码无害。插件可能读取聊天、访问文件或执行系统命令。4 级 Node 插件以当前用户权限运行，不是沙箱。请只安装你信任的插件。'),
                      const SizedBox(height: 12),
                      LauncherButton('阅读完整免责声明',
                          onPressed: () => _showDocument('插件免责声明')),
                    ])),
          ),
        )))),
      ],
    ]);
  }

  Widget _viewButton(String label, {required bool installed}) {
    final selected = _installedView == installed;
    return Semantics(
      selected: selected,
      child: LauncherButton(
        label,
        kind: selected ? LauncherButtonKind.primary : LauncherButtonKind.ghost,
        minWidth: 80,
        onPressed: () {
          if (selected) return;
          _resetListScroll();
          setState(() => _installedView = installed);
        },
      ),
    );
  }

  Widget _marketMenu() {
    return LauncherMenu<(_MarketAction, String?)>(
      tooltip: '更多操作',
      menuWidth: 230,
      onSelected: (selection) {
        switch (selection.$1) {
          case _MarketAction.refresh:
            _refresh(forceCatalog: true);
          case _MarketAction.installLocal:
            _pickLocalPackage();
          case _MarketAction.togglePlugins:
            _togglePlugins();
          case _MarketAction.document:
            _showDocument(selection.$2!);
        }
      },
      items: [
        LauncherMenuItem(
          value: (_MarketAction.refresh, null),
          enabled: !_loading && !_stickerLoading && _stickerBusyId == null,
          child: const Text('刷新目录'),
        ),
        LauncherMenuItem(
          value: (_MarketAction.installLocal, null),
          enabled: _busyId == null && _stickerBusyId == null,
          child: const Text('从本地安装…'),
        ),
        if (!_showStickerPacks)
          LauncherMenuItem(
            value: (_MarketAction.togglePlugins, null),
            enabled: _featuresLoaded && _busyId == null,
            child: Text(
              _pluginsEnabled ? '暂停插件、人设与主题' : '启用插件、人设与主题',
            ),
          ),
        const LauncherMenuItem.divider(),
        for (final name in _documents)
          LauncherMenuItem(
            value: (_MarketAction.document, name),
            child: Text(name),
          ),
      ],
      child: const Padding(
        padding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('更多操作'),
            SizedBox(width: 4),
            Icon(Icons.expand_more, size: 18),
          ],
        ),
      ),
    );
  }

  Widget _pluginCategoryMenu() {
    return LauncherMenu<int>(
      tooltip: '按用途筛选',
      onSelected: (index) {
        _resetListScroll();
        setState(() => _pluginCategory =
            index < 0 ? null : PluginMarketCategory.values[index]);
      },
      items: [
        LauncherMenuItem(
          value: -1,
          checked: _pluginCategory == null,
          child: const Text('全部用途'),
        ),
        for (final category in PluginMarketCategory.values)
          LauncherMenuItem(
            value: category.index,
            checked: _pluginCategory == category,
            child: Text(category.label),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_pluginCategory?.label ?? '全部用途'),
            const SizedBox(width: 4),
            const Icon(Icons.expand_more, size: 18),
          ],
        ),
      ),
    );
  }

  Widget _searchField(LauncherColors colors) {
    return LauncherInputHeight(
        child: TextField(
      controller: _search,
      style: TextStyle(color: colors.text, fontSize: LauncherTokens.field),
      decoration: InputDecoration(
        hintText: '搜索名称、作者、分类或简介',
        prefixIcon: Icon(Icons.search, size: 18, color: colors.muted),
        suffixIcon: _search.text.isEmpty
            ? null
            : IconButton(
                tooltip: '清除搜索',
                onPressed: () {
                  _search.clear();
                  _resetListScroll();
                  setState(() {});
                },
                icon: Icon(Icons.close, size: 16, color: colors.muted),
              ),
      ),
      onChanged: (_) {
        _resetListScroll();
        setState(() {});
      },
    ));
  }

  Future<void> _managePersona(PersonaCatalogEntry entry) async {
    if (!_disclaimerAccepted) return;
    setState(() => _busyId = entry.id);
    try {
      if (market.personaInstalled(entry.id)) {
        if (!await showAppDialog(context,
            title: '卸载人设', body: '确定卸载 ${entry.name}？', danger: true)) {
          return;
        }
        await market.uninstallPersona(entry.id);
      } else {
        if (!_pluginsEnabled) throw StateError('请先启用插件总开关');
        await market.installPersona(entry);
      }
      if (mounted) setState(() => _status = '人设包已更新；在人设页选择预设后应用');
    } catch (error) {
      if (mounted) setState(() => _status = '$error');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Widget _catalogGrid() {
    final entries = _visibleCatalog;
    final personas = _visiblePersonas(false);
    final packs = _visibleStickerCatalog;
    if (entries.isEmpty && personas.isEmpty && packs.isEmpty) {
      if (_showStickerPacks && !_stickersEnabled) {
        return _StickerPackNotice(
          message: '表情包总开关尚未开启。请先到「表情包」页开启，再查看表情包市场。',
          actionLabel: '前往表情包',
          onAction: () => c.selectPage(LauncherPage.stickers),
        );
      }
      if (_showStickerPacks &&
          _stickerCatalogError != null &&
          !_stickerCatalogLoaded) {
        return _emptyState(
          icon: Icons.cloud_off_outlined,
          title: '表情包目录暂不可用',
          body: '当前无法读取表情包目录。可通过「更多操作」菜单刷新。',
        );
      }
      return _emptyState(
          icon: _showStickerPacks
              ? Icons.collections_outlined
              : Icons.storefront_outlined,
          title: (_showStickerPacks ? (_loading || _stickerLoading) : _loading)
              ? '正在读取市场目录…'
              : _showStickerPacks
                  ? '没有符合条件的表情包'
                  : '没有符合条件的内容',
          body: ((_showStickerPacks ? (_loading || _stickerLoading) : _loading))
              ? '正在加载目录。'
              : '调整搜索内容或分类后再试。');
    }
    final grid = PluginMarketGrid(children: [
      for (final entry in entries)
        PluginMarketCard(
            key: ValueKey('market-${entry.id}'),
            name: entry.name,
            author: entry.author,
            version: entry.version,
            description: entry.manifest.description,
            official: entry.isOfficial,
            badge: _pluginBadges(entry.manifest, entry.marketCategory),
            activity: _activity(entry),
            onOpen: () => _openDetail(entry),
            primary: _marketPrimary(entry)),
      for (final entry in packs)
        _stickerPackCard(
          manifest: entry.manifest,
          animatedCount: entry.animatedCount,
          previewBytes: entry.previewBytes,
          installedView: false,
        ),
      for (final entry in personas) _personaCard(entry),
    ]);
    if (_showStickerPacks && !_stickersEnabled) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _StickerPackNotice(
            message: '表情包总开关尚未开启，当前不能安装、启用或重建向量。',
            actionLabel: '前往表情包',
            onAction: () => c.selectPage(LauncherPage.stickers),
          ),
          const SizedBox(height: 10),
          grid,
        ],
      );
    }
    return grid;
  }

  String? _incompatibility(PluginManifest manifest) => manifest
      .hostCompatibilityError(c.version, appEpoch: pluginHostAppEpoch);

  bool _compatible(PluginManifest manifest) => _incompatibility(manifest) == null;
  Widget _marketPrimary(PluginCatalogEntry entry) {
    final installed = _installedFor(entry.id);
    if (_busyId == entry.id) {
      return const SizedBox(
          width: 13,
          height: 13,
          child: CircularProgressIndicator(strokeWidth: 1.5));
    }
    final incompatibility = _incompatibility(entry.manifest);
    // 卡片底栏由「活动区 + 主操作」共用，这里保持短标签，完整原因放在悬浮提示与详情页。
    if (incompatibility != null) {
      return Tooltip(
          message: incompatibility,
          child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 6),
              child: Small('不兼容')));
    }
    if (installed != null &&
        installed.manifest.author.trim().toLowerCase() !=
            entry.author.trim().toLowerCase()) {
      return const Small('作者不一致，请先卸载');
    }
    if (installed != null &&
        _compareVersions(entry.version, installed.manifest.version) <= 0) {
      return const Small('已安装');
    }
    return MarketAction(installed == null ? '安装' : '更新',
        primary: true,
        onPressed: !_pluginsEnabled || _busyId != null
            ? null
            : () => _installCatalogEntry(entry));
  }

  List<PersonaCatalogEntry> _visiblePersonas(bool installedOnly) {
    if (_section != _MarketSection.overview &&
        _section != _MarketSection.personas) {
      return [];
    }
    final query = _search.text.trim().toLowerCase();
    return _personas
        .where((entry) =>
            (!installedOnly || market.personaInstalled(entry.id)) &&
            '${entry.name} ${entry.author} ${entry.description}'
                .toLowerCase()
                .contains(query))
        .toList();
  }

  Widget _stickerPackCard({
    required _StickerPackManifest manifest,
    required int animatedCount,
    required bool installedView,
    Uint8List? previewBytes,
  }) {
    final installed = _installedStickerFor(manifest.id);
    final damaged = installed?.damaged == true;
    final busy = _stickerBusyId == 'pack:${manifest.id}';
    Widget primary;
    if (busy || _stickerLoading) {
      primary = const SizedBox(
        width: 13,
        height: 13,
        child: CircularProgressIndicator(strokeWidth: 1.5),
      );
    } else if (damaged) {
      primary = MarketAction(
        '卸载',
        primary: true,
        onPressed: _stickerBusyId == null
            ? () => _uninstallStickerPack(installed!)
            : null,
      );
    } else if (installedView) {
      primary = Small(installed?.enabled == true ? '已启用' : '已停用');
    } else if (!_stickerInstalledLoaded || _stickerInstalledError != null) {
      primary = const Small('安装状态待刷新');
    } else if (installed == null) {
      primary = MarketAction(
        '安装',
        primary: true,
        onPressed: !_stickersEnabled || _stickerBusyId != null
            ? null
            : () => _installStickerPack(manifest),
      );
    } else if (installed.manifest.author != manifest.author) {
      primary = const Small('作者不一致，请先卸载');
    } else if (_compareVersions(manifest.version, installed.manifest.version) <=
        0) {
      primary = const Small('已安装');
    } else {
      primary = MarketAction(
        '更新',
        primary: true,
        onPressed: !_stickersEnabled || _stickerBusyId != null
            ? null
            : () => _installStickerPack(manifest),
      );
    }
    return PluginMarketCard(
      key: ValueKey(installedView
          ? 'sticker-installed-${manifest.id}'
          : 'sticker-market-${manifest.id}'),
      name: manifest.name,
      author: manifest.author,
      version: manifest.version,
      description: manifest.description,
      badge: _StickerPackBadge(animatedCount: animatedCount),
      preview: previewBytes == null
          ? null
          : _StickerPackThumbnail(bytes: previewBytes),
      onOpen: () => _openStickerPackDetail(
        installedView
            ? (_stickerCatalogFor(manifest.id)?.manifest ??
                installed?.manifest ??
                manifest)
            : manifest,
      ),
      primary: primary,
    );
  }

  Widget _personaCard(PersonaCatalogEntry entry) => PluginMarketCard(
      name: entry.name,
      author: entry.author,
      version: entry.version,
      description: entry.description,
      badge: const Tooltip(
          message: '人设预设 · 纯数据，不执行代码', child: _MarketCategoryBadge('人设包')),
      onOpen: () => setState(() => _detailPersona = entry),
      primary: _installedView || market.personaInstalled(entry.id)
          ? const Small('已安装')
          : MarketAction('安装',
              primary: true,
              onPressed: !_pluginsEnabled || _busyId != null
                  ? null
                  : () => _managePersona(entry)));
  Widget? _installedActivity(String id) {
    final entry = _catalog.where((entry) => entry.id == id).firstOrNull;
    return entry == null ? null : _activity(entry);
  }

  bool get _showLegacyPlugins =>
      _section == _MarketSection.overview ||
      (_section == _MarketSection.plugins && _pluginCategory == null);

  String _legacyUpgradeError(Object error) =>
      error is PluginMarketException ? error.message : '无法完成下载、备份或文件写入。请刷新后重试。';

  Future<void> _upgradeLegacyPlugins(
      Map<LegacyInstalledPlugin, PluginCatalogEntry> candidates) async {
    if (_busyId != null || _loading || candidates.isEmpty) return;
    final service = market;
    final hostVersion = c.version;
    final capacity = pluginMaxInstalled - _installed.length;
    const capacityError = '新版插件最多可安装 $pluginMaxInstalled 个。'
        '剩余名额不足以升级整批，请先腾出名额。';
    final unavailable = [
      for (final old in _legacyInstalled)
        if (!candidates.containsKey(old))
          '${old.id}：${_legacyStatus(old, null)}',
    ];
    setState(() {
      _busyId = 'legacy-upgrade/batch';
      _legacyUpgradeResults = const [];
      _status = '正在准备 ${candidates.length} 个旧插件的升级…';
    });
    try {
      final previews = <LegacyPluginUpgrade>[];
      final failed = <String>[];
      for (final candidate in candidates.entries) {
        try {
          previews.add(await service.previewLegacyUpgrade(
              candidate.key, candidate.value, hostVersion));
        } catch (error) {
          failed.add('${candidate.value.name}：${_legacyUpgradeError(error)}');
        }
        if (!mounted) return;
        if (previews.length > capacity) {
          setState(() => _status = capacityError);
          return;
        }
      }

      if (previews.isEmpty) {
        setState(() {
          _status = '本次没有可升级的旧插件。';
          _legacyUpgradeResults = [...failed, ...unavailable];
        });
        return;
      }

      String summarize(List<String> names) {
        final shown = names.take(6).map((name) {
          final plain = name.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '');
          return plain.characters.take(32).join();
        }).join('、');
        return names.length <= 6 ? shown : '$shown 等 ${names.length} 项';
      }

      final confirmed = await showAppDialog(
        context,
        title: '升级全部旧版插件',
        body: [
          '本次将升级 ${previews.length} 个插件。旧包和原设置会先备份。'
              '新版安装后处于停用状态，请在插件设置中重新授权。',
          for (final preview in previews)
            [
              '${preview.manifest.name} · ${preview.manifest.author}\n'
                  '${preview.source.version} → ${preview.manifest.version} · '
                  '${preview.manifest.levelLabel}',
              if (preview.importedFields.isNotEmpty)
                '将保留的设置：${summarize(preview.importedFields)}',
              if (preview.manualFields.isNotEmpty)
                '需重新配置：${summarize(preview.manualFields)}',
              if (preview.unreadableSettings) '原设置无法读取，原件将保存在备份中。',
            ].join('\n'),
          if (failed.isNotEmpty || unavailable.isNotEmpty)
            ['本次保留原件', ...failed, ...unavailable].join('\n'),
        ].join('\n\n'),
        confirm: '备份并全部升级',
        cancel: '取消',
      );
      if (!mounted) return;
      if (!confirmed) {
        setState(() => _status = '已取消插件升级。');
        return;
      }
      setState(() => _status = '正在备份并升级 ${previews.length} 个旧插件…');
      if ((await service.listInstalled()).length + previews.length >
          pluginMaxInstalled) {
        throw const PluginMarketException(capacityError);
      }
      final succeeded = <String>[];
      for (final preview in previews) {
        final name = preview.manifest.name;
        try {
          final installed = await service.applyLegacyUpgrade(preview);
          succeeded.add('$name：已升级，等待重新授权。');
          if (mounted) {
            setState(() {
              _legacyInstalled = _legacyInstalled
                  .where((item) => item != preview.source)
                  .toList();
              _installed = [
                ..._installed.where((item) => item.id != installed.id),
                installed,
              ];
            });
          }
        } catch (error) {
          failed.add('$name：${_legacyUpgradeError(error)}');
        }
      }
      if (mounted) {
        setState(() {
          final notUpgraded = failed.length + unavailable.length;
          _status = '已升级 ${succeeded.length} 个插件'
              '${notUpgraded == 0 ? '。' : '，$notUpgraded 个未升级。'}';
          _legacyUpgradeResults = [...succeeded, ...failed, ...unavailable];
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _status = '升级失败：${_legacyUpgradeError(error)}');
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  String _legacyStatus(LegacyInstalledPlugin old, PluginCatalogEntry? entry) =>
      old.recoveryPending
          ? '检测到未完成的升级，正在保留恢复文件。刷新页面重试恢复。'
          : !old.recognized
              ? '旧包无法识别，原文件已保留。'
              : entry != null
                  ? '兼容新版 ${entry.version}'
                  : _pluginCatalogUnavailable
                      ? '市场目录暂不可用，请刷新后重试。'
                      : '暂无同作者的兼容新版。';

  Widget _legacyUpgradeNotice() {
    final candidates = <LegacyInstalledPlugin, PluginCatalogEntry>{};
    if (!_pluginCatalogUnavailable) {
      for (final old in _legacyInstalled) {
        final candidate =
            market.legacyUpgradeCandidate(old, _catalog, c.version);
        if (candidate != null) candidates[old] = candidate;
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_legacyInstalled.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _StickerPackNotice(
              message: candidates.isEmpty
                  ? (_pluginCatalogUnavailable
                      ? '市场目录暂不可用，请刷新后重试。'
                      : '当前没有可升级的旧版插件。')
                  : '${candidates.length} 个旧版插件有兼容新版。',
              actionLabel: candidates.isEmpty ? null : '预览全部升级',
              onAction: _busyId == null && !_loading
                  ? () => _upgradeLegacyPlugins(candidates)
                  : null,
            ),
          ),
        for (final result in _legacyUpgradeResults)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Small(result),
          ),
      ],
    );
  }

  Widget _legacyCard(LegacyInstalledPlugin old) {
    final entry = _pluginCatalogUnavailable
        ? null
        : market.legacyUpgradeCandidate(old, _catalog, c.version);
    final info = _legacyStatus(old, entry);
    return PluginMarketCard(
      key: ValueKey('legacy-${old.id}'),
      name: old.id,
      author: old.author,
      version: old.version,
      description: info,
      badge: const Small('旧版 · 已停用'),
      primary: const SizedBox.shrink(),
      onOpen: () =>
          showAppDialog(context, title: old.id, body: info, confirm: '确定'),
    );
  }

  Widget _installedGrid() {
    final entries = _visibleInstalled;
    final personas = _visiblePersonas(true);
    final packs = _visibleStickerInstalled;
    final query = _search.text.trim().toLowerCase();
    final legacy = _showLegacyPlugins
        ? _legacyInstalled.where((old) =>
            old.id.contains(query) || old.author.toLowerCase().contains(query))
        : const <LegacyInstalledPlugin>[];
    if (entries.isEmpty &&
        personas.isEmpty &&
        packs.isEmpty &&
        legacy.isEmpty) {
      if (_showStickerPacks && !_stickersEnabled) {
        return _StickerPackNotice(
          message: '表情包总开关尚未开启。请先到「表情包」页开启，再查看已安装表情包。',
          actionLabel: '前往表情包',
          onAction: () => c.selectPage(LauncherPage.stickers),
        );
      }
      if (_showStickerPacks &&
          _stickerInstalledError != null &&
          !_stickerInstalledLoaded) {
        return _emptyState(
          icon: Icons.cloud_off_outlined,
          title: '无法读取已安装表情包',
          body: '当前无法读取已安装内容。可通过「更多操作」菜单刷新。',
        );
      }
      final residualIds = !_showStickerPacks &&
              !_loading &&
              _installed.isEmpty &&
              _legacyInstalled.isEmpty
          ? _pluginResidualIds
          : const <String>[];
      final emptyBody = _showStickerPacks && (_loading || _stickerLoading)
          ? '正在加载已安装内容。'
          : residualIds.isEmpty
              ? '从市场安装后会在这里显示。'
              : '从市场安装后会在这里显示。\n'
                  '发现 ${residualIds.length} 个已卸载插件的残留数据'
                  '（${residualIds.join('、')}），重新安装同名插件时会复用这些数据。';
      return _emptyState(
          icon: _showStickerPacks
              ? Icons.collections_bookmark_outlined
              : Icons.extension_off_outlined,
          title: _showStickerPacks
              ? ((_loading || _stickerLoading) ? '正在读取已安装表情包…' : '还没有安装表情包')
              : _search.text.trim().isNotEmpty ||
                      (_section == _MarketSection.plugins &&
                          _pluginCategory != null)
                  ? '没有符合条件的已安装内容'
                  : '此分类下没有已安装内容',
          body: emptyBody);
    }
    final grid = PluginMarketGrid(children: [
      for (final old in legacy) _legacyCard(old),
      for (final item in entries)
        PluginMarketCard(
            key: ValueKey('installed-${item.id}'),
            name: item.manifest.name,
            author: item.manifest.author,
            version: item.manifest.version,
            description: item.manifest.description,
            badge: _pluginBadges(
                item.manifest, _catalogForInstalled(item)?.marketCategory),
            official: market.isOfficialPackage(item),
            activity: _installedActivity(item.id),
            primary: Small(item.manifest.isTheme
                ? (_effectiveEnabled(item) ? '已启用' : '已停用')
                : '已安装'),
            onOpen: () => _openInstalledDetail(item)),
      for (final item in packs)
        _stickerPackCard(
          manifest: item.manifest,
          animatedCount: item.animatedCount,
          previewBytes: _stickerCatalogFor(item.manifest.id)?.previewBytes,
          installedView: true,
        ),
      for (final entry in personas) _personaCard(entry),
    ]);
    if (_showStickerPacks && !_stickersEnabled) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _StickerPackNotice(
            message: '表情包总开关尚未开启；已安装的表情包仍可停用或卸载。',
            actionLabel: '前往表情包',
            onAction: () => c.selectPage(LauncherPage.stickers),
          ),
          const SizedBox(height: 10),
          grid,
        ],
      );
    }
    return grid;
  }

  Widget _pluginBadges(
      PluginManifest manifest, PluginMarketCategory? declared) {
    final category = _categoryFor(manifest, declared);
    if (category == null) return _LevelBadge(manifest: manifest);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      _MarketCategoryBadge(category.label),
      const SizedBox(width: 4),
      _LevelBadge(manifest: manifest),
    ]);
  }

  Widget _emptyState({
    required IconData icon,
    required String title,
    required String body,
  }) {
    final colors = LauncherTheme.of(context).colors;
    return LauncherCard(
      child: SizedBox(
        height: 230,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 430),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(icon, size: 34, color: colors.dim),
                const SizedBox(height: 12),
                ValueText(title),
                const SizedBox(height: 6),
                Small(body, textAlign: TextAlign.center),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

extension<T> on Iterable<T> {
  T? get firstOrNull {
    final iterator = this.iterator;
    return iterator.moveNext() ? iterator.current : null;
  }
}

class PluginSettingsEditor extends StatefulWidget {
  const PluginSettingsEditor(
      {super.key,
      required this.item,
      required this.current,
      required this.drafts,
      required this.save,
      required this.onClose,
      required this.onSaved});
  final InstalledPlugin item;
  final Map<String, dynamic> current;
  final ThemeSettingsDrafts drafts;
  final Future<void> Function(Map<String, dynamic>) save;
  final VoidCallback onClose, onSaved;
  @override
  State<PluginSettingsEditor> createState() => PluginSettingsEditorState();
}

class PluginSettingsEditorState extends State<PluginSettingsEditor> {
  bool _raw = false;
  void discardDraft() => widget.drafts.close(_draftScope);
  late final String _draftScope = _scope();

  String _scope() {
    final schema = widget.item.manifest.settingsSchema;
    final digest = sha256
        .convert(utf8.encode(jsonEncode(schema ?? const <String, dynamic>{})))
        .toString()
        .substring(0, 16);
    return 'launcher/plugin-settings/${widget.item.id}/$digest';
  }

  @override
  void initState() {
    super.initState();
    final initialRaw =
        const JsonEncoder.withIndent('  ').convert(widget.current);
    widget.drafts.open(_draftScope, <String, Object?>{'raw': initialRaw});
    final draft = widget.drafts.read(_draftScope);
    _editor.text = '${draft['raw'] ?? initialRaw}';
    _editor.addListener(_stageRawDraft);
    final schema = widget.item.manifest.settingsSchema;
    if (schema != null) {
      try {
        final value = jsonDecode(_editor.text);
        if (value is! Map<String, dynamic>) {
          throw const FormatException('设置必须是 JSON 对象');
        }
        validatePluginSettings(schema, value);
      } on FormatException catch (error) {
        _raw = true;
        _error = '当前设置不符合插件声明，已保留原始 JSON：${error.message}';
      }
    }
  }

  late final _editor = TextEditingController(
      text: const JsonEncoder.withIndent('  ').convert(widget.current));
  void _stageRawDraft() {
    widget.drafts.replace(_draftScope, <String, Object?>{'raw': _editor.text});
  }

  bool _busy = false;
  String? _error;
  @override
  void dispose() {
    _editor.removeListener(_stageRawDraft);
    _editor.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final value = jsonDecode(_editor.text);
      if (value is! Map<String, dynamic>) {
        throw const FormatException('设置必须是 JSON 对象');
      }
      final schema = widget.item.manifest.settingsSchema;
      if (schema != null) validatePluginSettings(schema, value);
      final submitted = Map<String, dynamic>.from(value);
      final submittedRaw = _editor.text;
      await widget.save(submitted);
      final latest = widget.drafts.read(_draftScope);
      widget.drafts.commit(_draftScope, <String, Object?>{'raw': submittedRaw});
      widget.drafts.update(_draftScope, latest);
      if (mounted) widget.onSaved();
    } catch (error) {
      if (mounted) setState(() => _error = '保存失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        H1('${widget.item.manifest.name} · 设置'),
        const SizedBox(height: 12),
        _settingsBody(context),
        const SizedBox(height: 12),
        Wrap(spacing: 8, children: [
          LauncherButton(_busy ? '正在保存…' : '保存设置',
              kind: LauncherButtonKind.primary,
              onPressed: _busy ? null : _save),
          LauncherButton('取消', onPressed: _busy ? null : widget.onClose)
        ]),
      ]);
  Widget _settingsBody(BuildContext context) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Small('保存设置只更新 settings 快照，不会重新选择或扩大权限集合。'),
            const SizedBox(height: 12),
            if (widget.item.manifest.settingsSchema != null) ...[
              LauncherButton(_raw ? '返回表单' : '编辑原始 JSON',
                  onPressed: _busy
                      ? null
                      : () {
                          try {
                            final value = jsonDecode(_editor.text);
                            if (value is! Map<String, dynamic>) {
                              throw const FormatException('设置必须是 JSON 对象');
                            }
                            if (_raw) {
                              validatePluginSettings(
                                  widget.item.manifest.settingsSchema!, value);
                            }
                            setState(() {
                              _raw = !_raw;
                              _error = null;
                            });
                          } catch (error) {
                            setState(() => _error = '$error');
                          }
                        }),
              const SizedBox(height: 8),
            ],
            if (!_raw && widget.item.manifest.settingsSchema != null)
              PluginSettingsForm(
                  schema: widget.item.manifest.settingsSchema!,
                  value: jsonDecode(_editor.text) as Map<String, dynamic>,
                  enabled: !_busy,
                  onChanged: (value) {
                    _editor.text =
                        const JsonEncoder.withIndent('  ').convert(value);
                  })
            else
              SizedBox(
                  height: 240,
                  child: TextField(
                      controller: _editor,
                      enabled: !_busy,
                      maxLines: null,
                      expands: true,
                      decoration: const InputDecoration(hintText: '{}'))),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Small(_error!, color: LauncherTheme.of(context).colors.bad)
            ],
          ]);
}

class _MarketCategoryBadge extends StatelessWidget {
  const _MarketCategoryBadge(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.ghostBg,
        border: Border.all(color: colors.line),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Text(label, style: TextStyle(color: colors.text2, fontSize: 11)),
      ),
    );
  }
}

class _LevelBadge extends StatelessWidget {
  const _LevelBadge({required this.manifest});
  final PluginManifest manifest;
  @override
  Widget build(BuildContext context) {
    final foreground = manifest.isTheme
        ? 0xff86adff
        : const [
            0xff86adff,
            0xff98a6b8,
            0xff48e3a1,
            0xffffc266,
            0xffff7b7b
          ][(manifest.level ?? 0).clamp(0, 4)];
    final background = manifest.isTheme
        ? 0xff1a2a47
        : const [
            0xff1a2a47,
            0xff1a2431,
            0xff123126,
            0xff3a2a12,
            0xff3a171a
          ][(manifest.level ?? 0).clamp(0, 4)];
    return Align(
        alignment: Alignment.centerLeft,
        child: Tooltip(
          message: manifest.levelLabel,
          child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                  color: Color(background),
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: Color(foreground))),
              child: Text(manifest.isTheme ? '启动器主题' : 'LV.${manifest.level}',
                  style: TextStyle(color: Color(foreground), fontSize: 11))),
        ));
  }
}
