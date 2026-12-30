import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import 'app/launcher_controller.dart';
import 'app/launcher_theme.dart';
import 'app/window_geometry.dart';
import 'data/theme/launcher_theme_package.dart';
import 'platform/launcher_platform.dart';
import 'ui/shell/launcher_shell.dart';
import 'ui/tokens/launcher_tokens.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final runningInTest = Platform.environment.containsKey('FLUTTER_TEST');
  if (!runningInTest &&
      (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    await windowManager.ensureInitialized();
    final display = await screenRetriever.getPrimaryDisplay();
    final visible = display.visibleSize ?? display.size;
    final options = WindowOptions(
      size: launcherWindowSize(visible),
      minimumSize: const Size(
        LauncherTokens.minWindowWidth,
        LauncherTokens.minWindowHeight,
      ),
      center: true,
      title: '鲸鲸',
      // Windows 上传入透明色会启用系统透明合成。留空沿用普通 Win32 窗口。
      backgroundColor: Platform.isWindows ? null : Colors.transparent,
      skipTaskbar: false,
    );
    // 拦截窗口关闭：Windows 点 × 时由 onWindowClose 先弹「最小化到后台 / 退出鲸鲸」，
    // Linux 走同一入口按 keep-running/stop-runtime 设置处理。不拦截就只能原生直接关掉。
    await windowManager.setPreventClose(Platform.isLinux || Platform.isWindows);
    await windowManager.waitUntilReadyToShow(options, () async {
      await windowManager.show();
      await windowManager.focus();
    });
  }
  final root = await LauncherPlatform.findRoot();
  final platform = LauncherPlatform(root);
  final controller = LauncherAppController(platform: platform);
  await controller.initialize();
  final requestedPage = Platform.environment['WHALE_LAUNCHER_PAGE'];
  if (requestedPage != null) {
    for (final page in LauncherPage.values) {
      if (page.name == requestedPage) {
        controller.selectPage(page);
        break;
      }
    }
  }
  runApp(LauncherApp(controller: controller));
}

class LauncherApp extends StatelessWidget {
  const LauncherApp({super.key, required this.controller});
  final LauncherAppController controller;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final colors = controller.config.isDark
            ? LauncherColors.dark()
            : LauncherColors.light();
        final merged = colors.copyWith(
          accent: launcherColorFromHex(
            controller.config.accentColor,
            fallback: colors.accent,
          ),
          text: launcherColorFromHex(
            controller.config.textColor,
            fallback: colors.text,
          ),
          backdropTint: launcherColorFromHex(
            controller.config.tintColor,
            fallback: colors.backdropTint.withValues(
              alpha: controller.config.backdropOpacity,
            ),
          ),
          cardBg: colors.cardBg.withValues(
            alpha: controller.config.surfaceOpacity,
          ),
          ghostBg: colors.ghostBg.withValues(
            alpha: controller.config.surfaceOpacity,
          ),
          fieldBg: colors.fieldBg.withValues(
            alpha: controller.config.surfaceOpacity,
          ),
          popupBg: colors.popupBg.withValues(
            alpha: 1,
          ),
          surface3: colors.surface3.withValues(
            alpha: controller.config.surfaceOpacity,
          ),
        );
        final tokens = controller.activeTheme == null
            ? const LauncherChromeTokens()
            : LauncherChromeTokens.fromPackage(controller.activeTheme!);
        final themed = controller.activeTheme == null
            ? merged
            : applyThemePackage(merged, controller.activeTheme!);
        return LauncherTheme(
          colors: themed,
          config: controller.config,
          tokens: tokens,
          child: MaterialApp(
            title: '鲸鲸',
            debugShowCheckedModeBanner: false,
            theme: buildLauncherTheme(themed, tokens: tokens),
            builder: (context, child) {
              final media = MediaQuery.of(context);
              final content = child ?? const SizedBox.shrink();
              return MediaQuery(
                data: media.copyWith(
                  textScaler: TextScaler.linear(
                    media.textScaler.scale(1) * tokens.fontScale,
                  ),
                ),
                // 背景和弹窗可以半透明，但窗口底层必须覆盖整个客户区。
                child: Platform.isWindows
                    ? ColoredBox(
                        key: const ValueKey('windows-window-background'),
                        color: themed.bg.withAlpha(255),
                        child: content,
                      )
                    : content,
              );
            },
            home: LauncherShell(controller: controller),
          ),
        );
      },
    );
  }
}
