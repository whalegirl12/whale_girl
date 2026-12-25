import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_update.dart';
import 'package:whale_launcher/data/api/launcher_update_policy.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';
import 'package:whale_launcher/ui/widgets/update_dialog.dart';

Widget wrap(Widget child) => LauncherTheme(
        colors: LauncherColors.dark(),
        config: const LauncherUiConfig(),
        child: MaterialApp(home: Scaffold(body: child)));

LauncherUpdateDecision decision(LauncherUpdatePolicy policy) {
  final release = LauncherUpdate.parse(
      '{"latest":"4.1.8","release_notes":"修复摘要","force_versions":[]}')!;
  return LauncherUpdateDecision(
      policy: policy,
      current: '4.1.6',
      release: release,
      warning: policy == LauncherUpdatePolicy.warn ? '桥接有问题的用户请更新' : '',
      message: policy == LauncherUpdatePolicy.kill ? '存在严重问题，已停止使用。' : '');
}

void main() {
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }

  testWidgets('强制更新与熔断不可关闭、不能点蒙层或返回跳过', (tester) async {
    for (final policy in [LauncherUpdatePolicy.force, LauncherUpdatePolicy.kill]) {
      final controller =
          LauncherAppController(platform: LauncherPlatform(Directory.systemTemp.path));
      addTearDown(controller.dispose);
      controller.version = '4.1.6';
      final request = Future.value(decision(policy));
      await tester.pumpWidget(wrap(Builder(
          builder: (context) => LauncherButton('open',
              onPressed: () => showDialog<void>(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) => UpdateDialog(
                      controller: controller,
                      request: request,
                      onExit: () async {}))))));
      await tester.tap(find.text('open'));
      await settle(tester);
      expect(find.text(policy == LauncherUpdatePolicy.kill ? '版本已停用' : '需要更新到 4.1.8'),
          findsOneWidget);
      expect(find.text('退出应用'), findsOneWidget);
      expect(find.text('关闭'), findsNothing);
      if (policy == LauncherUpdatePolicy.kill) {
        expect(find.text('存在严重问题，已停止使用。'), findsOneWidget);
      }
      // 点击蒙层、触发系统返回都不能绕过阻断。
      await tester.tapAt(const Offset(4, 4));
      await settle(tester);
      expect(find.byType(UpdateDialog), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(UpdateDialog), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    }
  });

  testWidgets('普通更新与警告更新可关闭，并展示专用警告', (tester) async {
    for (final policy in [LauncherUpdatePolicy.notify, LauncherUpdatePolicy.warn]) {
      final controller =
          LauncherAppController(platform: LauncherPlatform(Directory.systemTemp.path));
      addTearDown(controller.dispose);
      controller.version = '4.1.6';
      await tester.pumpWidget(wrap(Builder(
          builder: (context) => LauncherButton('open',
              onPressed: () => showDialog<void>(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) => UpdateDialog(
                      controller: controller,
                      request: Future.value(decision(policy))))))));
      await tester.tap(find.text('open'));
      await settle(tester);
      expect(find.text('关闭'), findsOneWidget);
      if (policy == LauncherUpdatePolicy.warn) {
        expect(find.text('更新提示：桥接有问题的用户请更新'), findsOneWidget);
      }
      if (Platform.isWindows) {
        expect(find.text('立即更新'), findsOneWidget);
      } else {
        expect(find.text('立即更新'), findsNothing);
      }
      await tester.tap(find.text('关闭'));
      await settle(tester);
      expect(find.byType(UpdateDialog), findsNothing);
    }
  });

  test('启动检查结论未出时先等待，force/kill 阻止启动内核', () async {
    final root = await Directory.systemTemp.createTemp('whale-update-');
    addTearDown(() => root.delete(recursive: true));
    final controller = LauncherAppController(platform: LauncherPlatform(root.path));
    addTearDown(controller.dispose);
    controller.version = '4.1.6';
    for (final policy in [LauncherUpdatePolicy.force, LauncherUpdatePolicy.kill]) {
      final check = Completer<LauncherUpdateDecision>();
      controller.applyUpdateDecision(
          LauncherUpdateDecision(policy: LauncherUpdatePolicy.none, current: '4.1.6'));
      controller.trackUpdateCheck(check.future);
      var finished = false;
      final start = controller.startAll().then((_) => finished = true);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(finished, isFalse, reason: '检查未出结论前不能先启动旧版内核');
      check.complete(decision(policy));
      await start;
      expect(controller.updateBlocked, isTrue);
      expect(controller.statusText, contains(policy == LauncherUpdatePolicy.kill ? '停用' : '需要更新'));
      expect(controller.kernelOwned, isFalse);
      expect(finished, isTrue);
    }
  });
}
