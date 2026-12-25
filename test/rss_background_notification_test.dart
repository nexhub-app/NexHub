/// Tests for RSS background detection & notification content
/// (rss_background.dart / rss_notification_content.dart).
library;

import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nexhub/core/comic/models/reader_preferences.dart';
import 'package:nexhub/core/rss/rss_background.dart';
import 'package:nexhub/core/rss/rss_article_store.dart';
import 'package:nexhub/core/rss/rss_feed.dart';
import 'package:nexhub/core/rss/rss_manager.dart';
import 'package:nexhub/core/rss/rss_notification_content.dart';
import 'package:nexhub/core/rss/rss_update_checker.dart';
import 'package:nexhub/generated/app_localizations.dart';

/// Stub RssManager returning fixed parsed feeds (same shape as the checker tests).
class _StubRssManager extends RssManager {
  _StubRssManager({required PrefsBackend backend}) : super(backend: backend);

  final Map<String, ParsedFeed> feedResponses = <String, ParsedFeed>{};

  @override
  Future<ParsedFeed> fetchFeed(RssFeed feed, {bool force = false}) async {
    final ParsedFeed? parsed = feedResponses[feed.id];
    if (parsed != null) return parsed;
    throw Exception('No stub response for feed ${feed.id}');
  }
}

/// Fake background port：只记录调用，不碰平台通道。
class _FakeBackgroundPort implements RssBackgroundPort {
  _FakeBackgroundPort({this.supported = true, this.lockGranted = true});

  final bool supported;
  bool lockGranted;

  int scheduleCalls = 0;
  int cancelCalls = 0;
  int? lastIntervalMinutes;
  int acquireCalls = 0;
  int releaseCalls = 0;
  String? lastToken;
  Future<Map<String, Object?>?> Function(Map<Object?, Object?> args)? handler;

  /// null 时 status() 报错（模拟原生未注册）。
  Map<String, Object?>? statusResponse = <String, Object?>{
    'scheduled': true,
    'intervalMinutes': 60,
  };

  @override
  bool get isSupported => supported;

  @override
  void setRunHandler(
    Future<Map<String, Object?>?> Function(Map<Object?, Object?> args)? handler,
  ) {
    this.handler = handler;
  }

  @override
  Future<void> schedule({required int intervalMinutes}) async {
    scheduleCalls++;
    lastIntervalMinutes = intervalMinutes;
  }

  @override
  Future<void> cancel() async {
    cancelCalls++;
  }

  @override
  Future<Map<String, Object?>?> status() async => statusResponse;

  @override
  Future<bool> acquireLock({required String token, required int timeoutMs}) async {
    acquireCalls++;
    lastToken = token;
    return lockGranted;
  }

  @override
  Future<void> releaseLock({required String token}) async {
    releaseCalls++;
  }
}

ParsedFeed _parsed(List<String> titles) => ParsedFeed(
      title: 'Stub',
      items: titles
          .map((String t) => RssItem(title: t, url: 'https://example.com/$t'))
          .toList(),
    );

RssNewItem _item(String feedId, String feedTitle, String title) => RssNewItem(
      feedId: feedId,
      feedTitle: feedTitle,
      title: title,
      url: 'https://example.com/$title',
    );

void main() {
  // 原生 runCheck 回调里会读隐私设置（SharedPreferences）：给测试一个内存实现。
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  final AppLocalizations zh = lookupAppLocalizations(const Locale('zh'));

  group('buildRssNotificationContent', () {
    test('single item shows the article title and routes to its feed', () {
      final RssNotificationContent content = buildRssNotificationContent(
        <RssNewItem>[_item('f1', '少数派', '一篇文章')],
        l10n: zh,
        hideContent: false,
      );
      expect(content.title, '一篇文章');
      expect(content.lines, <String>['一篇文章']);
      expect(content.summaryText, '1 条新内容');
      expect(content.route, 'rss:f1');
    });

    test('items from several feeds are prefixed with the feed title', () {
      final RssNotificationContent content = buildRssNotificationContent(
        <RssNewItem>[
          _item('f1', 'FeedA', 'a1'),
          _item('f2', 'FeedB', 'b1'),
          _item('f2', 'FeedB', 'b2'),
        ],
        l10n: zh,
        hideContent: false,
      );
      expect(content.title, 'RSS 更新：3 条新内容');
      expect(content.lines, <String>['FeedA: a1', 'FeedB: b1', 'FeedB: b2']);
      expect(content.summaryText, '3 条新内容');
      expect(content.route, kRssNotificationRouteList);
    });

    test('lists at most kRssNotificationMaxLines and folds the rest', () {
      final List<RssNewItem> items = List<RssNewItem>.generate(
        kRssNotificationMaxLines + 2,
        (int i) => _item('f1', 'FeedA', 't$i'),
      );
      final RssNotificationContent content = buildRssNotificationContent(
        items,
        l10n: zh,
        hideContent: false,
      );
      expect(content.lines.length, kRssNotificationMaxLines);
      expect(content.body, contains('…另有 2 条'));
    });

    test('hideContent leaks neither titles nor counts', () {
      final RssNotificationContent content = buildRssNotificationContent(
        <RssNewItem>[_item('f1', 'FeedA', 'secret')],
        l10n: zh,
        hideContent: true,
      );
      expect(content.title, isNot(contains('secret')));
      expect(content.body, '有新内容');
      expect(content.lines, isEmpty);
      expect(content.route, kRssNotificationRouteList);
    });

    test('long titles are clipped', () {
      final String long = 'x' * (kRssNotificationMaxTitleChars + 20);
      final RssNotificationContent content = buildRssNotificationContent(
        <RssNewItem>[_item('f1', 'FeedA', long)],
        l10n: zh,
        hideContent: false,
      );
      expect(content.title.length, kRssNotificationMaxTitleChars + 1);
      expect(content.title, endsWith('…'));
    });

    test('empty titles fall back to the untitled label', () {
      final RssNotificationContent content = buildRssNotificationContent(
        <RssNewItem>[_item('f1', 'FeedA', '')],
        l10n: zh,
        hideContent: false,
      );
      expect(content.title, '无标题');
    });
  });

  group('RssUpdateChecker background scheduling', () {
    late InMemoryBackend backend;
    late _StubRssManager rssManager;
    late _FakeBackgroundPort port;

    setUp(() {
      backend = InMemoryBackend();
      RssArticleStore.instance.useBackendForTest(backend);
      // 检测收尾会自动抓新文章正文：替身掉文章页抓取，不碰网络层。
      RssArticleStore.instance.usePageFetcherForTest(
        (_) async => '<html><body><p>正文</p></body></html>',
      );
      rssManager = _StubRssManager(backend: backend);
      port = _FakeBackgroundPort();
    });

    Future<RssUpdateChecker> makeChecker() async {
      final RssUpdateChecker checker = RssUpdateChecker(
        rssManager: rssManager,
        backend: backend,
        backgroundPort: port,
      );
      await checker.init();
      return checker;
    }

    test('no feeds → background stays off and nothing is scheduled', () async {
      final RssUpdateChecker checker = await makeChecker();
      await checker.setEnabled(true);
      await checker.setSystemNotification(true);
      expect(checker.shouldRunInBackground, isFalse);
      expect(checker.backgroundState, RssBackgroundState.off);
      expect(port.scheduleCalls, 0);
      expect(port.cancelCalls, greaterThan(0));
    });

    test('enabled + system notification + feeds → scheduled with interval',
        () async {
      await rssManager.addFeed(url: 'https://example.com/f1', title: 'F1');
      final RssUpdateChecker checker = await makeChecker();
      await checker.setEnabled(true);
      await checker.setSystemNotification(true);

      expect(checker.shouldRunInBackground, isTrue);
      expect(port.scheduleCalls, greaterThan(0));
      expect(port.lastIntervalMinutes, checker.interval.duration.inMinutes);
      expect(checker.backgroundState, RssBackgroundState.scheduled);
      expect(checker.backgroundIntervalMinutes, 60);
    });

    test('turning the system notification off cancels the schedule', () async {
      await rssManager.addFeed(url: 'https://example.com/f1', title: 'F1');
      final RssUpdateChecker checker = await makeChecker();
      await checker.setEnabled(true);
      await checker.setSystemNotification(true);
      final int cancelBefore = port.cancelCalls;
      await checker.setSystemNotification(false);

      expect(checker.shouldRunInBackground, isFalse);
      expect(checker.backgroundState, RssBackgroundState.off);
      expect(port.cancelCalls, greaterThan(cancelBefore));
    });

    test('removing the last feed cancels the schedule', () async {
      final RssFeed feed =
          await rssManager.addFeed(url: 'https://example.com/f1', title: 'F1');
      final RssUpdateChecker checker = await makeChecker();
      await checker.setEnabled(true);
      await checker.setSystemNotification(true);
      final int cancelBefore = port.cancelCalls;

      await rssManager.removeFeed(feed.id);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(checker.shouldRunInBackground, isFalse);
      expect(port.cancelCalls, greaterThan(cancelBefore));
    });

    test('schedule failure surfaces as failed state', () async {
      await rssManager.addFeed(url: 'https://example.com/f1', title: 'F1');
      port.statusResponse = null; // 原生返回空：视为未登记成功
      final RssUpdateChecker checker = await makeChecker();
      await checker.setEnabled(true);
      await checker.setSystemNotification(true);
      expect(checker.backgroundState, RssBackgroundState.failed);
    });

    test('unsupported platform reports unsupported and never schedules',
        () async {
      await rssManager.addFeed(url: 'https://example.com/f1', title: 'F1');
      port = _FakeBackgroundPort(supported: false);
      final RssUpdateChecker checker = await makeChecker();
      await checker.setEnabled(true);
      await checker.setSystemNotification(true);
      expect(checker.backgroundState, RssBackgroundState.unsupported);
      expect(port.scheduleCalls, 0);
      expect(port.cancelCalls, 0);
    });

    test('native runCheck delegates to a normal check', () async {
      final RssFeed feed =
          await rssManager.addFeed(url: 'https://example.com/f1', title: 'F1');
      rssManager.feedResponses[feed.id] = _parsed(<String>['a1', 'a2']);
      final RssUpdateChecker checker = await makeChecker();
      await checker.setEnabled(true);
      await checker.setSystemNotification(true);

      // 第一次：建立已见集合
      await checker.checkAllFeeds();

      rssManager.feedResponses[feed.id] =
          _parsed(<String>['a3', 'a1', 'a2']);
      final Map<String, Object?>? result = await port.handler!(
        <Object?, Object?>{'budgetMs': 0, 'reason': 'periodic'},
      );

      expect(result, isNotNull);
      expect(result!['newCount'], 1);
      expect(checker.newCountFor(feed.id), 1);
    });
  });

  group('RssUpdateChecker 新条目详情', () {
    late InMemoryBackend backend;
    late _StubRssManager rssManager;

    setUp(() {
      backend = InMemoryBackend();
      RssArticleStore.instance.useBackendForTest(backend);
      // 检测收尾会自动抓新文章正文：替身掉文章页抓取，不碰网络层。
      RssArticleStore.instance.usePageFetcherForTest(
        (_) async => '<html><body><p>正文</p></body></html>',
      );
      rssManager = _StubRssManager(backend: backend);
    });

    test('check result carries feed and item details for notifications',
        () async {
      final RssFeed feed = await rssManager.addFeed(
        url: 'https://example.com/f1',
        title: '少数派',
      );
      rssManager.feedResponses[feed.id] = _parsed(<String>['a1']);
      final RssUpdateChecker checker = RssUpdateChecker(
        rssManager: rssManager,
        backend: backend,
        backgroundPort: _FakeBackgroundPort(),
      );
      await checker.init();
      await checker.checkAllFeeds(); // 首次记录，不报新条目

      rssManager.feedResponses[feed.id] = _parsed(<String>['a2', 'a1']);
      final RssCheckResult? result = await checker.checkAllFeeds();

      expect(result, isNotNull);
      expect(result!.newCount, 1);
      final RssNewItem item = result.newItems.single;
      expect(item.feedId, feed.id);
      expect(item.feedTitle, '少数派');
      expect(item.title, 'a2');
      expect(item.url, 'https://example.com/a2');
      expect(result.trigger, RssCheckTrigger.manual);
    });

    test('auto-read keywords are excluded from new items', () async {
      final RssFeed feed = await rssManager.addFeed(
        url: 'https://example.com/f1',
        title: 'F1',
      );
      rssManager.feedResponses[feed.id] =
          _parsed(<String>['广告：买它', 'a1']);
      final RssUpdateChecker checker = RssUpdateChecker(
        rssManager: rssManager,
        backend: backend,
        backgroundPort: _FakeBackgroundPort(),
      );
      await checker.init();
      await checker.setAutoReadKeywords(<String>['广告']);
      await checker.checkAllFeeds();
      rssManager.feedResponses[feed.id] =
          _parsed(<String>['广告：再买', '广告：还买', 'a1']);
      final RssCheckResult? result = await checker.checkAllFeeds();
      expect(result!.newCount, 0);
      expect(result.newItems, isEmpty);
    });

    test('background isolate gives way when the lock is taken', () async {
      final RssFeed feed = await rssManager.addFeed(
        url: 'https://example.com/f1',
        title: 'F1',
      );
      rssManager.feedResponses[feed.id] = _parsed(<String>['a1']);
      final _FakeBackgroundPort port = _FakeBackgroundPort(lockGranted: false);
      final RssUpdateChecker checker = RssUpdateChecker(
        rssManager: rssManager,
        backend: backend,
        backgroundPort: port,
        isBackgroundIsolate: true,
      );
      await checker.init();
      final RssCheckResult? result = await checker.checkAllFeeds(
        trigger: RssCheckTrigger.background,
      );
      expect(result, isNull);
      expect(port.acquireCalls, 1);
      expect(port.releaseCalls, 0);
    });

    test('main isolate still checks when the lock cannot be acquired',
        () async {
      final RssFeed feed = await rssManager.addFeed(
        url: 'https://example.com/f1',
        title: 'F1',
      );
      rssManager.feedResponses[feed.id] = _parsed(<String>['a1']);
      final _FakeBackgroundPort port = _FakeBackgroundPort(lockGranted: false);
      final RssUpdateChecker checker = RssUpdateChecker(
        rssManager: rssManager,
        backend: backend,
        backgroundPort: port,
      );
      await checker.init();
      final RssCheckResult? result = await checker.checkAllFeeds();
      expect(result, isNotNull);
      expect(port.acquireCalls, 1);
    });

    test('lock is released after a check', () async {
      final RssFeed feed = await rssManager.addFeed(
        url: 'https://example.com/f1',
        title: 'F1',
      );
      rssManager.feedResponses[feed.id] = _parsed(<String>['a1']);
      final _FakeBackgroundPort port = _FakeBackgroundPort();
      final RssUpdateChecker checker = RssUpdateChecker(
        rssManager: rssManager,
        backend: backend,
        backgroundPort: port,
      );
      await checker.init();
      await checker.checkAllFeeds();
      expect(port.acquireCalls, 1);
      expect(port.releaseCalls, 1);
      expect(port.lastToken, isNotEmpty);
    });

    test('last check record persists across instances', () async {
      final RssFeed feed = await rssManager.addFeed(
        url: 'https://example.com/f1',
        title: 'F1',
      );
      rssManager.feedResponses[feed.id] = _parsed(<String>['a1']);
      final RssUpdateChecker checker = RssUpdateChecker(
        rssManager: rssManager,
        backend: backend,
        backgroundPort: _FakeBackgroundPort(),
      );
      await checker.init();
      await checker.checkAllFeeds(trigger: RssCheckTrigger.background);
      expect(checker.lastCheck?.trigger, RssCheckTrigger.background);

      final RssUpdateChecker second = RssUpdateChecker(
        rssManager: rssManager,
        backend: backend,
        backgroundPort: _FakeBackgroundPort(),
      );
      await second.init();
      expect(second.lastCheck?.trigger, RssCheckTrigger.background);
    });

    test('concurrent checks are coalesced into one run', () async {
      final RssFeed feed = await rssManager.addFeed(
        url: 'https://example.com/f1',
        title: 'F1',
      );
      rssManager.feedResponses[feed.id] = _parsed(<String>['a1']);
      final RssUpdateChecker checker = RssUpdateChecker(
        rssManager: rssManager,
        backend: backend,
        backgroundPort: _FakeBackgroundPort(),
      );
      await checker.init();
      final Future<RssCheckResult?> first = checker.checkAllFeeds();
      final Future<RssCheckResult?> second = checker.checkAllFeeds();
      expect(identical(first, second), isTrue);
      await first;
      await second;
    });
  });

  group('buildRssItemNotifications', () {
    test('one notification per new item, each with a stable id', () {
      final List<RssNewItem> items = <RssNewItem>[
        _item('feed_1', '订阅A', '文章一'),
        _item('feed_1', '订阅A', '文章二'),
        _item('feed_2', '订阅B', '文章三'),
      ];
      final List<RssItemNotification> list = buildRssItemNotifications(
        items,
        l10n: zh,
        hideContent: false,
      );

      expect(list.length, 3);
      expect(list.first.title, '文章一');
      expect(list.first.body, '订阅A');
      expect(
        list.first.route,
        startsWith(kRssNotificationRouteItemPrefix),
      );
      // 三条各自一个通知 id，通知栏才能各占一行。
      expect(list.map((RssItemNotification n) => n.id).toSet().length, 3);
      // 同一条文章重算必须得到同一个 id：重复检测覆盖自己那条，而不是堆两条。
      expect(
        rssNotificationIdFor('feed_1', 'https://example.com/文章一'),
        list.first.id,
      );
    });

    test('privacy mode collapses to one neutral notification', () {
      final List<RssItemNotification> list = buildRssItemNotifications(
        <RssNewItem>[
          _item('feed_1', '订阅A', '文章一'),
          _item('feed_2', '订阅B', '文章二'),
        ],
        l10n: zh,
        hideContent: true,
      );
      expect(list.length, 1);
      expect(list.single.id, kRssNotificationSummaryId);
      expect(list.single.route, kRssNotificationRouteList);
      expect(list.single.title, isNot(contains('文章')));
    });

    test('caps per-item notifications and appends a summary', () {
      final List<RssNewItem> items = <RssNewItem>[
        for (int i = 0; i < kRssNotificationMaxItems + 2; i++)
          _item('feed_1', '订阅A', '文章$i'),
      ];
      final List<RssItemNotification> list = buildRssItemNotifications(
        items,
        l10n: zh,
        hideContent: false,
      );
      expect(list.length, kRssNotificationMaxItems + 1);
      // 末条是汇总：点击打开订阅（单源）而不是某一篇。
      expect(list.last.id, kRssNotificationSummaryId);
      expect(
        list.last.route,
        '$kRssNotificationRouteFeedPrefix${items.first.feedId}',
      );
    });
  });
}
