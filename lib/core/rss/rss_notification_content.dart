/// RSS 更新通知的文案组装（纯函数）。
///
/// 通知有两条发出路径——应用在跑时由通知插件发出，应用未运行时由原生侧
/// 兜底发出——两条路径展示的必须是同一份内容，所以文案只在这里拼一次，
/// 以 [RssNotificationContent.toMap] 交给原生渲染。
library;

import 'package:flutter/widgets.dart' show Locale;

import '../../generated/app_localizations.dart';
import 'rss_update_checker.dart';

/// 跳转目标：打开订阅列表。
const String kRssNotificationRouteList = 'rss';

/// 跳转目标前缀：`rss:<feedId>` 打开指定订阅。
const String kRssNotificationRouteFeedPrefix = 'rss:';

/// 跳转目标前缀：`rss-item:<feedId>|<itemUrl>` 直接打开某篇文章。
///
/// 分隔符用 `|`：feedId 是 `feed_<数字>`、不含该字符；url 里即使出现 `|`
/// 也只会落在后半段，解析时按**第一个** `|` 切开即可。
const String kRssNotificationRouteItemPrefix = 'rss-item:';

/// 汇总通知的固定 id：隐私模式 / 超出上限合并成一条时用。
const int kRssNotificationSummaryId = 1001;

/// 一轮最多单独提醒的条数，其余合并成一条「另有 N 条」。
///
/// 不是硬性上限（每条通知都能点开具体文章才是目的），只是防止某个源一次
/// 换掉整份列表时把通知栏刷满——十篇以内逐条提醒，超出部分留一条汇总。
const int kRssNotificationMaxItems = 10;

/// 通知展开后最多列出的条目数，其余折叠进「等 N 条」。
const int kRssNotificationMaxLines = 5;

/// 单行标题的最大字符数，超出截断加省略号。
const int kRssNotificationMaxTitleChars = 80;

/// 一条 RSS 更新通知要展示的内容。
class RssNotificationContent {
  const RssNotificationContent({
    required this.title,
    required this.body,
    required this.lines,
    required this.summaryText,
    required this.route,
  });

  /// 通知标题（折叠态显示）。
  final String title;

  /// 通知正文。不支持多行样式的平台直接显示这一段。
  final String body;

  /// 展开后的逐行条目（Android 收件箱样式）。隐私模式下为空。
  final List<String> lines;

  /// 展开态的汇总文案。
  final String summaryText;

  /// 点击后的跳转目标，见 [kRssNotificationRouteList]。
  final String route;

  Map<String, Object?> toMap() => <String, Object?>{
        'title': title,
        'body': body,
        'lines': lines,
        'summaryText': summaryText,
        'route': route,
      };
}

/// 把本轮新条目拼成通知内容。
///
/// - 只有一个订阅源有更新：标题是最新一篇的标题，逐行列出各篇标题；
/// - 多个订阅源：标题是「RSS 更新：N 条新内容」，逐行为「订阅名: 文章标题」；
/// - [hideContent]（隐私「隐藏通知内容」）：只显示中性文案，不透露标题与条数。
RssNotificationContent buildRssNotificationContent(
  List<RssNewItem> items, {
  required AppLocalizations l10n,
  required bool hideContent,
}) {
  final int count = items.length;
  final String summaryText = count == 1
      ? l10n.rssNewContentOne
      : l10n.rssNewContentMany(count);

  if (hideContent) {
    return RssNotificationContent(
      title: l10n.rssNotificationsTitle,
      body: l10n.rssNewContentGeneric,
      lines: const <String>[],
      summaryText: l10n.rssNewContentGeneric,
      route: kRssNotificationRouteList,
    );
  }

  final Set<String> feedIds = items.map((RssNewItem i) => i.feedId).toSet();
  final bool singleFeed = feedIds.length == 1;
  final List<RssNewItem> shown = items.take(kRssNotificationMaxLines).toList();
  final int rest = count - shown.length;

  final List<String> lines = shown.map((RssNewItem item) {
    final String title = _clip(item.title.isEmpty ? l10n.rssArticleUntitled : item.title);
    return singleFeed ? title : '${_clip(item.feedTitle)}: $title';
  }).toList();

  final StringBuffer body = StringBuffer()..writeAll(lines, '\n');
  if (rest > 0) {
    body
      ..write('\n')
      ..write(l10n.rssNewContentMore(rest));
  }

  return RssNotificationContent(
    title: singleFeed && count == 1
        ? lines.first
        : l10n.rssNewContentTitle(count),
    body: body.toString(),
    lines: lines,
    summaryText: summaryText,
    route: singleFeed
        ? '$kRssNotificationRouteFeedPrefix${feedIds.first}'
        : kRssNotificationRouteList,
  );
}

/// 把任意语言环境归一到应用支持的界面语言：中文原样保留，其余回落英文。
///
/// 生成的 [lookupAppLocalizations] 遇到不支持的语言会直接抛错，后台没有界面
/// 上下文可兜底，必须在调用前归一。
Locale supportedL10nLocale(Locale locale) =>
    locale.languageCode.toLowerCase() == 'zh'
        ? const Locale('zh')
        : const Locale('en');

/// 单篇文章的通知（一条通知 = 一篇新文章）。
class RssItemNotification {
  const RssItemNotification({
    required this.id,
    required this.title,
    required this.body,
    required this.route,
  });

  /// 系统通知 id：同一篇文章永远算出同一个值，重复检测覆盖同一条而不是堆两条。
  final int id;

  /// 通知标题（文章标题）。
  final String title;

  /// 通知正文（订阅名；隐私模式下是中性文案）。
  final String body;

  /// 点击后的跳转目标，见 [kRssNotificationRouteItemPrefix]。
  final String route;

  Map<String, Object?> toMap() => <String, Object?>{
        'id': id,
        'title': title,
        'body': body,
        'route': route,
      };
}

/// 单篇文章通知的稳定 id。
///
/// **必须自己算，不能用 `String.hashCode`**：前台与后台是两个 isolate（甚至
/// 两个进程），运行时哈希不保证一致，同一条文章会得到两个 id、在通知栏各占
/// 一行。这里用与 [feedIdFromUrl] 同一套逐字节累加，跨 isolate/进程稳定。
///
/// [itemKey] 传条目稳定键（url；url 为空时用标题，与 `RssUpdateChecker` 的
/// 去重口径一致）。
///
/// 结果压到 1..99999：这个值同时当安卓 PendingIntent 与鸿蒙 wantAgent 的
/// requestCode（点击目标按它区分），太大在部分系统版本上不被接受。
int rssNotificationIdFor(String feedId, String itemKey) {
  final String key = '$feedId\u0000$itemKey';
  int h = 0;
  for (final int c in key.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  final int id = h % 99999 + 1;
  // 避开汇总通知的固定 id，否则两者会互相覆盖。
  return id == kRssNotificationSummaryId ? id + 1 : id;
}

/// 把本轮新条目拆成「一条通知一篇」的列表。
///
/// - 每条通知标题是文章标题，正文是订阅名，点击直达该文章；
/// - [hideContent]（隐私「隐藏通知内容」）：拆开也没有信息量，退化为一条
///   中性通知，点击打开订阅列表；
/// - 超过 [kRssNotificationMaxItems] 的部分合并成一条汇总，点击打开订阅。
List<RssItemNotification> buildRssItemNotifications(
  List<RssNewItem> items, {
  required AppLocalizations l10n,
  required bool hideContent,
}) {
  if (items.isEmpty) return const <RssItemNotification>[];

  if (hideContent) {
    return <RssItemNotification>[
      RssItemNotification(
        id: kRssNotificationSummaryId,
        title: l10n.rssNotificationsTitle,
        body: l10n.rssNewContentGeneric,
        route: kRssNotificationRouteList,
      ),
    ];
  }

  final List<RssNewItem> shown = items.take(kRssNotificationMaxItems).toList();
  final int rest = items.length - shown.length;
  final Set<String> feedIds = items.map((RssNewItem i) => i.feedId).toSet();

  final List<RssItemNotification> notifications = shown
      .map((RssNewItem item) => RssItemNotification(
            id: rssNotificationIdFor(
              item.feedId,
              item.url.isEmpty ? item.title : item.url,
            ),
            title: _clip(item.title.isEmpty
                ? l10n.rssArticleUntitled
                : item.title),
            body: _clip(item.feedTitle.isEmpty
                ? l10n.rssNotificationsTitle
                : item.feedTitle),
            // 没有原文链接的条目（极少数源）无法直达文章，退化为打开该订阅。
            route: item.url.isEmpty
                ? '$kRssNotificationRouteFeedPrefix${item.feedId}'
                : '$kRssNotificationRouteItemPrefix'
                    '${item.feedId}|${item.url}',
          ))
      .toList();

  if (rest > 0) {
    notifications.add(
      RssItemNotification(
        id: kRssNotificationSummaryId,
        title: l10n.rssNewContentTitle(items.length),
        body: l10n.rssNewContentMore(rest),
        route: feedIds.length == 1
            ? '$kRssNotificationRouteFeedPrefix${feedIds.first}'
            : kRssNotificationRouteList,
      ),
    );
  }
  return notifications;
}

String _clip(String text) {
  final String t = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (t.length <= kRssNotificationMaxTitleChars) return t;
  return '${t.substring(0, kRssNotificationMaxTitleChars)}…';
}
