import 'package:material_ui/material_ui.dart';

import '../data/theme/launcher_theme_package.dart';
import '../ui/tokens/launcher_tokens.dart';

class LauncherTheme extends InheritedWidget {
  const LauncherTheme({
    super.key,
    required this.colors,
    required this.config,
    this.tokens = const LauncherChromeTokens(),
    required super.child,
  });

  final LauncherColors colors;
  final dynamic config;
  final LauncherChromeTokens tokens;

  static LauncherTheme of(BuildContext context) {
    final theme = context.dependOnInheritedWidgetOfExactType<LauncherTheme>();
    assert(theme != null, 'LauncherTheme is missing');
    return theme!;
  }

  @override
  bool updateShouldNotify(LauncherTheme oldWidget) =>
      colors != oldWidget.colors ||
      config != oldWidget.config ||
      tokens != oldWidget.tokens;
}

ThemeData buildLauncherTheme(
  LauncherColors c, {
  LauncherChromeTokens tokens = const LauncherChromeTokens(),
}) {
  final base = ThemeData(
    brightness:
        c.bg.computeLuminance() < 0.5 ? Brightness.dark : Brightness.light,
    useMaterial3: true,
    visualDensity: VisualDensity.compact,
    scaffoldBackgroundColor: c.bg,
    fontFamily: tokens.fontFamily,
    fontFamilyFallback: const <String>[
      'Microsoft YaHei',
      'Segoe UI',
      'Noto Sans CJK SC'
    ],
  );
  return base.copyWith(
    colorScheme: ColorScheme.fromSeed(
      seedColor: c.accent,
      brightness: base.brightness,
      surface: c.cardBg,
      error: c.bad,
    ),
    textTheme: base.textTheme
        .apply(
          bodyColor: c.text,
          displayColor: c.text,
          fontFamily: tokens.fontFamily,
        )
        .copyWith(
          bodyMedium: base.textTheme.bodyMedium?.copyWith(
              fontSize: tokens.font('body', LauncherTokens.body, 'size'),
              fontWeight: tokens.fontWeight('body', 400),
              height: tokens.font('body', 1.2, 'lineHeight'),
              letterSpacing: tokens.font('body', 0, 'letterSpacing')),
          bodySmall: base.textTheme.bodySmall?.copyWith(
              fontSize: tokens.font('caption', LauncherTokens.small, 'size'),
              fontWeight: tokens.fontWeight('caption', 400),
              height: tokens.font('caption', 1.35, 'lineHeight'),
              letterSpacing: tokens.font('caption', 0, 'letterSpacing')),
          titleLarge: base.textTheme.titleLarge?.copyWith(
              fontSize: tokens.font('title', 22, 'size'),
              fontWeight: tokens.fontWeight('title', 700),
              height: tokens.font('title', 1.15, 'lineHeight'),
              letterSpacing: tokens.font('title', 0, 'letterSpacing')),
          titleMedium: base.textTheme.titleMedium?.copyWith(
              fontSize: tokens.font('value', 17, 'size'),
              fontWeight: tokens.fontWeight('value', 600),
              height: tokens.font('value', 1.2, 'lineHeight'),
              letterSpacing: tokens.font('value', 0, 'letterSpacing')),
          labelLarge: base.textTheme.labelLarge?.copyWith(
              fontSize: tokens.font('control', LauncherTokens.control, 'size'),
              fontWeight: tokens.fontWeight('control', 600),
              height: tokens.font('control', 1.2, 'lineHeight'),
              letterSpacing: tokens.font('control', 0, 'letterSpacing')),
          labelMedium: base.textTheme.labelMedium?.copyWith(
              fontSize: tokens.font('label', LauncherTokens.label, 'size'),
              fontWeight: tokens.fontWeight('label', 500),
              height: tokens.font('label', 1.2, 'lineHeight'),
              letterSpacing: tokens.font('label', 0, 'letterSpacing')),
        ),
    dividerColor: c.line,
    iconTheme:
        IconThemeData(color: c.muted, size: tokens.font('icon', 17, 'size')),
    sliderTheme: SliderThemeData(
      activeTrackColor: c.accent,
      inactiveTrackColor: c.line,
      thumbColor: c.accent,
      overlayColor: c.accent.withValues(alpha: 0.16),
      trackHeight: tokens.sliderTrackHeight,
      thumbShape:
          RoundSliderThumbShape(enabledThumbRadius: tokens.sliderThumbRadius),
      overlayShape:
          RoundSliderOverlayShape(overlayRadius: tokens.sliderThumbRadius + 4),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith<Color?>((states) =>
          states.contains(WidgetState.selected) ? c.accent : c.fieldBg),
      checkColor: WidgetStatePropertyAll<Color>(c.bg),
      side: BorderSide(color: c.idle),
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.checkboxRadius)),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith<Color?>((states) =>
          states.contains(WidgetState.selected) ? c.accent : c.muted),
      trackColor: WidgetStateProperty.resolveWith<Color?>((states) =>
          states.contains(WidgetState.selected) ? c.accentDim : c.fieldBg),
      trackOutlineColor: WidgetStatePropertyAll<Color>(c.line),
      padding: tokens.switchPadding < 0
          ? null
          : EdgeInsets.all(tokens.switchPadding),
      materialTapTargetSize: tokens.switchTapTarget == 'shrink'
          ? MaterialTapTargetSize.shrinkWrap
          : MaterialTapTargetSize.padded,
    ),
    chipTheme: ChipThemeData(
      backgroundColor: c.chipBg,
      selectedColor: c.accentDim,
      side: BorderSide(color: c.line),
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.chipRadius)),
      labelStyle: TextStyle(
          color: c.text2,
          fontSize: tokens.font('label', LauncherTokens.body, 'size'),
          fontWeight: tokens.fontWeight('label', 500)),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: c.accent,
      linearTrackColor: c.line,
      circularTrackColor: c.line,
      linearMinHeight: tokens.progressThickness,
      borderRadius: BorderRadius.circular(tokens.progressRadius),
      strokeWidth: tokens.progressThickness,
    ),
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    hoverColor: c.hover,
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStatePropertyAll<Color>(c.scrollThumb),
      trackColor: WidgetStatePropertyAll<Color>(Colors.transparent),
      thickness: const WidgetStatePropertyAll<double>(6),
      radius: const Radius.circular(6),
      thumbVisibility: const WidgetStatePropertyAll<bool>(true),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: (tokens.dialogSurface ?? c.popupBg).withValues(alpha: 1),
      surfaceTintColor: Colors.transparent,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: c.popupBg.withValues(alpha: 1),
        border: Border.all(color: c.cardBorder),
        borderRadius: BorderRadius.circular(7),
      ),
      textStyle: TextStyle(
          color: c.text,
          fontSize: tokens.font('tooltip', LauncherTokens.small, 'size'),
          fontWeight: tokens.fontWeight('tooltip', 400)),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
      backgroundColor: c.primaryBg,
      foregroundColor: c.primaryFg,
      minimumSize: Size(0, tokens.buttonHeight),
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.buttonRadius)),
    )),
    outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
      foregroundColor: c.text2,
      minimumSize: Size(0, tokens.buttonHeight),
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.buttonRadius)),
      side: BorderSide(color: c.line),
    )),
    textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
      foregroundColor: c.accent,
      minimumSize: Size(0, tokens.buttonHeight),
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.buttonRadius)),
    )),
    inputDecorationTheme: InputDecorationTheme(
      filled: tokens.inputStyle == 'filled',
      fillColor: c.fieldBg,
      isDense: true,
      contentPadding: EdgeInsets.symmetric(
          horizontal: 12, vertical: (tokens.inputHeight - 20) / 2),
      prefixIconConstraints: BoxConstraints.tightFor(
          width: tokens.inputHeight, height: tokens.inputHeight),
      suffixIconConstraints: BoxConstraints(
        minWidth: tokens.inputHeight,
        minHeight: tokens.inputHeight,
        maxHeight: tokens.inputHeight,
      ),
      hintStyle: TextStyle(
          color: c.dim,
          fontSize: tokens.font('input', LauncherTokens.field, 'size'),
          fontWeight: tokens.fontWeight('input', 400),
          height: tokens.font('input', 1, 'lineHeight'),
          letterSpacing: tokens.font('input', 0, 'letterSpacing')),
      labelStyle: TextStyle(
          color: c.muted,
          fontSize: tokens.font('input', LauncherTokens.label, 'size'),
          fontWeight: tokens.fontWeight('input', 400),
          height: tokens.font('input', 1.2, 'lineHeight'),
          letterSpacing: tokens.font('input', 0, 'letterSpacing')),
      border: tokens.inputStyle == 'underline'
          ? UnderlineInputBorder(borderSide: BorderSide(color: c.fieldBorder))
          : OutlineInputBorder(
              borderRadius: BorderRadius.circular(tokens.inputRadius),
              borderSide: BorderSide(color: c.fieldBorder)),
      enabledBorder: tokens.inputStyle == 'underline'
          ? UnderlineInputBorder(borderSide: BorderSide(color: c.fieldBorder))
          : OutlineInputBorder(
              borderRadius: BorderRadius.circular(tokens.inputRadius),
              borderSide: BorderSide(color: c.fieldBorder)),
      focusedBorder: tokens.inputStyle == 'underline'
          ? UnderlineInputBorder(
              borderSide: BorderSide(color: c.accent, width: 2))
          : OutlineInputBorder(
              borderRadius: BorderRadius.circular(tokens.inputRadius),
              borderSide: BorderSide(color: c.accent)),
    ),
  );
}
