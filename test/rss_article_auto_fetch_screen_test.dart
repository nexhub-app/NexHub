/// 文章阅读页的自动抓全文：打开时本地没有正文 → 自动抓一次并显示出来。
///
/// 此前「自动抓取全文」只在跳转之后往后台扔一次抓取，结果不回显——新文章
/// 第一次打开永远只有摘要；从通知直达更是完全不抓。这里锁死阅读页自己的
/// 抓取与回显：摘要页抓到即替换、feed 自带正文的不打断、已有缓存 / 没开
/// 开关的不请求。
library;

import 'dart:async';

import 'package:flutter_html/flutter_html.dart' show Html;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexhub/core/article/article_reading_preferences.dart';
import 'package:nexhub/core/comic/models/reader_preferences.dart';
import 'package:nexhub/core/rss/rss_article_store.dart';
import 'package:nexhub/core/rss/rss_feed.dart';
import 'package:nexhub/features/home/presentation/browse_article_detail_screen.dart';
import 'package:nexhub/generated/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _feedId = 'feed_1';

/// 只带摘要的新文章（feed 没给正文）。
const RssItem _summaryOnly = RssItem(
  title: '新文章',
  url: 'https://example.com/post',
  description: '<p>只有摘要</p>',
);

/// feed 自带正文（content:encoded）的文章。
const RssItem _withFeedContent = RssItem(
  title: '新文章',
  url: 'https://example.com/post',
  description: '<p>只有摘要</p>',
  content: '<p>feed 自带正文</p>',
);

Widget _wrap(Widget screen) =>
    ChangeNotifierProvider<ArticleReadingPreferencesNotifier>(
      create: (_) => ArticleReadingPreferencesNotifier(),
      child: MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const <Locale>[Locale('zh'), Locale('en')],
        // 分叉的 material_ui 有自己的 MaterialLocalizations：委托必须用
        // 它那一份（与 app.dart 同写法），不能直接用 generated 的整组。
        localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: screen,
      ),
    );

/// 当前渲染的正文 HTML。
String _shownHtml(WidgetTester tester) =>
    tester.widget<Html>(find.byType(Html)).data ?? '';

void main() {
  /// 文章页抓取请求的地址（按序）。
  List<String> requestedPages = <String>[];

  /// 文章页抓取替身：记录地址，按 [respond] 应答。
  void stubPages(Future<String> Function(String url) respond) {
    RssArticleStore.instance.usePageFetcherForTest((String url) {
      requestedPages.add(url);
      return respond(url);
    });
  }

  /// 一直不回话的替身（观察「抓取进行中」的状态）。
  Completer<String> hang() {
    final Completer<String> page = Completer<String>();
    stubPages((String _) => page.future);
    return page;
  }

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    RssArticleStore.instance.useBackendForTest(InMemoryBackend());
    requestedPages = <String>[];
    stubPages((String _) async => '<html><body><p>x</p></body></html>');
  });

  BrowseArticleDetailScreen screenFor(
    RssItem item, {
    bool autoFetchFullText = true,
  }) =>
      BrowseArticleDetailScreen(
        item: item,
        feedId: _feedId,
        autoFetchFullText: autoFetchFullText,
      );

  /// 收尾：卸载页面并把时间推过标题跑马灯的延时。它用 `Future.delayed`，
  /// 取消不了，留着会让用例报「仍有定时器」。
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 4));
  }

  testWidgets('没有正文：顶部出现进度条，抓到后正文替换摘要',
      (WidgetTester tester) async {
    final Completer<String> page = hang();

    await tester.pumpWidget(_wrap(screenFor(_summaryOnly)));
    await tester.pump();

    expect(requestedPages, <String>['https://example.com/post']);
    expect(_shownHtml(tester), '<p>只有摘要</p>');
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    page.complete('<html><body><p>网站正文</p></body></html>');
    await tester.pump();

    expect(_shownHtml(tester), contains('网站正文'));
    expect(find.byType(LinearProgressIndicator), findsNothing);
    // 正文进了文章库：下次打开（含离线）直接可用。
    expect(
      RssArticleStore.instance.getContent(_feedId, _summaryOnly),
      contains('网站正文'),
    );
    await finish(tester);
  });

  testWidgets('本地已有正文（检测时抓好）：直接显示，不再请求',
      (WidgetTester tester) async {
    stubPages(
      (String _) async => '<html><body><p>检测时抓好的正文</p></body></html>',
    );
    await RssArticleStore.instance.cacheFeed(_feedId, <RssItem>[_summaryOnly]);
    await RssArticleStore.instance.fetchFullText(_feedId, _summaryOnly);
    requestedPages = <String>[];
    hang();

    await tester.pumpWidget(_wrap(screenFor(_summaryOnly)));
    await tester.pump();

    expect(requestedPages, isEmpty);
    expect(_shownHtml(tester), contains('检测时抓好的正文'));
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await finish(tester);
  });

  testWidgets('订阅没开自动抓全文：不请求，只显示摘要',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      _wrap(screenFor(_summaryOnly, autoFetchFullText: false)),
    );
    await tester.pump();

    expect(requestedPages, isEmpty);
    expect(_shownHtml(tester), '<p>只有摘要</p>');
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await finish(tester);
  });

  testWidgets('feed 自带正文：照样后台缓存，但不打断当前阅读',
      (WidgetTester tester) async {
    final Completer<String> page = hang();

    await tester.pumpWidget(_wrap(screenFor(_withFeedContent)));
    await tester.pump();

    expect(requestedPages, <String>['https://example.com/post']);
    expect(_shownHtml(tester), '<p>feed 自带正文</p>');
    expect(find.byType(LinearProgressIndicator), findsNothing);

    page.complete('<html><body><p>网站正文</p></body></html>');
    await tester.pump();

    expect(_shownHtml(tester), '<p>feed 自带正文</p>');
    expect(
      RssArticleStore.instance.getContent(_feedId, _withFeedContent),
      contains('网站正文'),
    );
    await finish(tester);
  });

  testWidgets('抓取失败：摘要保留，进度条收起', (WidgetTester tester) async {
    final Completer<String> page = hang();

    await tester.pumpWidget(_wrap(screenFor(_summaryOnly)));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    page.completeError(Exception('403'));
    await tester.pump();

    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(_shownHtml(tester), '<p>只有摘要</p>');
    expect(RssArticleStore.instance.getContent(_feedId, _summaryOnly), isNull);
    await finish(tester);
  });

  testWidgets('进度条不会一直转：到时间先收起，正文晚到仍然显示',
      (WidgetTester tester) async {
    final Completer<String> page = hang();

    await tester.pumpWidget(_wrap(screenFor(_summaryOnly)));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    await tester.pump(const Duration(seconds: 16));
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(_shownHtml(tester), '<p>只有摘要</p>');

    page.complete('<html><body><p>网站正文</p></body></html>');
    await tester.pump();
    expect(_shownHtml(tester), contains('网站正文'));
    await finish(tester);
  });
}
