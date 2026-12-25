import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/platform/desktop_endpoint.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';

// Exercise production spawn and API code with isolated data and no WeChat.
class _Sandbox extends LauncherPlatform {
  _Sandbox(super.rootDirectory, this.home)
      : super(environment: {
          'WHALE_DATA_HOME': home,
          'WHALE_CONFIG_HOME': home,
          'WHALE_DESKTOP_IPC': '1'
        });

  final String home;

  @override
  Future<Process> spawnProcess(String executable, List<String> arguments,
      {Map<String, String>? environment,
      String? workingDirectory,
      bool runInShell = false}) {
    return super.spawnProcess(executable, arguments,
        workingDirectory: workingDirectory,
        environment: {
          ...?environment,
          'WHALE_DATA_HOME': home,
          'WHALE_CONFIG_HOME': home
        });
  }
}

Future<int> _waitForExit(Process child,
    {Duration timeout = const Duration(seconds: 8)}) async {
  try {
    return await child.exitCode.timeout(timeout);
  } on TimeoutException {
    child.kill();
    return child.exitCode
        .timeout(const Duration(seconds: 2), onTimeout: () => -1);
  }
}

void main() {
  test('启动器通过生产本地传输访问自管内核，退出后可重新连接', () async {
    final root = Directory.current.parent.path;
    final dir = await Directory.systemTemp.createTemp('whale-integration-');
    addTearDown(() => dir.delete(recursive: true));
    await File(p.join(dir.path, 'config.json')).writeAsString(jsonEncode({
      'watchConfig': false,
      'deepseek': {'mock': true},
    }));
    await File(p.join(dir.path, 'settings.json'))
        .writeAsString(jsonEncode({'mock': true, 'provider': 'deepseek'}));
    final platform = _Sandbox(root, dir.path);
    final api = LauncherApi(
      windowsDataDirectory: Platform.isWindows ? dir.path : null,
      localIpcResolver: platform.ipcResolver,
    );
    addTearDown(api.close);
    String? oldKey;
    for (var i = 0; i < 2; i++) {
      final info = await platform.startKernel();
      final child = info.process!;
      String? endpointPath;
      try {
        final endpoint = info.desktopEndpoint!;
        expect(endpoint.pid, child.pid);
        expect(endpoint.key == oldKey, isFalse);
        oldKey = endpoint.key;
        endpointPath = endpoint.path;
        if (Platform.isWindows) {
          api.useDesktopIpc(
              path: endpoint.path, key: endpoint.key, pid: endpoint.pid);
        } else {
          expect(platform.ipcResolver, isNotNull);
        }
        final deadline = DateTime.now().add(const Duration(seconds: 15));
        var snapshot = await api.status();
        while (!snapshot.nodeReady && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          snapshot = await api.status();
        }
        expect(snapshot.nodeReady, isTrue, reason: snapshot.error);
        expect(snapshot.kernelPid, child.pid);
        expect(api.usesDesktopIpc, isTrue);
        expect(api.endpointVerified, isTrue);
        expect(api.discoveredPort, isNull);
        if (Platform.isMacOS) {
          expect(endpoint.path, startsWith('/'));
          expect(DesktopEndpoint.validUnixPath(endpoint.path), isTrue);
          expect(await FileSystemEntity.type(endpoint.path, followLinks: false),
              FileSystemEntityType.unixDomainSock);
        }
        expect((await api.get('/api/config')).ok, isTrue);
        expect(File(p.join(dir.path, 'server-port.txt')).existsSync(), isFalse);
        if (Platform.isWindows) {
          final heartbeat = await Process.run(
              platform.bridgeRuntime, ['-B', '-c', _bridgeProbe],
              workingDirectory: root,
              environment: {
                ...endpoint.clientEnvironment,
                'WHALE_DATA_HOME': dir.path,
                'WHALE_CONFIG_HOME': dir.path,
                'WHALE_BOT_URL': '',
              });
          expect(heartbeat.exitCode, 0, reason: '桥接心跳或演示流式请求失败');
          expect((await api.status()).bridgeOnline, isTrue);
        }
        await child.stdin.close();
        expect(await _waitForExit(child), 0);
      } finally {
        api.clearDesktopIpc();
        await _waitForExit(child);
        await platform.clearDesktopEndpoint();
        final path = endpointPath;
        if (Platform.isMacOS && path != null && path.startsWith('/')) {
          expect(await FileSystemEntity.type(path, followLinks: false),
              FileSystemEntityType.notFound);
        }
      }
    }
  },
      skip: !(Platform.isWindows || Platform.isMacOS) ||
          Platform.environment['WHALE_TEST_DESKTOP_KERNEL'] != '1',
      timeout: const Timeout(Duration(seconds: 60)));

  test('Linux 启动器通过 Supervisor 控制套接字切换真实内核会话', () async {
    final root = Directory.current.parent.path;
    final dir = await Directory('/tmp').createTemp('whale-it-');
    addTearDown(() => dir.delete(recursive: true));
    final env = {
      'WHALE_DATA_HOME': dir.path,
      'WHALE_CONFIG_HOME': dir.path,
      'XDG_RUNTIME_DIR': dir.path,
      'WHALE_RUNTIME_SOCKET': p.join(dir.path, 'runtime.sock'),
      'WHALE_RUNTIME_TOKEN_FILE': p.join(dir.path, 'runtime.token'),
      'WHALE_DESKTOP_IPC': '1',
      'WHALE_BOT_URL': '',
    };
    await File(p.join(dir.path, 'config.json')).writeAsString(jsonEncode({
      'linux': {'profile': 'desktop'},
      'watchConfig': false,
      'deepseek': {'mock': true},
    }));
    final platform = LauncherPlatform(root, environment: env);
    final api = LauncherApi(localIpcResolver: platform.ipcResolver);
    addTearDown(api.close);
    expect(platform.ipcResolver, isNotNull);
    final child = await Process.start('python3', ['-B', '-c', _linuxSupervisor],
        workingDirectory: root, environment: env);
    final errors = child.stderr.transform(utf8.decoder).join();
    final output = StreamIterator(
        child.stdout.transform(utf8.decoder).transform(const LineSplitter()));
    try {
      String? previousPath;
      String? previousKey;
      for (var i = 0; i < 2; i++) {
        final ready =
            await output.moveNext().timeout(const Duration(seconds: 30));
        if (!ready) fail('Supervisor exited early: ${await errors}');
        expect(output.current, 'ready');
        final session = (await platform.linuxRuntime.kernelEndpoint())!;
        expect(session.key == previousKey, isFalse);
        if (previousPath != null) {
          expect(session.path == previousPath, isFalse);
          expect(await FileSystemEntity.type(previousPath),
              FileSystemEntityType.notFound);
        }
        previousKey = session.key;
        previousPath = session.path;
        final status = await api.status();
        expect(status.nodeReady, isTrue, reason: status.error);
        expect(status.kernelPid, session.pid);
        expect(status.bridgeOnline, isTrue);
        expect((await api.get('/api/config')).ok, isTrue);
        expect(File(p.join(dir.path, 'server-port.txt')).existsSync(), isFalse);
        child.stdin.writeln('next');
        await child.stdin.flush();
      }
      expect(await child.exitCode.timeout(const Duration(seconds: 12)), 0);
    } finally {
      await child.stdin.close();
      await child.exitCode.timeout(const Duration(seconds: 12), onTimeout: () {
        child.kill();
        return -1;
      });
      await output.cancel();
    }
  },
      skip: !Platform.isLinux ||
          Platform.environment['WHALE_TEST_DESKTOP_KERNEL'] != '1',
      timeout: const Timeout(Duration(seconds: 90)));
}

// Only the supervisor's kernel component runs. No display or WeChat is needed.
const _linuxSupervisor = r'''
import sys
from pathlib import Path
from bridge_linux.supervisor import Supervisor
from bridge_linux.runtime_control import ControlServer

runtime = Supervisor(Path.cwd(), full_config={"linux": {"profile": "desktop"}})
control = ControlServer(runtime.dispatch, socket_path=runtime.control_socket,
                        token_path=runtime.control_token)
control.start()
try:
    for _ in range(2):
        runtime._start_component("kernel")
        if not runtime._wait_kernel():
            raise RuntimeError("kernel did not become ready")
        status, _ = runtime._endpoint.request("POST", "/api/bridge/heartbeat", b'{"platform":"wechat","uia":true}',
            {"Content-Type":"application/json","X-Bot-Token":"change-me-wechat"}, 5)
        assert status == 200
        print("ready", flush=True)
        if sys.stdin.readline().strip() != "next":
            break
        runtime._stop_component("kernel")
finally:
    runtime._stop_component("kernel")
    control.stop()
''';

const _bridgeProbe = r'''
import sys, os, json
from pathlib import Path
sys.path.insert(0, str(Path.cwd() / "bridge"))
from http_client import ThreadLocalHTTP
client = ThreadLocalHTTP()
try:
    assert client.transport_mode == "desktop_pipe"
    headers = {"x-bot-token": "change-me-wechat"}
    url = "http://localhost/api/"
    status = client.get(url + "status", timeout=5).json()
    assert status["mock"] is True
    response = client.post(url + "bridge/heartbeat", headers=headers,
                           json={"platform": "wechat", "uia": True}, timeout=5)
    assert response.status_code == 200 and response.json()["ok"]
    for mode in ("private", "group"):
        with client.post(url + "chat", headers=headers, stream=True, timeout=10,
                         json={"text": "hello", "mode": mode, "atMe": True}) as result:
            assert result.status_code == 200
            body = b"".join(result.iter_content(1024))
            events = [json.loads(line[6:]) for line in body.splitlines() if line.startswith(b"data: ")]
            assert events and events[-1]["type"] == "done" and not events[-1].get("error")
finally:
    client.close()
''';
