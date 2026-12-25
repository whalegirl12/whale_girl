import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/ui/pages/settings_page.dart';

void main() {
  test('chat probe result reads message and sample from the probe object', () {
    final status = formatServiceTestStatus(<String, dynamic>{
      'ok': true,
      'probe': <String, dynamic>{
        'ok': true,
        'provider': 'deepseek',
        'providerLabel': 'DeepSeek 官方',
        'model': 'deepseek-flash',
        'baseUrl': 'https://api.deepseek.com',
        'ms': 12,
        'sample': '咕噜',
      },
    });
    expect(status, '接口调用成功 咕噜');
    expect(status, isNot(contains('{provider')));
    expect(status, isNot(contains('probe')));
  });

  test('top-level message/sample still work and win over probe fields', () {
    expect(
        formatServiceTestStatus(<String, dynamic>{
          'ok': true,
          'message': '搜索接口调用成功，返回 1 条结果（不使用其他搜索源兜底）',
        }),
        '搜索接口调用成功，返回 1 条结果（不使用其他搜索源兜底）');
    expect(
        formatServiceTestStatus(<String, dynamic>{
          'ok': true,
          'message': '语音识别调用成功',
          'sample': '你好',
        }),
        '语音识别调用成功 你好');
    expect(
        formatServiceTestStatus(<String, dynamic>{
          'ok': true,
          'sample': '红色',
          'vision': <String, dynamic>{'provider': 'visual'},
        }),
        '接口调用成功 红色');
    expect(
        formatServiceTestStatus(<String, dynamic>{
          'ok': true,
          'message': '顶层文案',
          'sample': '顶层样例',
          'probe': <String, dynamic>{
            'message': '嵌套文案',
            'sample': '嵌套样例',
          },
        }),
        '顶层文案 顶层样例');
  });

  test('probe without text never leaks a Map or empty sample suffix', () {
    expect(
        formatServiceTestStatus(<String, dynamic>{
          'ok': true,
          'probe': <String, dynamic>{
            'ok': true,
            'provider': 'deepseek',
            'ms': 3,
          },
        }),
        '接口调用成功');
    expect(
        formatServiceTestStatus(<String, dynamic>{
          'ok': true,
          'message': '',
          'probe': '旧版探针文本',
        }),
        '旧版探针文本');
    expect(
        formatServiceTestStatus(<String, dynamic>{
          'ok': true,
          'message': 42,
          'sample': <String, dynamic>{'bad': true},
        }),
        '接口调用成功');
  });
}
