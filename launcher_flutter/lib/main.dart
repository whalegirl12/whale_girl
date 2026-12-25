import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import 'app/launcher_controller.dart';
import 'app/launcher_theme.dart';
import 'app/theme/theme_startup_guard.dart';
import 'app/window_geometry.dart';
import 'data/config/launcher_ui_config.dart';
import 'data/theme/launcher_theme_package.dart';
import 'platform/launcher_platform.dart';
import 'ui/shell/launcher_shell.dart';
import 'ui/tokens/launcher_tokens.dart';

Future<void> main(List<String> arguments) async {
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
    // Windows keeps the native close path. Linux intercepts once so the
    // configured keep-running/stop-runtime choice can be applied before exit.
    await windowManager.setPreventClose(Platform.isLinux);
    await windowManager.waitUntilReadyToShow(options, () async {
      await windowManager.show();
      await windowManager.focus();
    });
  }
  final root = await LauncherPlatform.findRoot();
  final platform = LauncherPlatform(root);
  final startupGuard = ThemeStartupGuard(platform.dataDirectory);
  final safeMode =
      ThemeStartupGuard.explicitlyRequested(arguments, Platform.environment) ||
          startupGuard.needsRecovery;
  final controller = LauncherAppController(
    platform: platform,
    themeStartupGuard: startupGuard,
  );
  await controller.initialize(skipThirdPartyThemes: safeMode);
  if (safeMode) {
    controller.statusText = '主题安全模式：已跳过第三方主题，可在原生页面重新应用主题';
  }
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
        final package = controller.activeTheme;
        // 内置偏好留在配置文件里，主题包从独立的基础色板开始绘制。
        final appearance = package == null
            ? controller.config
            : LauncherUiConfig(
                theme:
                    (package.colors['background']?.computeLuminance() ?? 0) < .5
                        ? 'dark'
                        : 'light',
                backdropBlur: 0,
                surfaceOpacity: 1,
                monet: false,
                textHalo: false,
              );
        final colors =
            appearance.isDark ? LauncherColors.dark() : LauncherColors.light();
        final merged = colors.copyWith(
          accent: launcherColorFromHex(
            appearance.accentColor,
            fallback: colors.accent,
          ),
          text: launcherColorFromHex(
            appearance.textColor,
            fallback: colors.text,
          ),
          backdropTint: launcherColorFromHex(
            appearance.tintColor,
            fallback: colors.backdropTint.withValues(
              alpha: appearance.backdropOpacity,
            ),
          ),
          cardBg: colors.cardBg.withValues(
            alpha: appearance.surfaceOpacity,
          ),
          ghostBg: colors.ghostBg.withValues(
            alpha: appearance.surfaceOpacity,
          ),
          fieldBg: colors.fieldBg.withValues(
            alpha: appearance.surfaceOpacity,
          ),
          popupBg: colors.popupBg.withValues(
            alpha: 1,
          ),
          surface3: colors.surface3.withValues(
            alpha: appearance.surfaceOpacity,
          ),
        );
        final tokens = package == null
            ? const LauncherChromeTokens()
            : LauncherChromeTokens.fromPackage(package);
        final themed =
            package == null ? merged : applyThemePackage(merged, package);
        return LauncherTheme(
          colors: themed,
          config: appearance,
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
