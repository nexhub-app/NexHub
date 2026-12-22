/// 详情单飞回归（§169 R42-03）：详情页冷启动同时发起「目录」与「详情」时，
/// 同一本书的详情页只应被请求一次（目录入口的 tocUrl 补抓与 detail 共享同一次
/// 抓取；后到的 detail 复用已解析结果）。全程本地 HTTP，不访问外网。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/presentation/shuyuan_novel_resolver.dart';
import 'package:nexhub/features/shuyuan/shuyuan_adapter.dart';
import 'package:nexhub/features/shuyuan/shuyuan_explore_info_store.dart';
import 'package:nexhub/features/shuyuan/shuyuan_explore_kinds_store.dart';
import 'package:nexhub/features/shuyuan/shuyuan_source_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

late HttpServer _server;
late String _base;
final List<String> _detailHits = <String>[];
Duration _detailDelay = Duration.zero;

Future<void> _startServer() async {
  _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  _base = 'http://${_server.address.host}:${_server.port}';
  _server.listen((req) async {
    final path = req.uri.path;
    String body;
    if (path.startsWith('/book/')) {
      _detailHits.add(path);
      if (_detailDelay > Duration.zero) await Future<void>.delayed(_detailDelay);
      final id = path.split('/')[2];
      body = '<html><body><h1>书名$id</h1>'
          '<a id="toc" href="/toc/index.html">目录</a></body></html>';
    } else if (path.startsWith('/toc/')) {
      body = '<div id="list"><a href="c1.html">第一章</a></div>';
    } else {
      req.response.statusCode = 404;
      req.response.close();
      return;
    }
    final bytes = utf8.encode(body);
    req.response
      ..statusCode = 200
      ..headers.contentType = ContentType.html
      ..add(bytes);
    req.response.close();
  });
}

PluginConfig _config() {
  return ShuyuanAdapter.toPluginConfig(ShuyuanSource.fromJson(<String, dynamic>{
    'bookSourceName': '本地详情单飞测试源',
    'bookSourceUrl': '$_base/site/',
    'bookSourceType': 0,
    'enabled': true,
    'ruleBookInfo': <String, dynamic>{
      'name': 'h1@text',
      // 用 CSS 属性规则而非 <js>：单测进程里没有 quickjs 原生库，
      // JS 规则会求值失败；目录地址只需与详情页不同即可验证单飞。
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
    _detailHits.clear();
    _detailDelay = Duration.zero;
    await _startServer();
  });

  tearDown(() => _server.close(force: true));

  test('冷启动同时起目录与详情：详情页只请求一次，两者结果正确', () async {
    final resolver = ShuyuanNovelResolver();
    final cfg = _config();
    final id = '$_base/book/1';
    final chaptersFuture =
        resolver.resolve(cfg, 'chapters', vars: <String, String>{'id': id});
    final detailFuture =
        resolver.resolve(cfg, 'detail', vars: <String, String>{'id': id});
    final results = await Future.wait(<Future<dynamic>>[
      chaptersFuture,
      detailFuture,
    ]);
    expect((results[0] as List).length, 1);
    expect((results[1] as dynamic).title, '书名1');
    expect(_detailHits.length, 1, reason: '详情页不应被目录补抓与详情各抓一次');
  });

  test('详情在飞行中时并发的 detail 调用复用同一 Future', () async {
    final resolver = ShuyuanNovelResolver();
    final cfg = _config();
    final id = '$_base/book/2';
    _detailDelay = const Duration(milliseconds: 200);
    final first = resolver.resolve(cfg, 'detail', vars: <String, String>{'id': id});
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final second =
        resolver.resolve(cfg, 'detail', vars: <String, String>{'id': id});
    final results = await Future.wait(<Future<dynamic>>[first, second]);
    expect((results[0] as dynamic).title, '书名2');
    expect((results[1] as dynamic).title, '书名2');
    expect(_detailHits.length, 1);
  });

  test('不同书的详情互不复用', () async {
    final resolver = ShuyuanNovelResolver();
    final cfg = _config();
    await resolver.resolve(cfg, 'detail',
        vars: <String, String>{'id': '$_base/book/3'});
    await resolver.resolve(cfg, 'detail',
        vars: <String, String>{'id': '$_base/book/4'});
    expect(_detailHits.toSet(), <String>{'/book/3', '/book/4'});
    expect(_detailHits.length, 2);
  });
}
