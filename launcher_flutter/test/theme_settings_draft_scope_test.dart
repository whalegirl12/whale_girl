import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/theme/theme_settings_drafts.dart';

void main() {
  test('replace supports optional removal and commit keeps edits made in flight', () {
    final drafts = ThemeSettingsDrafts();
    drafts.open('launcher/plugin-settings/demo/schema-a', {'enabled': true, 'label': 'old'});
    drafts.replace('launcher/plugin-settings/demo/schema-a', {'enabled': false});
    expect(drafts.read('launcher/plugin-settings/demo/schema-a'), {'enabled': false});
    drafts.replace('launcher/plugin-settings/demo/schema-a', {'enabled': true, 'label': 'editing'});
    final submitted = {'enabled': false, 'label': 'saved'};
    drafts.commit('launcher/plugin-settings/demo/schema-a', submitted);
    drafts.replace('launcher/plugin-settings/demo/schema-a', {'enabled': true, 'label': 'new edit'});
    expect(drafts.read('launcher/plugin-settings/demo/schema-a'),
        {'enabled': true, 'label': 'new edit'});
  });

  test('schema digest scopes isolate replacement package values', () {
    final drafts = ThemeSettingsDrafts();
    drafts.open('launcher/theme-settings/demo/aaaa', {'density': 1});
    drafts.open('launcher/theme-settings/demo/bbbb', {'density': 'compact'});
    expect(drafts.read('launcher/theme-settings/demo/aaaa')['density'], 1);
    expect(drafts.read('launcher/theme-settings/demo/bbbb')['density'], 'compact');
  });
}
