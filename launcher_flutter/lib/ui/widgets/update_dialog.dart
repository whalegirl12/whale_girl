import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../../app/launcher_controller.dart';
import '../../app/launcher_theme.dart';
import '../../data/api/launcher_update.dart';
import '../../data/api/launcher_update_policy.dart';
import '../../data/api/windows_update.dart';
import '../tokens/launcher_tokens.dart';
import 'launcher_links.dart';
import 'launcher_markdown.dart';
import 'launcher_widgets.dart';

bool _showingUpdate = false;

Future<void> showUpdateDialog(
    BuildContext context, LauncherAppController controller,
    {bool automatic = false}) async {
  if (_showingUpdate || controller.version.isEmpty) return;
  final request = LauncherUpdate.check(
      controller.platform.rootDirectory, controller.version);
  // 结论先落到控制器：即使弹窗来不及展示，force/kill 也会阻止旧版继续启动内核。
  controller.trackUpdateCheck(request);
  if (automatic) {
    final LauncherUpdateDecision decision;
    try {
      decision = await request;
    } catch (_) {
      // 启动时网络异常不打断使用，手动检查时显示错误。
      return;
    }
    if (!decision.hasUpdate) return;
    if (!context.mounted || _showingUpdate) return;
    // 阻断策略必须让用户看到；普通更新若已有其它弹窗打开则不叠加。
    if (Navigator.canPop(context) && !decision.blocking) return;
  }
  _showingUpdate = true;
  try {
    await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => UpdateDialog(controller: controller, request: request));
  } finally {
    _showingUpdate = false;
  }
}

class UpdateDialog extends StatefulWidget {
  const UpdateDialog(
      {super.key, required this.controller, required this.request, this.onExit});
  final LauncherAppController controller;
  final Future<LauncherUpdateDecision> request;

  /// 测试可注入；默认在退出前尽量保存设置，再停止内核与启动器。
  final Future<void> Function()? onExit;

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  bool _expanded = false;
  bool _busy = false;
  bool _installing = false;
  bool _cancelled = false;
  http.Client? _client;

  @override
  void dispose() {
    _client?.close();
    super.dispose();
  }

  String _message = '';

  double? get _downloadProgress {
    final match = RegExp(r'^正在下载 (\d+)%').firstMatch(_message);
    return match == null ? null : int.parse(match[1]!) / 100;
  }

  bool _slim = false;
  bool _checking = true;

  @override
  void initState() {
    super.initState();
    _choosePackage();
  }

  Future<void> _choosePackage() async {
    try {
      final decision = await widget.request;
      final update = decision.release;
      if (update == null || !mounted) return;
      final root = widget.controller.platform.rootDirectory;
      final slim = Platform.isWindows
          ? update.packages.containsKey('slim') &&
              await WindowsUpdate.canReuseRuntime(root, update.runtimeId)
          : await update.preferSlim(root);
      if (mounted) setState(() => _slim = slim);
    } catch (_) {
      // 获取失败由更新弹窗统一展示。
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _exitApp() async {
    final custom = widget.onExit;
    if (custom != null) {
      await custom();
      return;
    }
    try {
      await AutoSaveForm.flushAll(timeout: const Duration(seconds: 5));
    } catch (_) {
      // 强制退出不应被未保存的表单卡住；正常关闭路径仍会等待保存结果。
    }
    await widget.controller.shutdownForExit();
    exit(0);
  }

  Future<void> _apply(LauncherUpdate release, {bool full = false}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = '正在准备下载…';
    });
    final client = http.Client();
    _client = client;
    File? setup;
    try {
      setup = await WindowsUpdate(release, client).download((value) {
        if (mounted && value != _message) setState(() => _message = value);
      },
          root: widget.controller.platform.rootDirectory,
          forceFull: full || !_slim);
      if (!mounted || _client == null) return;
      setState(() {
        _installing = true;
        _message = '下载校验完成，正在保存设置…';
      });
      if (!await AutoSaveForm.flushAll(timeout: const Duration(seconds: 8))) {
        throw const FormatException('还有设置未保存，请先重试保存。');
      }
      if (!mounted) return;
      setState(() => _message = '正在启动安装程序…');
      await WindowsUpdate.install(
          setup, widget.controller.platform.rootDirectory);
      setup = null;
      if (mounted) {
        setState(() => _message = '正在退出鲸鲸，安装完成后将自动重新打开，请稍候…');
        await WidgetsBinding.instance.endOfFrame;
      }
      await widget.controller.shutdownForExit();
      exit(0);
    } on FormatException catch (error) {
      if (!_cancelled) _message = error.message;
    } catch (_) {
      if (!_cancelled) _message = '更新失败，请重试或打开发布页手动下载。';
    } finally {
      client.close();
      _client = null;
      _cancelled = false;
      if (mounted) {
        setState(() {
          _busy = false;
          _installing = false;
        });
      }
      if (setup != null) {
        try {
          await setup.parent.delete(recursive: true);
        } on FileSystemException {
          // 文件仍被系统占用时由临时目录清理。
        }
      }
    }
  }

  String _title(LauncherUpdatePolicy policy, LauncherUpdate? release) {
    if (policy == LauncherUpdatePolicy.kill) return '版本已停用';
    if (policy == LauncherUpdatePolicy.force && release != null) {
      return '需要更新到 ${release.version}';
    }
    return release == null ? '检查更新' : '发现新版本 ${release.version}';
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<LauncherUpdateDecision>(
      future: widget.request,
      builder: (context, snapshot) {
        final decision = snapshot.data;
        final release = decision?.release;
        final policy = decision?.policy ?? LauncherUpdatePolicy.none;
        final blocking = policy == LauncherUpdatePolicy.force ||
            policy == LauncherUpdatePolicy.kill;
        final warning = decision?.warning ?? '';
        final colors = LauncherTheme.of(context).colors;
        final current = widget.controller.version;
        final selected = release?.packages[_slim ? 'slim' : 'full'];
        return PopScope(
          canPop: !_busy && !blocking,
          child: LauncherDialog(
            danger: policy == LauncherUpdatePolicy.kill,
            title: H2(_title(policy, release)),
            actions: [
              if (_busy && !_installing)
                LauncherButton('取消下载', onPressed: () {
                  _cancelled = true;
                  _client?.close();
                  _client = null;
                  if (!blocking) {
                    Navigator.pop(context);
                  } else if (mounted) {
                    // 强制/熔断态取消下载只是停止这次下载，不能借机关闭弹窗继续用旧版。
                    setState(() {
                      _busy = false;
                      _installing = false;
                      _message = '已取消下载，请完成更新后继续使用。';
                    });
                  }
                }),
              if (!_busy) ...[
                if (blocking)
                  LauncherButton('退出应用',
                      danger: policy == LauncherUpdatePolicy.kill,
                      onPressed: _exitApp)
                else
                  LauncherButton('关闭', onPressed: () => Navigator.pop(context)),
                LauncherButton('打开发布页',
                    kind: blocking && !Platform.isWindows
                        ? LauncherButtonKind.primary
                        : LauncherButtonKind.ghost,
                    onPressed: () => openLauncherLink(context,
                        release?.releasePage ?? LauncherUpdate.releases)),
                if (release != null &&
                    !Platform.isWindows &&
                    !_checking &&
                    release.asset.isNotEmpty)
                  LauncherButton('下载当前系统版本',
                      onPressed: () => openLauncherLink(
                          context,
                          selected == null
                              ? release.downloadUrl
                              : '${LauncherUpdate.releases}/download/${release.platform}-v${release.version}/${selected.name}')),
                if (release != null && _slim && !_checking)
                  LauncherButton('下载完整包',
                      onPressed: () => Platform.isWindows
                          ? _apply(release, full: true)
                          : openLauncherLink(context, release.downloadUrl)),
                if (release != null && Platform.isWindows && !_checking)
                  LauncherButton('立即更新',
                      kind: LauncherButtonKind.primary,
                      onPressed: () => _apply(release)),
              ],
            ],
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (snapshot.hasError)
                    const Small('获取失败，请检查网络后重试。')
                  else if (snapshot.connectionState != ConnectionState.done)
                    const Small('正在检查更新…')
                  else if (release == null)
                    Small('当前版本 $current，暂无可用更新。')
                  else ...[
                    Small('当前版本 $current'),
                    if (policy == LauncherUpdatePolicy.kill) ...[
                      const SizedBox(height: 8),
                      SelectableText(
                          (decision?.message.isNotEmpty ?? false)
                              ? decision!.message
                              : '这个版本存在已知的严重问题，请下载最新版。',
                          style: TextStyle(
                              color: colors.bad,
                              fontSize: LauncherTokens.body,
                              height: 1.5)),
                      const SizedBox(height: 6),
                      Small('当前版本已被停用，请安装最新版后再继续使用。',
                          color: colors.bad),
                    ],
                    if (policy == LauncherUpdatePolicy.force) ...[
                      const SizedBox(height: 6),
                      Small(
                          '当前版本 v$current 已停止支持，需要更新到 v${release.version}；更新完成前无法继续启动内核与桥接。',
                          color: colors.warn),
                    ],
                    if (warning.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: colors.warn.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                          border:
                              Border.all(color: colors.warn.withValues(alpha: 0.45)),
                        ),
                        child: SelectableText('更新提示：$warning',
                            style: TextStyle(
                                color: colors.text,
                                fontSize: LauncherTokens.body,
                                height: 1.5)),
                      ),
                    ],
                    const SizedBox(height: 12),
                    LauncherMarkdown(data: release.notes),
                    if (_checking)
                      const Small('正在检查运行环境…')
                    else if (selected != null) ...[
                      Small(
                          '更新方式  ${_slim ? "精简升级" : "完整包"}    下载大小  ${(selected.bytes / 1048576).toStringAsFixed(1)} MiB'),
                      if (Platform.isWindows || Platform.isLinux)
                        Small(_slim ? '可以复用已有运行环境' : '使用完整包更新运行环境'),
                    ],
                    if (Platform.isWindows)
                      const Small('校验通过后将退出鲸鲸，覆盖当前安装目录并重新启动。'),
                    if (release.details.isNotEmpty) ...[
                      LauncherButton(_expanded ? '收起详情' : '详细更新',
                          onPressed: () =>
                              setState(() => _expanded = !_expanded)),
                      if (_expanded) LauncherMarkdown(data: release.details),
                    ],
                  ],
                  if (_message.isNotEmpty) Small(_message),
                  if (_busy) ...[
                    LinearProgressIndicator(value: _downloadProgress),
                    const Small('安装时鲸鲸会退出，完成后自动打开，请稍候。'),
                  ],
                ]),
          ),
        );
      });
}
