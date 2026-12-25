import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/theme/theme_settings_drafts.dart';

void main() {
  test('dirty draft survives reopening and discard restores committed values',
      () {
    final drafts = ThemeSettingsDrafts();
    drafts.open('theme-a/settings', {'density': 'normal', 'labels': true});
    drafts.update('theme-a/settings', {'density': 'compact'});

    // A recreated page opens the same host-owned scope with persisted values.
    drafts.open('theme-a/settings', {'density': 'normal', 'labels': true});

    expect(drafts.read('theme-a/settings'),
        {'density': 'compact', 'labels': true});
    expect(drafts.isDirty('theme-a/settings'), isTrue);
    drafts.discard('theme-a/settings');
    expect(
        drafts.read('theme-a/settings'), {'density': 'normal', 'labels': true});
    expect(drafts.isDirty('theme-a/settings'), isFalse);
  });

  test('scopes are isolated and successful commit advances the baseline', () {
    final drafts = ThemeSettingsDrafts();
    drafts.open('theme-a/settings', {'size': 10});
    drafts.open('theme-b/settings', {'size': 20});
    drafts.update('theme-a/settings', {'size': 12});
    drafts.update('theme-b/settings', {'size': 22});

    drafts.commit('theme-a/settings', {'size': 11});

    expect(drafts.read('theme-a/settings'), {'size': 11});
    expect(drafts.isDirty('theme-a/settings'), isFalse);
    expect(drafts.read('theme-b/settings'), {'size': 22});
    expect(drafts.isDirty('theme-b/settings'), isTrue);
  });

  test('reads are defensive and edits reject undeclared keys and bad scopes',
      () {
    final drafts = ThemeSettingsDrafts();
    drafts.open('theme-a/settings', {
      'items': <Object?>['one']
    });
    final outside = drafts.read('theme-a/settings');
    (outside['items'] as List<Object?>).add('outside');

    expect(drafts.read('theme-a/settings'), {
      'items': ['one']
    });
    expect(() => drafts.update('theme-a/settings', {'private': true}),
        throwsFormatException);
    expect(() => drafts.open('bad\nscope', const {}), throwsFormatException);
    expect(() => drafts.read('closed'), throwsStateError);
  });

  test('invalid JSON values are rejected before entering draft state', () {
    final drafts = ThemeSettingsDrafts();
    expect(() => drafts.open('theme-a/settings', {'callback': () {}}),
        throwsFormatException);
  });
}
