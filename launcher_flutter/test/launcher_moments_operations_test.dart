import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:whale_launcher/app/launcher_moments_operations.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';

void main() {
  test('comment assistant methods map account fields and fixed routes',
      () async {
    final requests = <String>[];
    final api = LauncherApi(client: MockClient((request) async {
      requests.add('${request.method} ${request.url.path}');
      if (request.url.path.endsWith('/snapshot')) {
        return Response(jsonEncode({'ok': true, 'account': 'wx-1'}), 200);
      }
      return Response(jsonEncode({'ok': true}), 200);
    }));
    final operations = LauncherMomentsOperations(api);
    expect((await operations.loadCommentSnapshot())['account'], 'wx-1');
    await operations.commentAction('check', account: 'wx-1');
    await operations.commentAction('reply',
        account: 'wx-1', id: 'post-1', content: '你好');
    await operations.saveCommentSettings(
        account: 'wx-1', revision: 3, settings: {'enabled': true});
    expect(requests, contains('POST /api/moments/comments/check'));
    expect(requests, contains('POST /api/moments/comments/reply'));
    expect(requests, contains('POST /api/moments/comments/settings'));
    await expectLater(operations.commentAction('reply', account: 'wx-1'),
        throwsA(isA<LauncherApiException>()));
    api.close();
  });

  test('unconfirmed interaction fails at once with the kernel reason',
      () async {
    var resultCalls = 0;
    const reason = '已执行界面操作，未核验微信服务器结果，请在微信中确认；不要重复点击。';
    final api = LauncherApi(client: MockClient((request) async {
      Map<String, dynamic> data;
      if (request.url.path == '/api/moments/action') {
        data = <String, dynamic>{'ok': true, 'id': 'job-1'};
      } else if (request.url.path == '/api/moments/result') {
        expect(request.url.queryParameters['id'], 'job-1');
        resultCalls++;
        data = <String, dynamic>{
          'ok': true,
          'id': 'job-1',
          'status': 'unconfirmed',
          'error': reason,
        };
      } else {
        data = <String, dynamic>{'ok': false, 'error': 'unexpected'};
      }
      return Response(jsonEncode(data), 200,
          headers: const <String, String>{
            'content-type': 'application/json; charset=utf-8',
          });
    }));
    final operations = LauncherMomentsOperations(api);
    try {
      await operations.interact(
        action: 'like',
        publisher: '主人',
        keyword: '关键词',
        content: '',
        replyTo: '',
      );
      fail('unconfirmed is a terminal state, not a success');
    } on LauncherApiException catch (error) {
      expect(error.message, reason);
    }
    expect(resultCalls, 1);
    api.close();
  });

  test('unconfirmed without kernel text uses the explicit retry warning',
      () async {
    var resultCalls = 0;
    final api = LauncherApi(client: MockClient((request) async {
      Map<String, dynamic> data;
      if (request.url.path == '/api/moments/result') {
        resultCalls++;
        data = <String, dynamic>{
          'ok': true,
          'id': 'job-2',
          'status': 'unconfirmed',
        };
      } else {
        data = <String, dynamic>{'ok': false, 'error': 'unexpected'};
      }
      return Response(jsonEncode(data), 200,
          headers: const <String, String>{
            'content-type': 'application/json; charset=utf-8',
          });
    }));
    final operations = LauncherMomentsOperations(api);
    await expectLater(
      operations.waitResult('job-2'),
      throwsA(isA<LauncherApiException>().having((error) => error.message,
          'message', '操作结果待确认，请在微信中核实，不要重复操作')),
    );
    expect(resultCalls, 1);
    api.close();
  });
}
