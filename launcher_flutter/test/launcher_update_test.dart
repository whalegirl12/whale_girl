import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/data/api/windows_update.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_update.dart';
import 'package:whale_launcher/data/api/remote_feed.dart';

void main() {
  const release = LauncherUpdate('4.4.1', 1, '摘要');
  const name = 'whale-girl-4.4.1-setup.exe';
  final bytes = utf8.encode('fake installer');
  final hash = sha256.convert(bytes).toString();

  test('platform tags and file names must match the running client', () {
    for (final entry in {
      'windows': 'whale-girl-1.2.3-setup.exe',
      'linux': 'whale-linux-desktop-1.2.3.tar.gz',
      'docker': 'whale-docker-1.2.3.tar.gz',
      'macos': 'whale-macos-1.2.3.dmg',
      'android': 'whale-android-1.2.3.apk'
    }.entries) {
      final feed = {
        'platform': entry.key,
        'latest': '1.2.3',
        'tag': '${entry.key}-v1.2.3',
        'files': [entry.value],
        'packages': {
          'full': {'name': entry.value, 'bytes': 123, 'sha256': hash},
          'slim': {'name': 'other.apk', 'bytes': 12, 'sha256': hash}
        }
      };
      final update = LauncherUpdate.fromFeed(jsonEncode(feed), entry.key)!;
      expect(update.packages.keys, ['full']);
      expect(update.packages['full']!.bytes, 123);
      expect(
          update.downloadUrl, endsWith('/${entry.key}-v1.2.3/${entry.value}'));
      expect(
          LauncherUpdate.fromFeed(
              jsonEncode({
                ...feed,
                'files': ['other']
              }),
              entry.key),
          isNull);
      expect(
          LauncherUpdate.fromFeed(
              jsonEncode({...feed, 'tag': 'v1.2.3'}), entry.key),
          isNull);
    }
    expect(
        LauncherUpdate.parse('{"platform":"docker","latest":"9.9.9"}'), isNull);
  });

  test(
      'reuse only matching runtime, fall back on missing hashes or damaged files',
      () async {
    final root = await Directory.systemTemp.createTemp('whale-runtime-');
    addTearDown(() => root.delete(recursive: true));
    Future<void> write(String path, String value) async {
      final file = File('${root.path}/runtime/$path');
      await file.create(recursive: true);
      await file.writeAsString(value);
    }

    await write('runtime-id.txt', hash);
    await write(
        'manifest.json',
        jsonEncode({
          'node': {'sha256': hash},
          'python': {'sha256': hash}
        }));
    for (final path in [
      'node.exe',
      'python/python.exe',
      'python/python312.zip',
      'python/Lib/site-packages/wechatauto/__init__.py'
    ]) {
      await write(path, 'fake installer');
    }
    const slim = 'whale-girl-4.4.1-slim.exe';
    final update = LauncherUpdate('4.4.1', 1, '', '', 0, hash);
    Future<String> download(bool includeSlim,
        {bool forceFull = false, int? size}) async {
      final client = MockClient((req) async => req.url.path.endsWith('.txt')
          ? http.Response(
              includeSlim ? '$hash  $name\n$hash  $slim' : '$hash  $name', 200)
          : http.Response.bytes(bytes, 200));
      final file = await WindowsUpdate(
              size == null
                  ? update
                  : LauncherUpdate('4.4.1', 1, '', '', 0, hash, 'windows', '',
                      {'slim': ReleasePackage(slim, size, hash)}),
              client)
          .download((_) {}, root: root.path, forceFull: forceFull);
      addTearDown(() => file.parent.delete(recursive: true));
      return file.uri.pathSegments.last;
    }

    expect(await download(true), slim);
    expect(await download(false), name);
    expect(await download(true, forceFull: true), name);
    expect(await download(true, size: bytes.length), slim);
    await expectLater(
        download(true, size: bytes.length + 1), throwsFormatException);
    await write('node.exe', 'damaged');
    expect(await download(true), name);
  });

  test('only verified bytes from a pinned version may be installed', () async {
    final client = MockClient((request) async {
      expect(request.url.path, contains('/download/windows-v4.4.1/'));
      if (request.url.path.endsWith('SHA256SUMS.txt')) {
        expect(request.url.host, 'github.com');
        return http.Response('$hash  $name', 200);
      }
      if (request.url.host == 'github.com') {
        return http.Response('corrupt', 200);
      }
      return http.Response.bytes(bytes, 200);
    });
    final setup = await WindowsUpdate(release, client).download((_) {});
    addTearDown(() => setup.parent.delete(recursive: true));
    expect(await setup.readAsBytes(), bytes);
  });

  test('download reports bytes without content length', () async {
    final messages = <String>[];
    final client = MockClient.streaming((request, body) async =>
        http.StreamedResponse(
            Stream.value(request.url.path.endsWith('.txt')
                ? utf8.encode('$hash  $name')
                : bytes),
            200));
    addTearDown(client.close);
    final setup = await WindowsUpdate(release, client).download(messages.add);
    addTearDown(() => setup.parent.delete(recursive: true));
    expect(messages, contains('正在连接官方下载源…'));
    expect(messages.any((m) => m.contains('MB（总大小未知）')), isTrue);
  });

  test('mismatched, conflicting and missing checksums fail closed', () async {
    expect(WindowsUpdate.checksum('$hash  other.exe', name), isNull);
    final other = sha256.convert([0]).toString();
    expect(WindowsUpdate.checksum('$hash  $name\n$other  $name', name), isNull);
    final client = MockClient((req) async => http.Response(
        req.url.path.endsWith('.txt') ? '$hash  $name' : 'broken', 200));
    await expectLater(
        WindowsUpdate(release, client).download((_) {}), throwsFormatException);
  });

  test('popup keeps summary and details separate', () {
    final parsed = LauncherUpdate.parse(
        '{"latest":"4.4.1","manifest_version":24,"release_notes":"摘要","release_details":"详细修复"}')!;
    expect(parsed.notes, '摘要');
    expect(parsed.details, '详细修复');
    expect(parsed.manifestVersion, 24);
  });
  test('first valid result wins even when another mirror never responds',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      if (request.uri.path == '/slow') return;
      request.response.write(
          request.uri.path == '/ok' ? '{"latest":"4.10.0","epoch":1}' : 'bad');
      await request.response.close();
    });
    final result = await firstValidFeed(['$base/slow', '$base/bad', '$base/ok'],
            LauncherUpdate.parse, const Duration(seconds: 4))
        .timeout(const Duration(seconds: 1));
    expect(result!.newerThan('4.9.9', 1), true);
    expect(result.newerThan('4.10.0.1', 1), false);
    expect(result.newerThan('4.0.0', 2), false);
    expect(
        await firstValidFeed(
            ['$base/bad'], LauncherUpdate.parse, const Duration(seconds: 1)),
        isNull);
  });
  test('the highest manifest version wins regardless of response order',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      if (request.uri.path == '/release') {
        await Future<void>.delayed(const Duration(milliseconds: 90));
        request.response
            .write('{"latest":"4.2.2","manifest_version":22,"epoch":1}');
      } else if (request.uri.path == '/main') {
        request.response
            .write('{"latest":"4.5.0","manifest_version":24,"epoch":1}');
      } else {
        request.response.statusCode = 503;
      }
      await request.response.close();
    });
    final current =
        await LauncherUpdate.fetch(sources: ['$base/release', '$base/main']);
    expect(current?.version, '4.5.0');
    final fallback =
        await LauncherUpdate.fetch(sources: ['$base/down', '$base/main']);
    expect(fallback?.version, '4.5.0');
  });
  test('update track and selected target must match', () {
    expect(LauncherUpdate.parse('{"latest":"9.1","target":"4.2"}'), isNull);
    expect(LauncherUpdate.parse('{"latest":"4.5","channel":"dev"}'), isNull);
    expect(LauncherUpdate.parse('{"latest":"4.5","manifest_version":"24"}'),
        isNull);
    final value = LauncherUpdate.parse(
        '{"latest":"9.1","brand_latest":"4.2.1","epoch":2,"target":"4.2.1"}')!;
    expect(value.newerThan('4.4.0', 1), true);
    expect(value.newerThan('4.4.0', 2), false);
  });
}
