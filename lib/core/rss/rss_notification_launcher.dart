/// 处理「用户点了 RSS 更新通知」后的跳转。
///
/// 两种通知走同一个跳转目标：
/// - 应用在跑时由通知插件发出的：点击经插件回调到达，目标暂存在
///   [RssNotificationService]，由 [consumePending] 取走；
/// - 应用未运行时由原生发出的：点击沿用桌面卡片的通道（Intent / want 里的
///   `nexhub_card_route`），由 [HomeWidgetLauncher] 取走后转交 [open]。
///
/// 支持的目标：
/// * `rss` —— 打开订阅列表；
/// * `rss:<feedId>` —— 打开该订阅（找不到时退回订阅列表）；
/// * `rss-item:<feedId>|<itemUrl>` —— 直接打开该订阅下的这一篇文章
///   （缓存里没有这篇时退回该订阅的列表页）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../features/home/presentation/browse_article_detail_screen.dart';
import '../../features/rss/presentation/rss_feed_detail_screen.dart';
import '../../features/rss/presentation/rss_feed_list_screen.dart';
import '../navigation/app_navigator.dart';
import '../navigation/app_page_route.dart';
import 'rss_article_store.dart';
import 'rss_feed.dart';
import 'rss_manager.dart';
import 'rss_notification_content.dart';
import 'rss_notification_service.dart';

/// 解析后的「直达文章」目标。
class _RssItemTarget {
  const _RssItemTarget(this.feedId, this.itemUrl);

  final String feedId;
  final String itemUrl;
}

class RssNotificationLauncher {
  RssNotificationLauncher._();

  /// 是否是 RSS 通知的跳转目标。
  static bool isRssRoute(String route) =>
      route == kRssNotificationRouteList ||
      route.startsWith(kRssNotificationRouteFeedPrefix) ||
      route.startsWith(kRssNotificationRouteItemPrefix);

  /// 取走待跳转目标并打开；没有目标时什么都不做。
  static Future<void> consumePending() async {
    final String? route = RssNotificationService.takePendingRoute();
    if (route == null || !isRssRoute(route)) return;
    final NavigatorState? navigator = await _waitNavigator();
    if (navigator == null) return;
    await open(navigator, route);
  }

  static Future<void> open(NavigatorState navigator, String route) async {
    if (!navigator.mounted) return;

    // 单篇文章：优先直接进文章详情，退回该订阅的列表。
    if (route.startsWith(kRssNotificationRouteItemPrefix)) {
      final _RssItemTarget? target = _parseItemRoute(route);
      final RssFeed? feed =
          target == null ? null : _findFeed(navigator, target.feedId);
      if (target != null && feed != null) {
        if (await _openItem(navigator, feed, target.itemUrl)) return;
        await _pushPage(navigator, RssFeedDetailScreen(feed: feed));
        return;
      }
      // 订阅已删 / 目标损坏：退回订阅列表。
      await _pushPage(navigator, const RssFeedListScreen(moduleType: null));
      return;
    }

    if (route.startsWith(kRssNotificationRouteFeedPrefix)) {
      final String feedId =
          route.substring(kRssNotificationRouteFeedPrefix.length);
      final RssFeed? feed = _findFeed(navigator, feedId);
      if (feed != null) {
        await _pushPage(navigator, RssFeedDetailScreen(feed: feed));
        return;
      }
    }

    await _pushPage(navigator, const RssFeedListScreen(moduleType: null));
  }

  /// 打开具体文章：从本地缓存里找到这篇（检测时已写入），标记已读后进详情。
  ///
  /// 返回 false 表示缓存里没有这篇（例如刚清理过缓存），由调用方退回订阅页。
  static Future<bool> _openItem(
    NavigatorState navigator,
    RssFeed feed,
    String itemUrl,
  ) async {
    final RssArticleStore store = RssArticleStore.instance;
    try {
      await store.init();
    } on Object {
      return false;
    }
    final List<RssItem> cached = store.getFeedItems(feed.id);
    RssItem? item;
    for (final RssItem i in cached) {
      if (i.url == itemUrl) {
        item = i;
        break;
      }
    }

    if (item != null) {
      await store.markRead(feed.id, item);
      final String? content = store.getContent(feed.id, item);
      await _pushPage(
        navigator,
        BrowseArticleDetailScreen(
          item: item.copyWith(content: content),
          feedId: feed.id,
          contextItems: cached,
          contextIndex: cached.indexOf(item),
          // 通知直达的多是刚发布的新文章，正文未必已经抓好：按订阅开关让
          // 文章页自己抓、抓到就显示（此前这条路完全不抓，只有摘要）。
          autoFetchFullText: feed.autoFetchFullText,
        ),
      );
      return true;
    }

    // 列表缓存已轮换（旧文章被挤出去）：退回按文章记录打开，仍能看标题与正文。
    final RssArticleRecord? record = store.recordForUrl(feed.id, itemUrl);
    if (record == null) return false;
    final RssItem restored = record.toItem();
    await store.markRead(feed.id, restored);
    await _pushPage(
      navigator,
      BrowseArticleDetailScreen(
        item: restored,
        feedId: feed.id,
        autoFetchFullText: feed.autoFetchFullText,
      ),
    );
    return true;
  }

  /// 先回到首页再进目标页：点通知时用户可能停在阅读器或别的哪一层。
  static Future<void> _pushPage(NavigatorState navigator, Widget page) async {
    if (!navigator.mounted) return;
    navigator.popUntil((Route<dynamic> r) => r.isFirst);
    await navigator.push(
      AppPageRoute<void>(builder: (_) => page),
    );
  }

  static RssFeed? _findFeed(NavigatorState navigator, String feedId) {
    try {
      for (final RssFeed f in navigator.context.read<RssManager>().feeds) {
        if (f.id == feedId) return f;
      }
    } on Object {
      // 取不到订阅管理器：按找不到处理。
    }
    return null;
  }

  static _RssItemTarget? _parseItemRoute(String route) {
    final String payload =
        route.substring(kRssNotificationRouteItemPrefix.length);
    final int sep = payload.indexOf('|');
    if (sep <= 0) return null;
    final String feedId = payload.substring(0, sep);
    final String itemUrl = payload.substring(sep + 1);
    if (feedId.isEmpty || itemUrl.isEmpty) return null;
    return _RssItemTarget(feedId, itemUrl);
  }

  /// 首帧刚触发时 Navigator 可能还未挂载，短轮询最多 1 秒（同卡片跳转的做法）。
  static Future<NavigatorState?> _waitNavigator() async {
    for (int i = 0; i < 20; i++) {
      final NavigatorState? navigator = AppNavigator.navigator;
      if (navigator != null) return navigator;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return null;
  }
}
