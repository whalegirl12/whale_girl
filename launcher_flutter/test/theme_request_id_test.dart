import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/ui/widgets/launcher_theme_surface.dart';

void main() {
  test('host validates request IDs and strips the envelope before dispatch',
      () {
    final parsed = parseThemeHostRequest({
      'id': 'page-a-1',
      'method': 'runtime.getStatus',
      'params': <String, Object?>{},
    });
    expect(parsed?.id, 'page-a-1');
    expect(parsed?.payload, {
      'method': 'runtime.getStatus',
      'params': <String, Object?>{},
    });

    for (final invalid in [
      {'method': 'runtime.getStatus', 'params': <String, Object?>{}},
      {
        'id': '../1',
        'method': 'runtime.getStatus',
        'params': <String, Object?>{}
      },
      {
        'id': List<String>.filled(97, 'x').join(),
        'method': 'runtime.getStatus',
        'params': <String, Object?>{}
      },
      {'id': 'valid-1', 'method': 'runtime.getStatus'},
      {
        'id': 'valid-1',
        'method': 'runtime.getStatus',
        'params': <String, Object?>{},
        'extra': true
      },
    ]) {
      expect(parseThemeHostRequest(invalid), isNull);
    }
  });

  test('host echoes the exact request ID on success and error responses', () {
    expect(
      correlateThemeHostResponse('page-a-1', {'ok': true, 'result': null}),
      {'id': 'page-a-1', 'ok': true, 'result': null},
    );
    expect(
      correlateThemeHostResponse('page-a-2', {
        'id': 'spoofed',
        'ok': false,
        'error': {'code': 'PERMISSION_DENIED'},
      }),
      {
        'id': 'page-a-2',
        'ok': false,
        'error': {'code': 'PERMISSION_DENIED'},
      },
    );
    expect(correlateThemeHostResponse('page-a-3', null), {
      'id': 'page-a-3',
      'ok': false,
      'error': {'code': 'INVALID_RESPONSE'},
    });
  });
}
