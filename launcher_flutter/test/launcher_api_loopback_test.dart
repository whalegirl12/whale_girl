import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';

void main() {
  test('LauncherApi 只接受同机回环 HTTP 内核地址', () {
    for (final url in <String>[
      'http://127.0.0.1:8787',
      'http://127.0.0.1:9123',
      'http://localhost:8787',
      'http://[::1]:8787',
    ]) {
      final api = LauncherApi(baseUrl: url);
      expect(api.baseUrl, url);
      api.close();
    }
    for (final url in <String>[
      'http://192.168.1.20:8787',
      'https://kernel.example.com',
      'http://0.0.0.0:8787',
      'http://127.0.0.2:8787',
      'ws://127.0.0.1:8787',
      'not a url',
    ]) {
      expect(() => LauncherApi(baseUrl: url), throwsArgumentError, reason: url);
    }
  });
}
