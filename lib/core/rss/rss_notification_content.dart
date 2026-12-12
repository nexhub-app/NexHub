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

String _clip(String text) {
  final String t = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (t.length <= kRssNotificationMaxTitleChars) return t;
  return '${t.substring(0, kRssNotificationMaxTitleChars)}…';
}
