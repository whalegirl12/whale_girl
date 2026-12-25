import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:archive/archive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../app/launcher_controller.dart';
import '../../app/launcher_theme.dart';
import '../../ui/tokens/launcher_tokens.dart';
import '../../ui/widgets/launcher_widgets.dart';

class DiagnosticsPage extends StatefulWidget {
  const DiagnosticsPage({super.key, required this.controller});

  final LauncherAppController controller;

  @override
  State<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends State<DiagnosticsPage> {
  final TextEditingController _search = TextEditingController();
  bool _onlyErrors = false;
  bool _includeRaw = false;
  int _tail = 500;
  bool _busy = false;

  LauncherAppController get c => widget.controller;

  String get _kernelDetail {
    final pid = c.snapshot.kernelPid;
    final localIpc = c.api.usesDesktopIpc || c.api.localIpcResolver != null;
    final connection =
        localIpc ? '本地连接' : '端口 ${c.api.discoveredPort ?? c.snapshot.port}';
    return pid > 0 ? '$connection · PID $pid' : connection;
  }

  @override
  void initState() {
    super.initState();
    c.addListener(_onControllerChanged);
  }

  @override
  void dispose() {
    c.removeListener(_onControllerChanged);
    _search.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _recheck() async {
    if (_busy) return;
    setState(() => _busy = true);
    await c.refreshStatus();
    if (!mounted) return;
    setState(() => _busy = false);
  }

  Future<void> _exportLogs() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (_includeRaw &&
          !await showAppDialog(context,
              title: '包含原文导出',
              body: '诊断包将包含最近三十分钟最多六十份判定链原文。可能含聊天正文，请只交给可信接收方。',
              confirm: '包含原文导出',
              danger: true)) {
        return;
      }
      final location = await getSaveLocation(
          suggestedName:
              'whale-diagnostic-${DateTime.now().millisecondsSinceEpoch}.zip',
          acceptedTypeGroups: const [
            XTypeGroup(label: '诊断压缩包', extensions: ['zip'])
          ]);
      if (location == null) return;
      Map<String, dynamic>? status;
      String doctor = 'doctor 未运行';
      try {
        final response = await c.api.get('/api/status', timeoutSeconds: 5);
        if (response.ok) status = response.data;
      } catch (_) {
        status = null;
      }
      try {
        final process = await Process.start(
          c.platform.nodeRuntime,
          ['server.js', '--doctor'],
          workingDirectory: c.platform.rootDirectory,
          runInShell: false,
        );
        final stdout = process.stdout.transform(utf8.decoder).join();
        final stderr = process.stderr.transform(utf8.decoder).join();
        try {
          final code = await process.exitCode
              .timeout(const Duration(seconds: 15), onTimeout: () {
            process.kill();
            throw TimeoutException('doctor 超时');
          });
          doctor = '退出码 $code\n${await stdout}${await stderr}'.trim();
        } catch (error) {
          doctor = 'doctor 执行失败：$error';
        }
      } catch (error) {
        doctor = 'doctor 无法启动：$error';
      }
      final process = await Process.start(c.platform.nodeRuntime,
          ['launcher_flutter/scripts/diagnostic-report.cjs'],
          workingDirectory: c.platform.rootDirectory);
      final output = process.stdout.transform(utf8.decoder).join();
      final errors = process.stderr.transform(utf8.decoder).join();
      process.stdin.write(jsonEncode({
        'includeRaw': _includeRaw,
        'logs': c.logs.join('\n'),
        'status': status,
        'doctor': doctor,
      }));
      await process.stdin.close();
      final code = await process.exitCode.timeout(const Duration(seconds: 30),
          onTimeout: () {
        process.kill();
        throw StateError('资料收集超时');
      });
      await errors;
      if (code != 0) throw StateError('诊断资料收集失败');
      final collected = jsonDecode(await output) as Map<String, dynamic>;
      final archive = Archive();
      for (final entry
          in (collected['files'] as Map<String, dynamic>).entries) {
        archive.addFile(
            ArchiveFile.bytes(entry.key, utf8.encode('${entry.value}')));
      }
      final file = File(location.path);
      await file.writeAsBytes(ZipEncoder().encode(archive), flush: true);
      if (!mounted) return;
      await showAppDialog(
        context,
        title: '日志已导出',
        body: file.path,
        confirm: '知道了',
        cancel: '关闭',
      );
    } catch (error) {
      if (!mounted) return;
      await showAppDialog(
        context,
        title: '导出失败',
        body: '$error',
        confirm: '知道了',
        cancel: '关闭',
        danger: true,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showUiaCheck() async {
    if (!c.platform.isWindows) {
      await showAppDialog(
        context,
        title: 'UIA 自检',
        body: '当前平台不使用 Windows UIA 微信桥接。',
        confirm: '知道了',
      );
      return;
    }
    final python = p.join(
      c.platform.rootDirectory,
      'runtime',
      'python',
      'python.exe',
    );
    final script = p.join(
      c.platform.rootDirectory,
      'scripts',
      'tools',
      'uia-check.py',
    );
    if (!File(python).existsSync() || !File(script).existsSync()) {
      await showAppDialog(
        context,
        title: 'UIA 自检失败',
        body: '缺少内置 Python 或 scripts/tools/uia-check.py，未执行检查。',
        confirm: '知道了',
        danger: true,
      );
      return;
    }
    await _runAndShow(
      title: 'UIA 自检',
      executable: python,
      args: <String>[script],
      timeout: const Duration(seconds: 60),
    );
  }

  Future<bool> _runAndShow({
    required String title,
    required String executable,
    required List<String> args,
    Duration timeout = const Duration(minutes: 5),
  }) async {
    if (_busy) return false;
    setState(() => _busy = true);
    try {
      final result = await Process.run(
        executable,
        args,
        workingDirectory: c.platform.rootDirectory,
        runInShell: false,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
        environment: <String, String>{
          'PYTHONIOENCODING': 'utf-8',
          'PYTHONUTF8': '1',
          'PYTHONUNBUFFERED': '1',
        },
      ).timeout(timeout);
      final output = '${result.stdout}${result.stderr}'.trim();
      if (!mounted) return false;
      await showAppDialog(
        context,
        title: title,
        body: output.isEmpty
            ? '命令结束，退出码 ${result.exitCode}。'
            : '退出码 ${result.exitCode}\n\n$output',
        confirm: '知道了',
        danger: result.exitCode != 0,
      );
      return result.exitCode == 0;
    } on TimeoutException {
      if (!mounted) return false;
      await showAppDialog(
        context,
        title: '$title超时',
        body: '命令超过 ${timeout.inSeconds} 秒仍未完成。',
        confirm: '知道了',
        danger: true,
      );
      return false;
    } catch (error) {
      if (!mounted) return false;
      await showAppDialog(
        context,
        title: '$title失败',
        body: '$error',
        confirm: '知道了',
        danger: true,
      );
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _backupMemory() async {
    final node = c.platform.nodeRuntime;
    final script =
        p.join(c.platform.rootDirectory, 'scripts', 'memory-tool.js');
    if (!File(node).existsSync() &&
        !const <String>{'node', 'node.exe'}.contains(node)) {
      await showAppDialog(
        context,
        title: '备份失败',
        body: '找不到 Node 运行时。',
        confirm: '知道了',
        danger: true,
      );
      return;
    }
    final location = await getSaveLocation(
      suggestedName:
          'whale-memory-${DateTime.now().toIso8601String().substring(0, 10)}.json',
      acceptedTypeGroups: const <XTypeGroup>[
        XTypeGroup(label: '记忆备份', extensions: <String>['json']),
      ],
    );
    if (location == null || !mounted) return;
    await _runAndShow(
      title: '备份记忆',
      executable: node,
      args: <String>[script, 'export', location.path],
    );
  }

  Future<void> _restoreMemory() async {
    final script =
        p.join(c.platform.rootDirectory, 'scripts', 'memory-tool.js');
    final node = c.platform.nodeRuntime;
    List<Map<String, dynamic>> snapshots = [];
    try {
      final result = await Process.run(node, [script, 'list', '--json'],
          workingDirectory: c.platform.rootDirectory, runInShell: false);
      if (result.exitCode == 0) {
        final decoded = jsonDecode('${result.stdout}');
        if (decoded is List) {
          snapshots = decoded
              .whereType<Map<dynamic, dynamic>>()
              .map((item) => Map<String, dynamic>.from(item))
              .toList(growable: false);
        }
      }
    } catch (_) {
      // 外部备份文件仍可恢复；快照列表失败时在选择界面说明原因。
    }
    if (!mounted) return;
    final source = await showDialog<String>(
      context: context,
      builder: (dialogContext) => LauncherDialog(
        title: const H2('选择记忆备份'),
        actions: [
          LauncherButton('选择备份文件',
              kind: LauncherButtonKind.primary,
              onPressed: () => Navigator.pop(dialogContext, 'file')),
          LauncherButton('取消', onPressed: () => Navigator.pop(dialogContext)),
        ],
        child: snapshots.isEmpty
            ? const Small('没有找到应用自动快照。也可以选择外部备份文件。')
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const Small('应用自动快照（新到旧）'),
                for (final item in snapshots)
                  LauncherButton(
                    '${item['name'] ?? '记忆快照'} · ${item['sessions'] ?? 0} 个聊天 / ${item['messages'] ?? 0} 条消息',
                    onPressed: () =>
                        Navigator.pop(dialogContext, '${item['file'] ?? ''}'),
                  ),
              ]),
      ),
    );
    if (source == null || !mounted) return;
    final selectedFile = source == 'file'
        ? await openFile(acceptedTypeGroups: const <XTypeGroup>[
            XTypeGroup(label: '记忆备份', extensions: <String>['json']),
          ]).then((file) => file?.path)
        : source;
    if (selectedFile == null || selectedFile.isEmpty || !mounted) return;
    final confirmed = await showAppDialog(
      context,
      title: '恢复记忆',
      body: '将恢复：$selectedFile\n\n'
          '恢复前会先停止由启动器接管的内核与桥接，并确认数据目录已空闲。'
          '外部启动的内核不会被强行终止。',
      confirm: '恢复',
      cancel: '取消',
      danger: true,
    );
    if (!confirmed) return;
    await c.stopAll();
    if (!await c.api.canUseOfflineData()) {
      if (!mounted) return;
      await showAppDialog(
        context,
        title: '恢复已取消',
        body: '无法确认数据目录空闲，未写入记忆。请关闭外部启动的内核后重试。',
        confirm: '知道了',
        danger: true,
      );
      return;
    }
    final restored = await _runAndShow(
      title: '恢复记忆',
      executable: c.platform.nodeRuntime,
      args: <String>[
        p.join(c.platform.rootDirectory, 'scripts', 'memory-tool.js'),
        'restore',
        selectedFile,
      ],
    );
    if (!restored || !mounted) return;
    final restart = await showAppDialog(
      context,
      title: '恢复完成',
      body: '现在重新启动内核和桥接吗？',
      confirm: '立即启动',
      cancel: '稍后',
    );
    if (restart) await c.startAll();
  }

  Future<void> _factoryReset() async {
    final first = await showAppDialog(
      context,
      title: '重置全部',
      body: '会清空聊天记忆、API Key、人设调教、主人名单、网关令牌和设置。\n\n'
          '重置前会尽量创建备份，但仍不可当作可靠归档。',
      confirm: '继续',
      cancel: '取消',
      danger: true,
    );
    if (!first || !mounted) return;
    final second = await showAppDialog(
      context,
      title: '最后确认',
      body: '确定恢复出厂设置吗？这个操作不可撤销。',
      confirm: '确定重置',
      cancel: '取消',
      danger: true,
    );
    if (!second) return;
    if (!mounted) return;
    if (!c.platform.isWindows) {
      await showAppDialog(
        context,
        title: '当前平台不支持',
        body: '现有 factory-reset.ps1 只适用于 Windows。Linux/macOS 重置流程尚未提供安全的等价脚本。',
        confirm: '知道了',
        danger: true,
      );
      return;
    }
    await c.stopAll();
    if (!await c.api.canUseOfflineData()) {
      if (!mounted) return;
      await showAppDialog(
        context,
        title: '重置已取消',
        body: '无法确认数据目录空闲，未删除数据。',
        confirm: '知道了',
        danger: true,
      );
      return;
    }
    await _runAndShow(
      title: '重置全部',
      executable: 'powershell.exe',
      args: <String>[
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        p.join(c.platform.rootDirectory, 'scripts', 'factory-reset.ps1'),
        '-Yes',
        '-NoStart',
      ],
    );
  }

  List<String> _filteredLogs() {
    final query = _search.text.trim().toLowerCase();
    var rows = c.logs.where((line) {
      if (_onlyErrors && !_looksLikeError(line)) return false;
      if (query.isNotEmpty && !line.toLowerCase().contains(query)) return false;
      return true;
    }).toList(growable: false);
    if (_tail > 0 && rows.length > _tail) {
      rows = rows.sublist(rows.length - _tail);
    }
    return rows;
  }

  bool _looksLikeError(String line) {
    final lower = line.toLowerCase();
    return lower.contains(' error ') ||
        lower.contains('失败') ||
        lower.contains('异常') ||
        lower.contains('exception') ||
        RegExp(r'\sE\s').hasMatch(line);
  }

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return PageScroll(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          PageHeader(
            title: '诊断',
            actions: <Widget>[
              RefreshButton(onPressed: _busy ? null : _recheck),
              LauncherButton(
                'UIA 自检',
                icon: Icons.accessibility_new,
                onPressed: _busy ? null : _showUiaCheck,
              ),
              LauncherButton(
                '数据目录',
                icon: Icons.folder_open_outlined,
                onPressed: c.openDataDirectory,
              ),
              LauncherCheckbox(
                  value: _includeRaw,
                  onChanged: (value) => setState(() => _includeRaw = value),
                  label: '包含原文'),
              LauncherButton(
                '导出日志',
                icon: Icons.download_outlined,
                onPressed: _busy ? null : _exportLogs,
              ),
            ],
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              final checks = _checks(colors);
              final logs = _logCard(colors);
              final compactDesktop = MediaQuery.sizeOf(context).width >= 1200 &&
                  MediaQuery.sizeOf(context).height >= 900;
              if (constraints.maxWidth < 760) {
                return Column(
                  children: <Widget>[
                    checks,
                    const SizedBox(height: 12),
                    SizedBox(height: compactDesktop ? 370 : 480, child: logs),
                  ],
                );
              }
              return SizedBox(
                height: compactDesktop ? 370 : 480,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    SizedBox(width: 330, child: checks),
                    const SizedBox(width: 12),
                    Expanded(child: logs),
                  ],
                ),
              );
            },
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              final paths = _pathsCard(colors);
              final runtime = _runtimeCard(colors);
              if (constraints.maxWidth < 680) {
                return Column(
                  children: <Widget>[
                    paths,
                    const SizedBox(height: 12),
                    runtime,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(child: paths),
                  const SizedBox(width: 12),
                  Expanded(child: runtime),
                ],
              );
            },
          ),
          const SizedBox(height: 12),
          _maintenanceCard(colors),
        ],
      ),
    );
  }

  Widget _checks(LauncherColors colors) {
    final snap = c.snapshot;
    final nodeRuntime = File(c.platform.nodeRuntime).existsSync();
    return LauncherCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const H2('自检'),
          const SizedBox(height: 10),
          _CheckRow(
            ok: snap.nodeUp,
            title: '内核在跑',
            detail: snap.nodeUp ? _kernelDetail : '点顶栏启动',
          ),
          _CheckRow(
            ok: snap.bridgeOnline,
            title: '桥接在线',
            detail: snap.bridgeOnline
                ? '心跳 ${snap.bridgeLastSeenSeconds < 0 ? '—' : '${snap.bridgeLastSeenSeconds} 秒前'}'
                : c.platform.bridgeSupported
                    ? '还没有桥接心跳'
                    : '当前平台暂不支持成熟桥接',
          ),
          _CheckRow(
            ok: nodeRuntime,
            title: 'Node 运行时',
            detail: c.platform.nodeRuntime,
          ),
          _CheckRow(
            ok: c.platform.kernelAvailable,
            title: '内核文件',
            detail: 'server.js',
          ),
          _CheckRow(
            ok: snap.bridgeUia,
            title: 'UIA 可用',
            detail: snap.bridgeUia ? '能读取微信窗口树' : '等待桥接报告',
          ),
          _CheckRow(
            ok: !snap.nodeReady
                ? null
                : !snap.needsKey || snap.hasKey || snap.mock,
            title: '模型 Key',
            detail: !snap.nodeReady
                ? '等待内核返回模型配置'
                : !snap.needsKey
                    ? '当前模型不需要 Key'
                    : snap.mock
                        ? '演示模式'
                        : snap.hasKey
                            ? '已配置'
                            : '去设置页填写',
          ),
          const SizedBox(height: 4),
          Small(
            _busy ? '正在刷新诊断状态…' : '检查结果只反映当前本机状态。',
            color: _busy ? colors.accent : colors.muted,
          ),
        ],
      ),
    );
  }

  Widget _logCard(LauncherColors colors) {
    final rows = _filteredLogs();
    return LauncherCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Container(
            padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: colors.line)),
            ),
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                const H2('内核日志'),
                Small('桥接日志在微信桥接页'),
                LauncherCheckbox(
                  value: _onlyErrors,
                  onChanged: (value) => setState(() => _onlyErrors = value),
                  label: '仅异常',
                ),
                SizedBox(
                  width: 140,
                  child: LauncherInputHeight(
                      child: TextField(
                    controller: _search,
                    style: TextStyle(
                      color: colors.text,
                      fontSize: LauncherTokens.body,
                    ),
                    decoration: const InputDecoration(hintText: '搜索关键字'),
                    onChanged: (_) => setState(() {}),
                  )),
                ),
                LauncherCombo(
                  value: _tail == 0 ? '全部' : '尾部 $_tail',
                  items: const <String>['尾部 500', '尾部 2000', '全部'],
                  width: 104,
                  onChanged: (value) => setState(() {
                    _tail = switch (value) {
                      '尾部 2000' => 2000,
                      '全部' => 0,
                      _ => 500,
                    };
                  }),
                ),
                LauncherButton(
                  '清屏',
                  kind: LauncherButtonKind.top,
                  onPressed: () {
                    c.clearLogs();
                    setState(() {});
                  },
                ),
                LauncherButton(
                  '复制',
                  kind: LauncherButtonKind.top,
                  onPressed: () => Clipboard.setData(
                    ClipboardData(text: rows.join('\n')),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: rows.isEmpty
                ? Center(
                    child: Small(
                      _onlyErrors ? '没有异常日志。' : '还没有内核日志。',
                      textAlign: TextAlign.center,
                    ),
                  )
                : Scrollbar(
                    child: ListView.builder(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      itemCount: rows.length,
                      itemBuilder: (context, index) {
                        final line = rows[index];
                        final error = _looksLikeError(line);
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(
                            line,
                            style: TextStyle(
                              color: error ? colors.bad : colors.text2,
                              fontSize: 11.5,
                              fontFamily: 'Cascadia Mono',
                              fontFamilyFallback: const <String>[
                                'Consolas',
                                'monospace',
                              ],
                              height: 1.35,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _pathsCard(LauncherColors colors) {
    return LauncherCard(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const Label('路径与占用'),
          const SizedBox(height: 8),
          _PathRow(label: '数据目录', value: c.platform.dataDirectory),
          _PathRow(label: '启动器日志', value: c.platform.logPath),
        ],
      ),
    );
  }

  Widget _runtimeCard(LauncherColors colors) {
    final snap = c.snapshot;
    return LauncherCard(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Label('运行与通道'),
          const SizedBox(height: 8),
          ValueText(
            '内核 node ${snap.nodeUp ? '运行中' : '未运行'}',
            bold: false,
          ),
          const SizedBox(height: 4),
          ValueText(
            '桥接 ${snap.bridgeOnline ? '在线' : '离线'}',
            bold: false,
          ),
          const SizedBox(height: 4),
          Small(
            '$_kernelDetail · ${snap.provider.isEmpty ? '模型服务未声明' : '${snap.provider}/${snap.model}'}',
          ),
        ],
      ),
    );
  }

  Widget _maintenanceCard(LauncherColors colors) {
    return LauncherCard(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final actions = Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              LauncherButton(
                '备份记忆',
                onPressed: _busy ? null : _backupMemory,
              ),
              LauncherButton(
                '恢复记忆',
                onPressed: _busy ? null : _restoreMemory,
              ),
              LauncherButton(
                '重置全部',
                danger: true,
                onPressed: _busy ? null : _factoryReset,
              ),
            ],
          );
          final hint = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Label('数据维护'),
              const SizedBox(height: 5),
              Small(
                '备份默认不含 Key；恢复前会自动留一份当前记忆。',
                color: colors.dim,
              ),
            ],
          );
          if (constraints.maxWidth < 700) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                hint,
                const SizedBox(height: 10),
                actions,
              ],
            );
          }
          return Row(
            children: <Widget>[
              Expanded(child: hint),
              const SizedBox(width: 14),
              actions,
            ],
          );
        },
      ),
    );
  }
}

class _CheckRow extends StatelessWidget {
  const _CheckRow({
    required this.ok,
    required this.title,
    required this.detail,
  });

  final bool? ok;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            margin: const EdgeInsets.only(top: 2),
            width: 16,
            height: 16,
            decoration: BoxDecoration(
              color: ok == null
                  ? colors.muted
                  : ok!
                      ? colors.ok
                      : colors.bad,
              shape: BoxShape.circle,
            ),
            child: Icon(
              ok == null
                  ? Icons.remove
                  : ok!
                      ? Icons.check
                      : Icons.close,
              size: 11,
              color: colors.bg,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                ValueText(title, bold: false),
                const SizedBox(height: 2),
                Small(detail, maxLines: 2),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PathRow extends StatelessWidget {
  const _PathRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(width: 82, child: Small(label)),
          Expanded(
            child: SelectableText(
              value,
              style: TextStyle(
                color: LauncherTheme.of(context).colors.text2,
                fontSize: LauncherTokens.small,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
