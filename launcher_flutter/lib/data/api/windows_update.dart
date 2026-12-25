import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'launcher_update.dart';

class WindowsUpdate {
  WindowsUpdate(this.release, this.client);
  final LauncherUpdate release;
  final http.Client client;

  String get name => 'whale-girl-${release.version}-setup.exe';

  static String? checksum(String raw, String filename) {
    final hashes = <String>{};
    for (final line in const LineSplitter().convert(raw)) {
      final match =
          RegExp(r'^([a-fA-F0-9]{64})\s+\*?(.+)$').firstMatch(line.trim());
      if (match != null && match[2] == filename) {
        hashes.add(match[1]!.toLowerCase());
      }
    }
    return hashes.length == 1 ? hashes.single : null;
  }

  Future<http.StreamedResponse> _open(String url) async {
    final response = await client
        .send(http.Request('GET', Uri.parse(url)))
        .timeout(const Duration(seconds: 12));
    if (response.statusCode != 200) {
      await response.stream.listen(null).cancel();
      throw HttpException('下载失败（HTTP ${response.statusCode}）');
    }
    return response;
  }

  static Future<bool> canReuseRuntime(String root, String id) async {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(id)) return false;
    final runtime = p.join(root, 'runtime');
    try {
      if (await File(p.join(runtime, 'runtime-id.txt')).readAsString() != id) {
        return false;
      }
      final metadata = jsonDecode(
          await File(p.join(runtime, 'manifest.json')).readAsString());
      for (final entry in {
        'node': 'node.exe',
        'python': p.join('python', 'python.exe')
      }.entries) {
        final file = File(p.join(runtime, entry.value));
        final digest = await sha256.bind(file.openRead()).first;
        if (digest.toString() != metadata[entry.key]['sha256']) return false;
      }
      return await File(p.join(runtime, 'python', 'python312.zip')).exists() &&
          await File(p.join(runtime, 'python', 'Lib', 'site-packages',
                  'wechatauto', '__init__.py'))
              .exists();
    } catch (_) {
      return false;
    }
  }

  Future<String?> _readHash(String base, String name) async {
    try {
      final response = await _open('$base/SHA256SUMS.txt');
      final bytes = <int>[];
      await for (final chunk
          in response.stream.timeout(const Duration(seconds: 8))) {
        if (bytes.length + chunk.length > 65536) return null;
        bytes.addAll(chunk);
      }
      return checksum(utf8.decode(bytes), name);
    } catch (_) {
      return null;
    }
  }

  Future<File> download(void Function(String) progress,
      {String? root, bool forceFull = false}) async {
    if (release.platform != 'windows') throw const FormatException('安装包平台不匹配');
    final reuse = !forceFull &&
        (release.packages.isEmpty || release.packages.containsKey('slim')) &&
        root != null &&
        await canReuseRuntime(root, release.runtimeId);
    final version = release.version;
    if (!RegExp(r'^\d{1,9}\.\d{1,9}(?:\.\d{1,9}){0,2}$').hasMatch(version)) {
      throw const FormatException('更新版本无效');
    }
    progress('正在读取校验清单…');
    for (final tag in ['windows-v$version', 'v$version']) {
      final base = '${LauncherUpdate.releases}/download/$tag';
      var name = this.name;
      String? hash;
      if (reuse && tag == 'windows-v$version') {
        final slim = 'whale-girl-$version-slim.exe';
        hash = await _readHash(base, slim);
        if (hash != null) name = slim;
      }
      hash ??= await _readHash(base, name);
      if (hash == null) continue;
      final expected = release.packages[name == this.name ? 'full' : 'slim'];
      if (expected != null && expected.sha256 != hash) {
        throw const FormatException('安装包与官方校验清单不一致，已停止安装');
      }
      final dir = await Directory.systemTemp.createTemp('whale-update-');
      final file = File(p.join(dir.path, name));
      try {
        // 校验值只取自官方固定版本。镜像只用于传输，不能提供信任依据。
        for (final prefix in [
          '',
          'https://gh-proxy.com/',
          'https://ghfast.top/'
        ]) {
          try {
            progress(prefix.isEmpty ? '正在连接官方下载源…' : '正在切换备用下载源…');
            final response = await _open('$prefix$base/$name');
            final total = response.contentLength;
            var received = 0;
            final sink = file.openWrite();
            try {
              await sink.addStream(response.stream
                  .timeout(const Duration(seconds: 25))
                  .map((chunk) {
                received += chunk.length;
                if (received > 1024 * 1024 * 1024) {
                  throw const FormatException('安装包过大');
                }
                if (total != null && total > 0) {
                  progress(
                      '正在下载 ${(100 * received / total).floor().clamp(0, 100)}%（${(received / 1048576).toStringAsFixed(1)} / ${(total / 1048576).toStringAsFixed(1)} MB）');
                } else {
                  progress(
                      '正在下载 ${(received / 1048576).toStringAsFixed(1)} MB（总大小未知）');
                }
                return chunk;
              }));
            } finally {
              await sink.close();
            }
            progress('正在校验 SHA-256…');
            final digest = await sha256.bind(file.openRead()).first;
            if (received > 0 &&
                digest.toString() == hash &&
                (expected == null || received == expected.bytes)) {
              return file;
            }
            if (name != this.name) {
              throw const FormatException('精简包校验失败，已停止安装，请重试或下载完整包。');
            }
          } on http.ClientException {
            continue;
          } on IOException {
            continue;
          } on TimeoutException {
            continue;
          }
        }
        throw const FormatException('下载失败或 SHA-256 校验不一致，已停止安装');
      } catch (_) {
        await dir.delete(recursive: true);
        rethrow;
      }
    }
    throw const FormatException('无法取得该版本的官方校验清单');
  }

  // 由独立进程等待启动器退出并覆盖原目录。路径只通过环境变量传入。
  static Future<void> install(File setup, String root) async {
    final launcher = p.join(root, 'WhaleLauncher.exe');
    if (!Platform.isWindows || !await File(launcher).exists()) {
      throw const FormatException('找不到当前 Windows 安装目录');
    }
    const script = r'''
$ErrorActionPreference = 'Stop'
$parent = Get-Process -Id $env:WHALE_PARENT_PID -ErrorAction SilentlyContinue
if ($parent -and -not $parent.WaitForExit(60000)) { exit 1 }
$target = [IO.Path]::GetDirectoryName($env:WHALE_RESTART_EXE)
try {
  $quote = [char]34
  $options = @('/SILENT','/NORESTART','/CLOSEAPPLICATIONS',('/DIR=' + $quote + $target + $quote))
  $setup = Start-Process -FilePath $env:WHALE_SETUP_EXE -ArgumentList $options -Wait -PassThru
  if ($setup.ExitCode -ne 0) { exit $setup.ExitCode }
} finally {
  if (Test-Path -LiteralPath $env:WHALE_RESTART_EXE) {
    Start-Process -FilePath $env:WHALE_RESTART_EXE -WorkingDirectory $target
  }
  Remove-Item -LiteralPath $env:WHALE_SETUP_EXE -ErrorAction SilentlyContinue
  [IO.Directory]::Delete([IO.Path]::GetDirectoryName($env:WHALE_SETUP_EXE))
}
''';
    final system = Platform.environment['SystemRoot']!;
    await Process.start(
        p.join(
            system, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe'),
        [
          '-NoProfile',
          '-NonInteractive',
          '-WindowStyle',
          'Hidden',
          '-Command',
          script
        ],
        mode: ProcessStartMode.detached,
        environment: {
          'WHALE_PARENT_PID': '$pid',
          'WHALE_SETUP_EXE': setup.path,
          'WHALE_RESTART_EXE': launcher,
        });
  }
}
