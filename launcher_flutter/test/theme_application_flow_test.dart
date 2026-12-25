import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/ui/pages/theme_application_flow.dart';

void main() {
  test('cancelled confirmation and failed form save never apply a theme',
      () async {
    var applied = false;
    final confirmed = await runThemeApplicationFlow(
      requiresConfirmation: true,
      confirm: () async => false,
      flushForms: () async => true,
      apply: () async => applied = true,
    );
    expect(confirmed, isFalse);
    expect(applied, isFalse);

    final saved = await runThemeApplicationFlow(
      requiresConfirmation: false,
      confirm: () async => fail('unexpected confirmation'),
      flushForms: () async => false,
      apply: () async => applied = true,
    );
    expect(saved, isFalse);
    expect(applied, isFalse);
  });

  test('theme is applied only after confirmation and pending forms are saved',
      () async {
    final order = <String>[];
    final applied = await runThemeApplicationFlow(
      requiresConfirmation: true,
      confirm: () async {
        order.add('confirm');
        return true;
      },
      flushForms: () async {
        order.add('save');
        return true;
      },
      apply: () async => order.add('apply'),
    );

    expect(applied, isTrue);
    expect(order, ['confirm', 'save', 'apply']);
  });
}
