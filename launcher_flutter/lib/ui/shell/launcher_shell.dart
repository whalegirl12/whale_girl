import 'dart:async';
import 'dart:io';
import 'dart:ui';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:window_manager/window_manager.dart';
import 'package:path/path.dart' as p;

import '../../app/launcher_controller.dart';
import '../../app/launcher_announcement_inbox.dart';
import '../../app/theme/theme_bridge.dart';
import '../../app/launcher_theme.dart';
import '../../data/theme/launcher_executable_theme.dart';
import '../../data/theme/launcher_theme_html.dart';
import '../../data/theme/theme_web_document.dart';
import '../../data/theme/theme_top_bar.dart';
import '../../data/theme/launcher_theme_package.dart';
import '../../data/api/launcher_announcements.dart';
import '../widgets/update_dialog.dart';
import '../widgets/announcement_dialog.dart';
import '../widgets/launcher_links.dart';
import '../../ui/tokens/launcher_tokens.dart';
import '../pages/bridge_page.dart';
import '../pages/diagnostics_page.dart';
import '../pages/moments_page.dart';
import '../pages/persona_page.dart';
import '../pages/plugins_page.dart';
import '../pages/reminders_page.dart';
import '../pages/settings_page.dart';
import '../pages/status_page.dart';
import '../pages/stickers_page.dart';
import '../pages/themes_page.dart';
import '../pages/voice_page.dart';
import '../widgets/launcher_widgets.dart';
import '../widgets/launcher_theme_surface.dart';

class LauncherShell extends StatefulWidget {
  const LauncherShell(
      {super.key, required this.controller, this.announcementInbox});
  final LauncherAppController controller;
  /// 测试可注入；默认由启动器数据目录创建，并负责公告状态与周期刷新。
  final LauncherAnnouncementInbox? announcementInbox;

  @override
  State<LauncherShell> createState() => _LauncherShellState();
}

class _LauncherShellState extends State<LauncherShell> with WindowListener {
  bool _closing = false;
  late final LauncherAnnouncementInbox _announcementInbox;
  late final bool _ownsAnnouncementInbox;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    _announcementInbox = widget.announcementInbox ??
        LauncherAnnouncementInbox(
            client: LauncherAnnouncements(controller.platform.dataDirectory,
                rootDirectory: controller.platform.rootDirectory,
                version: controller.version));
    _ownsAnnouncementInbox = widget.announcementInbox == null;
    _announcementInbox.addListener(_onAnnouncementsChanged);
    final desktop = Platform.isWindows || Platform.isLinux || Platform.isMacOS;
    if (desktop && !Platform.environment.containsKey('FLUTTER_TEST')) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_runStartupChecks());
      });
    }
  }

  void _onAnnouncementsChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _runStartupChecks() async {
    final update = Platform.isWindows
        ? showUpdateDialog(context, controller, automatic: true)
        : Future<void>.value();
    // 公告与更新同时开始读取，但启动弹窗等更新检查结束；强制/熔断优先。
    final refreshed =
        _announcementInbox.refresh().whenComplete(() {
      if (mounted) _announcementInbox.startPeriodicRefresh();
    });
    await update;
    await refreshed;
    if (!mounted || controller.updateBlocked) return;
    await showStartupAnnouncementPopups(
      context,
      _announcementInbox,
      onCheckUpdate: () => showUpdateDialog(context, controller),
    );
  }

  Future<void> _openAnnouncements() async {
    var feed = _announcementInbox.feed;
    feed ??= await _announcementInbox.refresh();
    if (!mounted) return;
    if (feed == null) {
      await showAnnouncementDialog(
        context,
        load: () async => throw const HttpException('无法获取公告'),
      );
      return;
    }
    final snapshot = feed;
    await showAnnouncementCenter(
      context,
      load: () async => snapshot,
      onRead: _announcementInbox.markAllRead,
      onCheckUpdate: () => showUpdateDialog(context, controller),
    );
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    _announcementInbox.removeListener(_onAnnouncementsChanged);
    if (_ownsAnnouncementInbox) _announcementInbox.dispose();
    super.dispose();
  }

  @override
  void onWindowClose() async {
    if (_closing) return;
    _closing = true;
    var stopLinuxRuntime = false;
    if (controller.platform.usesManagedRuntime &&
        await controller.platform.linuxCloseAction() == 'ask') {
      if (!mounted) {
        _closing = false;
        return;
      }
      final choice = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('关闭鲸鲸'),
          content: const Text('关闭窗口后是否继续后台运行？'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('继续后台运行')),
            TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('停止运行')),
          ],
        ),
      );
      if (choice == null) {
        _closing = false;
        return;
      }
      stopLinuxRuntime = choice;
    }
    final saved = await AutoSaveForm.flushAll();
    if (!saved) {
      // 保存失败或超时时保留窗口，让用户能看到失败提示并重试。
      _closing = false;
      return;
    }
    await controller.shutdownForExit(stopLinuxRuntime: stopLinuxRuntime);
    exit(0);
  }

  Future<bool> _confirmPersonaSelect(String id) async {
    if (!await AutoSaveForm.flushAll() || !mounted) return false;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('主题请求切换人设'),
            content: Text('请求应用的预设：$id\n\n确认后将切换当前使用的人设。可在原生人设页面查看和编辑预设。'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('取消')),
              TextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('确认')),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _themeWindowOperation(String method) async {
    switch (method) {
      case 'window.minimize':
        await windowManager.minimize();
      case 'window.maximize':
        await windowManager.maximize();
      case 'window.restore':
        await windowManager.unmaximize();
        await windowManager.restore();
    }
  }

  Future<bool> _confirmSettingsUpdate(Map<String, Object?> patch) async {
    if (!await AutoSaveForm.flushAll() || !mounted) return false;
    const labels = {
      'theme': '明暗模式',
      'monet': '背景取色',
      'textHalo': '文字光晕',
      'backdropOpacity': '背景不透明度',
      'surfaceOpacity': '面板不透明度'
    };
    String display(Object? value) => value is bool
        ? (value ? '开启' : '关闭')
        : value == 'dark'
            ? '深色'
            : value == 'light'
                ? '浅色'
                : '$value';
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('主题请求修改界面设置'),
            content: Text(patch.entries
                .map((entry) => '${labels[entry.key]}：${display(entry.value)}')
                .join('\n')),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('取消')),
              TextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('确认')),
            ],
          ),
        ) ??
        false;
  }

  Future<bool> _confirmRuntimeControl(String method) async {
    final label = switch (method) {
      'runtime.start' => '启动鲸鲸内核',
      'runtime.stop' => '停止鲸鲸内核',
      _ => '重启鲸鲸内核',
    };
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text('主题请求$label'),
            content: Text('当前主题请求$label。确认后将执行此操作。'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('取消')),
              TextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('确认')),
            ],
          ),
        ) ??
        false;
  }

  Future<bool> _confirmBusinessUpdate(
      String method, Map<String, Object?> patch) async {
    if (!await AutoSaveForm.flushAll() || !mounted) return false;
    const labels = {
      'enabled': '启用',
      'privateChats': '私聊语音',
      'groups': '群聊语音',
      'probability': '概率（百分比）',
      'timeout': '超时（秒）',
      'speed': '语速',
      'provider': '服务商',
      'model': '模型',
      'voice': '音色',
      'featureEnabled': '朋友圈总开关',
      'withImage': '配图',
      'interval': '间隔（小时）',
      'maxPerDay': '每日上限',
      'quietAfterMinutes': '安静间隔（分钟）',
      'name': '名称',
      'job': '职业',
      'personality': '性格',
      'appearance': '外貌',
      'background': '经历',
      'customPrompt': '自定义提示',
      'age': '年龄',
      'privateMaxChars': '私聊字数上限',
      'groupMaxChars': '群聊字数上限',
      'maxBubbles': '分段上限',
      'historyTurns': '私聊历史条数',
      'groupHistoryTurns': '群聊历史条数',
      'emojiChance': '表情使用比例',
      'id': '预设标识',
      'expectedSourcePreset': '当前预设',
    };
    final name = switch (method) {
      'bridge.restart' => '微信桥接重启',
      'persona.presets.create' => '另存当前人设',
      'persona.presets.rename' => '人设预设名称',
      'persona.presets.delete' => '删除人设预设',
      'voice.update' => '语音设置',
      'moments.update' => '朋友圈发表设置',
      'persona.update' => '人设内容',
      _ => '提醒规则'
    };
    return await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
                  title: Text(method == 'bridge.restart'
                      ? '主题请求重启微信桥接'
                      : '主题请求修改$name'),
                  content: SingleChildScrollView(
                      child: Text(patch.entries
                          .map((entry) =>
                              '${labels[entry.key] ?? entry.key}：${entry.value is bool ? (entry.value == true ? '开启' : '关闭') : entry.value}')
                          .join('\n'))),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('取消')),
                    TextButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: const Text('确认'))
                  ],
                )) ??
        false;
  }

  Future<bool> _confirmStickerRescan() async {
    if (!await AutoSaveForm.flushAll() || !mounted) return false;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('主题请求重扫表情包'),
            content: const Text('确认后重新扫描已配置的表情目录并更新索引。'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('取消')),
              TextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('确认')),
            ],
          ),
        ) ??
        false;
  }

  Future<bool> _confirmReminderOperation(
      String method, Map<String, Object?> params) async {
    final creating = method == 'reminders.create';
    final action = creating ? '创建提醒' : '取消提醒';
    final details = creating
        ? '发送对象：${params['chatId']}\n提醒内容：${params['text']}\n'
            '时间：${DateTime.fromMillisecondsSinceEpoch((params['dueAt'] as num).toInt()).toLocal()}'
        : '提醒编号：${params['id']}';
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text('主题请求$action'),
            content: Text('$details\n\n确认后将执行此操作。'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('取消')),
              TextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('确认')),
            ],
          ),
        ) ??
        false;
  }

  LauncherAppController get controller => widget.controller;
  final Map<LauncherPage, Widget> _pages = {};
  final Set<LauncherPage> _nativePages = {};
  bool _fullThemeBypassed = false;
  String _themePageKey = '';
  final Map<LauncherExecutableTheme, GlobalKey> _fullThemeKeys = {};

  GlobalKey _fullThemeKey(LauncherExecutableTheme theme) =>
      _fullThemeKeys.putIfAbsent(theme, () => GlobalKey());

  @override
  Widget build(BuildContext context) {
    final candidate = controller.pendingTheme;
    _fullThemeKeys.removeWhere((theme, _) =>
        !identical(theme, candidate) &&
        !identical(theme, controller.activeExecutableTheme));
    if (candidate == null) return _buildActive(context);
    final bridge = ThemeBridge(controller,
        isActive: () =>
            mounted && identical(controller.pendingTheme, candidate),
        openNative: (_) {},
        initializationPackage: candidate.package,
        initializationOnly: true);
    return Stack(children: [
      _buildActive(context),
      Positioned.fill(
          child: IgnorePointer(
              child: Opacity(
                  opacity: 0,
                  child: LauncherThemeSurfaceHost(
                    key: _fullThemeKey(candidate),
                    theme: candidate,
                    surface: candidate.fullSurface!,
                    page: controller.page.name,
                    onNavigate: (_) {},
                    onThemeRequest: bridge.call,
                    onThemeAsyncRequest: bridge.callAsync,
                    onThemeReady: () async {
                      try {
                        await controller.confirmPendingTheme(candidate);
                      } catch (_) {
                        controller.rejectPendingTheme(candidate);
                      }
                    },
                    onThemeFailure: () =>
                        controller.rejectPendingTheme(candidate),
                  )))),
    ]);
  }

  Widget _buildActive(BuildContext context) {
    final nextThemePageKey = '${controller.activeThemePluginId}:'
        '${identityHashCode(controller.activeExecutableTheme)}:'
        '${controller.activeTheme?.visualDigest() ?? ''}:'
        '${controller.activeExecutableTheme?.surfaces.length ?? 0}';
    if (_themePageKey != nextThemePageKey) {
      _themePageKey = nextThemePageKey;
      _pages.clear();
      _nativePages.clear();
      _fullThemeBypassed = false;
    }
    final colors = LauncherTheme.of(context).colors;
    final executable = controller.activeExecutableTheme;
    final full = executable?.fullSurface;
    if (executable != null && full != null && !_fullThemeBypassed) {
      final bridge = ThemeBridge(
        controller,
        confirmRuntimeControl: _confirmRuntimeControl,
        confirmSettingsUpdate: _confirmSettingsUpdate,
        windowOperation: _themeWindowOperation,
        confirmPersonaSelect: _confirmPersonaSelect,
        confirmReminderOperation: _confirmReminderOperation,
        confirmStickerRescan: _confirmStickerRescan,
        confirmBusinessUpdate: _confirmBusinessUpdate,
        isActive: () =>
            mounted &&
            !_fullThemeBypassed &&
            identical(controller.activeExecutableTheme, executable),
        openNative: (target) {
          setState(() => _fullThemeBypassed = true);
          controller.selectPage(target);
        },
      );
      return Scaffold(
          backgroundColor: colors.bg,
          body: Column(children: <Widget>[
            _TopBar(
                controller: controller,
                announcementUnread: _announcementInbox.unreadCount,
                onAnnouncements: _openAnnouncements,
                openNative: (page) {
                  setState(() => _fullThemeBypassed = true);
                  controller.selectPage(page);
                }),
            Expanded(
                child: LauncherThemeSurfaceHost(
              key: _fullThemeKey(executable),
              theme: executable,
              surface: full,
              page: controller.page.name,
              stateChanges: controller,
              readStorageChange: () =>
                  controller.themeStorageChange(executable.package.id),
              onThemeRequest: bridge.call,
              onThemeAsyncRequest: bridge.callAsync,
              onThemeReady: () => controller.themeStartupGuard
                  ?.markReady(executable.package.id),
              onThemeFailure: () {
                if (!mounted ||
                    _fullThemeBypassed ||
                    !identical(controller.activeExecutableTheme, executable)) {
                  return;
                }
                controller.themeStartupGuard?.markFailed(executable.package.id);
                setState(() => _fullThemeBypassed = true);
                controller.selectPage(LauncherPage.settings);
              },
              onNavigate: (_) {},
            )),
          ]));
    }
    _pages.putIfAbsent(controller.page, () => _pageFor(controller.page));
    return Scaffold(
      backgroundColor: colors.bg,
      body: Stack(
        children: <Widget>[
          Positioned.fill(
            child: LauncherThemeBackdrop(
              executableTheme: controller.activeExecutableTheme,
            ),
          ),
          Column(
            children: <Widget>[
              _TopBar(
                controller: controller,
                announcementUnread: _announcementInbox.unreadCount,
                onAnnouncements: _openAnnouncements,
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final compact =
                        constraints.maxWidth < LauncherTokens.compactBreakpoint;
                    if (compact != controller.compactSidebar) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        controller.setCompact(compact);
                      });
                    }
                    final chrome = LauncherTheme.of(context).tokens;
                    final bottomNavigation =
                        chrome.navigationLayout == 'bottom';
                    final sidebar = chrome.navigationLayout == 'rail' ||
                        chrome.navigationLayout == 'sidebar';
                    return Column(
                      children: <Widget>[
                        Expanded(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              if (sidebar)
                                _Sidebar(
                                    controller: controller,
                                    compact:
                                        chrome.navigationLayout == 'rail' ||
                                            compact),
                              if (sidebar)
                                Container(width: 1, color: colors.line),
                              Expanded(
                                child: IndexedStack(
                                  index: LauncherPage.values
                                      .indexOf(controller.page),
                                  children: [
                                    for (final page in LauncherPage.values)
                                      TickerMode(
                                        enabled: page == controller.page,
                                        child: _pages[page] ??
                                            const SizedBox.shrink(),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (bottomNavigation)
                          _BottomNavigation(controller: controller),
                      ],
                    );
                  },
                ),
              ),
              _Footer(controller: controller),
            ],
          ),
        ],
      ),
    );
  }

  Widget _themesPage() {
    final page = ThemesPage(controller: controller);
    final executable = controller.activeExecutableTheme;
    if (!_fullThemeBypassed || executable == null) return page;
    return Column(children: [
      Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            key: const ValueKey('full-theme-return'),
            onPressed: () async {
              final saved = await AutoSaveForm.flushAll();
              if (saved &&
                  mounted &&
                  identical(controller.activeExecutableTheme, executable)) {
                setState(() => _fullThemeBypassed = false);
              }
            },
            child: const Text('返回主题界面'),
          )),
      Expanded(child: page),
    ]);
  }

  Widget _pageFor(LauncherPage page) {
    final builtIn = switch (page) {
      LauncherPage.status => StatusPage(controller: controller),
      LauncherPage.persona => PersonaPage(controller: controller),
      LauncherPage.stickers => StickersPage(controller: controller),
      LauncherPage.voice => VoicePage(controller: controller),
      LauncherPage.moments => MomentsPage(controller: controller),
      LauncherPage.reminders => RemindersPage(controller: controller),
      LauncherPage.bridge => BridgePage(controller: controller),
      LauncherPage.diagnostics => DiagnosticsPage(controller: controller),
      LauncherPage.plugins => PluginsPage(controller: controller),
      LauncherPage.themes => _themesPage(),
      LauncherPage.settings => SettingsPage(controller: controller),
    };
    final executable = controller.activeExecutableTheme;
    final surface = executable?.surfaceFor(page.name);
    if (executable == null || surface == null || _nativePages.contains(page)) {
      return builtIn;
    }
    final bridge = ThemeBridge(
      controller,
      confirmRuntimeControl: _confirmRuntimeControl,
      confirmSettingsUpdate: _confirmSettingsUpdate,
      windowOperation: _themeWindowOperation,
      confirmPersonaSelect: _confirmPersonaSelect,
      confirmReminderOperation: _confirmReminderOperation,
      confirmStickerRescan: _confirmStickerRescan,
      confirmBusinessUpdate: _confirmBusinessUpdate,
      isActive: () =>
          mounted && identical(controller.activeExecutableTheme, executable),
      openNative: (target) {
        setState(() {
          _nativePages.add(target);
          _pages.remove(target);
        });
        controller.selectPage(target);
      },
      navigate: (target) {
        if (_nativePages.contains(target)) {
          setState(() {
            _nativePages.remove(target);
            _pages.remove(target);
          });
        }
        controller.selectPage(target);
      },
    );
    final themed = LauncherThemeSurfaceHost(
      key: ValueKey('theme:${executable.package.id}:${page.name}'),
      theme: executable,
      surface: surface,
      page: page.name,
      readStorageChange: () =>
          controller.themeStorageChange(executable.package.id),
      onThemeRequest: bridge.call,
      onThemeAsyncRequest: bridge.callAsync,
      stateChanges: controller,
      onNavigate: (name) {
        for (final target in LauncherPage.values) {
          if (target.name == name) {
            controller.selectPage(target);
            return;
          }
        }
      },
    );
    if (surface.mode == 'overlay') {
      return Stack(
        fit: StackFit.expand,
        children: <Widget>[builtIn, themed],
      );
    }
    return themed;
  }
}

class LauncherThemeBackdrop extends StatelessWidget {
  const LauncherThemeBackdrop({
    super.key,
    required this.executableTheme,
    this.imageProviderForPath,
  });

  final LauncherExecutableTheme? executableTheme;
  final ImageProvider<Object> Function(String path)? imageProviderForPath;

  @override
  Widget build(BuildContext context) {
    final theme = LauncherTheme.of(context);
    final config = theme.config;
    final colors = theme.colors;
    final executable = executableTheme;
    final htmlWallpaper = executable?.backgroundHtmlPath;
    if (htmlWallpaper != null && File(htmlWallpaper).existsSync()) {
      return Stack(
        fit: StackFit.expand,
        children: <Widget>[
          IgnorePointer(
            child: Opacity(
              opacity: executable!.package.backgroundOpacity,
              child: _ThemeHtmlWallpaper(
                theme: executable,
                htmlPath: htmlWallpaper,
                scriptPath: executable.backgroundScriptPath,
              ),
            ),
          ),
          ColoredBox(color: colors.backdropTint),
        ],
      );
    }
    final path = executable?.backgroundPath ?? config.backdrop as String;
    final image = path.isNotEmpty && File(path).existsSync()
        ? (imageProviderForPath?.call(path) ??
            FileImage(File(path)) as ImageProvider<Object>)
        : null;
    if (image == null) return ColoredBox(color: colors.bg);
    final fit = switch (config.backdropFit as String) {
      'fill' => BoxFit.cover,
      'stretch' => BoxFit.fill,
      'uniform' => BoxFit.contain,
      'contain' => BoxFit.contain,
      'cover' => BoxFit.cover,
      'none' => BoxFit.none,
      _ => BoxFit.cover,
    };
    final themedFit = switch (executable?.package.backgroundFit) {
      'fill' => BoxFit.cover,
      'stretch' => BoxFit.fill,
      'uniform' || 'contain' => BoxFit.contain,
      'none' => BoxFit.none,
      'cover' || null || '' => fit,
      _ => fit,
    };
    final themeOpacity = executable?.package.backgroundOpacity ?? 1.0;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        Opacity(
          opacity: themeOpacity,
          child: Transform.scale(
            scale: 1.06,
            child: ImageFiltered(
              imageFilter: ImageFilter.blur(
                sigmaX: (config.backdropBlur as num).toDouble() +
                    (executable?.package.backgroundBlur ?? 0),
                sigmaY: (config.backdropBlur as num).toDouble() +
                    (executable?.package.backgroundBlur ?? 0),
              ),
              child: Image(image: image, fit: themedFit),
            ),
          ),
        ),
        ColoredBox(color: colors.backdropTint),
      ],
    );
  }
}

class _ThemeHtmlWallpaper extends StatefulWidget {
  const _ThemeHtmlWallpaper({
    required this.theme,
    required this.htmlPath,
    required this.scriptPath,
  });

  final LauncherExecutableTheme theme;
  final String htmlPath;
  final String? scriptPath;

  @override
  State<_ThemeHtmlWallpaper> createState() => _ThemeHtmlWallpaperState();
}

class _ThemeHtmlWallpaperState extends State<_ThemeHtmlWallpaper> {
  String? _script;
  late final String _html;
  late final _document = Platform.isWindows
      ? ThemeWebDocument(
          widget.theme, widget.theme.package.backgroundHtml, _html)
      : null;

  @override
  void initState() {
    super.initState();
    _html = secureLauncherThemeHtml(File(widget.htmlPath).readAsStringSync());
    final path = widget.scriptPath;
    if (path != null && File(path).existsSync()) {
      _script = File(path).readAsStringSync();
    }
  }

  bool _insideTheme(String path) {
    final root =
        p.normalize(Directory(widget.theme.installDirectory).absolute.path);
    final candidate = p.normalize(File(path).absolute.path);
    final normalizedRoot = Platform.isWindows ? root.toLowerCase() : root;
    final normalizedCandidate =
        Platform.isWindows ? candidate.toLowerCase() : candidate;
    return normalizedCandidate
        .startsWith('$normalizedRoot${Platform.pathSeparator}');
  }

  bool _allowsUri(Uri? uri) {
    if (uri == null || uri.scheme == 'data') {
      return true;
    }
    if (uri.scheme != 'file') return false;
    try {
      return _insideTheme(uri.toFilePath());
    } on FormatException {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) => InAppWebView(
        onWebViewCreated: (controller) async {
          final document = _document;
          if (document != null) {
            await controller.loadUrl(
                urlRequest: URLRequest(url: WebUri(document.url.toString())));
          }
        },
        initialData: _document != null
            ? null
            : InAppWebViewInitialData(
                data: _html,
                baseUrl: WebUri(Uri.directory(
                  p.normalize(
                      Directory(widget.theme.installDirectory).absolute.path),
                  windows: Platform.isWindows,
                ).toString()),
              ),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          javaScriptCanOpenWindowsAutomatically: false,
          supportMultipleWindows: false,
          allowFileAccess: true,
          allowFileAccessFromFileURLs: false,
          allowUniversalAccessFromFileURLs: false,
          disableDefaultErrorPage: true,
          cacheEnabled: false,
          incognito: true,
          transparentBackground: true,
          useShouldInterceptRequest: true,
        ),
        shouldInterceptRequest: (controller, request) async {
          if (_document != null) return _document.respond(request.url);
          if (_allowsUri(request.url)) return null;
          return WebResourceResponse(
            data: Uint8List(0),
            contentType: 'text/plain',
            statusCode: 403,
            reasonPhrase: 'Blocked by launcher',
            headers: const <String, String>{'content-type': 'text/plain'},
          );
        },
        shouldOverrideUrlLoading: (controller, action) async {
          final uri = action.request.url;
          return (_document?.isEntry(uri) ??
                  (uri?.scheme == 'file' && _allowsUri(uri)))
              ? NavigationActionPolicy.ALLOW
              : NavigationActionPolicy.CANCEL;
        },
        onLoadStop: (controller, url) async {
          final script = _script;
          if (script != null && script.trim().isNotEmpty) {
            await controller.evaluateJavascript(source: script);
          }
        },
      );
}

// 即使主题把前景和背景设为同色，固定操作也必须可辨认。
Color _readableInk(Color ink, Color background) {
  if (contrastRatio(ink, background) >= LauncherThemePackage.textContrast) {
    return ink;
  }
  return background.computeLuminance() > 0.179 ? Colors.black : Colors.white;
}

class _TopBar extends StatelessWidget {
  const _TopBar(
      {required this.controller,
      this.openNative,
      this.announcementUnread = 0,
      this.onAnnouncements});
  final ValueChanged<LauncherPage>? openNative;
  final LauncherAppController controller;
  final int announcementUnread;
  final VoidCallback? onAnnouncements;

  @override
  Widget build(BuildContext context) {
    final theme = LauncherTheme.of(context);
    final colors = theme.colors;
    final chrome = theme.tokens;
    final snap = controller.snapshot;
    final running = snap.nodeUp || controller.kernelOwned;
    final localIpc = controller.api.usesDesktopIpc ||
        controller.api.localIpcResolver != null;
    final dense = MediaQuery.sizeOf(context).width < 1120;
    final skin =
        controller.activeExecutableTheme?.topBar ?? const ThemeTopBar();
    final bar = skin['bar'];
    final base = bar.background ?? colors.bgTop;
    final logo = skin['logo'];
    final status = skin['status'];
    Widget caption(String slot, String text, double width, bool brand) {
      final paint = skin[slot];
      return Container(
        width: width,
        height: 28,
        alignment: Alignment.centerLeft,
        decoration: BoxDecoration(
            color: paint.background ?? (brand ? null : colors.surface3),
            borderRadius: BorderRadius.circular(paint.radius ?? 6)),
        padding: EdgeInsets.symmetric(horizontal: brand ? 0 : 7),
        child: Text(text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                color: _readableInk(paint.color ?? bar.color ?? colors.text2,
                    paint.background ?? (brand ? base : colors.surface3)),
                fontSize: brand ? 17 : 12,
                fontWeight: brand ? FontWeight.w700 : FontWeight.w500)),
      );
    }

    return Container(
      key: const ValueKey('launcher-top-bar'),
      height: LauncherTokens.topBarHeight,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
          color: bar.background ?? colors.bgTop,
          border: Border(bottom: BorderSide(color: colors.line))),
      child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                  width:
                      constraints.maxWidth < 610 ? 610 : constraints.maxWidth,
                  child: Row(
                    children: <Widget>[
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          borderRadius:
                              BorderRadius.circular(logo.radius ?? 11),
                          color: logo.background ?? colors.accent,
                        ),
                        child: Icon(_brandIcon(chrome.topBarBrandIcon),
                            color: _readableInk(logo.color ?? colors.bg,
                                logo.background ?? colors.accent),
                            size: 22),
                      ),
                      const SizedBox(width: 11),
                      caption(
                          'brand',
                          skin['brand'].label ?? chrome.topBarBrandTitle,
                          dense ? 80 : 132,
                          true),
                      const SizedBox(width: 9),
                      caption(
                          'version',
                          controller.version.isEmpty
                              ? '版本未知'
                              : 'v${controller.version}',
                          84,
                          false),
                      const SizedBox(width: 16),
                      Container(width: 1, height: 20, color: colors.line),
                      const SizedBox(width: 16),
                      LauncherMenu<String>(
                        tooltip: '查看内核、桥接与微信状态',
                        menuWidth: 320,
                        onSelected: (value) {
                          if (value == 'bridge') {
                            (openNative ??
                                controller.selectPage)(LauncherPage.bridge);
                          }
                          if (value == 'diag') {
                            (openNative ?? controller.selectPage)(
                                LauncherPage.diagnostics);
                          }
                        },
                        items: [
                          LauncherMenuItem<String>(
                            enabled: false,
                            child: SizedBox(
                              width: 286,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  _PopupStatusRow(
                                    color: snap.nodeReady
                                        ? colors.ok
                                        : snap.nodeUp
                                            ? colors.warn
                                            : colors.idle,
                                    title: '内核',
                                    value: snap.nodeLabel,
                                    detail: snap.nodeUp
                                        ? '${snap.externalNode ? '外部进程 · ' : ''}${localIpc ? '本地连接' : '端口 ${snap.port}'}${snap.provider.isEmpty ? '' : ' · ${snap.provider}/${snap.model}'}'
                                        : '点顶栏「启动」',
                                  ),
                                  const SizedBox(height: 12),
                                  _PopupStatusRow(
                                    color: snap.bridgeOnline
                                        ? colors.ok
                                        : snap.nodeUp
                                            ? colors.warn
                                            : colors.idle,
                                    title: '桥接',
                                    value: snap.bridgeLabel,
                                    detail: snap.bridgeOnline
                                        ? '${snap.bridgeUia ? 'UIA 正常' : 'UIA 拿不到'} · ${snap.bridgeListener ? '收消息正常' : '收消息停了'}'
                                        : controller.platform.bridgeSupported
                                            ? '启动内核后会尝试连接'
                                            : '当前平台暂无成熟桥接',
                                  ),
                                  const SizedBox(height: 12),
                                  _PopupStatusRow(
                                    color: snap.wechatOnline
                                        ? colors.ok
                                        : colors.idle,
                                    title: '微信',
                                    value: snap.wechatLabel,
                                    detail: snap.wechatOnline
                                        ? '桥接已识别微信'
                                        : '等待桥接识别登录窗口',
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const LauncherMenuItem.divider(),
                          const LauncherMenuItem<String>(
                              value: 'bridge', child: Small('打开微信桥接')),
                          const LauncherMenuItem<String>(
                              value: 'diag', child: Small('打开诊断')),
                        ],
                        child: Container(
                          width: dense ? 112 : 148,
                          height: 32,
                          padding: const EdgeInsets.symmetric(horizontal: 11),
                          decoration: BoxDecoration(
                            color: status.background ?? colors.ghostBg,
                            border: Border.all(color: colors.line),
                            borderRadius: BorderRadius.circular(
                                status.radius ?? LauncherTokens.radiusButton),
                          ),
                          child: Row(
                            children: <Widget>[
                              Container(
                                width: 7,
                                height: 7,
                                decoration: BoxDecoration(
                                  color: snap.nodeReady
                                      ? colors.ok
                                      : snap.nodeUp
                                          ? colors.warn
                                          : colors.idle,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                  child: Text(
                                      dense
                                          ? (running ? '运行中' : '未启动')
                                          : (running ? '内核运行中' : '内核未启动'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                          color: _readableInk(
                                              status.color ??
                                                  bar.color ??
                                                  colors.text2,
                                              status.background ??
                                                  Color.alphaBlend(
                                                      colors.ghostBg, base)),
                                          fontSize: LauncherTokens.body,
                                          fontWeight: FontWeight.w600))),
                              const SizedBox(width: 8),
                              Icon(Icons.keyboard_arrow_down,
                                  size: 14, color: colors.muted),
                            ],
                          ),
                        ),
                      ),
                      const Spacer(),
                      for (final action
                          in const LauncherChromeTokens().topBarActions)
                        _actionWidget(context, action, dense, running, skin),
                    ],
                  )))),
    );
  }

  Widget _actionWidget(BuildContext context, String action, bool dense,
      bool running, ThemeTopBar skin) {
    final paint = skin[action == 'power' && running ? 'stop' : action];
    final base =
        skin['bar'].background ?? LauncherTheme.of(context).colors.bgTop;
    switch (action) {
      case 'announcement':
        return _TopIcon(
          paint: paint,
          base: base,
          foreground: skin['bar'].color,
          icon: Icons.notifications_none_rounded,
          tooltip: announcementUnread > 0 ? '通知（$announcementUnread 条未读）' : '通知',
          badge: announcementUnread,
          onTap: onAnnouncements ??
              () => showAnnouncementDialog(
                    context,
                    load: () => LauncherAnnouncements(
                            controller.platform.dataDirectory,
                            rootDirectory: controller.platform.rootDirectory,
                            version: controller.version)
                        .load(),
                    onCheckUpdate: () => showUpdateDialog(context, controller),
                  ),
        );
      case 'settings':
        return _TopIcon(
          paint: paint,
          base: base,
          foreground: skin['bar'].color,
          icon: Icons.settings_outlined,
          tooltip: '设置',
          onTap: () =>
              (openNative ?? controller.selectPage)(LauncherPage.settings),
        );
      case 'restart':
        return _TopIcon(
          paint: paint,
          base: base,
          foreground: skin['bar'].color,
          icon: Icons.restart_alt_rounded,
          tooltip: '重启',
          label: dense ? null : paint.label ?? '重启',
          onTap: controller.isBusy
              ? null
              : () async {
                  final ok = await showAppDialog(
                    context,
                    title: '重启内核与桥接',
                    body: '只会重启由 Flutter 启动器接管的进程；外部启动的内核不会被强行终止。',
                    confirm: '重启',
                  );
                  if (ok) await controller.restartAll();
                },
        );
      case 'power':
        return Padding(
          padding: const EdgeInsets.only(left: 8),
          child: _TopIcon(
            paint: paint,
            base: skin['bar'].background ??
                LauncherTheme.of(context).colors.bgTop,
            primary: true,
            tooltip: running ? '停止' : '启动',
            label: dense ? null : paint.label ?? (running ? '停止' : '启动'),
            icon: Icons.power_settings_new_rounded,
            onTap: controller.isBusy
                ? null
                : () async {
                    if (running) {
                      await controller.stopAll();
                    } else {
                      await controller.startAll();
                    }
                  },
          ),
        );
      default:
        return const SizedBox.shrink();
    }
  }
}

class _PopupStatusRow extends StatelessWidget {
  const _PopupStatusRow({
    required this.color,
    required this.title,
    required this.value,
    required this.detail,
  });
  final Color color;
  final String title;
  final String value;
  final String detail;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          margin: const EdgeInsets.only(top: 5),
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(children: <Widget>[
                ValueText(title, bold: false),
                const SizedBox(width: 8),
                ValueText(value),
              ]),
              const SizedBox(height: 3),
              Small(detail),
            ],
          ),
        ),
      ],
    );
  }
}

class _TopIcon extends StatelessWidget {
  const _TopIcon(
      {required this.icon,
      required this.tooltip,
      required this.paint,
      required this.base,
      this.foreground,
      this.primary = false,
      this.label,
      this.badge = 0,
      this.onTap});
  final IconData icon;
  final TopBarPaint paint;
  final Color base;
  final Color? foreground;
  final bool primary;
  final String tooltip;
  final String? label;
  final int badge;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    final bg =
        paint.background ?? (primary ? colors.accent : Colors.transparent);
    final fg = _readableInk(
        paint.color ?? foreground ?? (primary ? colors.bg : colors.text2),
        Color.alphaBlend(bg, base));
    final radius = BorderRadius.circular(paint.radius ?? 8);
    return Tooltip(
        message: tooltip,
        child: SizedBox(
            width: label == null ? 38 : 88,
            height: 34,
            child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Material(
                    color: bg,
                    borderRadius: radius,
                    child: InkWell(
                        onTap: onTap,
                        borderRadius: radius,
                        child: Opacity(
                            opacity: onTap == null ? 0.55 : 1,
                            child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  SizedBox(
                                    width: 22,
                                    height: 24,
                                    child: Stack(
                                      clipBehavior: Clip.none,
                                      alignment: Alignment.center,
                                      children: [
                                        Icon(icon, size: 19, color: fg),
                                        if (badge > 0)
                                          Positioned(
                                            key: const ValueKey(
                                                'announcement-badge'),
                                            right: -3,
                                            top: -1,
                                            child: Container(
                                              constraints:
                                                  const BoxConstraints(minWidth: 16),
                                              height: 16,
                                              padding: const EdgeInsets.symmetric(
                                                  horizontal: 3),
                                              alignment: Alignment.center,
                                              decoration: BoxDecoration(
                                                color: colors.bad,
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                                border: Border.all(
                                                    color: Color.alphaBlend(
                                                        bg, base),
                                                    width: 1),
                                              ),
                                              child: Text(
                                                badge > 9 ? '9+' : '$badge',
                                                maxLines: 1,
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 9,
                                                  fontWeight: FontWeight.w700,
                                                  height: 1,
                                                ),
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  if (label != null) ...[
                                    const SizedBox(width: 5),
                                    SizedBox(
                                        width: 48,
                                        child: Text(label!,
                                            textAlign: TextAlign.center,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                                color: fg,
                                                fontSize: LauncherTokens.body,
                                                fontWeight: FontWeight.w600))),
                                  ]
                                ])))))));
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.controller, required this.compact});
  final LauncherAppController controller;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    void site() => openLauncherLink(context, 'https://wgirl.zyyc.cc/');
    void sponsor() =>
        openLauncherLink(context, 'https://afdian.com/a/Banan1ce');
    void update() => showUpdateDialog(context, controller);
    final colors = LauncherTheme.of(context).colors;
    final chrome = LauncherTheme.of(context).tokens;
    final width =
        compact ? LauncherTokens.compactSidebarWidth : chrome.navigationWidth;
    final denseDesktop = MediaQuery.sizeOf(context).height >= 900;
    String groupKey(String group) => switch (group) {
          '工作台' => 'workspace',
          '连接' => 'connection',
          _ => 'system',
        };
    const groups = <String>['工作台', '连接', '系统'];
    return Container(
      width: width,
      color: colors.bgNav,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(height: denseDesktop ? 8 : 16),
          Expanded(
            child: SingleChildScrollView(
              padding: EdgeInsets.symmetric(horizontal: compact ? 9 : 13),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  for (final group in groups) ...<Widget>[
                    if (!compact)
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                            9,
                            group == '工作台'
                                ? 0
                                : denseDesktop
                                    ? 9
                                    : 17,
                            6,
                            denseDesktop ? 5 : 7),
                        child: Text(
                          chrome.navigationGroupLabels[groupKey(group)] ??
                              group,
                          style: TextStyle(
                            color: colors.dim,
                            fontSize:
                                chrome.font('navigationGroup', 10, 'size'),
                            fontWeight:
                                chrome.fontWeight('navigationGroup', 700),
                            letterSpacing: chrome.font(
                                'navigationGroup', .35, 'letterSpacing'),
                          ),
                        ),
                      )
                    else if (group != '工作台')
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 9),
                        child: Container(height: 1, color: colors.line),
                      ),
                    for (final page
                        in LauncherPage.values.where((p) => p.group == group))
                      _NavItem(
                        page: page,
                        selected: controller.page == page,
                        compact: compact,
                        dense: denseDesktop,
                        onTap: () => controller.selectPage(page),
                      ),
                  ],
                ],
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(compact ? 9 : 13,
                denseDesktop ? 6 : 10, compact ? 9 : 13, denseDesktop ? 7 : 12),
            child: compact
                ? Column(children: <Widget>[
                    _MiniLink(
                        icon: Icons.public, tooltip: '官网/教程', onTap: site),
                    const SizedBox(height: 6),
                    _MiniLink(
                        icon: Icons.favorite_border,
                        tooltip: '赞助',
                        onTap: sponsor),
                    const SizedBox(height: 6),
                    _MiniLink(
                        icon: Icons.system_update_alt,
                        tooltip: '检查更新',
                        onTap: update),
                  ])
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Container(height: 1, color: colors.line),
                      const SizedBox(height: 10),
                      LauncherChip(label: '官网/教程', onTap: site),
                      const SizedBox(height: 6),
                      Row(children: <Widget>[
                        Expanded(
                            child: LauncherChip(label: '赞助', onTap: sponsor)),
                        const SizedBox(width: 6),
                        Expanded(
                            child: LauncherChip(label: '检查更新', onTap: update)),
                      ]),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.page,
    required this.selected,
    required this.compact,
    required this.dense,
    required this.onTap,
  });
  final LauncherPage page;
  final bool selected;
  final bool compact;
  final bool dense;
  final VoidCallback onTap;

  IconData get _defaultIcon => switch (page) {
        LauncherPage.status => Icons.dashboard_outlined,
        LauncherPage.persona => Icons.person_outline,
        LauncherPage.stickers => Icons.photo_library_outlined,
        LauncherPage.voice => Icons.mic_none_rounded,
        LauncherPage.moments => Icons.camera_alt_outlined,
        LauncherPage.reminders => Icons.notifications_active_outlined,
        LauncherPage.bridge => Icons.chat_bubble_outline_rounded,
        LauncherPage.diagnostics => Icons.monitor_heart_outlined,
        LauncherPage.plugins => Icons.storefront_outlined,
        LauncherPage.themes => Icons.palette_outlined,
        LauncherPage.settings => Icons.settings_outlined,
      };

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    final chrome = LauncherTheme.of(context).tokens;
    final label = chrome.navigationItemLabels[page.name] ?? page.label;
    final icon =
        _navigationIcon(chrome.navigationItemIcons[page.name]) ?? _defaultIcon;
    final navRadius = chrome.navigationStyle == 'pill'
        ? 999.0
        : chrome.navigationStyle == 'tile'
            ? 2.0
            : 8.0;
    final shape =
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(navRadius));
    return Padding(
      padding: EdgeInsets.only(bottom: dense ? 2 : 4),
      child: Tooltip(
        message: compact ? label : '',
        child: Material(
          color: selected && chrome.navigationStyle != 'underline'
              ? colors.accentDim
              : Colors.transparent,
          shape: shape,
          child: InkWell(
            onTap: onTap,
            customBorder: shape,
            hoverColor: colors.hover,
            child: SizedBox(
              height: compact
                  ? 46
                  : dense
                      ? 38
                      : 42,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: compact ? 0 : 11),
                child: Row(
                  mainAxisAlignment: compact
                      ? MainAxisAlignment.center
                      : MainAxisAlignment.start,
                  children: <Widget>[
                    Icon(icon,
                        size: chrome.font('icon', 19, 'size'),
                        color: selected ? colors.accent : colors.muted),
                    if (!compact &&
                        LauncherTheme.of(context)
                            .tokens
                            .navigationLabels) ...<Widget>[
                      const SizedBox(width: 11),
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: selected ? colors.text : colors.text2,
                            fontSize: LauncherTheme.of(context).tokens.font(
                                'navigation', LauncherTokens.body, 'size'),
                            fontWeight: selected
                                ? chrome.fontWeight('navigation', 600)
                                : chrome.fontWeight('navigation', 400),
                            height:
                                chrome.font('navigation', 1.2, 'lineHeight'),
                            letterSpacing:
                                chrome.font('navigation', 0, 'letterSpacing'),
                          ),
                        ),
                      ),
                      if (selected && chrome.navigationStyle == 'underline')
                        Container(width: 3, height: 22, color: colors.accent),
                      if (selected && chrome.navigationStyle != 'underline')
                        Container(
                            width: 5,
                            height: 5,
                            decoration: BoxDecoration(
                                color: colors.accent, shape: BoxShape.circle)),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

IconData? _navigationIcon(String? name) => switch (name) {
      'dashboard' => Icons.dashboard_outlined,
      'person' => Icons.person_outline,
      'stickers' => Icons.photo_library_outlined,
      'voice' => Icons.mic_none_rounded,
      'moments' => Icons.camera_alt_outlined,
      'reminders' => Icons.notifications_active_outlined,
      'bridge' => Icons.chat_bubble_outline_rounded,
      'diagnostics' => Icons.monitor_heart_outlined,
      'plugins' => Icons.extension_outlined,
      'settings' => Icons.settings_outlined,
      _ => null,
    };

IconData _brandIcon(String name) => switch (name) {
      'water' => Icons.water_rounded,
      'star' => Icons.star_rounded,
      'heart' => Icons.favorite_rounded,
      'sparkle' => Icons.auto_awesome_rounded,
      'leaf' => Icons.eco_rounded,
      'whale' => Icons.water_rounded,
      _ => Icons.waves_rounded,
    };

class _BottomNavigation extends StatelessWidget {
  const _BottomNavigation({required this.controller});
  final LauncherAppController controller;
  @override
  Widget build(BuildContext context) {
    final c = LauncherTheme.of(context).colors;
    return Container(
      height: 58,
      decoration: BoxDecoration(
          color: c.bgNav, border: Border(top: BorderSide(color: c.line))),
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
        for (final page in LauncherPage.values)
          Expanded(
              child: _NavItem(
                  page: page,
                  selected: controller.page == page,
                  compact: !LauncherTheme.of(context).tokens.navigationLabels,
                  dense: true,
                  onTap: () => controller.selectPage(page))),
      ]),
    );
  }
}

class _MiniLink extends StatelessWidget {
  const _MiniLink(
      {required this.icon, required this.tooltip, required this.onTap});
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(7),
        child: Container(
          height: 28,
          decoration: BoxDecoration(
            border: Border.all(color: colors.line),
            borderRadius: BorderRadius.circular(7),
          ),
          child: Icon(icon, size: 14, color: colors.muted),
        ),
      ),
    );
  }
}

class _Footer extends StatelessWidget {
  const _Footer({required this.controller});
  final LauncherAppController controller;

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return Container(
      height: LauncherTokens.bottomBarHeight,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: colors.bgFoot,
        border: Border(top: BorderSide(color: colors.line)),
      ),
      child: Row(
        children: <Widget>[
          Expanded(child: Small(controller.statusText, maxLines: 1)),
          if (controller.isBusy) ...<Widget>[
            const SizedBox(width: 8),
            SizedBox(
              width: 11,
              height: 11,
              child: CircularProgressIndicator(
                  strokeWidth: 1.5, color: colors.accent),
            ),
          ],
        ],
      ),
    );
  }
}
