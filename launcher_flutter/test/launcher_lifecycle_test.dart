import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/platform/desktop_endpoint.dart';
import 'package:whale_launcher/platform/host_control.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/platform/linux_host_platform.dart';
import 'package:whale_launcher/platform/macos_host_platform.dart';
import 'package:whale_launcher/platform/windows_host_platform.dart';

class _FakeStdin implements IOSink {
  _FakeStdin({required this.label, required this.onEvent});

  final String label;
  final void Function(String event) onEvent;
  final List<String> writes = <String>[];
  final Completer<void> _done = Completer<void>();
  bool closed = false;

  @override
  void write(Object? object) {
    final text = '$object';
    writes.add(text);
    onEvent('$label.stdin:${text.trim()}');
  }

  @override
  void writeln([Object? object = '']) {
    final text = '${object ?? ''}\n';
    writes.add(text);
    onEvent('$label.stdin:${text.trim()}');
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {
    closed = true;
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Future<void> get done => _done.future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeProcess implements Process {
  _FakeProcess({
    required this.label,
    this.pidValue = 42000,
    this.exitOnShutdown = false,
    this.onEvent,
  });

  final String label;
  final int pidValue;
  final bool exitOnShutdown;
  final void Function(String event)? onEvent;
  bool allowPid = true;
  final List<ProcessSignal> kills = <ProcessSignal>[];
  final Completer<int> _exit = Completer<int>();
  late final _FakeStdin stdinSink = _FakeStdin(
    label: label,
    onEvent: (event) {
      onEvent?.call(event);
      if (exitOnShutdown &&
          event.endsWith('stdin:shutdown') &&
          !_exit.isCompleted) {
        _exit.complete(0);
      }
    },
  );

  @override
  int get pid {
    if (!allowPid) {
      throw StateError('pid must not be accessed while stopping');
    }
    return pidValue;
  }

  @override
  Future<int> get exitCode => _exit.future;

  @override
  IOSink get stdin => stdinSink;

  @override
  Stream<List<int>> get stdout => const Stream<List<int>>.empty();

  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    kills.add(signal);
    onEvent?.call('$label.kill');
    if (!_exit.isCompleted) _exit.complete(-9);
    return true;
  }

  void exitWith(int code) {
    if (!_exit.isCompleted) _exit.complete(code);
  }

  bool get exited => _exit.isCompleted;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StandardHost extends HostControl {
  _StandardHost() : super(Directory.systemTemp.path);

  @override
  Future<Map<String, dynamic>> load() async => {'standardUser': true};
}

class _LifecyclePlatform extends LauncherPlatform {
  final _host = _StandardHost();
  @override
  HostControl get hostControl => _host;

  _LifecyclePlatform({
    required this.createKernel,
    this.createBridge,
    this.desktopIpc = false,
    String? root,
  }) : super(root ?? Directory.systemTemp.path,
            hostPlatform: WindowsHostPlatform());

  final _FakeProcess Function(int index) createKernel;
  final _FakeProcess Function(int index)? createBridge;
  final bool desktopIpc;
  final List<_FakeProcess> kernels = <_FakeProcess>[];
  final List<_FakeProcess> bridges = <_FakeProcess>[];
  final List<DesktopEndpoint> endpoints = <DesktopEndpoint>[];

  @override
  Future<Map<String, dynamic>> memoryUpgradeStatus() async =>
      <String, dynamic>{'ok': true, 'status': 'idle'};

  @override
  Future<LauncherProcessInfo> startKernel() async {
    final process = createKernel(kernels.length);
    kernels.add(process);
    final endpoint =
        desktopIpc ? DesktopEndpoint.windows(pid: process.pidValue) : null;
    if (endpoint != null) endpoints.add(endpoint);
    return LauncherProcessInfo(
      process: process,
      label: 'kernel',
      desktopEndpoint: endpoint,
    );
  }

  @override
  Future<LauncherProcessInfo> startBridge() async {
    final factory = createBridge;
    if (factory == null) throw StateError('unexpected bridge start');
    final process = factory(bridges.length);
    bridges.add(process);
    return LauncherProcessInfo(process: process, label: 'bridge');
  }

  @override
  Future<void> clearDesktopEndpoint([DesktopEndpoint? endpoint]) async {
    endpoints.removeWhere(
      (item) => endpoint == null || identical(item, endpoint),
    );
    await super.clearDesktopEndpoint(endpoint);
  }
}

class _LifecycleApi extends LauncherApi {
  _LifecycleApi(this._status)
      : super(
          client: MockClient(
            (_) async => http.Response('{"ok":false}', 503),
          ),
        );

  final Future<LauncherRuntimeSnapshot> Function() _status;

  @override
  Future<LauncherRuntimeSnapshot> status() => _status();
}

class _Launch {
  _Launch({
    required this.executable,
    required this.arguments,
    required this.environment,
    required this.workingDirectory,
  });

  final String executable;
  final List<String> arguments;
  final Map<String, String>? environment;
  final String? workingDirectory;
}

class _CapturePlatform extends LauncherPlatform {
  // The synthetic OS flags must also select the matching host adapter.
  // ignore: use_super_parameters
  _CapturePlatform(
    String rootDirectory, {
    Map<String, String>? environment,
    bool windows = true,
    bool macos = false,
  })  : windows = windows,
        macos = macos,
        super(
          rootDirectory,
          environment: environment,
          hostPlatform: windows
              ? WindowsHostPlatform()
              : macos
                  ? MacOSHostPlatform()
                  : LinuxHostPlatform(),
        );

  final List<_Launch> launches = <_Launch>[];
  final bool windows;
  final bool macos;

  @override
  bool get isWindows => windows;

  @override
  bool get isLinux => false;

  @override
  bool get isMacOS => macos;

  @override
  Future<Process> spawnProcess(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
    String? workingDirectory,
    bool runInShell = false,
  }) async {
    launches.add(_Launch(
      executable: executable,
      arguments: List<String>.from(arguments),
      environment:
          environment == null ? null : Map<String, String>.from(environment),
      workingDirectory: workingDirectory,
    ));
    return _FakeProcess(
      label: 'spawn-${launches.length}',
      pidValue: 42000 + launches.length - 1,
    );
  }
}

Future<Directory> _createLifecycleRoot() async {
  final root = await Directory.systemTemp.createTemp('wg-lifecycle-ipc-');
  addTearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });
  await File(p.join(root.path, 'server.js')).writeAsString('');
  await Directory(p.join(root.path, 'bridge')).create(recursive: true);
  await File(p.join(root.path, 'bridge', '__main__.py')).writeAsString('');
  await Directory(p.join(root.path, 'bridge_linux')).create(recursive: true);
  await File(p.join(root.path, 'bridge_linux', '__main__.py'))
      .writeAsString('');
  return root;
}

Future<void> _settle(WidgetTester tester, Future<void> future) async {
  var done = false;
  Object? error;
  StackTrace? stackTrace;
  unawaited(future.then(
    (_) => done = true,
    onError: (Object value, StackTrace trace) {
      error = value;
      stackTrace = trace;
      done = true;
    },
  ));
  for (var index = 0; index < 100 && !done; index++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  if (error != null) {
    Error.throwWithStackTrace(error!, stackTrace!);
  }
  if (!done) throw StateError('lifecycle operation did not settle');
  await future;
}

void _expectDesktopEnvironmentAbsent(Map<String, String>? environment) {
  expect(environment, isNotNull);
  expect(environment!.containsKey(DesktopEndpoint.pipeEnvironment), isFalse);
  expect(environment.containsKey(DesktopEndpoint.keyEnvironment), isFalse);
  expect(environment.containsKey(DesktopEndpoint.pidEnvironment), isFalse);
}

void main() {
  testWidgets('first start waits for real readiness before starting bridge',
      (tester) async {
    var ready = false;
    final kernel = _FakeProcess(label: 'kernel');
    final bridge = _FakeProcess(label: 'bridge');
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (_) => bridge,
    );
    final api = _LifecycleApi(() async => ready
        ? const LauncherRuntimeSnapshot(
            nodeUp: true,
            nodeReady: true,
            kernelPid: 42000,
          )
        : const LauncherRuntimeSnapshot());
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    expect(platform.kernels, hasLength(1));
    expect(platform.bridges, isEmpty,
        reason: 'bridge must wait for kernel readiness');

    ready = true;
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    await starting;

    expect(controller.snapshot.nodeReady, isTrue);
    expect(controller.snapshot.ownedNode, isTrue);
    expect(controller.snapshot.kernelPid, 42000);
    expect(platform.bridges, hasLength(1));
  });

  testWidgets('reconnect waits for a ready kernel instead of stale nodeUp',
      (tester) async {
    var ready = false;
    final bridge = _FakeProcess(label: 'bridge');
    final platform = _LifecyclePlatform(
      createKernel: (_) => throw StateError('must not create a kernel'),
      createBridge: (_) => bridge,
    );
    final api = _LifecycleApi(() async => ready
        ? const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: true)
        : const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: false));
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    await controller.refreshStatus();
    expect(controller.snapshot.externalNode, isTrue);
    expect(controller.snapshot.nodeReady, isFalse);

    final starting = controller.startAll();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    expect(platform.kernels, isEmpty);
    expect(platform.bridges, isEmpty);

    ready = true;
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    await starting;
    expect(platform.bridges, hasLength(1));
  });

  testWidgets(
      'early owned-kernel exit is reported without creating a duplicate',
      (tester) async {
    final kernel = _FakeProcess(label: 'kernel');
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (_) => throw StateError('bridge must not start'),
    );
    final api = _LifecycleApi(() async => const LauncherRuntimeSnapshot());
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    expect(platform.kernels, hasLength(1));
    kernel.exitWith(7);
    await tester.pump(const Duration(milliseconds: 1100));
    await tester.pump();
    await starting;

    expect(platform.kernels, hasLength(1));
    expect(platform.bridges, isEmpty);
    expect(controller.kernelOwned, isFalse);
    expect(controller.statusText, contains('退出'));
  });

  testWidgets(
      'kernel readiness timeout is bounded and creates only one process',
      (tester) async {
    final kernel = _FakeProcess(label: 'kernel');
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (_) => throw StateError('bridge must not start'),
    );
    final api = _LifecycleApi(() async => const LauncherRuntimeSnapshot());
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    for (var i = 0; i < 45; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pump();
    await starting;

    expect(platform.kernels, hasLength(1));
    expect(platform.bridges, isEmpty);
    expect(kernel.kills, isNotEmpty);
    expect(controller.kernelOwned, isFalse);
    expect(controller.statusText, contains('超时'));
  });

  testWidgets('manual launches clear PAUSED, automatic recovery respects it',
      (tester) async {
    final root = Directory.systemTemp.createTempSync('whale-pause-');
    addTearDown(() => root.deleteSync(recursive: true));
    final platform = _LifecyclePlatform(
      root: root.path,
      createKernel: (_) => _FakeProcess(label: 'kernel', exitOnShutdown: true),
      createBridge: (index) => _FakeProcess(label: 'bridge$index'),
    );
    final api = _LifecycleApi(() async => platform.kernels.isEmpty
        ? const LauncherRuntimeSnapshot()
        : const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: true));
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);
    final paused = File(p.join(platform.dataDirectory, 'PAUSED'));
    paused.parent.createSync(recursive: true);
    paused.writeAsStringSync('stop');
    await _settle(tester, controller.startAll());
    expect(paused.existsSync(), isFalse);
    paused.writeAsStringSync('stop');
    platform.bridges.single.exitWith(7);
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(paused.existsSync(), isTrue);
    expect(platform.bridges, hasLength(1));
    await _settle(tester, controller.restartBridge());
    expect(paused.existsSync(), isFalse);
    platform.bridges.last.exitWith(7);
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(platform.bridges, hasLength(3));
    await _settle(tester, controller.stopAll());
  });

  testWidgets('restart keeps kernel and IPC when save is not confirmed',
      (tester) async {
    final kernel = _FakeProcess(label: 'kernel', pidValue: 42101);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (_) => _FakeProcess(label: 'bridge'),
      desktopIpc: true,
    );
    final api = _LifecycleApi(() async {
      final up = platform.kernels.isNotEmpty && !kernel.exited;
      return LauncherRuntimeSnapshot(
        nodeUp: up,
        nodeReady: up,
        kernelPid: up ? kernel.pidValue : 0,
      );
    });
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);
    await _settle(tester, controller.startAll());
    final endpoint = platform.endpoints.single;
    final restart = controller.restartAll();
    await tester.pump();
    for (var i = 0; i < 17; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await restart;
    expect(kernel.kills, isEmpty);
    expect(kernel.stdinSink.closed, isFalse);
    expect(platform.kernels, hasLength(1));
    expect(platform.bridges, hasLength(1));
    expect(platform.endpoints.single, same(endpoint));
    expect(controller.kernelOwned, isTrue);
    expect(controller.statusText, contains('保存'));
    await _settle(tester, controller.stopAll(force: true));
    expect(kernel.kills, isNotEmpty);
  });

  testWidgets('local script can stop only the exact owned desktop kernel',
      (tester) async {
    final kernel =
        _FakeProcess(label: 'kernel', pidValue: 42105, exitOnShutdown: true);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (_) => _FakeProcess(label: 'bridge'),
      desktopIpc: true,
    );
    final api = _LifecycleApi(() async {
      final up = platform.kernels.isNotEmpty && !kernel.exited;
      return LauncherRuntimeSnapshot(
          nodeUp: up, nodeReady: up, kernelPid: up ? kernel.pidValue : 0);
    });
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);
    await _settle(tester, controller.startAll());
    final wrong =
        await controller.handlePhoneAction('stop-owned-kernel', {'pid': 42106});
    expect(wrong['ok'], isFalse);
    expect(controller.kernelOwned, isTrue);
    expect(controller.bridgeOwned, isTrue);
    final response =
        controller.handlePhoneAction('stop-owned-kernel', {'pid': 42105});
    await _settle(tester, response.then<void>((_) {}));
    expect((await response)['ok'], isTrue);
    expect((await response)['pid'], 42105);
    expect(controller.kernelOwned, isFalse);
    expect(kernel.kills, isEmpty);
    expect(platform.endpoints, isEmpty);
  });

  testWidgets('normal stop stops bridge before kernel stdin shutdown',
      (tester) async {
    final events = <String>[];
    final kernel = _FakeProcess(
      label: 'kernel',
      exitOnShutdown: true,
      onEvent: events.add,
    );
    final bridge = _FakeProcess(label: 'bridge', onEvent: events.add);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (_) => bridge,
    );
    var probes = 0;
    final api = _LifecycleApi(() async => probes++ == 0
        ? const LauncherRuntimeSnapshot()
        : const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: true));
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await starting;
    expect(platform.bridges, hasLength(1));

    kernel.allowPid = false;
    bridge.allowPid = false;
    events.clear();

    final stopping = controller.stopAll();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await stopping;

    expect(events, contains('kernel.stdin:shutdown'));
    final bridgeIndex = events.indexOf('bridge.kill');
    final kernelIndex = events.indexOf('kernel.stdin:shutdown');
    expect(bridgeIndex, isNonNegative);
    expect(kernelIndex, greaterThan(bridgeIndex));
    expect(controller.kernelOwned, isFalse);
  });

  testWidgets('exit stops bridge then shuts kernel through stdin',
      (tester) async {
    final events = <String>[];
    final kernel = _FakeProcess(
      label: 'kernel',
      exitOnShutdown: true,
      onEvent: events.add,
    );
    final bridge = _FakeProcess(label: 'bridge', onEvent: events.add);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (_) => bridge,
    );
    var probes = 0;
    final api = _LifecycleApi(() async => probes++ == 0
        ? const LauncherRuntimeSnapshot()
        : const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: true));
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await starting;

    kernel.allowPid = false;
    bridge.allowPid = false;
    events.clear();

    final exiting = controller.shutdownForExit();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await exiting;

    final bridgeIndex = events.indexOf('bridge.kill');
    final kernelIndex = events.indexOf('kernel.stdin:shutdown');
    expect(bridgeIndex, isNonNegative);
    expect(kernelIndex, greaterThan(bridgeIndex));
    expect(controller.kernelOwned, isFalse);
    expect(controller.bridgeOwned, isFalse);
  });

  testWidgets(
      'kernel shutdown timeout falls back to killing only owned process',
      (tester) async {
    final events = <String>[];
    final kernel = _FakeProcess(label: 'kernel', onEvent: events.add);
    final bridge = _FakeProcess(label: 'bridge', onEvent: events.add);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (_) => bridge,
    );
    var probes = 0;
    final api = _LifecycleApi(() async => probes++ == 0
        ? const LauncherRuntimeSnapshot()
        : const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: true));
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await starting;

    kernel.allowPid = false;
    bridge.allowPid = false;
    events.clear();

    final exiting = controller.shutdownForExit();
    await tester.pump();
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pump();
    await exiting;

    expect(events, contains('kernel.stdin:shutdown'));
    expect(events, contains('kernel.kill'));
    expect(
      events.indexOf('kernel.kill'),
      greaterThan(events.indexOf('kernel.stdin:shutdown')),
    );
    expect(controller.kernelOwned, isFalse);
  });

  testWidgets('stopping leaves an external kernel untouched', (tester) async {
    final platform = _LifecyclePlatform(
      createKernel: (_) => throw StateError('must not create a kernel'),
    );
    final api = _LifecycleApi(
      () async => const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: true),
    );
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    await controller.refreshStatus();
    expect(controller.snapshot.externalNode, isTrue);
    expect(controller.snapshot.ownedNode, isFalse);

    await controller.stopAll(force: true);
    expect(platform.kernels, isEmpty);
    expect(controller.snapshot.externalNode, isTrue);
    expect(controller.snapshot.nodeReady, isTrue);

    await controller.shutdownForExit();
    expect(platform.kernels, isEmpty);
  });

  test(
      'windows launches use desktop pipes, lifecycle env, absolute scripts, and data dir',
      () async {
    final root = await _createLifecycleRoot();

    final customData = p.join(root.path, 'isolated-data');
    final platform = _CapturePlatform(
      root.path,
      environment: <String, String>{
        'WHALE_DATA_HOME': customData,
        'WHALE_CONFIG_HOME': p.join(root.path, 'isolated-config'),
      },
    );
    expect(platform.dataDirectory, customData);
    expect(
      _CapturePlatform(root.path, environment: const <String, String>{})
          .dataDirectory,
      p.join(root.path, 'data'),
    );

    final kernelInfo = await platform.startKernel();
    final endpoint = platform.desktopEndpoint;
    expect(endpoint, isNotNull);
    expect(kernelInfo.desktopEndpoint, same(endpoint));
    expect(
      endpoint!.path,
      matches(RegExp(r'^\\\\\.\\pipe\\whale-[0-9a-f]{32}$')),
    );
    expect(endpoint.key, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(endpoint.pid, 42000);
    await platform.startBridge();
    expect(platform.launches, hasLength(2));

    final kernel = platform.launches[0];
    final kernelScript =
        p.normalize(p.absolute(p.join(root.path, 'server.js')));
    expect(kernel.arguments.first, kernelScript);
    expect(kernel.arguments, contains('--desktop-pipe'));
    expect(kernel.arguments, isNot(contains('--desktop-ipc')));
    expect(kernel.arguments, isNot(contains('--desktop-port-fallback')));
    expect(kernel.arguments.join(' '), isNot(contains(endpoint.path)));
    expect(kernel.arguments.join(' '), isNot(contains(endpoint.key)));
    expect(p.isAbsolute(kernel.arguments.first), isTrue);
    expect(kernel.workingDirectory, p.absolute(root.path));
    expect(kernel.environment?['WHALE_CONTROL_STDIN'], '1');
    expect(kernel.environment?['WHALE_PARENT_PID'], '$pid');
    expect(kernel.environment?[DesktopEndpoint.pipeEnvironment], endpoint.path);
    expect(kernel.environment?[DesktopEndpoint.keyEnvironment], endpoint.key);
    expect(
      kernel.environment?.containsKey(DesktopEndpoint.pidEnvironment),
      isFalse,
    );

    final bridge = platform.launches[1];
    final bridgeScript =
        p.normalize(p.absolute(p.join(root.path, 'bridge', '__main__.py')));
    expect(bridge.arguments[1], bridgeScript);
    expect(p.isAbsolute(bridge.arguments[1]), isTrue);
    expect(bridge.arguments.join(' '), isNot(contains(endpoint.path)));
    expect(bridge.arguments.join(' '), isNot(contains(endpoint.key)));
    expect(bridge.environment?['WHALE_CONTROL_STDIN'], '1');
    expect(bridge.environment?['WHALE_PARENT_PID'], '$pid');
    expect(bridge.environment?[DesktopEndpoint.pipeEnvironment], endpoint.path);
    expect(bridge.environment?[DesktopEndpoint.keyEnvironment], endpoint.key);
    expect(bridge.environment?[DesktopEndpoint.pidEnvironment], '42000');
    expect(bridge.environment?['PYTHONIOENCODING'], 'utf-8');
    expect(bridge.environment?['PYTHONUTF8'], '1');

    final controller = LauncherAppController(platform: platform);
    addTearDown(controller.dispose);
    expect(controller.api.windowsDataDirectory, customData);
    expect(controller.api.baseUrl, platform.kernelBaseUrl);
    expect(controller.api.usesDesktopIpc, isFalse);
  });

  test('restarting a Windows kernel rotates the desktop pipe and key',
      () async {
    final root = await _createLifecycleRoot();
    final platform = _CapturePlatform(
      root.path,
      environment: const <String, String>{},
    );

    final first = await platform.startKernel();
    final firstEndpoint = first.desktopEndpoint!;
    await platform.clearDesktopEndpoint(firstEndpoint);
    expect(platform.desktopEndpoint, isNull);

    final second = await platform.startKernel();
    final secondEndpoint = second.desktopEndpoint!;
    expect(secondEndpoint.path, isNot(firstEndpoint.path));
    expect(secondEndpoint.key, isNot(firstEndpoint.key));
    expect(platform.desktopEndpoint, same(secondEndpoint));
    await platform.clearDesktopEndpoint(secondEndpoint);
  });

  test('explicit HTTP compatibility and external URL keep Windows on HTTP',
      () async {
    for (final environment in <Map<String, String>>[
      const <String, String>{'WHALE_DESKTOP_HTTP': '1'},
      const <String, String>{
        'WHALE_BOT_URL': 'http://127.0.0.1:9999/webhook/wechat',
      },
    ]) {
      final root = await _createLifecycleRoot();
      final platform = _CapturePlatform(
        root.path,
        environment: environment,
      );
      await platform.startKernel();
      await platform.startBridge();

      expect(platform.desktopEndpoint, isNull);
      final kernel = platform.launches[0];
      expect(kernel.arguments, isNot(contains('--desktop-pipe')));
      expect(kernel.arguments, isNot(contains('--desktop-ipc')));
      expect(kernel.arguments, contains('--desktop-port-fallback'));
      _expectDesktopEnvironmentAbsent(kernel.environment);
      _expectDesktopEnvironmentAbsent(platform.launches[1].environment);
    }
  });

  test('allowRemote keeps the Windows self-managed kernel on HTTP', () async {
    final root = await _createLifecycleRoot();
    await File(p.join(root.path, 'config.json')).writeAsString(
      jsonEncode(<String, dynamic>{
        'server': <String, dynamic>{'allowRemote': true},
      }),
    );
    final platform = _CapturePlatform(
      root.path,
      environment: const <String, String>{},
    );

    await platform.startKernel();
    await platform.startBridge();

    expect(platform.desktopEndpoint, isNull);
    final kernel = platform.launches[0];
    expect(kernel.arguments, isNot(contains('--desktop-pipe')));
    expect(kernel.arguments, contains('--desktop-port-fallback'));
    _expectDesktopEnvironmentAbsent(kernel.environment);
    _expectDesktopEnvironmentAbsent(platform.launches[1].environment);
  });

  test('default macOS keeps HTTP without explicit desktop IPC opt-in',
      () async {
    final root = await _createLifecycleRoot();
    final platform = _CapturePlatform(
      root.path,
      windows: false,
      macos: true,
      environment: const <String, String>{},
    );
    await platform.startKernel();

    expect(platform.desktopEndpoint, isNull);
    final kernel = platform.launches[0];
    expect(kernel.arguments, isNot(contains('--desktop-pipe')));
    expect(kernel.arguments, isNot(contains('--desktop-ipc')));
    expect(kernel.arguments, isNot(contains('--desktop-port-fallback')));
    _expectDesktopEnvironmentAbsent(kernel.environment);
  });

  test('macOS explicit IPC creates a private socket and cleans it on exit',
      () async {
    final root = await _createLifecycleRoot();
    final platform = _CapturePlatform(
      root.path,
      windows: false,
      macos: true,
      environment: const <String, String>{'WHALE_DESKTOP_IPC': '1'},
    );

    final kernelInfo = await platform.startKernel();
    final endpoint = kernelInfo.desktopEndpoint!;
    final privateDirectory = Directory(endpoint.privateDirectory!);
    expect(platform.desktopEndpoint, same(endpoint));
    expect(await privateDirectory.exists(), isTrue);
    expect(await privateDirectory.resolveSymbolicLinks(),
        endpoint.privateDirectory);
    expect(endpoint.path, p.join(endpoint.privateDirectory!, 'kernel.sock'));
    expect(
      utf8.encode(endpoint.path).length,
      lessThanOrEqualTo(DesktopEndpoint.maxUnixSocketBytes),
    );

    final kernel = platform.launches[0];
    expect(kernel.arguments, contains('--desktop-ipc'));
    expect(kernel.arguments, isNot(contains('--desktop-pipe')));
    expect(kernel.arguments, isNot(contains('--desktop-port-fallback')));
    expect(kernel.arguments.join(' '), isNot(contains(endpoint.path)));
    expect(kernel.arguments.join(' '), isNot(contains(endpoint.key)));
    expect(kernel.environment?[DesktopEndpoint.pipeEnvironment], endpoint.path);
    expect(kernel.environment?[DesktopEndpoint.keyEnvironment], endpoint.key);
    expect(
      kernel.environment?.containsKey(DesktopEndpoint.pidEnvironment),
      isFalse,
    );

    final clientEnvironment = endpoint.clientEnvironment;
    expect(
      clientEnvironment[DesktopEndpoint.pipeEnvironment],
      endpoint.path,
    );
    expect(clientEnvironment[DesktopEndpoint.keyEnvironment], endpoint.key);
    expect(clientEnvironment[DesktopEndpoint.pidEnvironment], '42000');

    await platform.clearDesktopEndpoint(endpoint);
    expect(platform.desktopEndpoint, isNull);
    expect(await File(endpoint.path).exists(), isFalse);
    expect(await privateDirectory.exists(), isFalse);
  });

  test('macOS IPC never probes HTTP before launch or after shutdown', () async {
    final root = await _createLifecycleRoot();
    final platform = _CapturePlatform(
      root.path,
      windows: false,
      macos: true,
      environment: const {'WHALE_DESKTOP_IPC': '1'},
    );
    final controller = LauncherAppController(platform: platform);
    addTearDown(controller.dispose);
    final resolve = controller.api.localIpcResolver;
    expect(resolve, isNotNull);
    expect(await resolve!(), isNull);
    final info = await platform.startKernel();
    final session = await resolve();
    expect(session?.path, info.desktopEndpoint!.path);
    expect(session?.pid, info.process!.pid);
    await platform.clearDesktopEndpoint();
    expect(await resolve(), isNull);
  });

  test('macOS cleanup preserves a non-empty private directory', () async {
    final root = await _createLifecycleRoot();
    final platform = _CapturePlatform(
      root.path,
      windows: false,
      macos: true,
      environment: const <String, String>{'WHALE_DESKTOP_IPC': '1'},
    );
    final kernelInfo = await platform.startKernel();
    final endpoint = kernelInfo.desktopEndpoint!;
    final privateDirectory = Directory(endpoint.privateDirectory!);
    final marker = File(p.join(privateDirectory.path, 'other-file'));
    addTearDown(() async {
      if (await privateDirectory.exists()) {
        await privateDirectory.delete(recursive: true);
      }
    });
    await marker.writeAsString('keep');
    await File(endpoint.path).writeAsString('stale socket');

    await platform.clearDesktopEndpoint(endpoint);

    expect(await File(endpoint.path).readAsString(), 'stale socket');
    expect(await marker.exists(), isTrue);
    expect(await privateDirectory.exists(), isTrue);
  });

  testWidgets('mismatched kernel pid is marked external rather than owned',
      (tester) async {
    var ready = false;
    final kernel = _FakeProcess(label: 'kernel', pidValue: 42001);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (index) => _FakeProcess(label: 'bridge$index'),
    );
    final api = _LifecycleApi(() async => ready
        ? const LauncherRuntimeSnapshot(
            nodeUp: true,
            nodeReady: true,
            kernelPid: 43002,
          )
        : const LauncherRuntimeSnapshot());
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    expect(platform.kernels, hasLength(1));
    ready = true;
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    await starting;

    expect(controller.snapshot.nodeReady, isTrue);
    expect(controller.snapshot.ownedNode, isFalse);
    expect(controller.snapshot.externalNode, isTrue);
    expect(controller.snapshot.kernelPid, 43002);
  });

  testWidgets('exited owned kernel connected to another process is external',
      (tester) async {
    var externalReady = false;
    final kernel = _FakeProcess(label: 'kernel', pidValue: 42001);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (index) => _FakeProcess(label: 'bridge$index'),
    );
    final api = _LifecycleApi(() async => externalReady
        ? const LauncherRuntimeSnapshot(
            nodeUp: true,
            nodeReady: true,
            kernelPid: 43002,
          )
        : const LauncherRuntimeSnapshot());
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    externalReady = true;
    kernel.exitWith(1);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    await starting;

    expect(controller.snapshot.nodeReady, isTrue);
    expect(controller.snapshot.ownedNode, isFalse);
    expect(controller.snapshot.externalNode, isTrue);
    expect(controller.snapshot.kernelPid, 43002);
    expect(controller.kernelOwned, isFalse);
    expect(platform.kernels, hasLength(1));

    await controller.shutdownForExit();
    expect(kernel.kills, isEmpty);
  });

  testWidgets('runtime owned kernel exit discovers an external kernel',
      (tester) async {
    var probes = 0;
    var external = false;
    final kernel = _FakeProcess(label: 'kernel', pidValue: 42001);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (index) => _FakeProcess(label: 'bridge$index'),
    );
    final api = _LifecycleApi(() async {
      if (probes++ == 0) return const LauncherRuntimeSnapshot();
      return LauncherRuntimeSnapshot(
        nodeUp: true,
        nodeReady: true,
        kernelPid: external ? 43002 : 42001,
      );
    });
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await starting;
    expect(controller.snapshot.ownedNode, isTrue);

    external = true;
    kernel.exitWith(1);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();

    expect(controller.kernelOwned, isFalse);
    expect(controller.snapshot.ownedNode, isFalse);
    expect(controller.snapshot.externalNode, isTrue);
    expect(controller.snapshot.nodeReady, isTrue);
    expect(controller.statusText, contains('外部'));
    expect(platform.bridges.single.kills, isNotEmpty);
    expect(controller.bridgeOwned, isFalse);
    await controller.startAll();
    expect(platform.bridges, hasLength(2));
    expect(platform.kernels, hasLength(1));
  });

  testWidgets('automatic bridge recovery waits for real kernel readiness',
      (tester) async {
    var ready = true;
    var probes = 0;
    final kernel = _FakeProcess(label: 'kernel', pidValue: 42001);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (index) => _FakeProcess(label: 'bridge$index'),
    );
    final api = _LifecycleApi(() async {
      if (probes++ == 0) return const LauncherRuntimeSnapshot();
      return LauncherRuntimeSnapshot(
        nodeUp: true,
        nodeReady: ready,
        kernelPid: 42001,
      );
    });
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await starting;
    expect(platform.bridges, hasLength(1));

    ready = false;
    platform.bridges.last.exitWith(7);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(platform.bridges, hasLength(1));

    ready = true;
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(platform.bridges, hasLength(2));
  });

  testWidgets('starting an owned kernel again does not create duplicates',
      (tester) async {
    var ready = true;
    var probes = 0;
    final kernel = _FakeProcess(label: 'kernel', pidValue: 42001);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (index) => _FakeProcess(label: 'bridge$index'),
    );
    final api = _LifecycleApi(() async {
      if (probes++ == 0) return const LauncherRuntimeSnapshot();
      return LauncherRuntimeSnapshot(
        nodeUp: true,
        nodeReady: ready,
        kernelPid: 42001,
      );
    });
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final first = controller.startAll();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await first;
    expect(platform.kernels, hasLength(1));
    expect(platform.bridges, hasLength(1));

    ready = false;
    final second = controller.startAll();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(platform.kernels, hasLength(1));
    expect(platform.bridges, hasLength(1));

    ready = true;
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    await second;
    expect(platform.kernels, hasLength(1));
    expect(platform.bridges, hasLength(1));
  });

  testWidgets('owned kernel adopts desktop IPC and stop clears it',
      (tester) async {
    final kernel = _FakeProcess(
      label: 'kernel',
      pidValue: 42010,
      exitOnShutdown: true,
    );
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (index) => _FakeProcess(label: 'bridge$index'),
      desktopIpc: true,
    );
    final api = _LifecycleApi(() async {
      final alive = platform.kernels.isNotEmpty && !kernel.exited;
      return LauncherRuntimeSnapshot(
        nodeUp: alive,
        nodeReady: alive,
        bridgeOnline: alive,
        kernelPid: alive ? kernel.pidValue : 0,
      );
    });
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    await _settle(tester, controller.startAll());
    expect(platform.endpoints, hasLength(1));
    expect(controller.api.usesDesktopIpc, isTrue);

    await _settle(tester, controller.stopAll());
    expect(platform.endpoints, isEmpty);
    expect(controller.api.usesDesktopIpc, isFalse);
  });

  testWidgets('restartAll rotates desktop IPC after stopping the old kernel',
      (tester) async {
    final platform = _LifecyclePlatform(
      createKernel: (index) => _FakeProcess(
        label: 'kernel$index',
        pidValue: 42020 + index,
        exitOnShutdown: true,
      ),
      createBridge: (index) => _FakeProcess(label: 'bridge$index'),
      desktopIpc: true,
    );
    final api = _LifecycleApi(() async {
      final kernel = platform.kernels.isEmpty ? null : platform.kernels.last;
      final alive = kernel != null && !kernel.exited;
      return LauncherRuntimeSnapshot(
        nodeUp: alive,
        nodeReady: alive,
        bridgeOnline: alive,
        kernelPid: alive ? kernel.pidValue : 0,
      );
    });
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    await _settle(tester, controller.startAll());
    final first = platform.endpoints.single;

    await _settle(tester, controller.restartAll());

    expect(platform.endpoints, hasLength(1));
    final second = platform.endpoints.single;
    expect(second.path, isNot(first.path));
    expect(second.key, isNot(first.key));
    expect(controller.api.usesDesktopIpc, isTrue);
  });

  testWidgets('unexpected kernel exit clears desktop IPC', (tester) async {
    final kernel = _FakeProcess(label: 'kernel', pidValue: 42030);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (index) => _FakeProcess(label: 'bridge$index'),
      desktopIpc: true,
    );
    final api = _LifecycleApi(() async {
      final alive = platform.kernels.isNotEmpty && !kernel.exited;
      return LauncherRuntimeSnapshot(
        nodeUp: alive,
        nodeReady: alive,
        bridgeOnline: alive,
        kernelPid: alive ? kernel.pidValue : 0,
      );
    });
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    await _settle(tester, controller.startAll());
    expect(controller.api.usesDesktopIpc, isTrue);

    kernel.exitWith(1);
    await tester.pump();
    await tester.pump();

    expect(controller.api.usesDesktopIpc, isFalse);
    expect(platform.endpoints, isEmpty);
  });

  testWidgets('external kernel clears stale desktop IPC and keeps HTTP',
      (tester) async {
    final stale = DesktopEndpoint.windows(pid: 43002);
    final api = _LifecycleApi(
      () async => const LauncherRuntimeSnapshot(
        nodeUp: true,
        nodeReady: true,
        bridgeOnline: true,
        kernelPid: 43002,
      ),
    );
    api.useDesktopIpc(path: stale.path, key: stale.key, pid: stale.pid);
    expect(api.usesDesktopIpc, isTrue);
    final platform = _LifecyclePlatform(
      createKernel: (_) => throw StateError('must not create a kernel'),
      desktopIpc: true,
    );
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    await _settle(tester, controller.startAll());

    expect(platform.kernels, isEmpty);
    expect(controller.api.usesDesktopIpc, isFalse);
    expect(controller.snapshot.externalNode, isTrue);
  });

  test('phone kernel-request delegates to the relay allowlist', () async {
    final platform = _LifecyclePlatform(
      createKernel: (_) => throw StateError('must not create a kernel'),
    );
    final api = _LifecycleApi(() async => const LauncherRuntimeSnapshot());
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final denied = await controller.handlePhoneAction(
      'kernel-request',
      <String, dynamic>{'method': 'GET', 'path': '/probe/not-allowed'},
    );
    expect(denied['ok'], isFalse);
    expect(denied['code'], 'invalid_request');

    final proxied = await controller.handlePhoneAction(
      'kernel-request',
      <String, dynamic>{'method': 'GET', 'path': '/api/status'},
    );
    expect(proxied['ok'], isFalse);
    expect(proxied['code'], 'rejected');
    expect(proxied['error'], isNot('未知操作'));
  });
}
