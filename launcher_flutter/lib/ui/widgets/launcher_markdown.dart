import 'package:material_ui/material_ui.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../../app/launcher_theme.dart';
import '../../data/theme/launcher_theme_package.dart';
import '../tokens/launcher_tokens.dart';

/// Markdown 使用 Flutter 原生 Material，必须显式传入启动器主题的所有文档样式。
class LauncherMarkdown extends StatelessWidget {
  const LauncherMarkdown({
    super.key,
    required this.data,
    this.imageBuilder,
    this.onTapLink,
  });

  final String data;
  final MarkdownImageBuilder? imageBuilder;
  final MarkdownTapLinkCallback? onTapLink;

  @override
  Widget build(BuildContext context) {
    final launcher =
        context.dependOnInheritedWidgetOfExactType<LauncherTheme>();
    final colors = launcher?.colors ??
        (Theme.of(context).brightness == Brightness.dark
            ? LauncherColors.dark()
            : LauncherColors.light());
    final tokens = launcher?.tokens ?? const LauncherChromeTokens();
    final body = TextStyle(
      fontFamily: tokens.fontFamily,
      fontFamilyFallback: const [
        'Microsoft YaHei UI',
        'Noto Sans CJK SC',
        'Segoe UI'
      ],
      color: colors.text2,
      fontSize: tokens.font('body', 14, 'size'),
      height: tokens.font('body', 1.7, 'lineHeight'),
      letterSpacing: tokens.font('body', 0, 'letterSpacing'),
    );
    TextStyle heading(double size) => body.copyWith(
          color: colors.text,
          fontSize: size * tokens.font('title', 24, 'size') / 24,
          fontWeight: tokens.fontWeight('title', 600),
          height: 1.4,
        );
    return Align(
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: MarkdownBody(
          data: data.replaceFirst('\uFEFF', ''),
          selectable: true,
          imageBuilder: imageBuilder,
          onTapLink: onTapLink,
          styleSheet: MarkdownStyleSheet(
            p: body,
            h1: heading(28),
            h2: heading(22),
            h3: heading(18),
            h4: heading(16),
            h5: heading(15),
            h6: heading(14),
            h1Padding: const EdgeInsets.only(top: 8, bottom: 8),
            h2Padding: const EdgeInsets.only(top: 16, bottom: 4),
            h3Padding: const EdgeInsets.only(top: 10, bottom: 2),
            h4Padding: const EdgeInsets.only(top: 8),
            h5Padding: const EdgeInsets.only(top: 6),
            h6Padding: const EdgeInsets.only(top: 6),
            a: TextStyle(
                color: colors.accent, decoration: TextDecoration.underline),
            strong: const TextStyle(fontWeight: FontWeight.w600),
            em: const TextStyle(fontStyle: FontStyle.italic),
            del: const TextStyle(decoration: TextDecoration.lineThrough),
            img: body,
            checkbox: body.copyWith(color: colors.accent),
            listBullet: body,
            listIndent: 24,
            listBulletPadding: const EdgeInsets.only(right: 8),
            blockquote: body,
            blockquotePadding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            blockquoteDecoration: BoxDecoration(
              color: colors.fieldBg,
              border: Border(left: BorderSide(color: colors.accent, width: 3)),
            ),
            code: body.copyWith(
              color: colors.text,
              fontFamily: 'Consolas',
              fontSize: tokens.font('code', 13, 'size'),
              fontWeight: tokens.fontWeight('code', 400),
              backgroundColor: colors.fieldBg,
              height: 1.6,
            ),
            codeblockPadding: const EdgeInsets.all(16),
            codeblockDecoration: BoxDecoration(
              color: colors.fieldBg,
              border: Border.all(color: colors.line),
              borderRadius: BorderRadius.circular(8),
            ),
            tableHead:
                body.copyWith(color: colors.text, fontWeight: FontWeight.w600),
            tableBody:
                body.copyWith(fontSize: tokens.font('table', 13, 'size')),
            tableHeadCellsDecoration: BoxDecoration(color: colors.fieldBg),
            tableBorder: TableBorder.all(color: colors.line),
            tableColumnWidth: const IntrinsicColumnWidth(),
            tableCellsPadding:
                const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            horizontalRuleDecoration: BoxDecoration(
              border: Border(top: BorderSide(color: colors.line)),
            ),
            blockSpacing: 14,
          ),
        ),
      ),
    );
  }
}
