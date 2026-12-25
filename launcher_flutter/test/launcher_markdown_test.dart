import 'dart:io';

import 'package:material_ui/material_ui.dart';
// Markdown 内部使用原生 SelectableText，检查真实生成的文字。
// ignore: deprecated_member_use
import 'package:flutter/material.dart' as flutter;
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_markdown.dart';

const samples = '''
# 一级标题
## 二级标题
### 三级标题
#### 四级标题
##### 五级标题
###### 六级标题

正文与 **加粗文字**、*斜体文字*、~~删除文字~~、[链接文字](https://example.com)。

> 引用文字

- 列表文字

1. 编号文字

`行内代码`

```json
{"enabled": true}
```

| 表头文字 | 第二列 |
| --- | --- |
| 单元文字 | 表格内容 |

---
''';

Widget document(String data, LauncherColors colors) => LauncherTheme(
      colors: colors,
      config: const LauncherUiConfig(),
      child: MaterialApp(
        theme: buildLauncherTheme(colors),
        home: Scaffold(
          body: SingleChildScrollView(child: LauncherMarkdown(data: data)),
        ),
      ),
    );

void main() {
  for (final colors in [LauncherColors.dark(), LauncherColors.light()]) {
    testWidgets('all Markdown text uses theme colors on ${colors.bg}',
        (tester) async {
      await tester.pumpWidget(document(samples, colors));
      await tester.pumpAndSettle();
      final seen = <String, Color?>{};
      void visit(InlineSpan span, Color? inherited) {
        final color = span.style?.color ?? inherited;
        if (span is TextSpan) {
          if (span.text?.isNotEmpty == true) seen[span.text!] = color;
          for (final child in span.children ?? <InlineSpan>[]) {
            visit(child, color);
          }
        }
      }

      for (final widget in tester.widgetList<flutter.SelectableText>(
          find.byType(flutter.SelectableText))) {
        if (widget.textSpan != null) {
          visit(widget.textSpan!, widget.style?.color);
        }
      }
      for (final text in [
        '一级标题',
        '二级标题',
        '三级标题',
        '四级标题',
        '五级标题',
        '六级标题',
        '表头文字',
        '行内代码'
      ]) {
        expect(seen[text], colors.text, reason: text);
      }
      for (final text in ['引用文字', '列表文字', '编号文字', '单元文字']) {
        expect(seen[text], colors.text2, reason: text);
      }
      expect(seen['链接文字'], colors.accent);
      expect(tester.takeException(), isNull);
    });

    for (final width in [390.0, 1440.0]) {
      testWidgets('bundled documents fit width $width on ${colors.bg}',
          (tester) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        for (final name in ['插件下载指南', '插件免责声明', '插件作者入门', '插件市场规范', '插件安全检测']) {
          final text = File('../docs/$name.md').readAsStringSync();
          await tester.pumpWidget(document(text, colors));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: name);
          final richTexts = find.descendant(
              of: find.byType(LauncherMarkdown),
              matching: find.byType(flutter.SelectableText));
          expect(richTexts, findsWidgets);
          for (final rich in richTexts.evaluate()) {
            // 表格和代码允许在自己的横向滚动区域内超过正文宽度。
            var horizontal = false;
            rich.visitAncestorElements((ancestor) {
              final widget = ancestor.widget;
              if (widget is SingleChildScrollView &&
                  widget.scrollDirection == Axis.horizontal) {
                horizontal = true;
              }
              return true;
            });
            if (horizontal) continue;
            expect((rich.renderObject! as RenderBox).size.width,
                lessThanOrEqualTo(width < 900 ? width : 900),
                reason: name);
          }
        }
      });
    }
  }

  testWidgets('wide tables scroll horizontally inside a narrow document',
      (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final columns = List.generate(10, (i) => 'column$i').join(' | ');
    final separators = List.filled(10, '---').join(' | ');
    await tester.pumpWidget(document(
        '| $columns |\n| $separators |\n| $columns |', LauncherColors.dark()));
    await tester.pumpAndSettle();
    final horizontal = find.byWidgetPredicate((widget) =>
        widget is SingleChildScrollView &&
        widget.scrollDirection == Axis.horizontal);
    expect(horizontal, findsOneWidget);
    await tester.drag(horizontal, const Offset(-400, 0));
    await tester.pumpAndSettle();
    final scrollable = tester.state<ScrollableState>(find
        .descendant(of: horizontal, matching: find.byType(Scrollable))
        .first);
    expect(scrollable.position.pixels, greaterThan(0));
    expect(tester.takeException(), isNull);
  });
}
