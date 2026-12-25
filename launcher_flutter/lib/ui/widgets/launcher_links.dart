import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'launcher_markdown.dart';
import 'launcher_widgets.dart';

Future<void> openLauncherLink(BuildContext context, String url) async {
  try {
    if (await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication)) {
      return;
    }
  } catch (_) {
    // 没有关联浏览器时保留可复制的地址。
  }
  if (context.mounted) {
    await showAppDialog(context,
        title: '无法打开浏览器', body: '请复制以下地址到浏览器中打开。\n\n$url', confirm: '知道了');
  }
}

Future<void> showLauncherFeed(BuildContext context,
    {required String title,
    required Future<String> Function() load,
    String? releasePage}) async {
  Future<String>? request;
  await showDialog<void>(
      context: context,
      builder: (dialog) => LauncherDialog(
            width: 460,
            title: H2(title),
            actions: [
              LauncherButton('关闭', onPressed: () => Navigator.pop(dialog)),
              if (releasePage != null)
                LauncherButton('打开发布页',
                    kind: LauncherButtonKind.primary,
                    onPressed: () => openLauncherLink(dialog, releasePage)),
            ],
            child: FutureBuilder<String>(
                future: request ??= Future.sync(load),
                builder: (_, snapshot) {
                  if (snapshot.hasError) return const Small('获取失败，请检查网络后重试。');
                  if (!snapshot.hasData) return const Small('正在获取，请稍候…');
                  return LauncherMarkdown(data: snapshot.requireData);
                }),
          ));
}
