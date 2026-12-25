import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app/launcher_theme.dart';
import '../../app/launcher_announcement_inbox.dart';
import '../../data/api/launcher_announcements.dart';
import 'launcher_links.dart';
import 'launcher_widgets.dart';

/// 兼容旧调用：没有已读状态的只读公告列表。
Future<void> showAnnouncementDialog(
  BuildContext context, {
  required Future<List<LauncherAnnouncement>> Function() load,
  VoidCallback? onCheckUpdate,
}) =>
    _showAnnouncementFeedDialog(
      context,
      request: () => Future.sync(load).then((items) => LauncherAnnouncementFeed(
            items: items,
            readIds: items.map((item) => item.id).toSet(),
          )),
      onCheckUpdate:
          onCheckUpdate == null ? null : () async => onCheckUpdate(),
    );

/// 公告中心：展示已读摘要与未读圆点；内容加载后通过 [onRead] 标记全部已读。
Future<void> showAnnouncementCenter(
  BuildContext context, {
  required Future<LauncherAnnouncementFeed> Function() load,
  Future<void> Function()? onRead,
  FutureOr<void> Function()? onCheckUpdate,
}) =>
    _showAnnouncementFeedDialog(
      context,
      request: () => Future.sync(load),
      onRead: onRead,
      onCheckUpdate: onCheckUpdate,
    );

Future<void> _showAnnouncementFeedDialog(
  BuildContext context, {
  required Future<LauncherAnnouncementFeed> Function() request,
  Future<void> Function()? onRead,
  FutureOr<void> Function()? onCheckUpdate,
}) async {
  var readScheduled = false;
  Future<LauncherAnnouncementFeed>? pending;
  await showDialog<void>(
    context: context,
    builder: (dialog) => LauncherDialog(
      width: 520,
      title: H2('公告'),
      actions: [
        LauncherButton('关闭', onPressed: () => Navigator.pop(dialog)),
      ],
      child: FutureBuilder<LauncherAnnouncementFeed>(
          future: pending ??= request(),
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const Small('获取失败，请检查网络后重试。');
            }
            if (!snapshot.hasData) return const Small('正在获取，请稍候…');
            final feed = snapshot.requireData;
            if (feed.items.isEmpty) return const Small('暂时没有公告。');
            if (!readScheduled && onRead != null) {
              readScheduled = true;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                unawaited(onRead());
              });
            }
            final unread = feed.unreadCount;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Small('共 ${feed.items.length} 条${unread > 0 ? ' · 未读 $unread 条' : ''}'),
                const SizedBox(height: 10),
                for (final item in feed.items)
                  _AnnouncementCard(
                    item: item,
                    unread: !feed.readIds.contains(item.id),
                    onCheckUpdate: onCheckUpdate,
                  ),
              ],
            );
          }),
    ),
  );
}

/// 单条公告提示（启动自动弹窗序列使用）。返回 false 表示「跳过本批」；
/// 最后一条无论点关闭还是动作都返回 true，不跳过其它未读。
Future<bool> showAnnouncementPopup(
  BuildContext context,
  LauncherAnnouncement item, {
  required bool moreAfter,
  FutureOr<void> Function()? onCheckUpdate,
}) async {
  final openUrl = item.canOpenUrl;
  final checkUpdate = item.canCheckUpdate && onCheckUpdate != null;
  final hasAction = openUrl || checkUpdate;
  final actionChosen = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialog) {
      final theme = LauncherTheme.of(dialog);
      final colors = theme.colors;
      return PopScope(
        canPop: false,
        child: LauncherDialog(
          width: 500,
          danger: item.level == 'critical',
          title: H2(item.title.isEmpty ? '公告' : item.title),
          actions: [
            if (hasAction)
              LauncherButton(moreAfter ? '跳过本批' : '知道了',
                  onPressed: () => Navigator.pop(dialog, false))
            else
              LauncherButton('知道了',
                  kind: LauncherButtonKind.primary,
                  onPressed: () => Navigator.pop(dialog, true)),
            if (hasAction)
              LauncherButton(
                openUrl ? '打开链接' : '检查更新',
                kind: LauncherButtonKind.primary,
                danger: openUrl && item.level == 'critical',
                onPressed: () => Navigator.pop(dialog, true),
              ),
          ],
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                item.body,
                style: TextStyle(
                  color: colors.text2,
                  fontSize: theme.tokens.font('dialog', 14, 'size'),
                  height: theme.tokens.font('dialog', 1.55, 'lineHeight'),
                ),
              ),
              if (item.publishedDate.isNotEmpty) ...[
                const SizedBox(height: 10),
                Small(item.publishedDate),
              ],
            ],
          ),
        ),
      );
    },
  );

  final actionTaken = hasAction && actionChosen == true;
  if (actionTaken && openUrl) {
    if (!context.mounted) return true;
    if (!LauncherAnnouncements.isAllowedUrl(item.url)) {
      await showAppDialog(context,
          title: '公告',
          body: '这条公告的链接不在允许的域名内，已拒绝打开。',
          confirm: '知道了');
    } else {
      openLauncherLink(context, item.url);
    }
  } else if (actionTaken && checkUpdate) {
    await Future<void>.sync(() => onCheckUpdate());
  }
  if (!moreAfter) return true;
  return actionTaken;
}

/// 启动时按 config 顺序弹出未读公告，最多 [LauncherNoticeConfig.maxPopupsPerLaunch] 条。
/// 每条展示后记已读；用户点「跳过本批」时，把本批尚未展示的也记已读。
Future<bool> showStartupAnnouncementPopups(
  BuildContext context,
  LauncherAnnouncementInbox inbox, {
  FutureOr<void> Function()? onCheckUpdate,
}) async {
  final batch = inbox.startupPopupBatch;
  if (batch.isEmpty) return false;
  final delay = inbox.config.popupDelay;
  if (delay > Duration.zero) await Future<void>.delayed(delay);
  if (!context.mounted) return false;
  final pending = batch
      .where((item) => inbox.unreadIds.contains(item.id))
      .toList(growable: false);
  var shown = false;
  for (var index = 0; index < pending.length; index++) {
    if (!context.mounted) break;
    final item = pending[index];
    final moreAfter = index + 1 < pending.length;
    final keepGoing = await showAnnouncementPopup(
      context,
      item,
      moreAfter: moreAfter,
      onCheckUpdate: onCheckUpdate,
    );
    shown = true;
    await inbox.markRead(<String>[item.id]);
    if (!keepGoing) {
      await inbox.markRead(
          pending.skip(index + 1).map((next) => next.id).toList(growable: false));
      break;
    }
  }
  return shown;
}

class _AnnouncementCard extends StatelessWidget {
  const _AnnouncementCard(
      {required this.item, this.onCheckUpdate, this.unread = false});

  final LauncherAnnouncement item;
  final FutureOr<void> Function()? onCheckUpdate;
  final bool unread;

  @override
  Widget build(BuildContext context) {
    final theme = LauncherTheme.of(context);
    final colors = theme.colors;
    final border = switch (item.level) {
      'critical' => colors.bad,
      'warn' => colors.warn,
      _ => null,
    };
    final title = item.title.isEmpty ? '公告' : item.title;
    final date = item.publishedDate;
    final openUrl = item.canOpenUrl;
    final checkUpdate = item.canCheckUpdate && onCheckUpdate != null;
    return LauncherCard(
      margin: const EdgeInsets.only(bottom: 10),
      borderColor: border,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              if (unread) ...[
                Container(
                  key: ValueKey('announcement-unread-${item.id}'),
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: border ?? colors.accent,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(child: ValueText(title)),
              if (date.isNotEmpty) ...[
                const SizedBox(width: 8),
                Small(date),
              ],
            ],
          ),
          const SizedBox(height: 6),
          Text(
            item.body,
            style: TextStyle(
              color: colors.text2,
              fontSize: theme.tokens.font('dialog', 14, 'size'),
              height: theme.tokens.font('dialog', 1.55, 'lineHeight'),
            ),
          ),
          if (openUrl || checkUpdate) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: LauncherButton(
                openUrl ? '打开链接' : '检查更新',
                onPressed: () {
                  if (openUrl) {
                    // 解析阶段已过滤过一次，这里再挡一层，避免以后有人绕过校验拼 URL。
                    if (!LauncherAnnouncements.isAllowedUrl(item.url)) {
                      showAppDialog(
                        context,
                        title: '公告',
                        body: '这条公告的链接不在允许的域名内，已拒绝打开。',
                        confirm: '知道了',
                      );
                      return;
                    }
                    openLauncherLink(context, item.url);
                    return;
                  }
                  Navigator.of(context).pop();
                  onCheckUpdate?.call();
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}
