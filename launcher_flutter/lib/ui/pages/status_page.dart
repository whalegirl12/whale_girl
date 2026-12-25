import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:path/path.dart' as p;

import 'package:material_ui/material_ui.dart';

import '../../app/launcher_controller.dart';
import '../../app/launcher_theme.dart';
import '../../data/api/launcher_api.dart';
import '../../ui/tokens/launcher_tokens.dart';
import '../widgets/launcher_links.dart';
import '../../ui/widgets/launcher_widgets.dart';

String formatRecentMessageTime(Object? raw) {
  final timestamp = raw is num ? raw.toInt() : int.tryParse('$raw') ?? 0;
  if (timestamp <= 0) return '';
  final date = DateTime.fromMillisecondsSinceEpoch(timestamp).toLocal();
  return '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
}

class StatusPage extends StatefulWidget {
  const StatusPage({super.key, required this.controller});
  final LauncherAppController controller;

  @override
  State<StatusPage> createState() => _StatusPageState();
}

class _StatusPageState extends State<StatusPage> {
  List<Map<String, dynamic>> _recent = const <Map<String, dynamic>>[];
  bool _loading = true;
  String? _error;
  Timer? _timer;
  Map<String, dynamic> _host = {};
  String? _hostError;
  String _careText = '主动搭话  —';

  LauncherAppController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _refreshRecent();
    _refreshHost();
    _refreshCare();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      _refreshRecent(silent: true);
      _refreshHost();
      _refreshCare();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refreshCare() async {
    if (!c.snapshot.nodeUp) return;
    try {
      final file = File(p.join(c.platform.dataDirectory, 'care-state.json'));
      final raw = await file.exists()
          ? jsonDecode(await file.readAsString())
          : <String, dynamic>{};
      final state = raw is Map ? raw : <String, dynamic>{};
      final now = DateTime.now();
      final day =
          '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
      final count = state['day'] == day ? state['count'] ?? 0 : 0;
      final last = state['lastTs'] is num
          ? ((state['lastTs'] as num) * 1000).round()
          : 0;
      final result =
          await c.api.get('/api/care/due?last=$last&sentToday=$count');
      if (!result.ok) return;
      final data = result.data;
      const reasons = {
        'disabled': '已关闭',
        'out_of_window': '现在不在时间窗里',
        'daily_limit': '今日次数已用完',
        'quiet': '等待会话安静',
        'no_target': '暂无可发言对象'
      };
      if (mounted) {
        setState(() => _careText = data['reason'] == 'disabled'
            ? '主动搭话  已关闭'
            : '主动搭话  今天 $count 次 · ${data['due'] == true ? '现在就该来一句了' : (data['waitMinutes'] is num && (data['waitMinutes'] as num) > 0) ? '下次约 ${data['waitMinutes']} 分后' : reasons[data['reason']] ?? data['reason'] ?? '等待调度'}');
      }
    } catch (_) {/* Missing status is displayed as unknown. */}
  }

  String _usageText() {
    final usage = c.snapshot.lastUsage;
    if (usage == null) return '本轮用量  —（还没调用过真实模型）';
    final hit = usage['hitRate'] as num? ?? 0;
    final ratio = usage['ratio'] as num? ?? 0;
    final cost = usage['cost'];
    final price = cost is Map && cost['cny'] is num
        ? ' · ¥${(cost['cny'] as num).toStringAsFixed(5)}'
        : '';
    return '本轮用量  命中 ${usage['cacheHitTokens']} / 输入 ${usage['promptTokens']}（${(hit * 100).toStringAsFixed(1)}%）/ 输出 ${usage['completionTokens']}'
        ' · 估算 ${usage['estimatedPromptTokens']}（${(ratio * 100).toStringAsFixed(1)}%）$price';
  }

  Future<void> _refreshHost() async {
    try {
      final state = await c.platform.hostControl.load();
      if (mounted) {
        setState(() {
          _host = state;
          _hostError = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _hostError = '$error');
    }
  }

  Future<void> _hostUpdate(String key, dynamic value) async {
    try {
      final state = await c.platform.hostControl.update(key, value);
      if (mounted) {
        setState(() {
          _host = state;
          _hostError = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _hostError = '$error');
    }
  }

  Widget _hostControls() {
    final supported = c.platform.hostControl.supported &&
        _host.isNotEmpty &&
        _hostError == null;
    final block = '${_host['displayOffBlockedReason'] ?? ''}';
    const modes = {'off': '关', 'system': '防睡眠', 'display': '防关屏'};
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Small(_host['unavailable']?.toString() ??
          '会话 ${_host['sessionId'] ?? '—'} · ${_host['locked'] == true ? '已锁定' : '桌面可用'} · 空闲 ${_host['idleSeconds'] ?? '—'} 秒'),
      if (_hostError != null) Small('主机状态读取失败：$_hostError'),
      if (block.isNotEmpty) Small(block),
      const SizedBox(height: 10),
      Wrap(
          spacing: 12,
          runSpacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Label('保活'),
            LauncherCombo(
                width: 100,
                value: modes[_host['keepAwake']] ?? '关',
                items: modes.values.toList(),
                enabled: supported,
                onChanged: (value) => _hostUpdate('keepAwake',
                    modes.entries.firstWhere((e) => e.value == value).key)),
            LauncherButton('关闭屏幕',
                onPressed: supported &&
                        block.isEmpty &&
                        _host['displayControl'] == true &&
                        _host['keepAwake'] != 'display'
                    ? () async {
                        try {
                          await c.platform.hostControl.displayOff();
                        } catch (error) {
                          if (mounted) setState(() => _hostError = '$error');
                        }
                      }
                    : null),
            LauncherCheckbox(
                value: _host['remoteProcessLaunch'] == true,
                label: '允许手机启动内核',
                enabled: supported &&
                    c.phoneControlReady &&
                    _host['standardUser'] == true,
                onChanged: (value) =>
                    _hostUpdate('remoteProcessLaunch', value)),
            LauncherCheckbox(
                value: _host['autoStart'] == true,
                label: '开机自启',
                enabled: supported,
                onChanged: (value) => _hostUpdate('autoStart', value)),
            LauncherCheckbox(
                value: _host['displayControl'] == true,
                label: '允许远程开关屏幕',
                enabled: supported && c.phoneControlReady && block.isEmpty,
                onChanged: (value) => _hostUpdate('displayControl', value)),
            LauncherButton('?',
                onPressed: () => openLauncherLink(
                    context, 'https://wgirl.zyyc.cc/guide/#phone-control')),
          ]),
      const SizedBox(height: 6),
      if (!c.phoneControlReady) const Small('手机控制通道未就绪，远程选项暂不可修改。'),
    ]);
  }

  Future<void> _refreshRecent({bool silent = false}) async {
    if (!silent && mounted) setState(() => _loading = true);
    try {
      final items = await c.api.recent();
      if (!mounted) return;
      setState(() {
        _recent = items;
        _loading = false;
        _error = null;
      });
    } on LauncherApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    final snap = c.snapshot;
    return PageScroll(
      padding: LauncherTokens.statusPagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          PageHeader(
            title: '状态',
            actions: <Widget>[
              LauncherButton(
                '打开插件市场',
                icon: Icons.storefront_outlined,
                kind: LauncherButtonKind.primary,
                onPressed: () => c.selectPage(LauncherPage.plugins),
              ),
              RefreshButton(onPressed: () async {
                await Future.wait([c.refreshStatus(), _refreshRecent()]);
              }),
            ],
          ),
          const SizedBox(height: 14),
          LayoutBuilder(
            builder: (context, constraints) {
              final width = (constraints.maxWidth - 20) / 3;
              final cards = <Widget>[
                StatusCard(
                  label: '内核',
                  value: snap.nodeLabel,
                  state: snap.nodeReady
                      ? 'ok'
                      : snap.nodeUp
                          ? 'warn'
                          : 'idle',
                  meta: snap.nodeUp
                      ? '${snap.externalNode ? '后台启动 · ' : ''}端口 ${snap.port} · ${snap.provider.isEmpty ? '模型未知' : snap.provider}${snap.model.isEmpty ? '' : '/${snap.model}'} · ${snap.needsKey && !snap.hasKey ? '缺少 Key' : snap.hasKey ? 'Key 已配置' : '无需 Key'}'
                      : '点顶栏启动',
                ),
                StatusCard(
                  label: '桥接',
                  value: snap.bridgeLabel,
                  state: snap.bridgeOnline
                      ? 'ok'
                      : snap.nodeUp
                          ? 'warn'
                          : 'idle',
                  meta: snap.bridgeOnline
                      ? '心跳 ${snap.bridgeLastSeenSeconds < 0 ? '—' : '${snap.bridgeLastSeenSeconds} 秒前'} · UIA ${snap.bridgeUia ? '正常' : '不可用'} · 收消息 ${snap.bridgeListener ? '正常' : '已停止'}'
                      : '启动内核后尝试连接',
                ),
                StatusCard(
                  label: '微信',
                  value: snap.wechatLabel,
                  state: snap.wechatOnline ? 'ok' : 'idle',
                  meta: snap.wechatOnline
                      ? '账号 ${snap.verifiedWechatAccountDisplay.isEmpty ? '已确认' : snap.verifiedWechatAccountDisplay} · 窗口 ${snap.wechatWindow.isEmpty ? '未知' : snap.wechatWindow} · 双开守卫 ${snap.wechatAccountGuard ? '已开' : '已关'}'
                      : snap.wechatAccountIssue.isNotEmpty
                          ? '账号未确认：${snap.wechatAccountIssue}'
                          : '等待桥接识别',
                ),
              ];
              if (MediaQuery.sizeOf(context).width <= 600) {
                return Column(
                  children: <Widget>[
                    for (var i = 0; i < cards.length; i++) ...<Widget>[
                      cards[i],
                      if (i != cards.length - 1) const SizedBox(height: 10),
                    ],
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  for (var i = 0; i < cards.length; i++) ...<Widget>[
                    SizedBox(width: width, child: cards[i]),
                    if (i != cards.length - 1) const SizedBox(width: 10),
                  ],
                ],
              );
            },
          ),
          const SizedBox(height: 10),
          LauncherCard(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const H2('最近动态'),
                    const Spacer(),
                    if (_loading)
                      SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(
                              strokeWidth: 1.5, color: colors.accent)),
                  ],
                ),
                const SizedBox(height: 12),
                if (_error != null)
                  _StateMessage(
                    icon: Icons.wifi_off_rounded,
                    title: '内核离线',
                    body: _error!,
                    action: LauncherButton('重试', onPressed: _refreshRecent),
                  )
                else if (_recent.isEmpty)
                  _StateMessage(
                    icon: snap.nodeUp
                        ? Icons.inbox_outlined
                        : Icons.hourglass_empty_rounded,
                    title: snap.nodeUp ? '暂无最近动态。' : '内核没起，看不到消息。',
                    body: snap.nodeUp
                        ? '有新聊天或处理结果后会显示最近 10 条动态。'
                        : '启动后会在这里显示最近 10 条动态。',
                  )
                else
                  for (final item in _recent.take(10))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 9),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          SizedBox(
                              width: 58,
                              child:
                                  Small(formatRecentMessageTime(item['ts']))),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Small('${item['who'] ?? item['name'] ?? ''}',
                                    color: colors.text2, maxLines: 1),
                                const SizedBox(height: 2),
                                Text('${item['text'] ?? item['message'] ?? ''}',
                                    style: TextStyle(
                                        color: colors.text,
                                        fontSize: LauncherTokens.body)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          LauncherCard(
            padding: const EdgeInsets.fromLTRB(14, 9, 14, 9),
            child: LauncherExpander(
              title: '用量与主动搭话',
              initiallyExpanded: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  ValueText(
                      '本次运行  ${snap.nodeUp ? _shortUptime(snap.uptimeSeconds) : '—'}'),
                  const SizedBox(height: 7),
                  Small(_usageText()),
                  const SizedBox(height: 6),
                  Small(_careText),
                  const SizedBox(height: 6),
                  Small(
                      '本次收发  收到 ${snap.gatewayStats['received'] ?? 0} · 回复 ${snap.gatewayStats['replied'] ?? 0} · 发送 ${snap.gatewayStats['sent'] ?? 0} · 失败 ${snap.gatewayStats['failed'] ?? 0}',
                      color: (snap.gatewayStats['failed'] ?? 0) > 0
                          ? colors.bad
                          : colors.text2),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          LauncherCard(
            padding: const EdgeInsets.fromLTRB(14, 9, 14, 9),
            child: LauncherExpander(
              title: '主机与远程控制',
              initiallyExpanded: true,
              child: _hostControls(),
            ),
          ),
        ],
      ),
    );
  }

  static String _shortUptime(int seconds) {
    if (seconds <= 0) return '—';
    if (seconds < 60) return '$seconds 秒';
    if (seconds < 3600) return '${seconds ~/ 60} 分钟';
    return '${seconds ~/ 3600} 小时';
  }
}

class _StateMessage extends StatelessWidget {
  const _StateMessage(
      {required this.icon,
      required this.title,
      required this.body,
      this.action});
  final IconData icon;
  final String title;
  final String body;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final c = LauncherTheme.of(context).colors;
    return SizedBox(
      height: 116,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 22, color: c.dim),
            const SizedBox(height: 7),
            Small(title, color: c.text2),
            const SizedBox(height: 3),
            Small(body, textAlign: TextAlign.center),
            if (action != null) ...<Widget>[const SizedBox(height: 8), action!],
          ],
        ),
      ),
    );
  }
}
