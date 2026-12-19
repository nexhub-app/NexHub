/// 订阅文章列表页跟上更新检测：页面开着时检测到新文章，列表自动出现新条目。
///
/// 此前检测到新文章只有订阅卡片的角标在变，开着的文章列表要下拉刷新才更新，
/// 看起来就是「有新内容没自动抓」。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/core/comic/models/reader_preferences.dart';
import 'package:nexhub/core/rss/rss_article_store.dart';
import 'package:nexhub/core/rss/rss_feed.dart';
import 'package:nexhub/core/rss/rss_manager.dart';
import 'package:nexhub/core/rss/rss_update_checker.dart';
import 'package:nexhub/core/widgets/app_error_state.dart';
import 'package:nexhub/features/rss/presentation/rss_feed_detail_screen.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 抓取由测试侧控制的订阅管理器。
class _StubRssManager extends RssManager {
  _StubRssManager({required PrefsBackend backend}) : super(backend: backend);

  /// 页面自己抓取时返回的列表。
  ParsedFeed response =
      const ParsedFeed(title: 'Stub', items: <RssItem>[]);

  /// 页面自己抓取是否失败（模拟断网）。
  bool fail = false;

  @override
  Future<ParsedFeed> fetchFeed(RssFeed feed, {bool force = false}) async {
    if (fail) throw Exception('network down');
    return response;
  }
}

RssItem _item(String name) =>
    RssItem(title: name, url: 'https://example.com/$name');

/// 页面脚手架。[checker] 为 null 时不提供更新检测器（拿不到 Provider 的入口）。
Widget _app({
  required RssManager manager,
  required RssFeed feed,
  RssUpdateChecker? checker,
}) =>
    MultiProvider(
      providers: [
        ChangeNotifierProvider<RssManager>.value(value: manager),
        if (checker != null)
          ChangeNotifierProvider<RssUpdateChecker>.value(value: checker),
      ],
      child: MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const <Locale>[Locale('zh'), Locale('en')],
        // 分叉的 material_ui 有自己的 MaterialLocalizations：委托用它那一份。
        localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: RssFeedDetailScreen(feed: feed),
      ),
    );

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    RssArticleStore.instance.useBackendForTest(InMemoryBackend());
  });

  /// 收尾：卸载页面并推过标题跑马灯的延时（`Future.delayed` 取消不了）。
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 4));
  }

  testWidgets('检测到新文章：开着的列表自动出现新条目，不用下拉',
      (WidgetTester tester) async {
    final _StubRssManager manager =
        _StubRssManager(backend: InMemoryBackend());
    await manager.init();
    final RssFeed feed =
        await manager.addFeed(url: 'https://example.com/f1', title: 'F1');
    manager.response = ParsedFeed(
      title: 'F1',
      items: <RssItem>[_item('a1'), _item('a2')],
    );
    final RssUpdateChecker checker =
        RssUpdateChecker(rssManager: manager, backend: InMemoryBackend());

    await tester.pumpWidget(_app(manager: manager, feed: feed, checker: checker));
    await tester.pump();
    await tester.pump();

    expect(find.text('a1'), findsOneWidget);
    expect(find.text('a2'), findsOneWidget);
    expect(find.text('a3'), findsNothing);

    // 更新检测抓到了新文章：写进条目缓存 + 收尾通知。
    await RssArticleStore.instance.cacheFeed(
      feed.id,
      <RssItem>[_item('a3'), _item('a1'), _item('a2')],
    );
    checker.notifyListeners();
    await tester.pump();

    expect(find.text('a3'), findsOneWidget);
    expect(find.text('a1'), findsOneWidget);

    // 同一批条目再来一次通知：页面照旧。
    checker.notifyListeners();
    await tester.pump();
    expect(find.text('a3'), findsOneWidget);

    await finish(tester);
  });

  testWidgets('页面自己加载失败且没有缓存：检测抓到后从错误态恢复成列表',
      (WidgetTester tester) async {
    final _StubRssManager manager =
        _StubRssManager(backend: InMemoryBackend());
    await manager.init();
    final RssFeed feed =
        await manager.addFeed(url: 'https://example.com/f1', title: 'F1');
    manager.fail = true;
    final RssUpdateChecker checker =
        RssUpdateChecker(rssManager: manager, backend: InMemoryBackend());

    await tester.pumpWidget(_app(manager: manager, feed: feed, checker: checker));
    await tester.pump();
    await tester.pump();
    expect(find.byType(AppErrorState), findsOneWidget);

    await RssArticleStore.instance
        .cacheFeed(feed.id, <RssItem>[_item('a1')]);
    checker.notifyListeners();
    await tester.pump();

    expect(find.byType(AppErrorState), findsNothing);
    expect(find.text('a1'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('没接更新检测器（拿不到 Provider）也能正常打开',
      (WidgetTester tester) async {
    final _StubRssManager manager =
        _StubRssManager(backend: InMemoryBackend());
    await manager.init();
    final RssFeed feed =
        await manager.addFeed(url: 'https://example.com/f1', title: 'F1');
    manager.response = ParsedFeed(
      title: 'F1',
      items: <RssItem>[_item('a1')],
    );

    await tester.pumpWidget(_app(manager: manager, feed: feed));
    await tester.pump();
    await tester.pump();

    expect(find.text('a1'), findsOneWidget);
    await finish(tester);
  });
}
