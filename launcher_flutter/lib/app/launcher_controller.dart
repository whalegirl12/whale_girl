import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:crypto/crypto.dart';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'launcher_version.dart';
import 'theme/theme_startup_guard.dart';
import 'theme/theme_settings_drafts.dart';
import 'theme/persona_operations.dart';
import '../data/theme/theme_storage.dart';
import '../data/api/launcher_api.dart';
import '../data/config/launcher_ui_config.dart';
import '../data/plugins/plugin_market_service.dart';
import '../data/theme/launcher_executable_theme.dart';
import '../data/theme/launcher_theme_package.dart';
import '../data/api/launcher_update.dart';
import '../data/api/launcher_update_policy.dart';
import '../platform/desktop_endpoint.dart';
import '../platform/launcher_platform.dart';
import '../platform/phone_control.dart';
import '../platform/phone_kernel_request.dart';

part 'phone_features.dart';

enum LauncherPage {
  status('状态', '工作台'),
  persona('人设', '工作台'),
  stickers('表情包', '工作台'),
  voice('语音发送', '工作台'),
  moments('朋友圈', '工作台'),
  reminders('主动与提醒', '工作台'),
  bridge('微信桥接', '连接'),
  diagnostics('诊断', '连接'),
  plugins('插件市场', '系统'),
  themes('外观与主题', '系统'),
  settings('设置', '系统');

  const LauncherPage(this.label, this.group);
  final String label;
  final String group;
}

enum _KernelWaitOutcome { ready, exited, external, timedOut }

class LauncherAppController extends ChangeNotifier {
  static const Duration _kernelReadyTimeout = Duration(seconds: 30);
  static const Duration _kernelReadyPollInterval = Duration(milliseconds: 250);
  static const Duration _kernelShutdownTimeout = Duration(seconds: 5);
  static const Duration _kernelShutdownGrace = Duration(seconds: 1);

  LauncherAppController({
    required this.platform,
    this.themeStartupGuard,
    LauncherApi? api,
    PluginMarketService? pluginMarket,
    LauncherUiConfig? initialConfig,
    String initialVersion = '',
  })  : api = api ??
            LauncherApi(
              baseUrl: platform.kernelBaseUrl,
              windowsDataDirectory:
                  platform.isWindows ? platform.dataDirectory : null,
              localIpcResolver: platform.ipcResolver,
              localRead: (path) => platform.localConfiguration(path),
              localWrite: (path, body) =>
                  platform.localConfiguration(path, body),
            ),
        pluginMarket = pluginMarket ??
            PluginMarketService(
              rootDirectory: platform.rootDirectory,
              dataDirectory: platform.dataDirectory,
            ),
        _config = initialConfig ?? const LauncherUiConfig(),
        version = initialVersion;

  final LauncherPlatform platform;
  final ThemeSettingsDrafts themeSettingsDrafts = ThemeSettingsDrafts();
  final PersonaOperations personaOperations = PersonaOperations();
  final ThemeStartupGuard? themeStartupGuard;
  final Map<String, ThemeStorage> _themeStorage = {};
  final Map<String, int> _themeStorageRevisions = <String, int>{};
  final Map<String, Map<String, Object?>> _themeStorageChanges =
      <String, Map<String, Object?>>{};

  /// Announces a successful theme-owned storage mutation without exposing its
  /// value. Visible surfaces can re-read the affected key after the event.
  void announceThemeStorageChange(String themeId,
      {required String operation, String? key, List<String>? keys}) {
    if (!{'set', 'remove', 'clear'}.contains(operation)) {
      throw ArgumentError.value(operation, 'operation');
    }
    final revision = (_themeStorageRevisions[themeId] ?? 0) + 1;
    _themeStorageRevisions[themeId] = revision;
    _themeStorageChanges[themeId] = <String, Object?>{
      'revision': revision,
      'operation': operation,
      if (key != null) 'key': key,
      if (keys != null) 'keys': List<String>.unmodifiable(keys),
    };
    if (!_disposed) notifyListeners();
  }

  Map<String, Object?>? themeStorageChange(String themeId) {
    final change = _themeStorageChanges[themeId];
    return change == null ? null : Map<String, Object?>.unmodifiable(change);
  }

  bool _themeRuntimeOperationPending = false;
  bool acquireThemeRuntimeOperation() {
    if (_themeRuntimeOperationPending) return false;
    _themeRuntimeOperationPending = true;
    return true;
  }

  void releaseThemeRuntimeOperation() => _themeRuntimeOperationPending = false;

  ThemeStorage storageForTheme(String id) => _themeStorage.putIfAbsent(
      id, () => ThemeStorage(platform.dataDirectory, id));
  final LauncherApi api;
  final PluginMarketService pluginMarket;
  LauncherUiConfig _config;
  LauncherThemePackage? activeTheme;
  LauncherExecutableTheme? activeExecutableTheme;
  String activeThemePluginId = '';
  LauncherExecutableTheme? pendingTheme;
  Completer<void>? _themeActivation;
  Future<void> _themeWrites = Future<void>.value();
  LauncherExecutableTheme? _confirmingTheme;

  Future<void> _serializeThemeWrite(Future<void> Function() action) {
    final next = _themeWrites.then((_) => action());
    _themeWrites = next.catchError((Object _) {});
    return next;
  }

  void rejectPendingTheme(LauncherExecutableTheme candidate) {
    if (!identical(pendingTheme, candidate)) return;
    themeStartupGuard?.markFailed(candidate.package.id);
    pendingTheme = null;
    final activation = _themeActivation;
    _themeActivation = null;
    statusText = '主题加载失败，保留原来的界面';
    if (activation != null && !activation.isCompleted) {
      activation.completeError(const LauncherThemeException('主题未能完成初始化。'));
    }
    notifyListeners();
  }

  Future<void> confirmPendingTheme(LauncherExecutableTheme candidate) async {
    if (!identical(pendingTheme, candidate)) return;
    if (identical(_confirmingTheme, candidate)) return;
    _confirmingTheme = candidate;
    try {
      await _serializeThemeWrite(() async {
        if (_disposed || !identical(pendingTheme, candidate)) return;
        final store = LauncherThemeStore(platform.dataDirectory);
        final previous = store.loadSelection();
        await store.save(candidate.package, pluginId: candidate.package.id);
        if (_disposed || !identical(pendingTheme, candidate)) {
          if (previous == null) {
            await store.clear();
          } else {
            await store.save(previous.package, pluginId: previous.pluginId);
          }
        }
      });
    } finally {
      if (identical(_confirmingTheme, candidate)) _confirmingTheme = null;
    }
    if (_disposed || !identical(pendingTheme, candidate)) return;
    themeStartupGuard?.markReady(candidate.package.id);
    // 从插件市场应用时，避免完整主题首屏停在插件列表。
    if (page == LauncherPage.plugins || page == LauncherPage.themes) {
      page = LauncherPage.status;
    }
    activeTheme = candidate.package;
    activeExecutableTheme = candidate;
    activeThemePluginId = candidate.package.id;
    pendingTheme = null;
    statusText = '已应用主题 ${candidate.package.name}';
    final activation = _themeActivation;
    _themeActivation = null;
    activation?.complete();
    notifyListeners();
  }

  LauncherRuntimeSnapshot snapshot = const LauncherRuntimeSnapshot();
  LauncherPage page = LauncherPage.status;
  bool compactSidebar = false;
  Future<void>? _initialStatus;
  Future<void>? _refreshing;
  bool _disposed = false;
  bool loadingStatus = false;
  bool shuttingDown = false;
  bool starting = false;
  bool logPaused = false;
  String statusText = '启动器就绪';
  String version;
  List<String> logs = <String>[];
  LauncherProcessInfo? _kernel;
  LauncherProcessInfo? _bridge;
  LauncherProcessInfo? _runtime;
  PhoneControl? _phoneControl;
  bool phoneControlReady = false;
  Timer? _pollTimer;
  Timer? _logTimer;

  LauncherUiConfig get config => _config;
  bool get kernelOwned => _kernel != null && _kernel!.exitCode == null;
  bool get bridgeOwned => _bridge != null && _bridge!.exitCode == null;
  bool get runtimeOwned => _runtime != null && _runtime!.exitCode == null;
  bool get isBusy => starting || shuttingDown;

  LauncherUpdateDecision? _updateDecision;
  Future<LauncherUpdateDecision>? _pendingUpdateCheck;

  /// 最近一次更新检查的结论；force/kill 时旧版不能再启动内核与桥接。
  LauncherUpdateDecision? get updateDecision => _updateDecision;
  bool get updateBlocked => _updateDecision?.blocking == true;

  /// 记录一次检查结论（包括「无更新」），后续启动以最新结论为准。
  void applyUpdateDecision(LauncherUpdateDecision decision) {
    _updateDecision = decision;
    _pendingUpdateCheck = null;
    if (!_disposed) notifyListeners();
  }

  /// 登记正在进行的启动检查：结论出来前启动内核会先等它，避免自动弹窗出现前
  /// 抢先启动旧版；检查失败或离线时保持既有放行行为。
  void trackUpdateCheck(Future<LauncherUpdateDecision> request) {
    _pendingUpdateCheck = request;
    request.then((decision) {
      if (!identical(_pendingUpdateCheck, request)) return;
      _updateDecision = decision;
      _pendingUpdateCheck = null;
      if (!_disposed) notifyListeners();
    }, onError: (Object _) {
      if (identical(_pendingUpdateCheck, request)) _pendingUpdateCheck = null;
    });
  }

  String get _updateBlockedMessage =>
      _updateDecision?.policy == LauncherUpdatePolicy.kill
          ? '当前版本已被停用，请先更新到 v${_updateDecision?.release?.version ?? '新版本'}'
          : '当前版本需要更新到 v${_updateDecision?.release?.version ?? '新版本'}，请先完成更新';

  Future<void> _resolvePendingUpdate() async {
    final pending = _pendingUpdateCheck;
    if (pending == null) return;
    try {
      final decision = await pending;
      if (identical(_pendingUpdateCheck, pending)) {
        _updateDecision = decision;
        _pendingUpdateCheck = null;
      }
    } catch (_) {
      if (identical(_pendingUpdateCheck, pending)) _pendingUpdateCheck = null;
    }
  }

  Future<bool> _allowRuntimeStart() async {
    starting = true;
    if (!_disposed) notifyListeners();
    try {
      await _resolvePendingUpdate();
    } finally {
      starting = false;
    }
    if (!updateBlocked) return true;
    statusText = _updateBlockedMessage;
    if (!_disposed) notifyListeners();
    return false;
  }

  Future<void> initialize({bool skipThirdPartyThemes = false}) async {
    final (installedVersion, savedConfig) = await (
      readLauncherVersion(platform.rootDirectory),
      LauncherUiConfigStore(platform.uiConfigPath).load(),
    ).wait;
    version = installedVersion;
    _config = savedConfig;
    try {
      await platform.hostControl.restore();
    } catch (error) {
      _appendLog('W', '主机电源配置恢复失败：$error');
    }
    final theme = LauncherThemeStore(platform.dataDirectory).loadSelection();
    activeTheme = null;
    activeThemePluginId = '';
    if (theme != null && !skipThirdPartyThemes) {
      try {
        validateThemeCompatibility(theme.package);
        validateThemeAgainstPalette(theme.package);
        activeTheme = theme.package;
        activeThemePluginId = theme.pluginId;
        if (theme.package.runtime.isNotEmpty) {
          final installed = (await pluginMarket.listInstalled())
              .where((item) => item.id == theme.pluginId);
          if (installed.isEmpty) {
            throw const LauncherThemeException('可执行主题对应的插件已不存在。');
          }
          final item = installed.first;
          activeExecutableTheme = LauncherExecutableTheme.parse(
            package: theme.package,
            installDirectory: item.installDirectory,
            archiveFiles: <String>{
              'plugin.json',
              item.manifest.entry,
              ...item.bundle.files.keys,
            },
            checkFiles: true,
          );
          if (activeExecutableTheme?.fullSurface != null) {
            themeStartupGuard?.begin(theme.package.id);
          }
        }
      } on LauncherThemeException catch (error) {
        // Persisted selections must meet the same rules as a fresh application.
        activeTheme = null;
        activeExecutableTheme = null;
        activeThemePluginId = '';
        _appendLog('W', '已保存主题未通过校验，使用内置外观：$error');
      }
    }
    try {
      if (await _phoneHostState() != null) {
        _phoneControl = PhoneControl(platform.rootDirectory, handlePhoneAction);
        await _phoneControl!.start();
        phoneControlReady = true;
      } else if (platform.isWindows) {
        _appendLog('W', _phonePrivilegeError);
      }
    } catch (error) {
      _appendLog('W', '手机控制通道启动失败：$error');
    }
    _appendLog('I', '启动器就绪 · ${platform.rootDirectory}');
    notifyListeners();
    _initialStatus = refreshStatus();
    _pollTimer =
        Timer.periodic(const Duration(seconds: 2), (_) => refreshStatus());
    _logTimer =
        Timer.periodic(const Duration(milliseconds: 350), (_) => _drainLogs());
  }

  Future<String> disclaimerHash() async {
    final file = File(p.join(platform.rootDirectory, 'docs', '插件免责声明.md'));
    final text = (await file.readAsString())
        .replaceFirst(RegExp(r'^﻿'), '')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
    return sha256.convert(utf8.encode(text)).toString();
  }

  Future<bool> disclaimerAcknowledged() async {
    try {
      final expected = await disclaimerHash();
      final response = await api.config();
      final config = response['config'];
      final plugins = config is Map ? config['plugins'] : null;
      final ack = plugins is Map ? plugins['disclaimer'] : null;
      return ack is Map &&
          ack['acknowledged'] == true &&
          '${ack['documentHash']}'.toLowerCase() == expected;
    } catch (_) {
      return false;
    }
  }

  late final _phoneFeatures = _PhoneFeatures(this);

  Future<Map<String, dynamic>> _restartWechat() async {
    starting = true;
    notifyListeners();
    try {
      await refreshStatus();
      final pid = snapshot.bridgeWechatPid;
      if (loadingStatus ||
          !kernelOwned ||
          !snapshot.wechatOnline ||
          !snapshot.bridgeOnline ||
          pid <= 0 ||
          !bridgeOwned) {
        return {'ok': false, 'error': '未唯一确认当前微信，请先在电脑上核对账号和桥接'};
      }
      _cancelRecovery();
      await _stopProcess(_bridge);
      try {
        await platform.restartWechat(pid);
      } finally {
        if (!_disposed && !_exiting && kernelOwned) await _launchBridge();
      }
      return {'ok': true, 'message': '已请求重新打开微信，请核对登录状态。'};
    } on StateError catch (e) {
      return {'ok': false, 'error': e.message};
    } catch (_) {
      return {'ok': false, 'error': '重启未完成，请在电脑上检查微信和桥接'};
    } finally {
      starting = false;
      if (!_disposed && !_exiting) notifyListeners();
    }
  }

  static const _phonePrivilegeError = '手机控制已停用，请在电脑端以普通用户运行鲸鲸。';

  Future<Map<String, dynamic>?> _phoneHostState() async {
    if (!platform.isWindows) return null;
    try {
      final state = await platform.hostControl.load();
      return state['standardUser'] == true ? state : null;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> handlePhoneAction(
      String action, Map<String, dynamic> payload) async {
    final state = await _phoneHostState();
    if (state == null) {
      return {
        'ok': false,
        'code': 'standard_user_required',
        'error': _phonePrivilegeError
      };
    }
    if (action == 'kernel-request') {
      return handlePhoneKernelRequest(api, payload);
    }
    final host = platform.hostControl;
    if (action.startsWith('host-')) {
      if (action == 'host-state') {
        return {'ok': true, 'data': state};
      }
      if (action == 'host-keep-awake') {
        return {
          'ok': true,
          'data': await host.update('keepAwake', payload['mode'])
        };
      }
      if (action == 'host-wake-display') {
        await host.wakeDisplay();
        return {'ok': true};
      }
      if (action == 'host-display-off') {
        await host.displayOff();
        return {'ok': true};
      }
      if (action == 'host-config') {
        if (payload.containsKey('remoteProcessLaunch')) {
          return {'ok': false, 'error': '请在电脑端更改允许手机启动内核。'};
        }
        for (final key in ['autoStart', 'displayControl']) {
          if (payload.containsKey(key)) {
            if (payload[key] is! bool) return {'ok': false, 'error': '主机设置无效'};
            await host.update(key, payload[key]);
          }
        }
        return {'ok': true, 'data': await host.load()};
      }
    }
    if (action == 'configuration-read' || action == 'configuration-save') {
      final reading = action == 'configuration-read';
      const readable = {
        '/api/config',
        '/api/persona',
        '/api/persona/presets',
        '/api/features',
        '/api/moments/settings',
        '/api/moments/publish-settings',
        '/api/reminders',
        '/api/settings'
      };
      const writable = {
        '/api/config',
        '/api/persona',
        '/api/persona/preset',
        '/api/features',
        '/api/settings',
        '/api/moments/settings',
        '/api/moments/publish-settings'
      };
      final path = payload['path'];
      if (path is! String || !(reading ? readable : writable).contains(path)) {
        return {'ok': false, 'error': '这个设置不能通过手机调整'};
      }
      if (!reading && payload['body'] is! Map<String, dynamic>) {
        return {'ok': false, 'error': '设置内容无效'};
      }
      final result =
          reading ? await api.get(path) : await api.post(path, payload['body']);
      return result.ok
          ? {'ok': true, 'data': result.data}
          : {'ok': false, 'error': result.error};
    }
    if (action == 'diagnostics') {
      await refreshStatus();
      return {
        'ok': true,
        'kernelRunning': snapshot.nodeUp,
        'kernelReady': snapshot.nodeReady,
        'bridgeRunning': bridgeOwned,
        'bridgeOnline': snapshot.bridgeOnline,
        'logs': logs.skip(logs.length > 120 ? logs.length - 120 : 0).toList()
      };
    }
    if (_PhoneFeatures.actions.contains(action)) {
      return _phoneFeatures.dispatch(action, payload);
    }
    // stop-all 仅通过本机已鉴权的控制连接请求，旧启动器遇到未知动作会拒绝。
    if (action == 'stop-owned-kernel') {
      final target = payload['pid'];
      final kernel = _kernel;
      if (isBusy ||
          _disposed ||
          _exiting ||
          snapshot.externalNode ||
          !kernelOwned ||
          kernel == null ||
          kernel.remote ||
          kernel.desktopEndpoint == null ||
          target is! int ||
          target <= 0 ||
          kernel.process?.pid != target) {
        return {'ok': false, 'error': '无法确认自管桌面内核或启动器正在忙'};
      }
      await stopAll();
      return {
        'ok': kernel.exitCode == 0 && !kernelOwned && !bridgeOwned,
        'pid': target,
      };
    }
    if (!{'start', 'stop', 'restart', 'restart-bridge', 'restart-wechat'}
        .contains(action)) {
      return {'ok': false, 'error': '未知操作'};
    }
    if (isBusy) return {'ok': false, 'error': '启动器正在执行另一项操作'};
    if (action != 'stop' && state['remoteProcessLaunch'] != true) {
      return {'ok': false, 'error': '请在电脑端以普通用户开启允许手机启动内核'};
    }
    if (snapshot.externalNode) {
      return {'ok': false, 'error': '内核由其他进程启动，请通过原入口停止'};
    }
    if (isBusy || _disposed || _exiting) {
      return {'ok': false, 'error': '启动器忙，请稍后再试'};
    }
    if (action == 'restart-wechat') return _restartWechat();
    final previousBridge = _bridge;
    switch (action) {
      case 'start':
        await startAll();
      case 'stop':
        await stopAll();
      case 'restart':
        await restartAll();
      case 'restart-bridge':
        await restartBridge();
    }
    // 创建进程后桥接可能因为配置错误或单实例锁立即退出。
    if (action != 'stop' && bridgeOwned && _bridge != previousBridge) {
      final process = _bridge?.process;
      if (process != null) {
        await Future.any<void>([
          process.exitCode.then<void>((_) {}),
          Future<void>.delayed(const Duration(seconds: 1))
        ]);
      }
    }
    final success = switch (action) {
      'stop' => !kernelOwned && !snapshot.nodeUp && !bridgeOwned,
      'restart-bridge' => bridgeOwned && _bridge != previousBridge,
      _ => snapshot.nodeReady &&
          (!platform.bridgeSupported ||
              bridgeOwned ||
              (_bridge == previousBridge && snapshot.bridgeOnline)),
    };
    return success
        ? {'ok': true, 'message': statusText}
        : {'ok': false, 'error': statusText};
  }

  void selectPage(LauncherPage value) {
    if (page == value) return;
    page = value;
    statusText = '${value.label} · 已切换';
    notifyListeners();
  }

  void setCompact(bool value) {
    if (compactSidebar == value) return;
    compactSidebar = value;
    notifyListeners();
  }

  Future<void> refreshStatus() {
    final active = _refreshing;
    if (active != null) return active;
    final future = _refreshStatusNow();
    _refreshing = future;
    return future.whenComplete(() {
      if (identical(_refreshing, future)) _refreshing = null;
    });
  }

  Future<void> _refreshStatusNow() async {
    loadingStatus = true;
    if (!_disposed) notifyListeners();
    try {
      final next = await api.status();
      final ownedNode = _statusMatchesOwnedKernel(next);
      final ownedBridge = bridgeOwned;
      // 只覆盖本控制器负责的进程归属字段；gatewayStats、wechatWindow、
      // wechatAccountGuard、账号 ID/昵称等其余字段必须从 next 原样继承，
      // 不能在这里逐个手抄（漏一个就会悄悄退回构造默认值）。
      snapshot = next.copyWith(
        externalNode: next.nodeUp && !ownedNode,
        ownedNode: ownedNode,
        bridgeOwned: ownedBridge,
      );
    } finally {
      loadingStatus = false;
      if (!_disposed) notifyListeners();
    }
  }

  bool _statusMatchesOwnedKernel(LauncherRuntimeSnapshot next) {
    final kernel = _kernel;
    if (kernel == null || kernel.exitCode != null || !next.nodeUp) return false;
    final process = kernel.process;
    if (process == null) return false;
    if (next.kernelPid > 0) return next.kernelPid == process.pid;
    // 旧版状态没有 PID，保留对仍存活的启动器子进程的兼容。
    return true;
  }

  void _adoptDesktopIpc(DesktopEndpoint? endpoint) {
    if (endpoint == null) {
      if (api.usesDesktopIpc) api.clearDesktopIpc();
      return;
    }
    api.useDesktopIpc(
      path: endpoint.path,
      key: endpoint.key,
      pid: endpoint.pid,
    );
  }

  Future<void> _releaseDesktopIpc(LauncherProcessInfo? child) async {
    if (child != null && _kernel != null && !identical(_kernel, child)) return;
    _adoptDesktopIpc(null);
    final endpoint = child?.desktopEndpoint ?? platform.desktopEndpoint;
    await platform.clearDesktopEndpoint(endpoint);
  }

  LauncherProcessInfo? _bridgeKernel;
  Timer? _recoverTimer;
  int _bridgeGeneration = 0;
  int _consecutiveRetries = 0;
  final _recoveries = <DateTime>[];
  bool _exiting = false;

  void _cancelRecovery() {
    _bridgeGeneration++;
    _recoverTimer?.cancel();
    _recoverTimer = null;
    _consecutiveRetries = 0;
    _recoveries.clear();
  }

  Future<_KernelWaitOutcome> _waitForKernelReady({
    required bool requireOwned,
  }) {
    final completer = Completer<_KernelWaitOutcome>();
    var stopped = false;
    late final Timer timeoutTimer;

    void finish(_KernelWaitOutcome outcome) {
      if (completer.isCompleted) return;
      stopped = true;
      timeoutTimer.cancel();
      completer.complete(outcome);
    }

    timeoutTimer = Timer(_kernelReadyTimeout, () {
      finish(_KernelWaitOutcome.timedOut);
    });

    unawaited(() async {
      try {
        while (!stopped) {
          await refreshStatus();
          if (stopped) return;
          if (requireOwned) {
            if (snapshot.nodeReady && snapshot.ownedNode) {
              finish(_KernelWaitOutcome.ready);
              return;
            }
            if (!kernelOwned) {
              await refreshStatus();
              if (stopped) return;
              finish(snapshot.nodeReady && snapshot.externalNode
                  ? _KernelWaitOutcome.external
                  : _KernelWaitOutcome.exited);
              return;
            }
            if (snapshot.externalNode) {
              finish(_KernelWaitOutcome.external);
              return;
            }
          } else if (snapshot.nodeReady) {
            finish(_KernelWaitOutcome.ready);
            return;
          }
          if (_exiting || _disposed) {
            finish(_KernelWaitOutcome.exited);
            return;
          }
          await _waitForNextKernelPoll(requireOwned ? _kernel?.process : null);
        }
      } catch (error, stackTrace) {
        if (completer.isCompleted) return;
        stopped = true;
        timeoutTimer.cancel();
        completer.completeError(error, stackTrace);
      }
    }());

    return completer.future;
  }

  Future<void> _waitForNextKernelPoll(Process? process) {
    final done = Completer<void>();
    final timer = Timer(_kernelReadyPollInterval, () {
      if (!done.isCompleted) done.complete();
    });
    if (process != null) {
      unawaited(process.exitCode.then((_) {
        timer.cancel();
        if (!done.isCompleted) done.complete();
      }));
    }
    return done.future;
  }

  void _watchKernelExit(LauncherProcessInfo child) {
    final process = child.process;
    if (process == null) return;
    unawaited(process.exitCode.then((code) async {
      if (_disposed ||
          child.stopping ||
          _exiting ||
          !identical(_kernel, child)) {
        return;
      }
      await _releaseDesktopIpc(child);
      // 桥接启动后会保留原内核地址。旧内核退出时不能继续向这个端口发消息。
      if (identical(_bridgeKernel, child)) {
        _cancelRecovery();
        final bridge = _bridge;
        _bridge = null;
        _bridgeKernel = null;
        await _stopProcess(bridge);
        if (_disposed || _exiting || !identical(_kernel, child)) return;
      }
      if (starting) {
        statusText = '内核已退出（退出码 $code）';
        if (!_disposed) notifyListeners();
        return;
      }
      await refreshStatus();
      if (_disposed || _exiting || !identical(_kernel, child)) return;
      statusText = snapshot.nodeReady && snapshot.externalNode
          ? '自管内核已退出，连接到外部内核'
          : '内核已退出（退出码 $code）';
      if (!_disposed) notifyListeners();
    }));
  }

  Future<void> _launchBridge({bool manual = false}) async {
    if (updateBlocked) {
      statusText = _updateBlockedMessage;
      if (!_disposed) notifyListeners();
      return;
    }
    if (!snapshot.nodeReady) {
      statusText = '内核尚未就绪，桥接未启动';
      if (!_disposed) notifyListeners();
      return;
    }
    final generation = _bridgeGeneration;
    final kernel = snapshot.ownedNode ? _kernel : null;
    if (_disposed || _exiting || shuttingDown || kernel?.exitCode != null) {
      return;
    }
    final paused = File(p.join(platform.dataDirectory, 'PAUSED'));
    // 只清理这次手动启动前已有的标记。启动失败或期间再次停止时保留暂停。
    final pausedAt = manual && platform.isWindows && paused.existsSync()
        ? paused.lastModifiedSync()
        : null;
    final child = await platform.startBridge();
    if (_disposed ||
        _exiting ||
        generation != _bridgeGeneration ||
        kernel?.exitCode != null) {
      await _stopProcess(child);
      return;
    }
    if (pausedAt != null) {
      try {
        if (paused.existsSync() && paused.lastModifiedSync() == pausedAt) {
          paused.deleteSync();
        }
      } on FileSystemException {
        await _stopProcess(child);
        throw StateError('无法解除桥接暂停，请检查 data/PAUSED 的写入权限');
      }
    }
    _bridgeKernel = kernel;
    _bridge = child;
    final process = child.process;
    if (process == null) return;
    final started = DateTime.now();
    // 旧进程的退出回调不能重启或覆盖手动切换后的新桥接。
    unawaited(process.exitCode.then((code) {
      if (_disposed ||
          _exiting ||
          generation != _bridgeGeneration ||
          child.stopping ||
          !identical(_bridge, child)) {
        return;
      }
      statusText = '桥接已退出（退出码 $code）';
      if (code != 0 && code != 1 && code != 2 && platform.isWindows) {
        if (DateTime.now().difference(started).inSeconds >= 60) {
          _consecutiveRetries = 0;
        }
        statusText = code == 7 ? '桥接请求重新连接，3 秒后重试' : '桥接异常退出，3 秒后重试';
        _recoverTimer =
            Timer(const Duration(seconds: 3), () => _recoverBridge(generation));
      }
      notifyListeners();
    }));
  }

  Future<void> _recoverBridge(int generation) async {
    _recoverTimer = null;
    if (_disposed ||
        _exiting ||
        generation != _bridgeGeneration ||
        isBusy ||
        bridgeOwned ||
        updateBlocked) {
      return;
    }
    starting = true;
    try {
      if (File(p.join(platform.dataDirectory, 'PAUSED')).existsSync()) {
        statusText = '桥接已退出，内核未运行或已暂停';
        return;
      }
      await refreshStatus();
      if (!snapshot.nodeReady) {
        if (!kernelOwned && !snapshot.nodeUp) {
          statusText = '桥接已退出，内核未运行或已暂停';
          return;
        }
        statusText = '内核尚未就绪，等待后再重连桥接…';
        notifyListeners();
        final outcome = await _waitForKernelReady(requireOwned: kernelOwned);
        if (outcome != _KernelWaitOutcome.ready) {
          statusText = '桥接已退出，内核尚未就绪';
          return;
        }
      }
      final now = DateTime.now();
      _recoveries.removeWhere((time) => now.difference(time).inMinutes >= 10);
      if (_consecutiveRetries >= 3 || _recoveries.length >= 5) {
        statusText = '桥接反复退出，已停止自动重试，请检查诊断后手动重启桥接';
        return;
      }
      _recoveries.add(now);
      _consecutiveRetries++;
      statusText = '正在重新连接微信…';
      notifyListeners();
      await _launchBridge();
    } catch (error) {
      statusText = '自动重启桥接失败：$error';
    } finally {
      starting = false;
      if (!_disposed && !_exiting) notifyListeners();
    }
  }

  // 与旧启动器一样先离线检查。转换工具负责目录锁、归档校验和中断恢复。
  Future<void> _prepareMemory(int generation) async {
    statusText = '正在检查记忆…';
    notifyListeners();
    var state = await platform.memoryUpgradeStatus();
    if (_startCancelled(generation)) return;
    if (state['ok'] == true &&
        state['status'] == 'pending' &&
        state['canAuto'] == true) {
      statusText = '正在备份并转换旧版记忆，请勿退出…';
      notifyListeners();
      final result = await platform.runAutoMemoryUpgrade();
      if (_startCancelled(generation)) return;
      if (result['ok'] != true ||
          !{'done', 'idle'}.contains(result['status'])) {
        throw StateError('旧版记忆转换未完成，请检查备份后重试。');
      }
      // 转换进程退出并不保证归档、清理和完成记录已全部落盘。
      state = await platform.memoryUpgradeStatus();
    }
    if (state['ok'] != true || state['status'] != 'idle') {
      throw StateError(switch (state['status']) {
        'future' => '记忆来自更高版本，请更新鲸鲸后再启动。',
        'invalid' => '记忆格式标记损坏，请保留原文件并检查备份。',
        _ => '记忆尚未准备好，请到「设置 → 旧版记忆」检查并转换。',
      });
    }
  }

  bool _startCancelled(int generation) =>
      _disposed || _exiting || generation != _bridgeGeneration;

  Future<void> startAll() async {
    if (isBusy || _disposed || _exiting) return;
    if (updateBlocked) {
      statusText = _updateBlockedMessage;
      notifyListeners();
      return;
    }
    if (_pendingUpdateCheck != null) {
      if (!await _allowRuntimeStart()) return;
      if (isBusy || _disposed || _exiting) return;
    }
    final generation = _bridgeGeneration;
    starting = true;
    notifyListeners();
    try {
      await _initialStatus;
      if (_startCancelled(generation)) return;
      if (platform.usesManagedRuntime) {
        statusText = '正在启动 Linux runtime…';
        notifyListeners();
        _runtime = await platform.startLinuxRuntime();
        await refreshStatus();
        statusText = snapshot.nodeReady
            ? 'Linux runtime 已就绪'
            : 'Linux runtime 已启动，等待内核或微信就绪';
        return;
      }

      if (_kernel != null && !kernelOwned) {
        final exited = _kernel;
        _kernel = null;
        await _releaseDesktopIpc(exited);
      }
      if (_kernel == null) _adoptDesktopIpc(null);
      await refreshStatus();
      if (_startCancelled(generation)) return;

      _KernelWaitOutcome? outcome;
      var spawned = false;
      if (snapshot.nodeReady) {
        if (snapshot.externalNode) {
          statusText = '检测到外部内核，将直接连接，不接管进程';
        } else {
          statusText = '内核已就绪';
        }
      } else if (kernelOwned) {
        statusText = '正在等待内核就绪…';
        notifyListeners();
        outcome = await _waitForKernelReady(requireOwned: true);
      } else if (snapshot.nodeUp) {
        statusText = '检测到外部内核，正在等待就绪…';
        notifyListeners();
        outcome = await _waitForKernelReady(requireOwned: false);
      } else {
        if (platform.isWindows) {
          await _prepareMemory(generation);
          if (_startCancelled(generation)) return;
        }
        statusText = '正在启动内核…';
        notifyListeners();
        final child = await platform.startKernel();
        if (_startCancelled(generation)) {
          await _shutdownKernel(child);
          return;
        }
        spawned = true;
        _kernel = child;
        _adoptDesktopIpc(child.desktopEndpoint ?? platform.desktopEndpoint);
        _watchKernelExit(child);
        outcome = await _waitForKernelReady(requireOwned: true);
      }

      if (outcome == _KernelWaitOutcome.timedOut) {
        if (spawned && kernelOwned) {
          final child = _kernel;
          _kernel = null;
          await _shutdownKernel(child);
          statusText = '内核启动超时，已停止本次启动的进程';
        } else {
          statusText = '等待内核就绪超时';
        }
        return;
      }
      if (outcome == _KernelWaitOutcome.exited) {
        final exited = _kernel;
        if (exited != null && !kernelOwned) {
          _kernel = null;
          await _releaseDesktopIpc(exited);
        }
        final code = exited?.exitCode ?? _kernel?.exitCode;
        statusText = code == null ? '内核启动失败：进程提前退出' : '内核启动失败：进程已退出（退出码 $code）';
        return;
      }
      if (outcome == _KernelWaitOutcome.external) {
        if (_kernel != null && !kernelOwned) {
          final exited = _kernel;
          _kernel = null;
          await _releaseDesktopIpc(exited);
        } else if (_kernel == null) {
          _adoptDesktopIpc(null);
        }
        await refreshStatus();
        if (!snapshot.externalNode) {
          statusText = '内核启动失败：未确认内核归属';
          return;
        }
        statusText =
            snapshot.nodeReady ? '检测到外部内核，将直接连接，不接管进程' : '检测到其他内核进程，启动器未接管';
        if (!snapshot.nodeReady) return;
      } else if (outcome == _KernelWaitOutcome.ready) {
        statusText = snapshot.externalNode ? '检测到外部内核，将直接连接，不接管进程' : '内核已就绪';
      }

      if (snapshot.nodeReady &&
          platform.bridgeSupported &&
          !snapshot.bridgeOnline &&
          !bridgeOwned) {
        try {
          _cancelRecovery();
          await _launchBridge(manual: true);
          if (bridgeOwned) {
            statusText =
                snapshot.externalNode ? '检测到外部内核，桥接正在连接微信…' : '内核已启动，桥接正在连接微信…';
          }
        } catch (error) {
          statusText = '内核已启动；桥接未启动：$error';
        }
      } else if (!platform.bridgeSupported) {
        statusText = snapshot.externalNode
            ? '检测到外部内核；macOS 微信桥接当前不可用'
            : '内核已启动；macOS 微信桥接当前不可用';
      }
      await refreshStatus();
    } catch (error) {
      if (!_startCancelled(generation)) statusText = '启动失败：$error';
    } finally {
      starting = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> stopAll({bool force = false}) async {
    if (shuttingDown) return;
    _cancelRecovery();
    shuttingDown = true;
    var stoppedNormally = false;
    statusText = '正在停止内核与桥接…';
    notifyListeners();
    try {
      if (platform.usesManagedRuntime) {
        if (force || _runtime != null) {
          await platform.stopLinuxRuntime();
        }
        _runtime = null;
        statusText = 'Linux runtime 已停止';
      } else {
        final bridge = _bridge;
        if (bridge != null) await _stopProcess(bridge);
        _bridge = null;
        final kernel = _kernel;
        if (kernel != null) {
          if (force) {
            await _stopProcess(kernel);
          } else {
            await _shutdownKernel(kernel, preserveOnTimeout: true);
          }
        }
        _kernel = null;
        await _releaseDesktopIpc(null);
        stoppedNormally = true;
        statusText = snapshot.externalNode ? '外部内核仍在运行；启动器未将它终止' : '已停止';
      }
    } catch (error) {
      statusText = '停止失败：$error';
    } finally {
      shuttingDown = false;
      if (!_disposed) notifyListeners();
    }
    await refreshStatus();
    if (stoppedNormally && !_disposed && !_exiting && snapshot.externalNode) {
      statusText = '外部内核仍在运行；启动器未将它终止';
      notifyListeners();
    }
  }

  Future<void> shutdownForExit({bool stopLinuxRuntime = false}) async {
    _exiting = true;
    _cancelRecovery();
    _pollTimer?.cancel();
    _logTimer?.cancel();
    _pollTimer = null;
    _logTimer = null;
    final phone = _phoneControl;
    _phoneControl = null;
    if (phone != null) unawaited(phone.dispose());
    if (platform.usesManagedRuntime) {
      final closeAction = await platform.linuxCloseAction();
      if (closeAction == 'stop-runtime' || stopLinuxRuntime) {
        try {
          await platform.shutdownLinuxRuntime();
        } catch (_) {}
      }
      _runtime = null;
      return;
    }
    final bridge = _bridge;
    _bridge = null;
    await _stopProcess(bridge);
    final kernel = _kernel;
    _kernel = null;
    await _shutdownKernel(kernel);
    await _releaseDesktopIpc(null);
  }

  Future<void> restartAll() async {
    if (updateBlocked) {
      statusText = _updateBlockedMessage;
      notifyListeners();
      return;
    }
    if (platform.usesManagedRuntime) {
      await platform.restartLinuxKernel();
      await refreshStatus();
      statusText = 'Linux runtime 内核已重启';
      notifyListeners();
      return;
    }
    await stopAll(force: false);
    if (kernelOwned) return;
    await startAll();
  }

  Future<void> restartBridge({bool strict = false}) async {
    if (isBusy) {
      if (strict) throw StateError('桥接操作繁忙');
      return;
    }
    if (updateBlocked) {
      statusText = _updateBlockedMessage;
      notifyListeners();
      if (strict) throw StateError(_updateBlockedMessage);
      return;
    }
    starting = true;
    notifyListeners();
    try {
      if (!platform.bridgeSupported) throw StateError('当前平台暂无微信桥接');
      if (platform.usesManagedRuntime) {
        await platform.restartLinuxBridge();
        await refreshStatus();
        statusText = 'Linux 桥接已重启，正在重新核对状态…';
        return;
      }
      await _ensureKernelReadyForBridge();
      if (!bridgeOwned && snapshot.bridgeOnline && _bridge == null) {
        throw StateError('桥接由其他进程启动，请通过原入口重启');
      }
      _cancelRecovery();
      await _stopProcess(_bridge);
      _bridge = null;
      await _ensureKernelReadyForBridge();
      await _launchBridge(manual: true);
      if (bridgeOwned) statusText = '桥接进程已启动，正在连接微信…';
    } catch (error) {
      statusText = '重启桥接失败：$error';
      if (strict) rethrow;
    } finally {
      starting = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _ensureKernelReadyForBridge() async {
    await refreshStatus();
    if (snapshot.nodeReady) return;
    if (!kernelOwned && !snapshot.nodeUp) {
      throw StateError('请先启动内核');
    }
    final outcome = await _waitForKernelReady(requireOwned: kernelOwned);
    final ready = outcome == _KernelWaitOutcome.ready ||
        (outcome == _KernelWaitOutcome.external &&
            snapshot.nodeReady &&
            snapshot.externalNode);
    if (!ready) throw StateError('内核尚未就绪，请稍后再试');
  }

  Future<void> _stopProcess(LauncherProcessInfo? info) async {
    if (info == null || info.exitCode != null) return;
    final process = info.process;
    if (info.remote || process == null) return;
    info.stopping = true;
    try {
      process.kill(ProcessSignal.sigterm);
      await process.exitCode.timeout(
        platform.isWindows
            ? const Duration(seconds: 3)
            : const Duration(seconds: 5),
      );
      return;
    } catch (_) {}
    try {
      process.kill(ProcessSignal.sigkill);
      await process.exitCode.timeout(const Duration(seconds: 1));
    } catch (_) {}
  }

  Future<void> _shutdownKernel(LauncherProcessInfo? info,
      {bool preserveOnTimeout = false}) async {
    if (info == null) return;
    if (info.exitCode != null) {
      await _releaseDesktopIpc(info);
      return;
    }
    final process = info.process;
    if (info.remote || process == null) return;
    info.stopping = true;
    try {
      try {
        process.stdin.writeln('shutdown');
        await process.stdin.flush().timeout(const Duration(seconds: 1));
      } catch (_) {}
      try {
        await process.exitCode.timeout(preserveOnTimeout
            ? const Duration(seconds: 12)
            : _kernelShutdownTimeout);
        await _closeProcessStdin(process);
        return;
      } catch (_) {
        if (preserveOnTimeout) {
          // 关 stdin 会被内核视为启动器已退出，即使保存失败也会退出。
          info.stopping = false;
          throw StateError('内核尚未确认保存，已保留进程。请检查磁盘空间和数据目录权限后重试');
        }
      }

      await _closeProcessStdin(process);
      try {
        await process.exitCode.timeout(_kernelShutdownGrace);
        return;
      } catch (_) {}
      try {
        process.kill(ProcessSignal.sigterm);
        await process.exitCode.timeout(const Duration(seconds: 2));
        return;
      } catch (_) {}
      try {
        process.kill(ProcessSignal.sigkill);
        await process.exitCode.timeout(const Duration(seconds: 1));
      } catch (_) {}
    } finally {
      if (info.stopping) await _releaseDesktopIpc(info);
    }
  }

  Future<void> _closeProcessStdin(Process process) async {
    try {
      await process.stdin.close().timeout(const Duration(seconds: 1));
    } catch (_) {}
  }

  Future<void> toggleTheme() async {
    _config = _config.copyWith(theme: _config.isDark ? 'light' : 'dark');
    await LauncherUiConfigStore(platform.uiConfigPath).save(_config);
    statusText = _config.isDark ? '已切换为深色模式' : '已切换为浅色模式';
    notifyListeners();
  }

  Future<void> updateConfig(LauncherUiConfig value, {String? message}) async {
    _config = value;
    await LauncherUiConfigStore(platform.uiConfigPath).save(value);
    statusText = message ?? '外观设置已保存';
    notifyListeners();
  }

  void validateThemeCompatibility(LauncherThemePackage package) {
    final name = platform.isWindows
        ? 'windows'
        : platform.isMacOS
            ? 'macos'
            : 'linux';
    if (!package.supportsHost(platform: name, sdkVersion: '1.0.0')) {
      throw const LauncherThemeException('主题不兼容当前平台或 SDK 版本。');
    }
  }

  Future<void> applyThemePackage(
    String pluginId,
    List<int> bytes, {
    String? installDirectory,
  }) async {
    final package = LauncherThemePackage.parse(
      bytes,
      allowExecutable: true,
    );
    if (package.id != pluginId) {
      throw const LauncherThemeException('theme.json 的 id 必须与插件清单 id 一致。');
    }
    validateThemeCompatibility(package);
    validateThemeAgainstPalette(package);
    LauncherExecutableTheme? executable;
    if (package.runtime.isNotEmpty) {
      var directory = installDirectory;
      if (directory == null || directory.isEmpty) {
        final installed = (await pluginMarket.listInstalled())
            .where((item) => item.id == pluginId);
        if (installed.isEmpty) {
          throw const LauncherThemeException('可执行主题尚未安装。');
        }
        directory = installed.first.installDirectory;
      }
      final installed = (await pluginMarket.listInstalled())
          .where((item) => item.id == pluginId);
      if (installed.isEmpty) {
        throw const LauncherThemeException('可执行主题尚未安装。');
      }
      executable = LauncherExecutableTheme.parse(
        package: package,
        installDirectory: directory,
        archiveFiles: <String>{
          'plugin.json',
          installed.first.manifest.entry,
          ...installed.first.bundle.files.keys,
        },
        checkFiles: true,
      );
    }
    if (executable?.fullSurface != null) {
      if (pendingTheme != null) {
        throw const LauncherThemeException('已有主题正在加载，请稍后重试。');
      }
      themeStartupGuard?.begin(executable!.package.id);
      pendingTheme = executable;
      final activation = Completer<void>();
      _themeActivation = activation;
      notifyListeners();
      return activation.future;
    }
    if (pendingTheme != null) rejectPendingTheme(pendingTheme!);
    await _serializeThemeWrite(
        () => LauncherThemeStore(platform.dataDirectory).save(
              package,
              pluginId: pluginId,
            ));
    activeTheme = package;
    activeExecutableTheme = executable;
    activeThemePluginId = pluginId;
    statusText = '已应用主题 ${package.name}';
    notifyListeners();
  }

  Future<void> clearThemePackage() async {
    if (pendingTheme != null) rejectPendingTheme(pendingTheme!);
    await _serializeThemeWrite(
        () => LauncherThemeStore(platform.dataDirectory).clear());
    activeTheme = null;
    activeExecutableTheme = null;
    activeThemePluginId = '';
    statusText = '已恢复内置外观';
    notifyListeners();
  }

  Future<bool> savePatch(Map<String, dynamic> patch, {String? done}) async {
    try {
      await api.patchConfig(patch);
      statusText = done ?? '已保存';
      notifyListeners();
      return true;
    } on LauncherApiException catch (error) {
      statusText = '保存失败：${error.message}';
      notifyListeners();
      return false;
    }
  }

  Future<void> openDataDirectory() async {
    await platform.openPath(platform.dataDirectory);
  }

  void setLogPaused(bool value) {
    logPaused = value;
    notifyListeners();
  }

  void clearLogs() {
    logs = <String>[];
    notifyListeners();
  }

  void appendUiLog(String level, String message) => _appendLog(level, message);

  void _appendLog(String level, String message) {
    final stamp = DateTime.now().toIso8601String().substring(11, 19);
    logs.add('$stamp  $level  $message');
    if (logs.length > 2000) logs.removeAt(0);
  }

  void _drainLogs() {
    if (logPaused) return;
    final sources = <LauncherProcessInfo?>[_kernel, _bridge, _runtime];
    var changed = false;
    for (final source in sources) {
      if (source == null) continue;
      if (source.logLines.isNotEmpty) {
        logs.addAll(source.logLines);
        source.logLines.clear();
        changed = true;
      }
    }
    if (changed) {
      if (logs.length > 2000) logs.removeRange(0, logs.length - 2000);
      notifyListeners();
    }
  }

  @override
  void dispose() {
    if (pendingTheme != null) rejectPendingTheme(pendingTheme!);
    _disposed = true;
    _cancelRecovery();
    _pollTimer?.cancel();
    _logTimer?.cancel();
    unawaited(_phoneControl?.dispose() ?? Future<void>.value());
    api.clearDesktopIpc();
    api.close();
    unawaited(platform.clearDesktopEndpoint(_kernel?.desktopEndpoint));
    pluginMarket.close();
    super.dispose();
  }
}
