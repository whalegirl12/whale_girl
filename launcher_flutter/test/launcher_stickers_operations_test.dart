import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:whale_launcher/app/launcher_stickers_operations.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';

void main() {
  test('upload batch filters uploaded names and preserves request fields',
      () async {
    late Request request;
    final api = LauncherApi(client: MockClient((value) async {
      request = value;
      return Response(
          jsonEncode({
            'ok': true,
            'uploaded': [
              {'name': 'a.png'},
              {'name': 'b.webp'},
              'invalid',
            ],
          }),
          200);
    }));
    final operations = LauncherStickersOperations(api);
    final names = await operations.uploadBatch(emotion: 'x:cat', files: [
      {'name': 'a.png', 'data': 'AA'}
    ]);
    expect(names, ['a.png', 'b.webp']);
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    expect(request.url.path, '/api/stickers/upload');
    expect(body['emotion'], 'x:cat');
    expect((body['files'] as List).single['name'], 'a.png');
    api.close();
  });

  test('meaning batch reports partial failures without hiding successful rows',
      () async {
    var calls = 0;
    final api = LauncherApi(client: MockClient((request) async {
      calls++;
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      if (body['hash'] == 'bad') {
        return Response(
            jsonEncode({'ok': false, 'error': 'invalid meaning'}), 200);
      }
      return Response(jsonEncode({'ok': true}), 200);
    }));
    final result = await LauncherStickersOperations(api).saveMeaningBatch([
      <String, dynamic>{
        'emotion': 'x:cat',
        'name': 'good.png',
        'hash': 'good',
        'metadata': <String, dynamic>{},
        'failureLabel': 'good'
      },
      <String, dynamic>{
        'emotion': 'x:cat',
        'name': 'bad.png',
        'hash': 'bad',
        'metadata': <String, dynamic>{},
        'failureLabel': 'bad'
      },
    ]);
    expect(calls, 2);
    expect(result['saved'], 1);
    expect(result['failures'], hasLength(1));
    expect((result['failures'] as List).single, contains('bad'));
    api.close();
  });

  test('category failure is surfaced instead of reporting success', () async {
    final api = LauncherApi(client: MockClient((request) async {
      expect(request.url.path, '/api/stickers/category');
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body, {'action': 'rename', 'label': 'old', 'newLabel': 'new'});
      return Response(
          jsonEncode({'ok': false, 'error': 'category locked'}), 200);
    }));
    await expectLater(
        LauncherStickersOperations(api)
            .category(action: 'rename', label: 'old', newLabel: 'new'),
        throwsA(isA<LauncherApiException>()));
    api.close();
  });
}
