import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path/path.dart' as p;

import 'desktop_pipe_client.dart';
import 'unix_socket_client.dart';

class LauncherApiException implements Exception {
  const LauncherApiException(this.message, {this.code});

  final String message;
  final String? code;

  @override
  String toString() => message;
}

class LauncherApiResult {
  const LauncherApiResult({required this.ok, required this.data, this.error});

  final bool ok;
  final Map<String, dynamic> data;
  final String? error;

  String string(String key, [String fallback = '']) {
    final value = data[key];
    return value is String ? value : fallback;
  }

  bool boolean(String key, [bool fallback = false]) {
    final value = data[key];
    return value is bool ? value : fallback;
  }

  num number(String key, [num fallback = 0]) {
    final value = data[key];
    return value is num ? value : fallback;
  }
}

/// 贴纸状态连同本次响应的来源一起返回。
///
/// 在线判定不能读共享的 [LauncherApi.isOffline]：状态轮询和图片请求并发时，
/// 另一个请求的超时或失败路径会把标志翻回去，页面就会在本地降级后仍显示在线。
class LauncherStickerStatus {
  const LauncherStickerStatus({required this.data, required this.online});

  final Map<String, dynamic> data;
  final bool online;
}

class _JsonSource {
  bool? online;
}

/// 把 Unix 时间戳转成本机 `yyyy-MM-dd HH:mm`，非法或非正值返回空串。
///
/// 朋友圈 `create_time` 是秒，提醒 `dueAt` 是毫秒；两者只在这里做转换，
/// 避免把 13 位毫秒或 10 位秒当成展示文案。
String formatLocalDateTime(Object? raw, {bool milliseconds = false}) {
  final num? value =
      raw is num ? raw : raw is String ? num.tryParse(raw.trim()) : null;
  if (value == null || !value.isFinite) return '';
  final rawMilliseconds = milliseconds ? value.toDouble() : value * 1000;
  if (!rawMilliseconds.isFinite) return '';
  final ms = rawMilliseconds.round();
  // DateTime 的可表示范围是 ±8.64e15 毫秒，越界会抛异常而不是显示「未知」。
  if (ms <= 0 || ms > 8640000000000000) return '';
  final date = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')} '
      '${date.hour.toString().padLeft(2, '0')}:'
      '${date.minute.toString().padLeft(2, '0')}';
}

/// 朋友圈动态的展示时间：保留旧/替换字段 `time` 的字符串优先，
/// 否则把内核真实发送的 `create_time`（Unix 秒）转成本机时间。
String formatMomentsTime(Map<Object?, Object?> item) {
  final label = item['time'];
  if (label is String && label.trim().isNotEmpty) return label.trim();
  return formatLocalDateTime(item['create_time']);
}

/// 提醒列表的展示时间：旧字段 `time` 字符串优先，
/// 否则把内核真实发送的 `dueAt`（Unix 毫秒）转成本机时间。
String formatReminderDueTime(Map<Object?, Object?> item) {
  final label = item['time'];
  if (label is String && label.trim().isNotEmpty) return label.trim();
  return formatLocalDateTime(item['dueAt'], milliseconds: true);
}

class LauncherRuntimeSnapshot {
  const LauncherRuntimeSnapshot({
    this.nodeUp = false,
    this.nodeReady = false,
    this.externalNode = false,
    this.ownedNode = false,
    this.bridgeOnline = false,
    this.bridgeOwned = false,
    this.wechatOnline = false,
    this.verifiedWechatAccount = '',
    this.verifiedWechatAccountNick = '',
    this.wechatAccountIssue = '',
    this.port = 8787,
    this.kernelPid = 0,
    this.uptimeSeconds = 0,
    this.provider = '',
    this.model = '',
    this.needsKey = false,
    this.hasKey = false,
    this.mock = false,
    this.bridgeLastSeenSeconds = -1,
    this.bridgeUia = false,
    this.bridgeListener = false,
    this.bridgeWechatPid = 0,
    this.wechatWindow = '',
    this.wechatAccountGuard = false,
    this.gatewayStats = const <String, int>{},
    this.error = '',
    this.lastUsage,
  });

  final bool nodeUp;
  final bool nodeReady;
  final bool externalNode;
  final bool ownedNode;
  final bool bridgeOnline;
  final bool bridgeOwned;
  final bool wechatOnline;

  /// 桥接确认的账号目录 ID（`bridge.account`，例如 `wxid_xxx_abcd`）。
  ///
  /// 只用于和 `/api/wechat/accounts` 的 `account/current` 以及切换等待目标比较；
  /// 不要拿它当昵称展示，展示请用 [verifiedWechatAccountDisplay]。
  final String verifiedWechatAccount;

  /// 桥接确认账号的微信昵称（`bridge.accountNick`，缺失时回退账号目录 ID）。
  final String verifiedWechatAccountNick;
  final String wechatAccountIssue;
  final int port;
  final int kernelPid;
  final int uptimeSeconds;
  final String provider;
  final String model;
  final bool needsKey;
  final bool hasKey;
  final bool mock;
  final int bridgeLastSeenSeconds;
  final bool bridgeUia;
  final bool bridgeListener;
  final int bridgeWechatPid;
  final String wechatWindow;
  final bool wechatAccountGuard;
  final Map<String, int> gatewayStats;
  final String error;
  final Map<String, dynamic>? lastUsage;

  String get nodeLabel => !nodeUp
      ? '未启动'
      : nodeReady
          ? '运行中'
          : '等待就绪';
  String get bridgeLabel => bridgeOnline
      ? '在线'
      : nodeUp
          ? '离线'
          : '未启动';
  String get wechatLabel => wechatOnline
      ? '已连接'
      : bridgeOnline
          ? '待确认'
          : '未知';

  /// 状态页展示用账号名：优先昵称；旧 fixture 只给了 [verifiedWechatAccount] 时回退到它。
  String get verifiedWechatAccountDisplay =>
      verifiedWechatAccountNick.isNotEmpty
          ? verifiedWechatAccountNick
          : verifiedWechatAccount;

  /// 只覆盖调用方明确要改的字段，其余字段原样保留。
  ///
  /// 控制器每次刷新状态都会基于接口返回的 [next] 重新组装快照；逐个字段手抄
  /// 容易在新增字段（如 gatewayStats / wechatWindow / wechatAccountGuard）时
  /// 悄悄退回默认值，所以统一走 copyWith。
  LauncherRuntimeSnapshot copyWith({
    bool? nodeUp,
    bool? nodeReady,
    bool? externalNode,
    bool? ownedNode,
    bool? bridgeOnline,
    bool? bridgeOwned,
    bool? wechatOnline,
    String? verifiedWechatAccount,
    String? verifiedWechatAccountNick,
    String? wechatAccountIssue,
    int? port,
    int? kernelPid,
    int? uptimeSeconds,
    String? provider,
    String? model,
    bool? needsKey,
    bool? hasKey,
    bool? mock,
    int? bridgeLastSeenSeconds,
    bool? bridgeUia,
    bool? bridgeListener,
    int? bridgeWechatPid,
    String? wechatWindow,
    bool? wechatAccountGuard,
    Map<String, int>? gatewayStats,
    String? error,
    Map<String, dynamic>? lastUsage,
  }) {
    return LauncherRuntimeSnapshot(
      nodeUp: nodeUp ?? this.nodeUp,
      nodeReady: nodeReady ?? this.nodeReady,
      externalNode: externalNode ?? this.externalNode,
      ownedNode: ownedNode ?? this.ownedNode,
      bridgeOnline: bridgeOnline ?? this.bridgeOnline,
      bridgeOwned: bridgeOwned ?? this.bridgeOwned,
      wechatOnline: wechatOnline ?? this.wechatOnline,
      verifiedWechatAccount: verifiedWechatAccount ?? this.verifiedWechatAccount,
      verifiedWechatAccountNick:
          verifiedWechatAccountNick ?? this.verifiedWechatAccountNick,
      wechatAccountIssue: wechatAccountIssue ?? this.wechatAccountIssue,
      port: port ?? this.port,
      kernelPid: kernelPid ?? this.kernelPid,
      uptimeSeconds: uptimeSeconds ?? this.uptimeSeconds,
      provider: provider ?? this.provider,
      model: model ?? this.model,
      needsKey: needsKey ?? this.needsKey,
      hasKey: hasKey ?? this.hasKey,
      mock: mock ?? this.mock,
      bridgeLastSeenSeconds:
          bridgeLastSeenSeconds ?? this.bridgeLastSeenSeconds,
      bridgeUia: bridgeUia ?? this.bridgeUia,
      bridgeListener: bridgeListener ?? this.bridgeListener,
      bridgeWechatPid: bridgeWechatPid ?? this.bridgeWechatPid,
      wechatWindow: wechatWindow ?? this.wechatWindow,
      wechatAccountGuard: wechatAccountGuard ?? this.wechatAccountGuard,
      gatewayStats: gatewayStats ?? this.gatewayStats,
      error: error ?? this.error,
      lastUsage: lastUsage ?? this.lastUsage,
    );
  }

  factory LauncherRuntimeSnapshot.fromJson(
    Map<String, dynamic> json, {
    int fallbackPort = 8787,
  }) {
    Map<String, dynamic> obj(Object? value) =>
        value is Map<String, dynamic> ? value : <String, dynamic>{};
    bool boolOf(Object? value) =>
        value == true || (value is String && value.toLowerCase() == 'true');
    int intOf(Object? value) => value is num ? value.toInt() : 0;
    final rawPort = intOf(json['port']);
    final port = rawPort >= 1 && rawPort <= 65535
        ? rawPort
        : (fallbackPort >= 1 && fallbackPort <= 65535 ? fallbackPort : 8787);
    final rawPid = intOf(json['pid']);
    final probe = obj(json['probe']);
    final wechat = obj(json['wechat']);
    final gateways = json['gateways'];
    final gateway = gateways is List
        ? gateways.map(obj).firstWhere((item) => item['platform'] == 'wechat',
            orElse: () =>
                gateways.length == 1 && obj(gateways.first)['platform'] == null
                    ? obj(gateways.first)
                    : <String, dynamic>{})
        : <String, dynamic>{};
    final bridge = obj(gateway['bridge'] ?? json['bridge']);
    final nodeOk = boolOf(json['ok']);
    final bridgeOnline = boolOf(bridge['online'] ?? json['bridgeOnline']);
    // 下线后内核仍保留上次账号。仅在线且通过窗口校验的心跳能确认当前账号。
    final verified = bridgeOnline && boolOf(bridge['accountOk']);
    // 同一个 bridge 对象里 account 是账号目录 ID、accountNick 是微信昵称：
    // 账号卡/切换确认按目录 ID 比较，昵称只用于展示，不能混用。
    final accountId = '${bridge['account'] ?? ''}'.trim();
    final accountNick = '${bridge['accountNick'] ?? ''}'.trim();
    final legacyOnline = boolOf(json['wechatOnline']) ||
        boolOf(wechat['online']) ||
        boolOf(gateway['online']);
    final bridgeSeen = bridge['lastSeenSec'];
    return LauncherRuntimeSnapshot(
      lastUsage: obj(json['budget'])['lastUsage'] is Map<String, dynamic>
          ? obj(json['budget'])['lastUsage'] as Map<String, dynamic>
          : null,
      nodeUp: boolOf(json['nodeUp']) || nodeOk || boolOf(probe['ok']),
      nodeReady: json.containsKey('nodeReady')
          ? boolOf(json['nodeReady'])
          : nodeOk || boolOf(probe['ready']),
      externalNode: boolOf(json['externalNode']),
      ownedNode: boolOf(json['ownedNode']),
      bridgeOnline: bridgeOnline,
      bridgeOwned: boolOf(json['bridgeOwned']),
      wechatOnline: bridge.containsKey('accountOk') ? verified : legacyOnline,
      wechatAccountIssue: bridgeOnline && bridge['accountOk'] == false
          ? '${bridge['accountWhy'] ?? ''}'.trim()
          : '',
      verifiedWechatAccount: verified ? accountId : '',
      verifiedWechatAccountNick:
          verified ? (accountNick.isNotEmpty ? accountNick : accountId) : '',
      port: port,
      kernelPid: rawPid > 0 ? rawPid : 0,
      uptimeSeconds: intOf(json['uptimeSec']),
      provider: '${json['provider'] ?? probe['provider'] ?? ''}',
      model: '${json['model'] ?? probe['model'] ?? ''}',
      needsKey: boolOf(json['needsKey']) || boolOf(probe['needsKey']),
      hasKey: boolOf(json['hasKey']) || boolOf(probe['hasKey']),
      mock: boolOf(json['mock']) || boolOf(probe['mock']),
      bridgeLastSeenSeconds: bridgeSeen is num ? bridgeSeen.toInt() : -1,
      bridgeUia: boolOf(bridge['uia']),
      bridgeListener: boolOf(bridge['listener']),
      bridgeWechatPid: intOf(bridge['wechatPid']),
      wechatWindow: '${bridge['window'] ?? ''}',
      wechatAccountGuard: boolOf(bridge['accountGuard']),
      gatewayStats: <String, int>{
        for (final key in const <String>[
          'received',
          'replied',
          'sent',
          'failed'
        ])
          key: intOf(obj(gateway['stats'])[key]),
      },
      error: '${json['error'] ?? probe['message'] ?? ''}',
    );
  }
}

class LauncherApi {
  /// 启动器只和同机内核通信（Windows/macOS 固定 127.0.0.1，Linux 也是回环端口）。
  /// `server.allowRemote + x-bot-token` 面向外部网关/第三方 API；这里没有远程内核
  /// 客户端，也不能把内核凭据带进一个不受支持的远程地址，所以在入口直接拒绝。
  static bool isLoopbackKernelBaseUrl(String baseUrl) {
    final uri = Uri.tryParse(baseUrl);
    if (uri == null || uri.scheme.toLowerCase() != 'http' || !uri.hasAuthority) {
      return false;
    }
    final host = uri.host.toLowerCase();
    return host == '127.0.0.1' || host == 'localhost' || host == '::1';
  }

  static String _checkedKernelBaseUrl(String baseUrl) {
    if (!isLoopbackKernelBaseUrl(baseUrl)) {
      throw ArgumentError.value(
          baseUrl,
          'baseUrl',
          '启动器只支持同机回环内核（http://127.0.0.1、http://localhost 或 http://[::1]）；'
              '远程访问请使用电脑上的手机远程控制台。');
    }
    return baseUrl;
  }

  LauncherApi({
    String baseUrl = 'http://127.0.0.1:8787',
    http.Client? client,
    this.localRead,
    this.localWrite,
    this.windowsDataDirectory,
    this.localIpcResolver,
  })  : _baseUrl = _checkedKernelBaseUrl(baseUrl),
        _client = client ?? _createClient(baseUrl);

  static http.Client _createClient(String baseUrl) {
    if (Uri.parse(baseUrl).host != '127.0.0.1') return http.Client();
    // Windows 对未监听的回环端口会重试约两秒。只限制建连，不能截断已送达的保存请求。
    return IOClient(HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = const Duration(milliseconds: 100));
  }

  String _baseUrl;
  final http.Client _client;
  final Future<Map<String, dynamic>?> Function(String path)? localRead;
  final Future<Map<String, dynamic>?> Function(String path, Object? body)?
      localWrite;
  final String? windowsDataDirectory;
  final Future<({String path, String key, int pid})?> Function()?
      localIpcResolver;

  _IpcSession? _ipcSession;
  int _transportGeneration = 0;
  Future<void> _resolverQueue = Future<void>.value();
  int? _verifiedPort;
  bool _isOffline = false;
  bool _endpointVerified = false;
  String? _livenessLockRaw;
  bool? _livenessAlive;
  DateTime? _livenessCheckedAt;

  static const _livenessCacheFor = Duration(seconds: 5);

  String get baseUrl => _baseUrl;
  int? get discoveredPort => _verifiedPort;
  bool get isOffline => _isOffline;
  bool get usesDesktopIpc => _ipcSession != null;
  bool get endpointVerified {
    if (_isOffline) return false;
    if (usesDesktopIpc || localIpcResolver != null || _usesWindowsDiscovery) {
      return _endpointVerified;
    }
    return true;
  }

  void useDesktopIpc({
    required String path,
    required String key,
    required int pid,
  }) {
    final current = _ipcSession;
    if (current != null &&
        current.path == path &&
        current.key == key &&
        current.pid == pid) {
      return;
    }
    final _IpcSession next;
    if (path.startsWith('/')) {
      final unix = UnixSocketClient(path: path, key: key, pid: pid);
      next = _IpcSession(
        client: unix,
        sendWithTimeout: unix.sendWithTimeout,
        path: path,
        key: key,
        pid: pid,
      );
    } else {
      final pipe = DesktopPipeClient(path: path, key: key, pid: pid);
      next = _IpcSession(
        client: pipe,
        sendWithTimeout: pipe.sendWithTimeout,
        path: path,
        key: key,
        pid: pid,
      );
    }
    _ipcSession = next;
    _transportGeneration++;
    current?.retire();
    _verifiedPort = null;
    _isOffline = false;
    _endpointVerified = false;
    _livenessLockRaw = null;
    _livenessAlive = null;
    _livenessCheckedAt = null;
  }

  void clearDesktopIpc() {
    final current = _ipcSession;
    _ipcSession = null;
    _transportGeneration++;
    current?.close();
    _endpointVerified = false;
  }

  void _dropIpcSession() {
    final current = _ipcSession;
    if (current == null) return;
    _ipcSession = null;
    _transportGeneration++;
    current.close();
  }

  bool get _usesWindowsDiscovery =>
      windowsDataDirectory != null && windowsDataDirectory!.isNotEmpty;

  int get _fallbackPort {
    final known = _verifiedPort;
    if (known != null) return known;
    final parsed = Uri.tryParse(_baseUrl)?.port ?? 0;
    return parsed >= 1 && parsed <= 65535 ? parsed : 8787;
  }

  Uri endpointUri(
    String path, [
    Map<String, String>? queryParameters,
  ]) {
    return _uriFor(path, queryParameters, ipc: usesDesktopIpc);
  }

  Uri _uriFor(
    String path,
    Map<String, String>? queryParameters, {
    required bool ipc,
  }) {
    final uri = Uri.parse(ipc ? 'http://localhost$path' : '$_baseUrl$path');
    return queryParameters == null
        ? uri
        : uri.replace(queryParameters: queryParameters);
  }

  Future<LauncherApiResult> _offline(
    String path,
    Object? body,
    bool write, {
    int? generation,
  }) async {
    _goOffline(generation: generation);
    Map<String, dynamic>? data;
    try {
      data = write
          ? await localWrite?.call(path, body)
          : await localRead?.call(path);
    } catch (error) {
      throw LauncherApiException('本地配置操作失败：$error', code: 'local');
    }
    if (data == null) {
      throw const LauncherApiException(refusedText, code: 'refused');
    }
    return LauncherApiResult(
        ok: data['ok'] == true, data: data, error: data['error'] as String?);
  }

  String? _goOffline({int? generation}) {
    if (generation != null && generation != _transportGeneration) return null;
    _isOffline = true;
    _endpointVerified = false;
    return null;
  }

  Never _endpointFailure(
    String message, {
    int? generation,
    _IpcSession? session,
  }) {
    final current = session != null
        ? identical(_ipcSession, session)
        : generation == null || generation == _transportGeneration;
    if (current) {
      _isOffline = false;
      _endpointVerified = false;
    }
    throw LauncherApiException(message, code: 'endpoint');
  }

  // 恢复、重置前保守判断。最终写入仍由工具自身检查数据目录锁。
  Future<bool> canUseOfflineData() async {
    if (!_usesWindowsDiscovery) {
      if (localIpcResolver == null) {
        return !usesDesktopIpc && !(await status()).nodeUp;
      }
      // 状态查询失败也会显示离线，只有明确没有会话才能恢复或重置数据。
      try {
        await _resolveLocalIpc();
        return !usesDesktopIpc;
      } catch (_) {
        return false;
      }
    }
    try {
      if (await File(p.join(windowsDataDirectory!, '.data.lock.recover'))
          .exists()) {
        return false;
      }
      final session = _ipcSession;
      if (session != null) {
        return await _checkIpcDataLock(session) == _IpcDataLockDecision.offline;
      }
      if (localIpcResolver != null) {
        return (await _prepareTransport()).kind == _LocalTransport.offline;
      }
      final generation = _transportGeneration;
      final endpoint = await _resolveEndpoint();
      if (_transportGeneration != generation) return false;
      return endpoint == null;
    } on LauncherApiException {
      return false;
    }
  }

  Future<void> _applyLocalIpcResolver() async {
    final generation = _transportGeneration;
    final session = await localIpcResolver!();
    if (_transportGeneration != generation) return;
    if (session == null) {
      _dropIpcSession();
      _endpointVerified = false;
      return;
    }
    try {
      useDesktopIpc(
        path: session.path,
        key: session.key,
        pid: session.pid,
      );
    } catch (_) {
      _endpointVerified = false;
      _isOffline = false;
      throw const LauncherApiException(
        '本地连接信息无效，已停止请求。',
        code: 'endpoint',
      );
    }
  }

  Future<void> _resolveLocalIpc() {
    final next = _resolverQueue.then((_) => _applyLocalIpcResolver());
    _resolverQueue = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<_PreparedTransport> _prepareTransport() async {
    if (localIpcResolver != null) {
      final generationBefore = _transportGeneration;
      try {
        await _resolveLocalIpc();
      } on LauncherApiException {
        if (_transportGeneration == generationBefore) {
          _endpointVerified = false;
          _isOffline = false;
        }
        rethrow;
      } catch (_) {
        if (_transportGeneration == generationBefore) {
          _endpointVerified = false;
          _isOffline = false;
        }
        throw const LauncherApiException(
          '无法确认本地连接，已停止请求。',
          code: 'endpoint',
        );
      }
      final resolved = _ipcSession;
      if (resolved == null) {
        return _PreparedTransport(
          kind: _LocalTransport.offline,
          generation: _transportGeneration,
        );
      }
      return _prepareIpcTransport(resolved);
    }

    final session = _ipcSession;
    if (session != null) {
      return _prepareIpcTransport(session);
    }

    final generation = _transportGeneration;
    final base = await _resolveEndpoint();
    if (_transportGeneration != generation) {
      throw const LauncherApiException(
        '连接方式已切换，请重试。',
        code: 'refused',
      );
    }
    if (base == null) {
      return _PreparedTransport(
        kind: _LocalTransport.offline,
        generation: generation,
      );
    }
    return _PreparedTransport(
      kind: _LocalTransport.http,
      generation: generation,
    );
  }

  Future<_PreparedTransport> _prepareIpcTransport(_IpcSession session) async {
    if (!identical(_ipcSession, session)) {
      throw const LauncherApiException(
        '本地连接已切换，请重试。',
        code: 'refused',
      );
    }
    if (session.rejected) {
      throw const LauncherApiException(
        '本地连接的内核进程不匹配，已停止请求。',
        code: 'endpoint',
      );
    }
    final generation = _transportGeneration;
    if (_usesWindowsDiscovery) {
      final decision = await _checkIpcDataLock(
        session,
        generation: generation,
      );
      if (!identical(_ipcSession, session) ||
          _transportGeneration != generation) {
        throw const LauncherApiException(
          '本地连接已切换，请重试。',
          code: 'refused',
        );
      }
      if (decision == _IpcDataLockDecision.offline) {
        session.verified = false;
        return _PreparedTransport(
          kind: _LocalTransport.offline,
          generation: generation,
        );
      }
    }
    return _PreparedTransport(
      kind: _LocalTransport.ipc,
      generation: generation,
      session: session,
    );
  }

  Future<_IpcDataLockDecision> _checkIpcDataLock(
    _IpcSession session, {
    bool afterConnectFailure = false,
    int? generation,
  }) async {
    if (!_usesWindowsDiscovery) return _IpcDataLockDecision.useIpc;
    final requestGeneration = generation ?? _transportGeneration;
    final dataDir = windowsDataDirectory!;
    final lockFile = File(p.join(dataDir, '.data.lock'));
    String rawLock;
    try {
      if (!await lockFile.exists()) {
        _livenessLockRaw = null;
        _livenessAlive = null;
        _livenessCheckedAt = null;
        return _IpcDataLockDecision.offline;
      }
      rawLock = await lockFile.readAsString();
    } on FileSystemException {
      _endpointFailure(
        '无法读取数据目录锁，已停止连接内核。',
        session: session,
      );
    }
    final lock = _parseDataLock(rawLock);
    if (lock == null) {
      _endpointFailure('数据目录锁无效，已停止连接内核。', session: session);
    }
    if (lock.purpose != 'server') {
      _endpointFailure(
        '数据目录正被其他任务占用，已停止连接内核。',
        session: session,
      );
    }
    if (lock.pid != session.pid) {
      if (await _lockHolderAlive(rawLock, lock.pid) == false) {
        return _IpcDataLockDecision.offline;
      }
      _endpointFailure(
        '数据目录正被另一套鲸鲸服务占用，已停止连接。',
        session: session,
      );
    }
    if (afterConnectFailure) {
      if (await _lockHolderAlive(rawLock, lock.pid) == false) {
        return _IpcDataLockDecision.offline;
      }
      session.verified = false;
      if (identical(_ipcSession, session) &&
          _transportGeneration == requestGeneration) {
        _isOffline = false;
      }
      throw const LauncherApiException(refusedText, code: 'refused');
    }
    _livenessLockRaw = null;
    _livenessAlive = null;
    _livenessCheckedAt = null;
    return _IpcDataLockDecision.useIpc;
  }

  Future<String?> _resolveEndpoint() async {
    if (!_usesWindowsDiscovery) return _baseUrl;
    final generation = _transportGeneration;
    final dataDir = windowsDataDirectory!;
    final lockFile = File(p.join(dataDir, '.data.lock'));
    String rawLock;
    try {
      if (!await lockFile.exists()) {
        _livenessLockRaw = null;
        _livenessAlive = null;
        _livenessCheckedAt = null;
        return _goOffline(generation: generation);
      }
      rawLock = await lockFile.readAsString();
    } on FileSystemException {
      _endpointFailure(
        '无法读取数据目录锁，已停止连接内核。',
        generation: generation,
      );
    }
    final lock = _parseDataLock(rawLock);
    if (lock == null) {
      _endpointFailure('数据目录锁无效，已停止连接内核。', generation: generation);
    }
    if (lock.purpose != 'server') {
      _endpointFailure('数据目录正被其他任务占用，已停止连接内核。', generation: generation);
    }
    if (_livenessLockRaw == rawLock && _livenessAlive == false) {
      return _goOffline(generation: generation);
    }

    int? port;
    try {
      final rawPort =
          await File(p.join(dataDir, 'server-port.txt')).readAsString();
      port = _parsePort(rawPort);
    } on FileSystemException {
      port = null;
    }

    if (port != null) {
      final healthPid = await _probeHealth(port);
      if (healthPid != null) {
        if (healthPid != lock.pid) {
          if (await _lockHolderAlive(rawLock, lock.pid) == false) {
            return _goOffline(generation: generation);
          }
          _endpointFailure('端口对应的是另一套鲸鲸服务，已停止连接。', generation: generation);
        }
        if (_transportGeneration != generation) return null;
        _baseUrl = 'http://127.0.0.1:$port';
        _verifiedPort = port;
        _livenessLockRaw = null;
        _livenessAlive = null;
        _livenessCheckedAt = null;
        _isOffline = false;
        _endpointVerified = true;
        return _baseUrl;
      }
      if (await _lockHolderAlive(rawLock, lock.pid) == false) {
        return _goOffline(generation: generation);
      }
      _endpointFailure('内核健康校验失败，已停止连接以避免误触其他服务。', generation: generation);
    }

    if (await _lockHolderAlive(rawLock, lock.pid) == false) {
      return _goOffline(generation: generation);
    }
    _endpointFailure('内核端口文件缺失或无效，已停止连接。', generation: generation);
  }

  _DataLock? _parseDataLock(String raw) {
    Object? value;
    try {
      value = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (value is! Map) return null;
    final rawPid = value['pid'];
    if (rawPid is! int || rawPid <= 0 || rawPid > 0x7fffffff) {
      return null;
    }
    final purpose = value['purpose'];
    if (purpose is! String) return null;
    if (value.containsKey('version') && value['version'] != 1) return null;
    final host = value['host'];
    if (host != null) {
      if (host is! String ||
          host.isEmpty ||
          host.toLowerCase() != Platform.localHostname.toLowerCase()) {
        return null;
      }
    }
    final token = value['token'];
    if (token != null && (token is! String || token.length < 8)) return null;
    final startedAt = value['startedAt'];
    if (startedAt != null && (startedAt is! num || !startedAt.isFinite)) {
      return null;
    }
    return _DataLock(pid: rawPid, purpose: purpose);
  }

  int? _parsePort(String raw) {
    final text = raw.trim();
    if (text.isEmpty || !RegExp(r'^[0-9]+$').hasMatch(text)) return null;
    final port = int.tryParse(text);
    if (port == null || port < 1 || port > 65535) return null;
    return port;
  }

  Future<int?> _probeHealth(int port) async {
    final request = http.Request(
      'GET',
      Uri.parse('http://127.0.0.1:$port/healthz'),
    )
      ..followRedirects = false
      ..headers['Accept'] = 'application/json';
    try {
      final streamed =
          await _client.send(request).timeout(const Duration(seconds: 3));
      final response = await http.Response.fromStream(streamed)
          .timeout(const Duration(seconds: 3));
      if (response.statusCode != 200) return null;
      final value = jsonDecode(response.body);
      if (value is! Map) return null;
      if (value['ok'] != true ||
          value['up'] != true ||
          value['service'] != 'whale-girl') {
        return null;
      }
      final rawPid = value['pid'];
      if (rawPid is! int || rawPid <= 0 || rawPid > 0x7fffffff) {
        return null;
      }
      return rawPid;
    } catch (_) {
      return null;
    }
  }

  Future<bool?> _isProcessAlive(int processId) async {
    if (processId <= 0) return false;
    if (processId == pid) return true;
    if (Platform.isWindows) {
      try {
        final result = await Process.run(
          'tasklist',
          <String>['/FI', 'PID eq $processId', '/FO', 'CSV', '/NH'],
          runInShell: false,
        ).timeout(const Duration(seconds: 3));
        final output = '${result.stdout}'.trim();
        final error = '${result.stderr}'.trim();
        if (result.exitCode != 0 || error.isNotEmpty) return null;
        if (RegExp('^"[^"]*","$processId",', multiLine: true)
            .hasMatch(output)) {
          return true;
        }
        if (output.isEmpty) return null;
        final lower = output.toLowerCase();
        if (lower.contains('error') ||
            lower.contains('denied') ||
            output.contains('错误') ||
            output.contains('拒绝')) {
          return null;
        }
        return false;
      } catch (_) {
        return null;
      }
    }
    if (Platform.isLinux) {
      try {
        return await Directory('/proc/$processId').exists();
      } on FileSystemException {
        return null;
      }
    }
    return null;
  }

  Future<bool?> _lockHolderAlive(String rawLock, int lockPid) async {
    final now = DateTime.now();
    if (_livenessLockRaw == rawLock && _livenessAlive != null) {
      if (_livenessAlive == false) return false;
      final checked = _livenessCheckedAt;
      if (checked != null && now.difference(checked) < _livenessCacheFor) {
        return _livenessAlive;
      }
    }
    final alive = await _isProcessAlive(lockPid);
    _livenessLockRaw = rawLock;
    _livenessAlive = alive;
    _livenessCheckedAt = now;
    return alive;
  }

  static const timeoutText = '内核没响应（可能正在整理图库），等几秒再试；别重复上传。';
  static const refusedText = '内核没在运行（连接被拒绝）。先点顶栏「启动」，或者直接在分类文件夹里拖图片。';

  Future<LauncherApiResult> get(
    String path, {
    int timeoutSeconds = 10,
  }) {
    return _requestJson(
      'GET',
      path,
      timeout: Duration(seconds: timeoutSeconds),
      write: false,
    );
  }

  Future<LauncherApiResult> post(
    String path,
    Object? body, {
    int? timeoutSeconds,
  }) {
    // 内核允许微信账号扫描运行 30 秒，另外留出返回结果的时间。
    final scanning = path == '/api/wechat/accounts/refresh';
    final seconds = timeoutSeconds ?? (scanning ? 35 : 10);
    return _requestJson(
      'POST',
      path,
      body: body,
      timeout: Duration(seconds: seconds),
      write: true,
      scanning: scanning,
    );
  }

  Future<LauncherApiResult> _requestJson(
    String method,
    String path, {
    Object? body,
    required Duration timeout,
    required bool write,
    bool scanning = false,
    _JsonSource? source,
  }) async {
    final transport = await _prepareTransport();
    if (transport.kind == _LocalTransport.offline) {
      if (transport.generation != _transportGeneration) {
        throw const LauncherApiException(
          '连接方式已切换，请重试。',
          code: 'refused',
        );
      }
      source?.online = false;
      return _offline(
        path,
        body,
        write,
        generation: transport.generation,
      );
    }
    final session = transport.session;
    final ipc = session != null;
    try {
      if (session != null && path != '/api/status') {
        await _ensureIpcVerified(session);
      }
      final request = http.Request(method, _uriFor(path, null, ipc: ipc))
        ..headers['Accept'] = 'application/json';
      if (write) {
        request.headers['Content-Type'] = 'application/json; charset=utf-8';
        request.body = jsonEncode(body);
      }
      final response = await _sendRequest(request, timeout, session: session);
      final result = _decode(response);
      source?.online = true;
      if (session != null) {
        _recordIpcResponse(session, path: path, result: result);
      } else {
        _markHttpSuccess(transport.generation);
      }
      return result;
    } on TimeoutException {
      if (session != null) _markIpcFailure(session);
      if (scanning) {
        throw const LauncherApiException(
          '扫描微信账号超时，请确认微信已登录后再刷新。',
          code: 'timeout',
        );
      }
      throw const LauncherApiException(timeoutText, code: 'timeout');
    } on SocketException {
      source?.online = false;
      return _afterTransportFailure(path, body, write, transport: transport);
    } on http.ClientException {
      source?.online = false;
      return _afterTransportFailure(path, body, write, transport: transport);
    } on FileSystemException {
      source?.online = false;
      return _afterTransportFailure(path, body, write, transport: transport);
    }
  }

  void _recordIpcResponse(
    _IpcSession session, {
    required String path,
    required LauncherApiResult result,
  }) {
    if (path == '/api/status') {
      if (result.ok) {
        _verifyIpcStatusPid(session, result.data);
        session.verified = true;
      }
    } else {
      session.verified = true;
    }
    if (!identical(_ipcSession, session)) return;
    _isOffline = false;
    if (path != '/api/status' || result.ok) {
      _endpointVerified = true;
    }
  }

  void _markIpcFailure(_IpcSession session) {
    session.verified = false;
    if (!identical(_ipcSession, session)) return;
    _endpointVerified = false;
    _isOffline = false;
  }

  void _markHttpSuccess(int generation) {
    if (generation != _transportGeneration) return;
    _endpointVerified = true;
    _isOffline = false;
  }

  Future<http.Response> _sendRequest(
    http.BaseRequest request,
    Duration timeout, {
    _IpcSession? session,
  }) async {
    final watch = Stopwatch()..start();
    final http.StreamedResponse streamed;
    if (session != null) {
      if (session.closed || session.retired) {
        throw http.ClientException('本地连接已关闭。', request.url);
      }
      streamed = await session.send(request, timeout);
    } else {
      streamed = await _client.send(request).timeout(timeout);
    }
    final remaining = timeout - watch.elapsed;
    if (remaining <= Duration.zero) {
      unawaited(streamed.stream.listen(null).cancel());
      throw TimeoutException('request timed out', timeout);
    }
    return http.Response.fromStream(streamed).timeout(remaining);
  }

  Future<void> _ensureIpcVerified(_IpcSession session) async {
    if (session.verified) return;
    if (session.rejected) {
      throw const LauncherApiException(
        '本地连接的内核进程不匹配，已停止请求。',
        code: 'endpoint',
      );
    }
    final request = http.Request('GET', _uriFor('/api/status', null, ipc: true))
      ..headers['Accept'] = 'application/json';
    http.Response response;
    try {
      response = await _sendRequest(
        request,
        const Duration(seconds: 3),
        session: session,
      );
    } on TimeoutException {
      _markIpcFailure(session);
      throw const LauncherApiException(timeoutText, code: 'timeout');
    } on SocketException {
      _markIpcFailure(session);
      throw const LauncherApiException(refusedText, code: 'refused');
    } on http.ClientException {
      _markIpcFailure(session);
      throw const LauncherApiException(refusedText, code: 'refused');
    } on FileSystemException {
      _markIpcFailure(session);
      throw const LauncherApiException(refusedText, code: 'refused');
    }
    final result = _decode(response);
    if (!result.ok) {
      _markIpcFailure(session);
      throw LauncherApiException(
        result.error ?? '本地连接状态校验失败。',
        code: 'endpoint',
      );
    }
    _verifyIpcStatusPid(session, result.data);
    session.verified = true;
    if (identical(_ipcSession, session)) {
      _endpointVerified = true;
      _isOffline = false;
    }
  }

  void _verifyIpcStatusPid(
    _IpcSession session,
    Map<String, dynamic> data,
  ) {
    final rawPid = data['pid'];
    final pidValue =
        rawPid is num && rawPid == rawPid.truncate() ? rawPid.toInt() : 0;
    if (pidValue <= 0 || pidValue != session.pid) {
      session.rejected = true;
      session.verified = false;
      if (identical(_ipcSession, session)) {
        _endpointVerified = false;
        _isOffline = false;
      }
      throw const LauncherApiException(
        '本地连接的内核进程不匹配，已停止连接。',
        code: 'endpoint',
      );
    }
  }

  Future<Uint8List> getBytes(
    String path, {
    Map<String, String>? queryParameters,
    int timeoutSeconds = 10,
  }) async {
    final transport = await _prepareTransport();
    if (transport.kind == _LocalTransport.offline) {
      if (transport.generation != _transportGeneration) {
        throw const LauncherApiException(
          '连接方式已切换，请重试。',
          code: 'refused',
        );
      }
      _goOffline(generation: transport.generation);
      throw const LauncherApiException(refusedText, code: 'refused');
    }
    final session = transport.session;
    try {
      if (session != null) await _ensureIpcVerified(session);
      final request = http.Request(
        'GET',
        _uriFor(path, queryParameters, ipc: session != null),
      )..headers['Accept'] = '*/*';
      final response = await _sendRequest(
        request,
        Duration(seconds: timeoutSeconds),
        session: session,
      );
      if (session != null) {
        session.verified = true;
        if (identical(_ipcSession, session)) {
          _endpointVerified = true;
          _isOffline = false;
        }
      } else {
        _markHttpSuccess(transport.generation);
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw LauncherApiException(
          '图片加载失败（HTTP ${response.statusCode}）。',
          code: 'http',
        );
      }
      return response.bodyBytes;
    } on TimeoutException {
      if (session != null) {
        _markIpcFailure(session);
      } else if (transport.generation == _transportGeneration) {
        _endpointVerified = false;
        _isOffline = false;
      }
      throw const LauncherApiException(timeoutText, code: 'timeout');
    } on SocketException {
      throw _afterBinaryTransportFailure(transport);
    } on http.ClientException {
      throw _afterBinaryTransportFailure(transport);
    } on FileSystemException {
      throw _afterBinaryTransportFailure(transport);
    }
  }

  LauncherApiException _afterBinaryTransportFailure(
    _PreparedTransport transport,
  ) {
    final session = transport.session;
    if (session != null) {
      session.verified = false;
      if (identical(_ipcSession, session)) {
        _endpointVerified = false;
        _isOffline = false;
      }
    } else if (transport.generation == _transportGeneration) {
      _endpointVerified = false;
    }
    return const LauncherApiException(refusedText, code: 'refused');
  }

  Future<LauncherApiResult> _afterTransportFailure(
    String path,
    Object? body,
    bool write, {
    required _PreparedTransport transport,
  }) async {
    final session = transport.session;
    if (session != null) {
      session.verified = false;
      if (!identical(_ipcSession, session)) {
        throw const LauncherApiException(refusedText, code: 'refused');
      }
      _endpointVerified = false;
      _isOffline = false;
      if (write || localIpcResolver != null) {
        throw const LauncherApiException(refusedText, code: 'refused');
      }
      if (_usesWindowsDiscovery) {
        final generation = _transportGeneration;
        final decision = await _checkIpcDataLock(
          session,
          afterConnectFailure: true,
          generation: generation,
        );
        if (!identical(_ipcSession, session) ||
            _transportGeneration != generation) {
          throw const LauncherApiException(refusedText, code: 'refused');
        }
        if (decision == _IpcDataLockDecision.offline) {
          return _offline(
            path,
            null,
            false,
            generation: generation,
          );
        }
      }
      throw const LauncherApiException(refusedText, code: 'refused');
    }
    if (transport.generation != _transportGeneration) {
      throw const LauncherApiException(refusedText, code: 'refused');
    }
    _endpointVerified = false;
    if (!_usesWindowsDiscovery) {
      return _offline(
        path,
        body,
        write,
        generation: transport.generation,
      );
    }
    if (write) {
      throw const LauncherApiException(refusedText, code: 'refused');
    }
    final nextBase = await _resolveEndpoint();
    if (transport.generation != _transportGeneration) {
      throw const LauncherApiException(refusedText, code: 'refused');
    }
    if (nextBase == null) {
      return _offline(
        path,
        null,
        false,
        generation: transport.generation,
      );
    }
    throw const LauncherApiException(refusedText, code: 'refused');
  }

  LauncherApiResult _decode(http.Response response) {
    Map<String, dynamic> json = <String, dynamic>{};
    final body = response.body;
    if (body.trim().isNotEmpty) {
      try {
        final value = jsonDecode(body);
        if (value is Map<String, dynamic>) json = value;
      } catch (_) {
        return LauncherApiResult(
          ok: false,
          data: json,
          error: '内核返回了无法读取的 JSON（HTTP ${response.statusCode}）。',
        );
      }
    }
    final topError = json['error'];
    final probe = json['probe'];
    var error = topError is String ? topError : '';
    if (error.isEmpty && probe is Map<String, dynamic>) {
      final message = probe['message'];
      final detail = probe['detail'];
      if (message is String) error = message;
      if (detail is String && detail.isNotEmpty) {
        error = error.isEmpty ? detail : '$error：$detail';
      }
    }
    final ok = response.statusCode >= 200 &&
        response.statusCode < 300 &&
        json['ok'] == true;
    if (error.isEmpty && !ok) {
      error = '请求失败（HTTP ${response.statusCode}）。';
    }
    return LauncherApiResult(
        ok: ok, data: json, error: error.isEmpty ? null : error);
  }

  Future<Map<String, dynamic>> config({int timeoutSeconds = 8}) async {
    final result = await get('/api/config', timeoutSeconds: timeoutSeconds);
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> patchConfig(
    Map<String, dynamic> patch, {
    int timeoutSeconds = 10,
  }) async {
    final result = await post(
      '/api/config',
      <String, dynamic>{'patch': patch},
      timeoutSeconds: timeoutSeconds,
    );
    _throwIfFailed(result);
    return result.data;
  }

  Future<LauncherRuntimeSnapshot> status() async {
    try {
      final result = await get('/api/status', timeoutSeconds: 3);
      if (!result.ok) {
        return LauncherRuntimeSnapshot(
          error: result.error ?? '',
          nodeUp: false,
          port: _fallbackPort,
        );
      }
      return LauncherRuntimeSnapshot.fromJson(
        result.data,
        fallbackPort: _fallbackPort,
      );
    } on LauncherApiException catch (error) {
      return LauncherRuntimeSnapshot(
        error: error.message,
        port: _fallbackPort,
      );
    }
  }

  Future<List<Map<String, dynamic>>> recent({int limit = 10}) async {
    final result = await get('/api/recent?limit=$limit', timeoutSeconds: 3);
    _throwIfFailed(result);
    return _listFrom(result.data, const ['items', 'recent']);
  }

  Future<List<Map<String, dynamic>>> accounts() async {
    final result = await get('/api/wechat/accounts', timeoutSeconds: 25);
    _throwIfFailed(result);
    return _listFrom(result.data, const ['accounts', 'items']);
  }

  Future<List<Map<String, dynamic>>> contacts() async {
    final result = await get('/api/wechat/contacts', timeoutSeconds: 20);
    _throwIfFailed(result);
    return _listFrom(result.data, const ['contacts', 'items', 'friends']);
  }

  Future<List<Map<String, dynamic>>> reminders() async {
    final result = await get('/api/reminders', timeoutSeconds: 8);
    _throwIfFailed(result);
    return _listFrom(result.data, const ['reminders', 'items']);
  }

  Future<Map<String, dynamic>> personPresets() async {
    final result = await get('/api/persona/presets');
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> pluginsStatus() async {
    final result = await get('/api/plugins/status');
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> momentsLatest() async {
    final result = await get('/api/moments/latest', timeoutSeconds: 12);
    _throwIfFailed(result);
    return result.data;
  }

  Future<LauncherStickerStatus> stickersStatus() async {
    final source = _JsonSource();
    final result = await _requestJson(
      'GET',
      '/api/stickers/status',
      timeout: const Duration(seconds: 8),
      write: false,
      source: source,
    );
    _throwIfFailed(result);
    return LauncherStickerStatus(
      data: result.data,
      online: source.online ?? false,
    );
  }

  Future<Map<String, dynamic>> settings({int timeoutSeconds = 8}) async {
    final result = await get('/api/settings', timeoutSeconds: timeoutSeconds);
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> saveSettings(
    Map<String, dynamic> settings, {
    int timeoutSeconds = 12,
  }) async {
    final result = await post(
      '/api/settings',
      settings,
      timeoutSeconds: timeoutSeconds,
    );
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> testSettings({
    Map<String, dynamic> body = const <String, dynamic>{},
  }) async {
    final result = await post(
      '/api/settings/test',
      body,
      timeoutSeconds: 60,
    );
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> testService(
    String kind,
    Map<String, dynamic> body,
  ) async {
    final result = await post(
      '/api/settings/test-service',
      <String, dynamic>{'kind': kind, ...body},
      timeoutSeconds: 60,
    );
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> testVision(
    Map<String, dynamic> body,
  ) async {
    final result = await post(
      '/api/vision/test',
      body,
      timeoutSeconds: 60,
    );
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> clearSecrets(List<String> paths) async {
    final result = await post(
      '/api/config/clear-secrets',
      <String, dynamic>{'paths': paths},
      timeoutSeconds: 12,
    );
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> resetConfig(List<String> paths) async {
    final result = await post(
      '/api/config/reset',
      <String, dynamic>{'paths': paths},
      timeoutSeconds: 12,
    );
    _throwIfFailed(result);
    return result.data;
  }

  List<Map<String, dynamic>> _listFrom(
    Map<String, dynamic> data,
    List<String> keys,
  ) {
    for (final key in keys) {
      final value = data[key];
      if (value is List) {
        return value
            .whereType<Map<String, dynamic>>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList(growable: false);
      }
    }
    return const <Map<String, dynamic>>[];
  }

  void _throwIfFailed(LauncherApiResult result) {
    if (!result.ok) {
      throw LauncherApiException(result.error ?? '请求失败。');
    }
  }

  void close() {
    _dropIpcSession();
    _client.close();
  }
}

class _DataLock {
  const _DataLock({required this.pid, required this.purpose});

  final int pid;
  final String purpose;
}

class _IpcSession {
  _IpcSession({
    required this.client,
    required Future<http.StreamedResponse> Function(
      http.BaseRequest request,
      Duration timeout,
    ) sendWithTimeout,
    required this.path,
    required this.key,
    required this.pid,
  }) : _sendWithTimeout = sendWithTimeout;

  final http.Client client;
  final Future<http.StreamedResponse> Function(
    http.BaseRequest request,
    Duration timeout,
  ) _sendWithTimeout;
  final String path;
  final String key;
  final int pid;
  bool verified = false;
  bool rejected = false;
  bool retired = false;
  bool closed = false;
  int _active = 0;

  Future<http.StreamedResponse> send(
    http.BaseRequest request,
    Duration timeout,
  ) async {
    if (retired || closed) {
      throw http.ClientException('本地连接已切换。', request.url);
    }
    _active++;
    try {
      final response = await _sendWithTimeout(request, timeout);
      var released = false;
      void release() {
        if (released) return;
        released = true;
        _active--;
        if (retired && _active == 0) _forceClose();
      }

      Stream<List<int>> tracked() async* {
        try {
          yield* response.stream;
        } finally {
          release();
        }
      }

      return http.StreamedResponse(
        tracked(),
        response.statusCode,
        contentLength: response.contentLength,
        request: request,
        headers: response.headers,
        isRedirect: response.isRedirect,
        persistentConnection: false,
        reasonPhrase: response.reasonPhrase,
      );
    } catch (_) {
      _active--;
      if (retired && _active == 0) _forceClose();
      rethrow;
    }
  }

  void retire() {
    retired = true;
    if (_active == 0) _forceClose();
  }

  void close() {
    retired = true;
    _forceClose();
  }

  void _forceClose() {
    if (closed) return;
    closed = true;
    client.close();
  }
}

class _PreparedTransport {
  const _PreparedTransport({
    required this.kind,
    required this.generation,
    this.session,
  });

  final _LocalTransport kind;
  final int generation;
  final _IpcSession? session;
}

enum _LocalTransport { http, ipc, offline }

enum _IpcDataLockDecision { useIpc, offline }
