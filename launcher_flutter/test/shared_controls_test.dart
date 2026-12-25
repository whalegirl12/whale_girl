import 'dart:async';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';
import 'package:whale_launcher/ui/widgets/launcher_links.dart';
import 'package:whale_launcher/ui/widgets/launcher_markdown.dart';

Widget themed(Widget child) => LauncherTheme(
    colors: LauncherColors.dark(),
    config: const LauncherUiConfig(),
    child: MaterialApp(home: Scaffold(body: child)));

void main() {
  testWidgets('长菜单向上展开并定位当前项，方向键选择后可用 Esc 取消', (tester) async {
    String? picked;
    await tester.pumpWidget(themed(Align(
      alignment: Alignment.bottomRight,
      child: LauncherCombo(
        width: 100,
        items: List.generate(40, (i) => '选项 $i'),
        value: '选项 35',
        onChanged: (v) => picked = v,
      ),
    )));
    await tester.tap(find.byType(LauncherCombo));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.check_rounded).hitTestable(), findsOneWidget);
    expect(tester.getBottomRight(find.text('选项 36')).dy,
        lessThan(tester.getTopLeft(find.byType(LauncherCombo)).dy));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(picked, '选项 36');
    await tester.tap(find.byType(LauncherCombo));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.check_rounded), findsNothing);
    expect(picked, '选项 36');
  });

  testWidgets('禁用的操作不触发回调，菜单仍可继续选择', (tester) async {
    int? picked;
    await tester.pumpWidget(themed(Center(child: LauncherMenu<int>(
      items: const [
        LauncherMenuItem(value: 1, enabled: false, child: Text('禁用')),
        LauncherMenuItem(value: 2, child: Text('可用')),
      ],
      onSelected: (value) => picked = value,
      child: const Text('操作'),
    ))));
    await tester.tap(find.text('操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('禁用'));
    await tester.pumpAndSettle();
    expect(picked, isNull);
    await tester.tap(find.text('可用'));
    await tester.pumpAndSettle();
    expect(picked, 2);
  });

  testWidgets('update dialog can close while a slow mirror is pending',
      (tester) async {
    final result = Completer<String>();
    await tester.pumpWidget(themed(Builder(
        builder: (context) => LauncherButton('检查',
            onPressed: () => showLauncherFeed(context,
                title: '检查更新',
                load: () => result.future,
                releasePage:
                    'https://github.com/whalegirl12/whale_girl/releases')))));
    await tester.tap(find.text('检查'));
    await tester.pumpAndSettle();
    expect(find.text('正在获取，请稍候…'), findsOneWidget);
    expect(find.text('打开发布页'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    result.complete('已完成');
    await tester.pump();
    expect(find.text('已完成'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('announcement feed renders Markdown content', (tester) async {
    await tester.pumpWidget(themed(Builder(
        builder: (context) => LauncherButton('公告',
            onPressed: () => showLauncherFeed(context,
                title: '公告', load: () async => '### 维护通知\n\n- **服务**将短暂维护')))));
    await tester.tap(find.text('公告'));
    await tester.pumpAndSettle();
    expect(find.byType(LauncherMarkdown), findsOneWidget);
    expect(find.text('### 维护通知'), findsNothing);
    expect(find.text('- **服务**将短暂维护'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('refresh action uses one shared label and icon', (tester) async {
    var clicked = false;
    await tester
        .pumpWidget(themed(RefreshButton(onPressed: () => clicked = true)));
    expect(find.text('刷新'), findsOneWidget);
    expect(find.byIcon(Icons.refresh), findsOneWidget);
    await tester.tap(find.text('刷新'));
    expect(clicked, true);
  });

  for (final width in [260.0, 390.0, 600.0, 880.0, 1240.0]) {
    testWidgets('header right edge and overflow actions at $width',
        (tester) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var clicked = false;
      await tester.pumpWidget(themed(Align(
          alignment: Alignment.topLeft,
          child: PageHeader(title: '插件市场', actions: [
            LauncherButton('安装',
                kind: LauncherButtonKind.primary, onPressed: () {}),
            LauncherButton('重新读取当前配置', onPressed: () => clicked = true),
            LauncherButton('刷新', onPressed: () {}),
          ]))));
      final menu = find.byType(LauncherMenu<int>);
      final last = menu.evaluate().isNotEmpty
          ? menu
          : find.widgetWithText(LauncherButton, '刷新');
      expect(tester.getBottomRight(last).dx, closeTo(width, 1));
      expect(tester.getTopLeft(last).dy, lessThan(40));
      if (menu.evaluate().isNotEmpty) {
        await tester.tap(menu);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('重新读取当前配置').last);
      await tester.pumpAndSettle();
      expect(clicked, true);
      expect(tester.takeException(), isNull);
    });
  }

  for (final confirm in [true, false]) {
    testWidgets(
        'forced dialog explicit ${confirm ? 'confirm' : 'cancel'} works',
        (tester) async {
      bool? result;
      await tester.pumpWidget(themed(Builder(
          builder: (context) => LauncherButton('打开', onPressed: () async {
                result = await showAppDialog(context,
                    title: '确认操作', body: '内容', confirm: '执行', cancel: '返回');
              }))));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.text('确认操作'), findsOneWidget);
      await tester.tap(find.text(confirm ? '执行' : '返回'));
      await tester.pumpAndSettle();
      expect(result, confirm);
      expect(find.text('确认操作'), findsNothing);
    });
  }

  testWidgets('edits during a save are serialized and failed saves stay dirty',
      (tester) async {
    final key = GlobalKey<AutoSaveFormState>();
    final first = Completer<void>();
    var calls = 0;
    var fail = false;
    await tester.pumpWidget(themed(AutoSaveForm(
        key: key,
        save: () async {
          calls++;
          if (calls == 1) await first.future;
          if (fail) throw StateError('disk full');
        },
        child: const SizedBox())));
    key.currentState!.changed(immediate: true);
    await tester.pump(const Duration(milliseconds: 1));
    key.currentState!.changed();
    first.complete();
    await tester.pump(const Duration(milliseconds: 1));
    expect(calls, 2);
    expect(key.currentState!.hasPendingChanges, false);
    fail = true;
    key.currentState!.changed(immediate: true);
    await tester.pump(const Duration(milliseconds: 1));
    expect(key.currentState!.hasPendingChanges, true);
    fail = false;
    await key.currentState!.flush();
    expect(key.currentState!.hasPendingChanges, false);
    expect(calls, 4);
  });
  testWidgets('failed autosave is visible and retry saves latest values',
      (tester) async {
    final key = GlobalKey<AutoSaveFormState>();
    var fail = true;
    var calls = 0;
    await tester.pumpWidget(themed(AutoSaveForm(
        key: key,
        save: () async {
          calls++;
          if (fail) throw StateError('disk full');
        },
        child: const Text('表单'))));
    key.currentState!.changed();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.textContaining('尚未保存'), findsOneWidget);
    expect(await AutoSaveForm.flushAll(), false);
    fail = false;
    await tester.tap(find.text('重试保存'));
    await tester.pump();
    expect(find.textContaining('尚未保存'), findsNothing);
    expect(key.currentState!.hasPendingChanges, false);
    expect(calls, 3);
    expect(await AutoSaveForm.flushAll(), true);
  });

  testWidgets('close-time save has a hard deadline', (tester) async {
    final key = GlobalKey<AutoSaveFormState>();
    final pending = Completer<void>();
    await tester.pumpWidget(themed(AutoSaveForm(
        key: key, save: () => pending.future, child: const SizedBox())));
    key.currentState!.changed(immediate: true);
    final started = DateTime.now();
    final saved = await tester.runAsync(
      () => AutoSaveForm.flushAll(
        timeout: const Duration(milliseconds: 60),
      ),
    );
    final elapsed = DateTime.now().difference(started);
    expect(saved, false);
    expect(elapsed, lessThan(const Duration(milliseconds: 800)));
    pending.complete();
    await tester.runAsync(() => key.currentState!.flush());
    await tester.pump();
    expect(key.currentState!.hasPendingChanges, false);
  });
}
