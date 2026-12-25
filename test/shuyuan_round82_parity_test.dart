/// 第八十二轮（R82-01…03）回归：
/// - R82-01 UrlOption 的 Int/Long 字段按 Gson `JsonReader.nextInt/nextLong`
///   口径：整值小数/指数/空白串合法，非整值与小数值越界失败，Long 越界饱和；
/// - R82-02 源 header 的对象/数组值序列化为紧凑 JSON（legado JsonElement.toString）；
/// - R82-03 渲染回灌正文走 WebBook.getContentFromFirstPage：nextContentUrl
///   后续页抓取与整章后处理同直连链路。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/core/models/novel_block.dart';
import 'package:nexhub/core/models/plugin_config.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_url.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/presentation/shuyuan_novel_resolver.dart';
import 'package:nexhub/features/shuyuan/shuyuan_adapter.dart';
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
    res.headers.contentType = ContentType('text', 'html', charset: 'utf-8');
    if (req.uri.path == '/site/c/1.html') {
      res.write('<div id="txt">第一页甲第一页甲第一页甲第一页甲</div>'
          '<a id="next" href="/site/c/2.html">下一页</a>');
    } else if (req.uri.path == '/site/c/2.html') {
      res.write('<div id="txt">第二页乙第二页乙第二页乙第二页乙</div>');
    } else {
      res.write('<html><body>ok</body></html>');
    }
    await res.close();
  });
}

PluginConfig _cfg(Map<String, dynamic> rules) {
  return ShuyuanAdapter.toPluginConfig(ShuyuanSource.fromJson(<String, dynamic>{
    'bookSourceName': 'r82-test',
    'bookSourceUrl': '$_base/site/',
    'bookSourceType': 0,
    'enabled': true,
    ...rules,
  }));
}

AnalyzeUrl _au(String option) => AnalyzeUrl(
      url: 'http://h.test/a,$option',
      baseUrl: 'http://h.test/',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  setUp(() async {
    HttpOverrides.global = null;
    JsEngine.resetPoolForTest();
    _hits.clear();
    await _startServer();
  });

  tearDown(() => _server.close(force: true));

  group('R82-01 UrlOption 的 Gson Int/Long 数值口径', () {
    test('retry：整值小数/指数/空白字符串合法，非整值与 Int32 越界整块忽略', () {
      // 整值形态：Gson nextInt 失败后退化为 double 并比较整值。
      for (final good in <String>[
        '" 2 "',
        '2.0',
        '2e0',
        '"2.0"',
        '"2e0"',
        '\t3\n',
      ]) {
        final au = _au('{"method":"POST","headers":{"X-T":"1"},"retry":$good}');
        expect(au.method, 'POST', reason: good);
        expect(au.retry, good.contains('3') ? 3 : 2, reason: good);
        expect(au.headerMap['X-T'], '1', reason: good);
      }
      // 非整值 / Int32 越界 / 非数字 / 布尔：整块忽略，其他字段不生效。
      for (final bad in <String>[
        '1.5',
        '"1.5"',
        '2147483648',
        '"2147483648"',
        '1e10',
        '2147483647.5',
        '-2147483649',
        '"abc"',
        '""',
        'true',
        'NaN',
        '"Infinity"',
        '"0x10"',
      ]) {
        final au = _au('{"method":"POST","headers":{"X-T":"1"},"retry":$bad}');
        expect(au.method, isNot('POST'), reason: bad);
        expect(au.headerMap.containsKey('X-T'), isFalse, reason: bad);
        expect(au.retry, 0, reason: bad);
      }
      // Int32 边界值本身（含整值小数）合法。
      expect(_au('{"retry":2147483647}').retry, 2147483647);
      expect(_au('{"retry":2147483647.0}').retry, 2147483647);
      expect(_au('{"retry":-2147483648}').retry, -2147483648);
    });

    test('serverID/webViewDelayTime：整值小数合法，Long 越界饱和', () {
      expect(_au('{"method":"POST","serverID":12.0}').serverID, 12);
      expect(_au('{"method":"POST","serverID":" 12 "}').serverID, 12);
      expect(_au('{"method":"POST","webViewDelayTime":1e2}').webViewDelayTime, 100);
      expect(_au('{"method":"POST","webViewDelayTime":"50.0"}').webViewDelayTime, 50);
      // Long 越界字符串：Gson 退化为 double 后按 (long) 饱和到 Long.MAX。
      expect(
        _au('{"method":"POST","serverID":"9223372036854775808"}').serverID,
        9223372036854775807,
      );
      expect(
        _au('{"method":"POST","serverID":1e20}').serverID,
        isNull,
        reason: '1e20 超出 Long 可表示范围，Gson 抛 NumberFormatException',
      );
      expect(
        _au('{"method":"POST","webViewDelayTime":-5.0}').webViewDelayTime,
        0,
        reason: 'legado max(0, webViewDelayTime)',
      );
      for (final bad in <String>['1.5', '"1.5"', 'true', '"abc"', '"0x10"']) {
        expect(
          _au('{"method":"POST","serverID":$bad}').method,
          isNot('POST'),
          reason: 'serverID=$bad',
        );
        expect(
          _au('{"method":"POST","webViewDelayTime":$bad}').method,
          isNot('POST'),
          reason: 'webViewDelayTime=$bad',
        );
      }
    });
  });

  group('R82-02 源 header 对象/数组值序列化', () {
    test('对象/数组输出紧凑 JSON，标量仍走 toString', () {
      final src = XiaoshuoBookSource(
        bookSourceUrl: 'http://h.test/',
        bookSourceName: 'h',
        header: '{"ext":{"a":1,"b":"y","c":[true,null]},"v":[1,2],'
            '"ua":"Mozilla/5.0"}',
      );
      final au = AnalyzeUrl(url: 'http://h.test/a', source: src);
      final headers = au.resolveRequestHeaders();
      expect(headers['ext'], '{"a":1,"b":"y","c":[true,null]}');
      expect(headers['v'], '[1,2]');
      expect(headers['ua'], 'Mozilla/5.0');
    });
  });

  group('R82-03 渲染回灌正文跟随 nextContentUrl', () {
    test('渲染首页后抓取后续页并拼接整章，命中第二页请求', () async {
      final resolver = ShuyuanNovelResolver();
      final cfg = _cfg(<String, dynamic>{
        'ruleContent': <String, dynamic>{
          'content': '#txt@text',
          'nextContentUrl': '#next@href',
        },
      });
      final chapterUrl = '$_base/site/c/1.html';
      final html = '<div id="txt">第一页甲第一页甲第一页甲第一页甲</div>'
          '<a id="next" href="/site/c/2.html">下一页</a>';
      final res = await resolver.resolveRenderedHtml(
        cfg,
        'content',
        html,
        vars: <String, String>{'url': chapterUrl},
      ) as NovelContentResult;
      final text = res.blocks
          .whereType<NovelTextBlock>()
          .map((b) => b.text)
          .join('\n');
      expect(text, contains('第一页甲'));
      expect(text, contains('第二页乙'),
          reason: '渲染回灌应跟随 nextContentUrl 抓取并拼接后续页');
      expect(_hits, contains('/site/c/2.html'));
    });
  });
}
