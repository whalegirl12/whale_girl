import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/theme/theme_runtime_subscription.dart';

class _Source extends ChangeNotifier {
  void change() => notifyListeners();
  bool get listening => hasListeners;
}

void main() {
  test(
      'sends initial state, deduplicates unrelated updates and removes listener',
      () {
    final source = _Source();
    var running = false;
    final received = <Map<String, Object?>>[];
    final subscription = ThemeRuntimeSubscription(
        source: source,
        readStatus: () => {
              'ok': true,
              'result': <String, Object?>{'running': running}
            },
        emit: received.add);
    subscription.start();
    subscription.start();
    source.change();
    expect(received, hasLength(1));
    expect(source.listening, true);
    running = true;
    source.change();
    expect(received.last['running'], true);
    expect(received, hasLength(2));
    subscription.stop();
    subscription.stop();
    expect(source.listening, false);
    source.change();
    expect(received, hasLength(2));
    subscription.start();
    expect(received, hasLength(3));
    subscription.stop();
    source.dispose();
  });
  test(
      'inactive theme stops receiving updates without emitting an error payload',
      () {
    final source = _Source();
    var active = true;
    final received = <Map<String, Object?>>[];
    final subscription = ThemeRuntimeSubscription(
        source: source,
        readStatus: () => active
            ? {
                'ok': true,
                'result': <String, Object?>{'running': true}
              }
            : {
                'ok': false,
                'error': {'code': 'THEME_INACTIVE'}
              },
        emit: received.add);
    subscription.start();
    active = false;
    source.change();
    expect(received, hasLength(1));
    expect(source.listening, false);
    source.dispose();
  });

  test('settings changes are emitted independently from runtime changes', () {
    final source = _Source();
    var settings = <String, Object?>{'theme': 'dark'};
    final received = <Map<String, Object?>>[];
    final subscription = ThemeRuntimeSubscription(
      source: source,
      readStatus: () => {
        'ok': true,
        'result': <String, Object?>{'running': true}
      },
      emit: (_) {},
      readSettings: () => {'ok': true, 'result': settings},
      emitSettings: received.add,
    );

    subscription.start();
    source.change();
    settings = <String, Object?>{'theme': 'light'};
    source.change();

    expect(received, [
      {'theme': 'dark'},
      {'theme': 'light'},
    ]);
    subscription.stop();
    source.dispose();
  });

  test('storage changes use a separate channel and deduplicate revisions', () {
    final source = _Source();
    Map<String, Object?>? change;
    final received = <Map<String, Object?>>[];
    final subscription = ThemeRuntimeSubscription(
      source: source,
      readStatus: () => {
        'ok': true,
        'result': <String, Object?>{'running': true}
      },
      emit: (_) {},
      readStorageChange: () => change,
      emitStorageChange: received.add,
    );

    subscription.start();
    change = <String, Object?>{
      'revision': 1,
      'operation': 'set',
      'key': 'layout',
    };
    source.change();
    source.change();
    change = <String, Object?>{'revision': 2, 'operation': 'clear'};
    source.change();

    expect(received, [
      {'revision': 1, 'operation': 'set', 'key': 'layout'},
      {'revision': 2, 'operation': 'clear'},
    ]);
    subscription.stop();
    source.dispose();
  });

  test('navigation changes are independent, deduplicated and stop with theme',
      () {
    final source = _Source();
    var page = 'status';
    var active = true;
    final received = <Map<String, Object?>>[];
    final subscription = ThemeRuntimeSubscription(
      source: source,
      readStatus: () => active
          ? {
              'ok': true,
              'result': <String, Object?>{'running': true}
            }
          : {
              'ok': false,
              'error': {'code': 'THEME_INACTIVE'}
            },
      emit: (_) {},
      readNavigation: () => {
        'ok': true,
        'result': <String, Object?>{'page': page}
      },
      emitNavigation: received.add,
    );
    subscription.start();
    source.change();
    page = 'themes';
    source.change();
    source.change();
    active = false;
    page = 'settings';
    source.change();
    expect(received, [
      {'page': 'status'},
      {'page': 'themes'}
    ]);
    expect(source.listening, false);
    source.dispose();
  });
}
