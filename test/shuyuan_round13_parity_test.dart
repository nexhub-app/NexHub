/// 书源解析全链第十三轮对等回归：
/// - 源 header 的 `proxy` 键提取为请求代理并从请求头移除；
/// - 重定向中间跳 Set-Cookie 按跳地址落库；
/// - 源 header 的 `Content-Type` 参与 POST 表单编码判定；
/// - HEAD 保留原始 query 不重编码；
/// - `baseUrl` / URL 选项截断吞掉逗号前的空白；
/// - jsLib 同名全局在绑定撤销后还原；
/// - 详情阶段旧暂存变量不覆盖书对象上的新值。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nexhub/core/scraper/http_fetcher.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_url.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:nexhub/features/shuyuan/web_book/book_info.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('源 header 的 proxy 键提取为请求代理且不再作为请求头发送', () {
    final source = XiaoshuoBookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': 'https://proxy.test',
      'bookSourceName': 'proxy-header-source',
      'bookSourceType': 0,
      'header': jsonEncode(<String, String>{
        'proxy': 'http://127.0.0.1:7890',
        'X-Trace': '1',
      }),
    });
    final au = AnalyzeUrl(
      url: 'https://proxy.test/book/1',
      baseUrl: 'https://proxy.test',
      source: source,
    );
    expect(au.proxy, 'http://127.0.0.1:7890');
    final headers = au.resolveRequestHeaders();
    expect(headers.containsKey('proxy'), isFalse);
    expect(headers['X-Trace'], '1');
  });

  test('resolveRequestHeaders 补默认 UA/Accept/Accept-Language，且源显式 UA 优先', () {
    final empty = XiaoshuoBookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': 'https://ua-default.test',
      'bookSourceName': 'ua-default-source',
      'bookSourceType': 0,
    });
    final defaults = AnalyzeUrl(
      url: 'https://ua-default.test/book/1',
      baseUrl: 'https://ua-default.test',
      source: empty,
    ).resolveRequestHeaders();
    expect(
      defaults['User-Agent'],
      HttpFetcher.instance
          .userAgentForUrl('https://ua-default.test/book/1'),
    );
    expect(defaults['Accept'], isNotEmpty);
    expect(defaults['Accept-Language'], isNotEmpty);

    final source = XiaoshuoBookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': 'https://ua-source.test',
      'bookSourceName': 'ua-source',
      'bookSourceType': 0,
      'header': jsonEncode(<String, String>{
        'user-agent': 'MobileUA',
        'X-From': 'src',
      }),
    });
    final headers = AnalyzeUrl(
      url: 'https://ua-source.test/book/1',
      baseUrl: 'https://ua-source.test',
      source: source,
    ).resolveRequestHeaders();
    final uaKeys = headers.keys
        .where((k) => k.toLowerCase() == 'user-agent')
        .toList();
    expect(uaKeys, hasLength(1));
    expect(headers[uaKeys.single], 'MobileUA');
    expect(headers['X-From'], 'src');
  });

  test('resolveRequestHeaders 的 URL 选项头覆盖源 UA', () {
    final source = XiaoshuoBookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': 'https://ua-opt.test',
      'bookSourceName': 'ua-opt-source',
      'bookSourceType': 0,
      'header': jsonEncode(<String, String>{'User-Agent': 'SourceUA'}),
    });
    final headers = AnalyzeUrl(
      url:
          'https://ua-opt.test/v ,{"headers":{"user-agent":"OptUA","X-Opt":"1"}}',
      baseUrl: 'https://ua-opt.test',
      source: source,
    ).resolveRequestHeaders();
    final uaKeys = headers.keys
        .where((k) => k.toLowerCase() == 'user-agent')
        .toList();
    expect(uaKeys, hasLength(1));
    expect(headers[uaKeys.single], 'OptUA');
    expect(headers['X-Opt'], '1');
  });

  test('baseUrl 与 URL 选项串截断吞掉逗号前空白', () {
    final au = AnalyzeUrl(
      url: 'rel  ,{"headers":{"X-Opt":"1"}}',
      baseUrl: 'https://h.test/dir/page  ,{"headers":{"X-Base":"1"}}',
    );
    expect(au.url, 'https://h.test/dir/rel');
    expect(au.resolveRequestHeaders()['X-Opt'], '1');
  });

  test('HEAD 保留原始 query 不按 charset 重编码', () {
    final au = AnalyzeUrl(
      url: 'http://h.test/q?name={{key}}&x=1  ,{"method":"HEAD","charset":"gbk"}',
      key: '中文',
      baseUrl: 'http://h.test/',
    );
    expect(au.url.contains('中文'), isTrue);
    expect(au.requestUrl, 'http://h.test/q?name=中文&x=1');
  });

  test('源 header 声明 Content-Type 时 POST 不做表单编码且类型保留', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    String? seenType;
    String? seenBody;
    server.listen((req) async {
      seenType = req.headers.value('content-type');
      seenBody = await utf8.decoder.bind(req).join();
      req.response
        ..statusCode = 200
        ..write('ok');
      await req.response.close();
    });
    try {
      final origin = 'http://${server.address.address}:${server.port}';
      final source = XiaoshuoBookSource.fromJson(<String, dynamic>{
        'bookSourceUrl': origin,
        'bookSourceName': 'ct-source',
        'bookSourceType': 0,
        'header': jsonEncode(<String, String>{
          'Content-Type': 'application/json; charset=utf-8',
        }),
      });
      final au = AnalyzeUrl(
        url: '$origin/post  ,{"method":"POST","body":"a=1&b=2"}',
        baseUrl: origin,
        source: source,
      );
      expect(await au.getStrResponse(), 'ok');
      expect(seenBody, 'a=1&b=2');
      expect(seenType, 'application/json; charset=utf-8');
    } finally {
      await server.close(force: true);
    }
  });

  test('重定向中间跳 Set-Cookie 按跳地址落库', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      if (req.uri.path == '/start') {
        req.response
          ..statusCode = 302
          ..headers.set('location', '/dest')
          ..headers.add('set-cookie', 'mid=1; Path=/');
      } else {
        req.response
          ..statusCode = 200
          ..headers.add('set-cookie', 'final=2; Path=/')
          ..write('ok');
      }
      await req.response.close();
    });
    try {
      final origin = 'http://${server.address.address}:${server.port}';
      final source = XiaoshuoBookSource.fromJson(<String, dynamic>{
        'bookSourceUrl': origin,
        'bookSourceName': 'redirect-cookie-source',
        'bookSourceType': 0,
        'enabledCookieJar': true,
      });
      final ctx = ShuyuanSourceContext('redirect-cookie')..bindSource(source);
      final body = await ShuyuanSourceContext.run(ctx, () async {
        final au = AnalyzeUrl(
          url: '$origin/start',
          baseUrl: origin,
          source: source,
        );
        return au.getStrResponse();
      });
      expect(body, 'ok');
      final cookies = ctx.cookiesForHost(server.address.address);
      expect(cookies['mid'], '1');
      expect(cookies['final'], '2');
    } finally {
      await server.close(force: true);
    }
  });

  test('jsLib 定义的同名全局在绑定撤销后还原', () {
    final source = XiaoshuoBookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': 'https://jslib.test',
      'bookSourceName': 'jslib-restore-source',
      'bookSourceType': 0,
      'jsLib': 'var result = "from-lib";',
    });
    final ctx = ShuyuanSourceContext('jslib-restore')..bindSource(source);
    final engine = JsEngine();
    try {
      ShuyuanSourceContext.run(ctx, () {
        expect(engine.eval('result', bindings: <String, dynamic>{
          'result': 'bound',
        }), 'bound');
        expect(engine.eval('result'), 'from-lib');
      });
    } finally {
      engine.dispose();
    }
  });

  test('详情阶段旧暂存变量不覆盖书对象上的新值', () {
    final source = XiaoshuoBookSource.fromJson(<String, dynamic>{
      'bookSourceName': 'stage-var-source',
      'bookSourceUrl': 'https://stage.test',
      'bookSourceType': 0,
      'ruleBookInfo': <String, dynamic>{
        'name': "<js>book.getVariable('gid')</js>",
        'author': "<js>book.getVariable('from-stage')</js>",
      },
    });
    final book = XiaoshuoBook(bookUrl: 'https://stage.test/book/1', name: '')
      ..variableMap['gid'] = 'fresh';
    final ctx = ShuyuanSourceContext('stage-var')..bindSource(source);
    ctx.bookItemVars[book.bookUrl] = <String, String>{
      'gid': 'stale',
      'from-stage': 'yes',
    };
    ShuyuanSourceContext.run(ctx, () {
      BookInfo.analyzeBookInfo(
        bookSource: source,
        book: book,
        baseUrl: book.bookUrl,
        redirectUrl: book.bookUrl,
        body: '<html></html>',
      );
    });
    expect(book.name, 'fresh');
    expect(book.author, 'yes');
  });
}
