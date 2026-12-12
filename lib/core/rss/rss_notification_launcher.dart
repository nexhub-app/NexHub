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
/// * `rss:<feedId>` —— 打开该订阅（找不到时退回订阅列表）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../features/rss/presentation/rss_feed_detail_screen.dart';
import '../../features/rss/presentation/rss_feed_list_screen.dart';
import '../navigation/app_navigator.dart';
import '../navigation/app_page_route.dart';
import 'rss_feed.dart';
import 'rss_manager.dart';
import 'rss_notification_content.dart';
import 'rss_notification_service.dart';

class RssNotificationLauncher {
  RssNotificationLauncher._();

  /// 是否是 RSS 通知的跳转目标。
  static bool isRssRoute(String route) =>
      route == kRssNotificationRouteList ||
      route.startsWith(kRssNotificationRouteFeedPrefix);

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
    // 先回到首页再进订阅页：点通知时用户可能停在阅读器或别的哪一层。
    navigator.popUntil((Route<dynamic> r) => r.isFirst);

    Widget page = const RssFeedListScreen(moduleType: null);
    if (route.startsWith(kRssNotificationRouteFeedPrefix)) {
      final String feedId =
          route.substring(kRssNotificationRouteFeedPrefix.length);
      try {
        final List<RssFeed> feeds = navigator.context.read<RssManager>().feeds;
        for (final RssFeed f in feeds) {
          if (f.id == feedId) {
            page = RssFeedDetailScreen(feed: f);
            break;
          }
        }
      } on Object {
        // 取不到订阅管理器：退回订阅列表。
      }
    }
    await navigator.push(
      AppPageRoute<void>(builder: (_) => page),
    );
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
