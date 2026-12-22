/// 第五十轮（R60-01…06）回归：
/// - R60-01 正文内嵌脚本动作：ajax 占位符结算后重跑脚本，`book`/`chapter`/`result`
///   绑定可用、脚本异常返回 false；
/// - R60-02 `resolveRenderedHtml` 外层 settle/重放循环：规则里的 `java.ajax`
///   结算后重跑并返回真值；
/// - R60-03 页面桥（`evalSourceScript`）绑定当前 `book`（含阅读进度）与 `chapter`；
/// - R60-04 `rememberActiveBook` 在漫画取图 null 分支与回灌 `images` 分支生效；
///   回灌 `content`/`images` 书缓存未命中时清空最近书身份；
/// - R60-05 回灌列表 `searchKey` 支持 `title` 键（keyword/key/title 三键兜底）；
/// - R60-06 `ExploreKind.default`/`title` 保留原始值（title 不再 trim，旧 trim
///   键值迁移到原文键；url/viewName 保留宽容 trim）。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/core/models/explore_kind.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/features/shuyuan/analyze/image_decoder.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:nexhub/features/shuyuan/presentation/shuyuan_novel_resolver.dart';
import 'package:nexhub/features/shuyuan/shuyuan_adapter.dart';
import 'package:nexhub/features/shuyuan/shuyuan_explore_info_store.dart';
import 'package:nexhub/features/shuyuan/shuyuan_explore_kinds_store.dart';
import 'package:nexhub/features/shuyuan/shuyuan_source_service.dart';

late HttpServer _server;
late String _base;
final List<String> _hits = <String>[];

Future<void> _startServer() async {
  _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  _base = 'http://${_server.address.host}:${_server.port}';
  _server.listen((req) async {
    _hits.add(req.uri.path);
    final res = req.response;
    res.statusCode = 200;
    if (req.uri.path == '/api/name') {
      res.headers.contentType = ContentType('text', 'plain', charset: 'utf-8');
      res.write('甲');
    } else if (req.uri.path == '/api/name.json') {
      res.headers.contentType = ContentType.json;
      res.write('{"name":"甲"}');
    } else {
      res.headers.contentType = ContentType('text', 'html', charset: 'utf-8');
      res.write('<html><body>ok</body></html>');
    }
    await res.close();
  });
}

PluginConfig _cfg(Map<String, dynamic> rules) {
  return ShuyuanAdapter.toPluginConfig(ShuyuanSource.fromJson(<String, dynamic>{
    'bookSourceName': 'r60-test',
    'bookSourceUrl': '$_base/site/',
    'bookSourceType': 0,
    'enabled': true,
    ...rules,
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
    _hits.clear();
    await _startServer();
  });

  tearDown(() => _server.close(force: true));

  group('R60-01 内嵌脚本动作', () {
    test('java.ajax 结算后重跑脚本，book/chapter/result 绑定可用', () async {
      final resolver = ShuyuanNovelResolver();
      final cfg = _cfg(<String, dynamic>{
        'ruleBookInfo': <String, dynamic>{'name': '#info h1@text'},
        'ruleToc': <String, dynamic>{
          'chapterList': '#list a',
          'chapterName': 'text',
          'chapterUrl': '@href',
        },
      });
      final bookUrl = '$_base/book/1';
      final chapterUrl = '$_base/toc/1.html';
      await resolver.resolveRenderedHtml(
        cfg,
        'detail',
        '<div id="info"><h1>书名甲</h1></div>',
        vars: <String, String>{'id': bookUrl},
      );
      await resolver.resolveRenderedHtml(
        cfg,
        'chapters',
        '<div id="list"><a href="/toc/1.html">第一章</a></div>',
        vars: <String, String>{'id': bookUrl},
      );

      final script = "var r = java.ajax('$_base/api/name');"
          "source.putVariable('r60a', book.name + '#' + chapter.title + '#'"
          " + chapter.index + '#' + result + '#' + r);";
      final ok = await resolver.resolve(cfg, 'scriptAction', vars: {
        'script': script,
        'result': 'R',
        'bookUrl': bookUrl,
        'chapterUrl': chapterUrl,
      });
      expect(ok, true);
      final value =
          await resolver.evalSourceScript(cfg, "source.getVariable('r60a')");
      expect(value, '书名甲#第一章#0#R#甲');
    });

    test('脚本抛错返回 false（不再吞错）', () async {
      final resolver = ShuyuanNovelResolver();
      final cfg = _cfg(<String, dynamic>{});
      final ok = await resolver.resolve(cfg, 'scriptAction', vars: {
        'script': 'noSuchFunctionR60();',
        'result': '',
      });
      expect(ok, false);
    });
  });

  group('R60-02 渲染回灌重放', () {
    test('搜索回灌列表规则里的 java.ajax 重跑后取到真值', () async {
      final resolver = ShuyuanNovelResolver();
      final cfg = _cfg(<String, dynamic>{
        'searchUrl': '/s?q={{key}}',
        'ruleSearch': <String, dynamic>{
          'bookList': '#list a',
          'name': "@js:java.ajax('$_base/api/name')",
          'bookUrl': '@href',
        },
      });
      final raw = await resolver.resolveRenderedHtml(
        cfg,
        'search',
        '<div id="list"><a href="/book/1">x</a></div>',
        vars: <String, String>{'keyword': 'k'},
      );
      final list = (raw as List).cast<dynamic>();
      expect(list, hasLength(1));
      expect(list.single.title, '甲');
      // 真值只抓一次：占位符收敛后第二轮命中缓存。
      expect(_hits.where((p) => p == '/api/name').length, 1);
    });

    test('详情回灌 init/ajax 结算后重跑，标题字段取真值', () async {
      final resolver = ShuyuanNovelResolver();
      final cfg = _cfg(<String, dynamic>{
        'ruleBookInfo': <String, dynamic>{
          'name': "@js:java.ajax('$_base/api/name.json')",
        },
      });
      final raw = await resolver.resolveRenderedHtml(
        cfg,
        'detail',
        '<html><body><div id="info"><h1>x</h1></div></body></html>',
        vars: <String, String>{'id': '$_base/book/9'},
      );
      final out = raw as dynamic;
      expect(out.title, '{"name":"甲"}');
      expect(_hits.where((p) => p == '/api/name.json').length, 1);
    });
  });

  group('R60-03 页面桥绑定当前书与章', () {
    test('evalSourceScript 可读 book（含 durChapterIndex）与 chapter', () async {
      final resolver = ShuyuanNovelResolver();
      final cfg = _cfg(<String, dynamic>{
        'ruleBookInfo': <String, dynamic>{'name': '#info h1@text'},
        'ruleToc': <String, dynamic>{
          'chapterList': '#list a',
          'chapterName': 'text',
          'chapterUrl': '@href',
        },
        'ruleContent': <String, dynamic>{'content': '#c p@text'},
      });
      final bookUrl = '$_base/book/1';
      final chapterUrl = '$_base/toc/1.html';
      await resolver.resolveRenderedHtml(
        cfg,
        'detail',
        '<div id="info"><h1>书名甲</h1></div>',
        vars: <String, String>{'id': bookUrl},
      );
      await resolver.resolveRenderedHtml(
        cfg,
        'chapters',
        '<div id="list"><a href="/toc/1.html">第一章</a></div>',
        vars: <String, String>{'id': bookUrl},
      );
      await resolver.resolveRenderedHtml(
        cfg,
        'content',
        '<div id="c"><p>正文</p></div>',
        vars: <String, String>{
          'id': bookUrl,
          'url': chapterUrl,
          'durChapterIndex': '2',
        },
      );
      final value = await resolver.evalSourceScript(
        cfg,
        "book.name + '|' + String(book.durChapterIndex) + '|' + chapter.title"
        " + '|' + chapter.url + '|' + (typeof chapter.getVariable);",
      );
      expect(value, '书名甲|2|第一章|$chapterUrl|function');
    });
  });

  group('R60-04 图片身份登记', () {
    test('漫画取图 bookId 为空时清空该书源最近书身份', () async {
      final resolver = ShuyuanNovelResolver();
      final cfg = _cfg(<String, dynamic>{
        'ruleContent': <String, dynamic>{'content': 'body@text'},
      });
      ShuyuanImageDecoder.rememberActiveBook(
        cfg.id,
        XiaoshuoBook(bookUrl: 'https://stale.r60.test/a', name: '旧书'),
      );
      expect(ShuyuanImageDecoder.bookBindingFor(cfg), isNotNull);
      await resolver.resolve(cfg, 'images', vars: <String, String>{
        'id': '',
        'chapterId': '$_base/c/1.html',
      });
      expect(ShuyuanImageDecoder.activeBookFor(cfg), isNull);
      expect(ShuyuanImageDecoder.bookBindingFor(cfg), isNull);
    });

    test('渲染回灌 images 登记真实书身份', () async {
      final resolver = ShuyuanNovelResolver();
      final cfg = _cfg(<String, dynamic>{
        'ruleBookInfo': <String, dynamic>{'name': '#info h1@text'},
        'ruleContent': <String, dynamic>{'content': 'body@html'},
      });
      final bookUrl = '$_base/book/2';
      await resolver.resolveRenderedHtml(
        cfg,
        'detail',
        '<div id="info"><h1>漫画书</h1></div>',
        vars: <String, String>{'id': bookUrl},
      );
      final urls = await resolver.resolveRenderedHtml(
        cfg,
        'images',
        '<div><img src="p1.jpg"></div>',
        vars: <String, String>{'id': bookUrl, 'url': '$_base/c/2.html'},
      );
      expect(urls, <String>['$_base/c/p1.jpg']);
      final active = ShuyuanImageDecoder.activeBookFor(cfg);
      expect(active, isNotNull);
      expect(active!.name, '漫画书');
      expect(ShuyuanImageDecoder.bookBindingFor(cfg), isNotNull);
    });

    test('渲染回灌 content 书缓存未命中时清空最近书身份（不登记空壳）', () async {
      final resolver = ShuyuanNovelResolver();
      final cfg = _cfg(<String, dynamic>{
        'ruleContent': <String, dynamic>{'content': 'body@text'},
      });
      ShuyuanImageDecoder.rememberActiveBook(
        cfg.id,
        XiaoshuoBook(bookUrl: 'https://stale.r60.test/a', name: '旧书'),
      );
      expect(ShuyuanImageDecoder.bookBindingFor(cfg), isNotNull);
      await resolver.resolveRenderedHtml(
        cfg,
        'content',
        '<div id="c"><p>正文</p></div>',
        vars: <String, String>{
          'id': '$_base/book/unknown',
          'url': '$_base/c/9.html',
        },
      );
      expect(ShuyuanImageDecoder.activeBookFor(cfg), isNull);
      expect(ShuyuanImageDecoder.bookBindingFor(cfg), isNull);
    });

    test('渲染回灌 images 书缓存未命中时同样清空最近书身份', () async {
      final resolver = ShuyuanNovelResolver();
      final cfg = _cfg(<String, dynamic>{
        'ruleContent': <String, dynamic>{'content': 'body@html'},
      });
      ShuyuanImageDecoder.rememberActiveBook(
        cfg.id,
        XiaoshuoBook(bookUrl: 'https://stale.r60.test/a', name: '旧书'),
      );
      expect(ShuyuanImageDecoder.bookBindingFor(cfg), isNotNull);
      final urls = await resolver.resolveRenderedHtml(
        cfg,
        'images',
        '<div><img src="p1.jpg"></div>',
        vars: <String, String>{
          'id': '$_base/book/unknown',
          'url': '$_base/c/9.html',
        },
      );
      expect(urls, isNotEmpty);
      expect(ShuyuanImageDecoder.activeBookFor(cfg), isNull);
      expect(ShuyuanImageDecoder.bookBindingFor(cfg), isNull);
    });
  });

  group('R60-05 回灌列表 searchKey 兜底', () {
    test('vars 仅带 title 键时搜索解析仍按关键字求值', () async {
      final resolver = ShuyuanNovelResolver();
      final cfg = _cfg(<String, dynamic>{
        'searchUrl': '/s?q={{key}}',
        'ruleSearch': <String, dynamic>{
          'bookList': '#list a',
          'name': '@text',
          'bookUrl': '@href',
        },
      });
      final raw = await resolver.resolveRenderedHtml(
        cfg,
        'search',
        '<div id="list"><a href="/book/1">书名</a></div>',
        vars: <String, String>{'title': '某关键字'},
      );
      final list = (raw as List).cast<dynamic>();
      expect(list.single.title, '书名');
    });
  });

  group('R60-06 ExploreKind 默认值原样保留', () {
    test('default 为空串/空白串不被 trim 成 null', () {
      final blank = ExploreKind.fromJson(<String, dynamic>{
        'title': '空白',
        'type': 'toggle',
        'chars': <String>['开', '关'],
        'default': ' ',
      });
      expect(blank.defaultValue, ' ');
      final empty = ExploreKind.fromJson(<String, dynamic>{
        'title': '空',
        'type': 'toggle',
        'chars': <String>['开', '关'],
        'default': '',
      });
      expect(empty.defaultValue, '');
      final none = ExploreKind.fromJson(<String, dynamic>{
        'title': '缺省',
        'type': 'toggle',
        'chars': <String>['开', '关'],
      });
      expect(none.defaultValue, isNull);
    });

    test('title 原样保留；url/viewName 的宽容 trim 不变', () {
      final kind = ExploreKind.fromJson(<String, dynamic>{
        'title': ' 筛选 ',
        'url': ' /list ',
        'viewName': '   ',
        'chars': <String>[' 开 ', '关'],
      });
      expect(kind.title, ' 筛选 ');
      expect(kind.url, '/list');
      expect(kind.viewName, isNull);
      expect(kind.chars, <String>[' 开 ', '关']);
      final named = ExploreKind.fromJson(<String, dynamic>{
        'title': ' 分类 ',
        'url': '/list',
        'viewName': ' infoMap[\' 分类 \'] + \'页\' ',
      });
      expect(named.title, ' 分类 ');
      expect(named.viewName, isNotNull);
    });

    test('带空格 title 的发现选项：旧 trim 键值迁移到原始 title 键', () async {
      final resolver = ShuyuanNovelResolver();
      final cfg = _cfg(<String, dynamic>{
        'exploreUrl': '['
            '{"title":" 排序 ","type":"select","chars":["默认","最新"],'
            '"default":"默认"},'
            '{"title":" 分类 ","url":"/list",'
            '"viewName":"infoMap[\' 排序 \'] + \'页\'"}'
            ']',
        'ruleExplore': <String, dynamic>{
          'bookList': '#list a',
          'name': '@text',
          'bookUrl': '@href',
        },
      });
      await ShuyuanExploreInfoStore.save(
        '$_base/site/',
        <String, String>{'排序': '最新'},
      );
      final result = await resolver.resolveExploreKinds(cfg);
      expect(result.error, isNull);
      final select = result.items.firstWhere((e) => e.kind.title == ' 排序 ');
      expect(select.value, '最新');
      final cat = result.items.firstWhere((e) => e.kind.title == ' 分类 ');
      expect(cat.displayName, '最新页');
      expect(cat.kind.url, '/list');
      expect(result.infoMap[' 排序 '], '最新');
    });
  });
}
