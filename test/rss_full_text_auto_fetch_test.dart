/// Tests for RSS「自动抓取全文」——更新检测发现新条目后补抓正文。
///
/// 三层各测各的，网络在两处替身化：
/// - [RssArticleStore]：「待抓正文」标记的持久化与批处理（每篇只自动抓一次、
///   无人值守的地址校验）——文章页抓取经 `usePageFetcherForTest` 替身；
/// - [RssUpdateChecker]：新条目挂标记、主 isolate 检测收尾后补抓、后台 isolate
///   只留标记；
/// - [RssManager.fetchFeed]：校验值回写以列表里的最新订阅为准、304 且缓存为
///   空时真正清空校验值——订阅源抓取经 `useFeedFetcherForTest` 替身。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/comic/models/reader_preferences.dart';
import 'package:nexhub/core/network/url_safety.dart';
import 'package:nexhub/core/rss/rss_article_store.dart';
import 'package:nexhub/core/rss/rss_feed.dart';
import 'package:nexhub/core/rss/rss_manager.dart';
import 'package:nexhub/core/rss/rss_update_checker.dart';

/// 只返回固定解析结果的订阅管理器（与 rss_update_checker_test 同款）。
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

RssItem _item(String name) =>
    RssItem(title: name, url: 'https://example.com/$name');

ParsedFeed _parsed(List<String> names) => ParsedFeed(
      title: 'Stub',
      items: names.map(_item).toList(),
    );

const String _feedXml = '<?xml version="1.0" encoding="UTF-8"?>'
    '<rss version="2.0"><channel><title>T</title>'
    '<item><title>a1</title><link>https://example.com/a1</link></item>'
    '</channel></rss>';

Map<String, dynamic> _ok(String etag) => <String, dynamic>{
      'status': 200,
      'headers': <String, String>{'etag': etag},
      'bytes': utf8.encode(_feedXml),
    };

Map<String, dynamic> _notModified() => <String, dynamic>{
      'status': 304,
      'headers': <String, String>{},
      'bytes': const <int>[],
    };

void main() {
  late InMemoryBackend backend;

  /// 文章页抓取请求的地址（按序）。
  late List<String> requestedPages;

  /// 文章页抓取替身：记录地址，按 [respond] 应答。
  void stubPages(Future<String> Function(String url) respond) {
    RssArticleStore.instance.usePageFetcherForTest((String url) {
      requestedPages.add(url);
      return respond(url);
    });
  }

  setUp(() {
    backend = InMemoryBackend();
    // 文章库是单例，默认走文件后端；测试必须注入内存后端。
    RssArticleStore.instance.useBackendForTest(backend);
    requestedPages = <String>[];
    stubPages(
      (String url) async => '<html><body><p>正文 $url</p></body></html>',
    );
  });

  group('isSafeRequestUrl（无人值守抓取的地址校验）', () {
    test('只放行 http/https 的公网地址', () {
      expect(isSafeRequestUrl('https://example.com/a'), isTrue);
      expect(isSafeRequestUrl('http://8.8.8.8/x'), isTrue);
      expect(isSafeRequestUrl('ftp://example.com/a'), isFalse);
      expect(isSafeRequestUrl('javascript:alert(1)'), isFalse);
      expect(isSafeRequestUrl('file:///etc/passwd'), isFalse);
      expect(isSafeRequestUrl('/relative/path'), isFalse);
    });

    test('拒绝 localhost / 环回 / 私有 / 保留地址', () {
      expect(isSafeRequestUrl('http://localhost/a'), isFalse);
      expect(isSafeRequestUrl('http://api.localhost/a'), isFalse);
      expect(isSafeRequestUrl('http://127.0.0.1:8080/a'), isFalse);
      expect(isSafeRequestUrl('http://10.0.0.5/a'), isFalse);
      expect(isSafeRequestUrl('http://192.168.1.1/admin'), isFalse);
      expect(isSafeRequestUrl('http://172.16.0.1/a'), isFalse);
      expect(isSafeRequestUrl('http://169.254.169.254/latest/meta-data'),
          isFalse);
      expect(isSafeRequestUrl('http://[::1]/a'), isFalse);
      expect(isSafeRequestUrl('http://[fe80::1]/a'), isFalse);
      expect(isSafeRequestUrl('http://[::ffff:127.0.0.1]/a'), isFalse);
    });
  });

  group('RssArticleStore 待抓正文', () {
    const String feedId = 'feed_1';

    test('标记落盘：重新加载后仍在；已有正文的不标', () async {
      final RssArticleStore store = RssArticleStore.instance;
      final RssItem withText = _item('has-text');
      await store.cacheFeed(feedId, <RssItem>[_item('a'), withText]);
      expect(
        await store.fetchFullText(feedId, withText),
        isTrue,
        reason: '先给 with-text 抓好正文',
      );
      requestedPages.clear();

      await store.markFullTextPending(feedId, <RssItem>[_item('a'), withText]);
      expect(store.pendingFullText(feedId).map((RssItem i) => i.title),
          <String>['a']);

      // 应用没打开时后台检测留下的标记，要等下次启动才补抓：必须读得回来。
      store.useBackendForTest(backend);
      await store.init();
      expect(store.pendingFullText(feedId).map((RssItem i) => i.title),
          <String>['a']);
    });

    test('抓到正文、清除标记，下一轮不再抓', () async {
      final RssArticleStore store = RssArticleStore.instance;
      await store.cacheFeed(feedId, <RssItem>[_item('a')]);
      await store.markFullTextPending(feedId, <RssItem>[_item('a')]);

      final ({int fetched, int handled}) result =
          await store.autoFetchPendingFullText(feedId);

      expect(result, (fetched: 1, handled: 1));
      expect(requestedPages, <String>['https://example.com/a']);
      expect(
        store.getContent(feedId, _item('a')),
        contains('正文 https://example.com/a'),
      );
      expect(store.pendingFullText(feedId), isEmpty);

      // 再跑一轮：没有请求。
      final ({int fetched, int handled}) again =
          await store.autoFetchPendingFullText(feedId);
      expect(again, (fetched: 0, handled: 0));
      expect(requestedPages, hasLength(1));
    });

    test('失败只自动试一次：标记清除、不再重试；用户点开时仍会抓', () async {
      final RssArticleStore store = RssArticleStore.instance;
      stubPages((String url) async => throw Exception('403'));
      await store.cacheFeed(feedId, <RssItem>[_item('a')]);
      await store.markFullTextPending(feedId, <RssItem>[_item('a')]);

      expect(await store.autoFetchPendingFullText(feedId),
          (fetched: 0, handled: 1));
      expect(store.getContent(feedId, _item('a')), isNull);
      expect(store.pendingFullText(feedId), isEmpty);
      expect(await store.autoFetchPendingFullText(feedId),
          (fetched: 0, handled: 0));
      expect(requestedPages, hasLength(1));

      // 用户点开（fetchFullText）不受「只自动一次」限制。
      stubPages((String url) async => '<html><body><p>正文</p></body></html>');
      expect(await store.fetchFullText(feedId, _item('a')), isTrue);
      expect(requestedPages, hasLength(2));
    });

    test('超时按失败处理，不拖住后面的文章', () async {
      final RssArticleStore store = RssArticleStore.instance;
      // 第一篇永远不回话，第二篇正常。
      stubPages((String url) async {
        if (url.endsWith('/slow')) {
          return Completer<String>().future;
        }
        return '<html><body><p>正文</p></body></html>';
      });
      await store.cacheFeed(feedId, <RssItem>[_item('slow'), _item('fast')]);
      await store.markFullTextPending(
        feedId,
        <RssItem>[_item('slow'), _item('fast')],
      );

      final ({int fetched, int handled}) result =
          await store.autoFetchPendingFullText(
        feedId,
        timeout: const Duration(milliseconds: 50),
        concurrency: 1,
      );

      expect(result, (fetched: 1, handled: 2));
      expect(store.getContent(feedId, _item('slow')), isNull);
      expect(store.getContent(feedId, _item('fast')), isNotNull);
      expect(store.pendingFullText(feedId), isEmpty);
    });

    test('本机 / 内网 / 非 http(s) 地址不发请求', () async {
      final RssArticleStore store = RssArticleStore.instance;
      final List<RssItem> items = <RssItem>[
        const RssItem(title: 'lan', url: 'http://192.168.1.1/admin'),
        const RssItem(title: 'local', url: 'http://127.0.0.1:8080/a'),
        const RssItem(title: 'data', url: 'data:text/html,hi'),
        _item('public'),
      ];
      await store.cacheFeed(feedId, items);
      await store.markFullTextPending(feedId, items);

      expect(await store.autoFetchPendingFullText(feedId),
          (fetched: 1, handled: 4));
      expect(requestedPages, <String>['https://example.com/public']);
      expect(store.pendingFullText(feedId), isEmpty);
    });

    test('limit：按列表顺序（最新在前）先抓，超出的留到下一轮', () async {
      final RssArticleStore store = RssArticleStore.instance;
      final List<RssItem> items = <RssItem>[
        _item('n3'),
        _item('n2'),
        _item('n1'),
      ];
      await store.cacheFeed(feedId, items);
      await store.markFullTextPending(feedId, items);

      expect(await store.autoFetchPendingFullText(feedId, limit: 2),
          (fetched: 2, handled: 2));
      expect(
        store.pendingFullText(feedId).map((RssItem i) => i.title),
        <String>['n1'],
      );
      expect(await store.autoFetchPendingFullText(feedId, limit: 2),
          (fetched: 1, handled: 1));
      expect(store.pendingFullText(feedId), isEmpty);
    });

    test('下一轮检测重写条目缓存不冲掉标记', () async {
      final RssArticleStore store = RssArticleStore.instance;
      await store.cacheFeed(feedId, <RssItem>[_item('n1')]);
      await store.markFullTextPending(feedId, <RssItem>[_item('n1')]);

      // 下一次检测：同一批条目重新写入（已读 / 收藏 / 标记都要保留）。
      await store.markRead(feedId, _item('n1'));
      await store.cacheFeed(feedId, <RssItem>[_item('n1')]);

      expect(store.pendingFullText(feedId).map((RssItem i) => i.title),
          <String>['n1']);
      expect(store.isRead(feedId, _item('n1')), isTrue);
    });
  });

  group('RssUpdateChecker 检测后自动抓正文', () {
    late _StubRssManager rssManager;

    setUp(() {
      rssManager = _StubRssManager(backend: backend);
    });

    /// 建订阅并完成首次检测（建立已见集合，不报新条目）。
    Future<RssFeed> subscribe({
      required List<String> initial,
      bool autoFetchFullText = true,
    }) async {
      final RssFeed feed = await rssManager.addFeed(
        url: 'https://example.com/f1',
        title: 'F1',
      );
      if (!autoFetchFullText) {
        await rssManager.updateFeed(
          feed.copyWith(autoFetchFullText: false),
        );
      }
      rssManager.feedResponses[feed.id] = _parsed(initial);
      final RssUpdateChecker checker =
          RssUpdateChecker(rssManager: rssManager, backend: backend);
      await checker.init();
      await checker.checkAllFeeds();
      await checker.debugFlushFullTextFetch();
      // 首次记录的旧条目不是新内容：不抓。
      expect(requestedPages, isEmpty);
      return feed;
    }

    test('新条目在检测收尾后抓好正文（旧条目不抓）', () async {
      final RssFeed feed = await subscribe(initial: <String>['a1', 'a2']);
      rssManager.feedResponses[feed.id] = _parsed(<String>['a3', 'a1', 'a2']);

      final RssUpdateChecker checker =
          RssUpdateChecker(rssManager: rssManager, backend: backend);
      await checker.init();
      final RssCheckResult? result = await checker.checkAllFeeds();
      expect(result!.newCount, 1);
      await checker.debugFlushFullTextFetch();

      expect(requestedPages, <String>['https://example.com/a3']);
      expect(
        RssArticleStore.instance.getContent(feed.id, _item('a3')),
        contains('正文 https://example.com/a3'),
      );
      expect(RssArticleStore.instance.getContent(feed.id, _item('a1')), isNull);
    });

    test('订阅关着「自动抓取全文」就不抓', () async {
      final RssFeed feed =
          await subscribe(initial: <String>['a1'], autoFetchFullText: false);
      rssManager.feedResponses[feed.id] = _parsed(<String>['a2', 'a1']);

      final RssUpdateChecker checker =
          RssUpdateChecker(rssManager: rssManager, backend: backend);
      await checker.init();
      expect((await checker.checkAllFeeds())!.newCount, 1);
      await checker.debugFlushFullTextFetch();

      expect(requestedPages, isEmpty);
      expect(RssArticleStore.instance.pendingFullText(feed.id), isEmpty);
    });

    test('后台 isolate 只留标记，主 isolate 下次检测时补抓', () async {
      final RssFeed feed = await subscribe(initial: <String>['a1']);
      rssManager.feedResponses[feed.id] = _parsed(<String>['a2', 'a1']);

      // 应用没打开：系统拉起的后台 isolate 检测到新条目。
      final RssUpdateChecker background = RssUpdateChecker(
        rssManager: rssManager,
        backend: backend,
        isBackgroundIsolate: true,
      );
      await background.init();
      await background.checkAllFeeds(trigger: RssCheckTrigger.background);
      await background.debugFlushFullTextFetch();
      expect(requestedPages, isEmpty);
      expect(
        RssArticleStore.instance.pendingFullText(feed.id)
            .map((RssItem i) => i.title),
        <String>['a2'],
      );

      // 打开应用：主 isolate 的首次检测不再把 a2 算新条目，但标记还在 → 补抓。
      final RssUpdateChecker main =
          RssUpdateChecker(rssManager: rssManager, backend: backend);
      await main.init();
      await main.checkAllFeeds();
      await main.debugFlushFullTextFetch();
      expect(requestedPages, <String>['https://example.com/a2']);
      expect(
        RssArticleStore.instance.getContent(feed.id, _item('a2')),
        isNotNull,
      );
    });

    test('命中自动已读关键词的新条目不抓', () async {
      final RssFeed feed = await subscribe(initial: <String>['a1']);
      rssManager.feedResponses[feed.id] =
          _parsed(<String>['广告：买它', 'a2', 'a1']);

      final RssUpdateChecker checker =
          RssUpdateChecker(rssManager: rssManager, backend: backend);
      await checker.init();
      await checker.setAutoReadKeywords(<String>['广告']);
      await checker.checkAllFeeds();
      await checker.debugFlushFullTextFetch();

      expect(requestedPages, <String>['https://example.com/a2']);
    });
  });

  group('RssManager.fetchFeed 校验值回写', () {
    late RssManager manager;
    late List<String> requestUrls;
    late List<Map<String, String>?> requestHeaders;
    late Future<Map<String, dynamic>> Function(String url) respond;

    setUp(() {
      manager = RssManager(backend: backend);
      requestUrls = <String>[];
      requestHeaders = <Map<String, String>?>[];
      respond = (String _) async => _ok('"v1"');
      manager.useFeedFetcherForTest(
        (String url, Map<String, String>? headers) async {
          requestUrls.add(url);
          requestHeaders.add(headers);
          return respond(url);
        },
      );
    });

    test('回写到列表里的最新订阅，不被调用方的旧快照冲掉', () async {
      await manager.init();
      final RssFeed added =
          await manager.addFeed(url: 'https://example.com/f1', title: 'F1');
      // 打开详情页之后，列表里这份被改过：关了「自动抓取全文」、换了地址。
      await manager.updateFeed(
        added.copyWith(
          autoFetchFullText: false,
          url: 'https://example.com/f2',
        ),
      );
      respond = (String _) async => _ok('"v2"');

      // 调用方手里还是添加时的那份快照（开关是开的、地址是旧的）。
      await manager.fetchFeed(added);

      final RssFeed current = manager.feedById(added.id)!;
      expect(current.autoFetchFullText, isFalse);
      expect(current.url, 'https://example.com/f2');
      expect(current.etag, '"v2"');
      // 请求也是按列表里的地址发的。
      expect(requestUrls, <String>['https://example.com/f2']);
    });

    test('304 且本地缓存为空：清空校验值，下次整取', () async {
      await manager.init();
      final RssFeed added =
          await manager.addFeed(url: 'https://example.com/f1', title: 'F1');
      await manager.fetchFeed(added);
      expect(manager.feedById(added.id)!.etag, '"v1"');

      // 恢复备份只带回了订阅（带校验值）、条目缓存没了；服务端仍回 304。
      respond = (String _) async => _notModified();
      final ParsedFeed empty = await manager.fetchFeed(added);
      expect(empty.items, isEmpty);
      expect(manager.feedById(added.id)!.etag, isNull);

      // 再请求不带条件头，服务端才会整篇返回。
      await manager.fetchFeed(added);
      expect(requestHeaders.last, isNull);
    });

    test('304 且本地有缓存：复用缓存，校验值保留', () async {
      await manager.init();
      final RssFeed added =
          await manager.addFeed(url: 'https://example.com/f1', title: 'F1');
      await manager.fetchFeed(added);
      await RssArticleStore.instance
          .cacheFeed(added.id, <RssItem>[_item('cached')]);

      respond = (String _) async => _notModified();
      final ParsedFeed parsed = await manager.fetchFeed(added);

      expect(parsed.items.map((RssItem i) => i.title), <String>['cached']);
      expect(manager.feedById(added.id)!.etag, '"v1"');
      expect(requestHeaders.last!['If-None-Match'], '"v1"');
    });
  });
}
