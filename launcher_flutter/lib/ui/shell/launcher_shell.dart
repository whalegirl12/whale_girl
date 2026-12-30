import 'dart:io';
import 'dart:ui';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:window_manager/window_manager.dart';
import 'package:path/path.dart' as p;

import '../../app/launcher_controller.dart';
import '../../app/launcher_theme.dart';
import '../../data/theme/launcher_executable_theme.dart';
import '../../data/theme/launcher_theme_html.dart';
import '../../data/api/launcher_announcements.dart';
import '../widgets/update_dialog.dart';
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
import '../pages/voice_page.dart';
import '../widgets/launcher_widgets.dart';
import '../widgets/launcher_theme_surface.dart';

class LauncherShell extends StatefulWidget {
  const LauncherShell({super.key, required this.controller});
  final LauncherAppController controller;

  @override
  State<LauncherShell> createState() => _LauncherShellState();
}

class _LauncherShellState extends State<LauncherShell> with WindowListener {
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    if (Platform.isWindows &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) showUpdateDialog(context, controller, automatic: true);
      });
    }
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  /// 托盘右键「停止鲸鲸」「退出鲸鲸」会先写 data/tray-exit.request 再关窗口：
  /// 那是用户已经明确选了退出，不再弹「最小化到后台 / 退出鲸鲸」选择框。
  /// 超过 20 秒的标记视为上次残留，忽略。
  Future<bool> _consumeTrayExitRequest() async {
    final file = File(p.join(
        controller.platform.rootDirectory, 'data', 'tray-exit.request'));
    try {
      if (!file.existsSync()) return false;
      final age = DateTime.now().difference(file.lastModifiedSync());
      file.deleteSync();
      return age.inSeconds <= 20;
    } on FileSystemException {
      return false;
    }
  }

  /// 关闭询问：标题 + 两个可点选项（'minimize' = 最小化到后台，'exit' = 退出鲸鲸）。
  /// 用应用内统一的 LauncherDialog（跟其它弹窗同一套 surface/圆角/字体）。
  Future<String?> _showCloseDialog() {
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      builder: (dialogContext) {
        final c = LauncherTheme.of(dialogContext).colors;
        return PopScope(
          canPop: false,
          child: LauncherDialog(
            width: 330,
            scrollable: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                const H2('关闭鲸鲸', role: 'dialog'),
                const SizedBox(height: 14),
                _CloseChoiceTile(
                  icon: Icons.minimize_rounded,
                  title: '最小化到后台',
                  subtitle: '窗口关掉，只留托盘图标在后台运行',
                  onTap: () => Navigator.pop(dialogContext, 'minimize'),
                ),
                const SizedBox(height: 8),
                _CloseChoiceTile(
                  icon: Icons.power_settings_new_rounded,
                  title: '退出鲸鲸',
                  subtitle: '后台的内核和微信桥接也一起关掉',
                  tone: c.bad,
                  onTap: () => Navigator.pop(dialogContext, 'exit'),
                ),
              ],
            ),
            actions: <Widget>[
              LauncherButton('取消',
                  onPressed: () => Navigator.pop(dialogContext, 'cancel')),
            ],
          ),
        );
      },
    );
  }

  @override
  void onWindowClose() async {
    if (_closing) return;
    _closing = true;
    var exiting = false;
    try {
      var stopLinuxRuntime = false;
      if (Platform.isWindows && !await _consumeTrayExitRequest()) {
        if (!mounted) return;
        // 窗口最小化时从任务栏「关闭窗口」也会走到这里：先把窗口还原，选择框才看得见。
        if (await windowManager.isMinimized()) {
          await windowManager.restore();
        }
        await windowManager.show();
        await windowManager.focus();
        if (!mounted) return;
        final choice = await _showCloseDialog();
        if (choice == null || choice == 'cancel') return;
        if (choice == 'minimize') {
          // 最小化到后台：窗口直接关掉（隐藏，不在任务栏留按钮），只留托盘图标 + 内核/桥接在后台跑。
          await windowManager.hide();
          return;
        }
      }
      if (controller.platform.usesManagedRuntime &&
          await controller.platform.linuxCloseAction() == 'ask') {
        if (!mounted) return;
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
        if (choice == null) return;
        stopLinuxRuntime = choice;
      }
      final saved = await AutoSaveForm.flushAll();
      if (!saved) {
        // 保存失败或超时时保留窗口，让用户能看到失败提示并重试。
        return;
      }
      await controller.shutdownForExit(stopLinuxRuntime: stopLinuxRuntime);
      exiting = true;
    } finally {
      // 取消 / 最小化 / 保存失败后恢复，下一次点 X 仍能弹出选择。
      _closing = false;
    }
    if (exiting) exit(0);
  }

  LauncherAppController get controller => widget.controller;
  final Map<LauncherPage, Widget> _pages = {};
  String _themePageKey = '';

  @override
  Widget build(BuildContext context) {
    final nextThemePageKey = '${controller.activeThemePluginId}:'
        '${controller.activeTheme?.visualDigest() ?? ''}:'
        '${controller.activeExecutableTheme?.surfaces.length ?? 0}';
    if (_themePageKey != nextThemePageKey) {
      _themePageKey = nextThemePageKey;
      _pages.clear();
    }
    _pages.putIfAbsent(controller.page, () => _pageFor(controller.page));
    final colors = LauncherTheme.of(context).colors;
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
              _TopBar(controller: controller),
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
      LauncherPage.settings => SettingsPage(controller: controller),
    };
    final executable = controller.activeExecutableTheme;
    final surface = executable?.surfaceFor(page.name);
    if (executable == null || surface == null) return builtIn;
    final themed = LauncherThemeSurfaceHost(
      key: ValueKey('theme:${executable.package.id}:${page.name}'),
      theme: executable,
      surface: surface,
      page: page.name,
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
        initialData: InAppWebViewInitialData(
          data: _html,
          baseUrl: WebUri(Uri.directory(
            p.normalize(Directory(widget.theme.installDirectory).absolute.path),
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
          return uri?.scheme == 'file' && _allowsUri(uri)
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

class _TopBar extends StatelessWidget {
  const _TopBar({required this.controller});
  final LauncherAppController controller;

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
    return Container(
      height: chrome.topBarHeight,
      margin: chrome.topBarStyle == 'floating'
          ? const EdgeInsets.fromLTRB(8, 6, 8, 0)
          : EdgeInsets.zero,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        color: chrome.topBarStyle == 'transparent'
            ? Colors.transparent
            : colors.bgTop,
        border: chrome.topBarStyle == 'floating'
            ? null
            : Border(bottom: BorderSide(color: colors.line)),
        borderRadius:
            chrome.topBarStyle == 'floating' ? BorderRadius.circular(14) : null,
      ),
      child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                  width:
                      constraints.maxWidth < 480 ? 480 : constraints.maxWidth,
                  child: Row(
                    children: <Widget>[
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          borderRadius:
                              BorderRadius.circular(chrome.radius(11)),
                          color: colors.accent,
                        ),
                        child: Icon(_brandIcon(chrome.topBarBrandIcon),
                            color: colors.bg,
                            size: chrome.font('icon', 22, 'size')),
                      ),
                      const SizedBox(width: 11),
                      H2(chrome.topBarBrandTitle, role: 'brand'),
                      if (!dense && chrome.topBarShowVersion) ...<Widget>[
                        const SizedBox(width: 9),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 3),
                          decoration: BoxDecoration(
                            color: colors.surface3,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Small(
                            controller.version.isEmpty
                                ? '版本未知'
                                : 'v${controller.version}',
                          ),
                        ),
                      ],
                      if (chrome.topBarShowStatus) ...<Widget>[
                        const SizedBox(width: 16),
                        Container(width: 1, height: 20, color: colors.line),
                        const SizedBox(width: 16),
                      ],
                      if (chrome.topBarShowStatus)
                        PopupMenuButton<String>(
                          tooltip: '查看内核、桥接与微信状态',
                          offset: const Offset(0, 42),
                          color: colors.popupBg,
                          surfaceTintColor: Colors.transparent,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                                LauncherTokens.radiusDialog),
                            side: BorderSide(color: colors.cardBorder),
                          ),
                          onSelected: (value) {
                            if (value == 'bridge') {
                              controller.selectPage(LauncherPage.bridge);
                            }
                            if (value == 'diag') {
                              controller.selectPage(LauncherPage.diagnostics);
                            }
                          },
                          itemBuilder: (context) => <PopupMenuEntry<String>>[
                            PopupMenuItem<String>(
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
                            const PopupMenuDivider(),
                            const PopupMenuItem<String>(
                                value: 'bridge', child: Small('打开微信桥接')),
                            const PopupMenuItem<String>(
                                value: 'diag', child: Small('打开诊断')),
                          ],
                          child: Container(
                            height: 32,
                            padding: const EdgeInsets.symmetric(horizontal: 11),
                            decoration: BoxDecoration(
                              color: colors.ghostBg,
                              border: Border.all(color: colors.line),
                              borderRadius: BorderRadius.circular(
                                  LauncherTokens.radiusButton),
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
                                Text(
                                  dense
                                      ? running
                                          ? '运行中'
                                          : '未启动'
                                      : running
                                          ? '内核运行中'
                                          : '内核未启动',
                                  style: TextStyle(
                                      color: colors.text2,
                                      fontSize: LauncherTokens.body,
                                      fontWeight: FontWeight.w600),
                                ),
                                const SizedBox(width: 8),
                                Icon(Icons.keyboard_arrow_down,
                                    size: 14, color: colors.muted),
                              ],
                            ),
                          ),
                        ),
                      const Spacer(),
                      for (final action in chrome.topBarActions)
                        _actionWidget(context, action, dense, running),
                    ],
                  )))),
    );
  }

  Widget _actionWidget(
      BuildContext context, String action, bool dense, bool running) {
    switch (action) {
      case 'announcement':
        return _TopIcon(
          icon: Icons.notifications_none_rounded,
          tooltip: '通知',
          onTap: () => showLauncherFeed(
            context,
            title: '公告',
            load: () async {
              final items = await LauncherAnnouncements(
                controller.platform.dataDirectory,
              ).load();
              return items.isEmpty
                  ? '暂时没有公告。'
                  : items
                      .map((item) =>
                          '${item.title.isEmpty ? '公告' : item.title}\n${item.body}')
                      .join('\n\n');
            },
          ),
        );
      case 'theme':
        return _TopIcon(
          icon: controller.config.isDark
              ? Icons.dark_mode_outlined
              : Icons.light_mode_outlined,
          tooltip: controller.config.isDark ? '切换浅色' : '切换深色',
          onTap: controller.toggleTheme,
        );
      case 'settings':
        return _TopIcon(
          icon: Icons.settings_outlined,
          tooltip: '设置',
          onTap: () => controller.selectPage(LauncherPage.settings),
        );
      case 'restart':
        return _TopIcon(
          icon: Icons.restart_alt_rounded,
          tooltip: '重启',
          label: dense ? null : '重启',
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
          child: LauncherButton(
            running ? '停止' : '启动',
            icon: Icons.power_settings_new_rounded,
            kind: LauncherButtonKind.primary,
            showLabel: !dense,
            onPressed: controller.isBusy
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
      {required this.icon, required this.tooltip, this.label, this.onTap});
  final IconData icon;
  final String tooltip;
  final String? label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
          child: Row(
            children: <Widget>[
              Icon(icon,
                  size:
                      LauncherTheme.of(context).tokens.font('icon', 19, 'size'),
                  color: colors.text2),
              if (label != null) ...<Widget>[
                const SizedBox(width: 5),
                Text(label!,
                    style: TextStyle(
                        color: colors.text2,
                        fontSize: LauncherTheme.of(context)
                            .tokens
                            .font('control', LauncherTokens.body, 'size'),
                        fontWeight: LauncherTheme.of(context)
                            .tokens
                            .fontWeight('control', 500))),
              ],
            ],
          ),
        ),
      ),
    );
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

/// 关闭询问里的一个选项行：图标徽章 + 标题/说明，悬停时底色和描边跟着主题高亮。
class _CloseChoiceTile extends StatefulWidget {
  const _CloseChoiceTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.tone,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final Color? tone;

  @override
  State<_CloseChoiceTile> createState() => _CloseChoiceTileState();
}

class _CloseChoiceTileState extends State<_CloseChoiceTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final theme = LauncherTheme.of(context);
    final c = theme.colors;
    final tone = widget.tone ?? c.accent;
    final radius = BorderRadius.circular(theme.tokens.buttonRadius);
    return Material(
      color: _hover ? c.ghostHover : c.surface3,
      borderRadius: radius,
      child: InkWell(
        borderRadius: radius,
        onTap: widget.onTap,
        onHover: (value) => setState(() => _hover = value),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(
                color: _hover
                    ? tone.withValues(alpha: 0.55)
                    : Colors.transparent),
          ),
          child: Row(children: <Widget>[
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: tone.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(widget.icon, size: 17, color: tone),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(widget.title,
                      style: TextStyle(
                          color: c.text,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          height: 1.2)),
                  const SizedBox(height: 2),
                  Text(widget.subtitle,
                      style: TextStyle(
                          color: c.muted, fontSize: 11, height: 1.3)),
                ],
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
