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


  group('R60-04 图片身份登记', () {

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

  group('R60-06 ExploreKind 默认值原样保留', () {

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
