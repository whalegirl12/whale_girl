import 'package:flutter_test/flutter_test.dart';

import 'package:whale_launcher/app/theme/theme_load_deadline.dart';

void main() {
  testWidgets('slow WebView creation leaves five seconds for the document',
      (tester) async {
    var failures = 0;
    final deadline = ThemeLoadDeadline(onTimeout: () => failures++);
    deadline.start(creatingView: true);
    await tester.pump(const Duration(seconds: 9));
    expect(failures, 0);
    deadline.start();
    await tester.pump(const Duration(seconds: 5));
    expect(failures, 1);
    deadline.start(creatingView: true);
    await tester.pump(const Duration(seconds: 20));
    expect(failures, 2);
  });
  testWidgets('unfinished load times out once after five seconds',
      (tester) async {
    var failures = 0;
    final deadline = ThemeLoadDeadline(onTimeout: () => failures++);
    deadline.start();
    await tester.pump(const Duration(seconds: 4));
    expect(failures, 0);
    await tester.pump(const Duration(seconds: 1));
    expect(failures, 1);
    await tester.pump(const Duration(seconds: 10));
    expect(failures, 1);
  });

  testWidgets('completed failed or disposed load cancels deadline',
      (tester) async {
    var failures = 0;
    final deadline = ThemeLoadDeadline(onTimeout: () => failures++);
    deadline.start();
    deadline.cancel();
    deadline.cancel();
    await tester.pump(const Duration(seconds: 10));
    expect(failures, 0);
  });

  testWidgets('new navigation replaces previous load deadline', (tester) async {
    var failures = 0;
    final deadline = ThemeLoadDeadline(onTimeout: () => failures++);
    deadline.start();
    await tester.pump(const Duration(seconds: 4));
    deadline.start();
    await tester.pump(const Duration(seconds: 4));
    expect(failures, 0);
    await tester.pump(const Duration(seconds: 1));
    expect(failures, 1);
  });
}
