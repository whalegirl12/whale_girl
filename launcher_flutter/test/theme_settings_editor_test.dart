import 'package:flutter_test/flutter_test.dart';

import 'package:whale_launcher/ui/widgets/theme_settings_editor.dart';

void main() {
  test('changed keys are calculated from the submitted save snapshot', () {
    final definitions = <Map<String, dynamic>>[
      {'key': 'accent', 'type': 'number'},
      {'key': 'compact', 'type': 'boolean'},
    ];
    final previous = <String, Object?>{'accent': 0.2, 'compact': false};
    final submitted = <String, Object?>{'accent': 0.8, 'compact': false};
    final newerDraft = <String, Object?>{'accent': 0.8, 'compact': true};

    expect(themeSettingChangedKeys(definitions, previous, submitted), ['accent']);
    expect(themeSettingChangedKeys(definitions, previous, newerDraft),
        ['accent', 'compact']);
  });
}
