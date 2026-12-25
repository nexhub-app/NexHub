/// 第四十三轮独立逐行复审收口（R53-01…03）：
/// - R53-01 渲染回灌详情：解析出的书籍字段 / tocUrl 要进入跨阶段详情缓存，
///   目录阶段按详情缓存的 tocUrl 解析相对章节链接；且详情缓存优先于搜索种子。
/// - R53-02 发现分类列表与完整选项栏共享 kinds 缓存（legado `exploreKinds()`
///   同一缓存）：动态 exploreUrl 只在首次/刷新时跑脚本与网络。
/// - R53-03 exploreUrl 文本声明以 `[` 开头但不以 `]` 结尾时不得按 JSON 解析
///   （legado `isJsonArray()` 要求首尾配对），否则整源变成一条 ERROR 项。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/presentation/shuyuan_novel_resolver.dart';
import 'package:nexhub/features/shuyuan/shuyuan_adapter.dart';
import 'package:nexhub/features/shuyuan/shuyuan_explore_info_store.dart';
import 'package:nexhub/features/shuyuan/shuyuan_explore_kinds_store.dart';
import 'package:nexhub/features/shuyuan/shuyuan_source_service.dart';
import 'package:nexhub/features/shuyuan/web_book/web_book_types.dart';
import 'package:shared_preferences/shared_preferences.dart';

late HttpServer _server;
late String _base;
int _hits = 0;

Future<void> _startServer() async {
  _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  _base = 'http://${_server.address.host}:${_server.port}';
  _server.listen((req) {
    _hits++;
    req.response
      ..statusCode = 200
      ..headers.contentType = ContentType.json
      ..write('[{"title":"分类A","url":"/a"},'
          '{"title":"开关","type":"toggle","chars":["开","关"],"default":"开"}]');
    req.response.close();
  });
}

PluginConfig _exploreConfig(String exploreUrl) {
  return ShuyuanAdapter.toPluginConfig(
      ShuyuanSource.fromJson(<String, dynamic>{
    'bookSourceName': '本地复审测试源',
    'bookSourceUrl': '$_base/cache/',
    'bookSourceType': 0,
    'enabled': true,
    'exploreUrl': exploreUrl,
  }));
}

PluginConfig _detailConfig() {
  return ShuyuanAdapter.toPluginConfig(
      ShuyuanSource.fromJson(<String, dynamic>{
    'bookSourceName': '本地回灌详情缓存测试源',
    'bookSourceUrl': '$_base/site/',
    'bookSourceType': 0,
    'enabled': true,
    'ruleBookInfo': <String, dynamic>{
      'name': '#info h1@text',
      'tocUrl': '#toc@href',
    },
    'ruleToc': <String, dynamic>{
      'chapterList': '#list a',
      'chapterName': 'text',
      'chapterUrl': '@href',
    },
  }));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  setUp(() async {
    HttpOverrides.global = null;
    JsEngine.resetPoolForTest();
    ShuyuanExploreInfoStore.resetCacheForTest();
    ShuyuanExploreKindsStore.resetCacheForTest();
    _hits = 0;
    await _startServer();
  });

  tearDown(() => _server.close(force: true));

  group('R53-01 渲染回灌详情的书籍字段进入详情缓存', () {
    test('回灌详情的 tocUrl 被目录阶段用于解析相对章节链接', () async {
      final resolver = ShuyuanNovelResolver();
      final cfg = _detailConfig();
      final bookUrl = '$_base/book/1';
      final detail = await resolver.resolveRenderedHtml(
        cfg,
        'detail',
        '<html><body><div id="info"><h1>回灌书名</h1></div>'
            '<a id="toc" href="/toc/">目录</a></body></html>',
        vars: <String, String>{'id': bookUrl},
      );
      expect((detail as dynamic).title, '回灌书名');

      final toc = await resolver.resolveRenderedHtml(
        cfg,
        'chapters',
        '<html><body><div id="list">'
            '<a href="1.html">第1章</a></div></body></html>',
        vars: <String, String>{'id': bookUrl},
      );
      final list = (toc as List).cast<dynamic>();
      expect(list.map((e) => (e as dynamic).title).toList(), <String>['第1章']);
      // 相对章节链接按详情阶段解析出的 tocUrl（/toc/）解析，而不是按
      // 书籍地址（/book/1）——没有详情缓存会得到 /book/1.html。
      expect((list.single as dynamic).url, '$_base/toc/1.html');
    });
  });

  group('R53-02 发现分类列表共享 kinds 缓存', () {
    test('分类列表第二次调用命中缓存，完整选项栏复用同一条目', () async {
      final cfg = _exploreConfig("@js:JSON.parse(java.ajax(baseUrl + 'cats.json'))");
      final first = await ShuyuanNovelResolver().resolveExploreCategories(cfg);
      expect(first.map((e) => '${e.title}|${e.id}').toList(), <String>['分类A|/a']);
      expect(_hits, 1);

      final second = await ShuyuanNovelResolver().resolveExploreCategories(cfg);
      expect(second.map((e) => '${e.title}|${e.id}').toList(),
          <String>['分类A|/a']);
      expect(_hits, 1);

      final kinds = await ShuyuanNovelResolver().resolveExploreKinds(cfg);
      expect(kinds.error, isNull);
      expect(kinds.items.map((e) => e.displayName).toList(),
          <String>['分类A', '开关']);
      expect(_hits, 1);
    });

    test('选项栏先构建时分类列表直接回放缓存', () async {
      final cfg = _exploreConfig("@js:JSON.parse(java.ajax(baseUrl + 'cats.json'))");
      final kinds = await ShuyuanNovelResolver().resolveExploreKinds(cfg);
      expect(kinds.error, isNull);
      expect(_hits, 1);

      final categories =
          await ShuyuanNovelResolver().resolveExploreCategories(cfg);
      expect(categories.map((e) => '${e.title}|${e.id}').toList(),
          <String>['分类A|/a']);
      expect(_hits, 1);
    });
  });

  group('R53-03 exploreUrl 文本声明的 JSON 判定', () {
    test('方括号开头的文本分类声明按文本解析而不是 JSON 报错', () {
      final kinds = parseExploreKinds('[玄幻]::/xh&&[都市]::/ds');
      expect(kinds.map((k) => '${k.title}|${k.url}').toList(), <String>[
        '[玄幻]|/xh',
        '[都市]|/ds',
      ]);
      expect(kinds.every((k) => k.isBrowsable), isTrue);
    });

    test('完整方括号数组仍走 JSON 路径', () {
      final kinds = parseExploreKinds('[{"title":"分类A","url":"/a"}]');
      expect(kinds.single.title, '分类A');
      expect(kinds.single.url, '/a');
    });
  });
}
