/// loginCheckJs 的 AnalyzeUrl 门面（legado WebBook：`res = analyzeUrl.evalJS
/// (checkJs, res)`）：检查由入口对首响应调用 [AnalyzeUrl.applyLoginCheck]
/// （getStrResponse 本身不执行）；脚本内 `java.getStrResponse()` 重取当前
/// 地址并以其响应替换结果、`java.headerMap.put` 参与重取、`java.initUrl()`
/// 重新解析 URL 模板、返回 code==500 判定未登录；重取走确定性重放且不递归
/// 执行检查；`result.url()/headers()` 为最终响应地址与真实响应头。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_url.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book_chapter.dart';

late HttpServer _server;
late String _origin;
final List<String> _hits = <String>[];
final List<String> _tokens = <String>[];
// /wall：首次返回墙页，之后返回真实页
int _wallHits = 0;

Future<void> _startServer() async {
  _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  _origin = 'http://${_server.address.address}:${_server.port}';
  _server.listen((req) {
    final path = req.uri.path;
    _hits.add('$path${req.uri.hasQuery ? '?${req.uri.query}' : ''}');
    _tokens.add(req.headers.value('x-token') ?? '');
    if (path == '/go') {
      req.response
        ..statusCode = 302
        ..headers.set(HttpHeaders.locationHeader, '/final');
      req.response.close();
      return;
    }
    String body;
    switch (path) {
      case '/wall':
        _wallHits++;
        body = _wallHits == 1 ? '<html>请先登录</html>' : '<html>REAL</html>';
      case '/final':
        req.response.headers.set('X-Marker', 'yes');
        body = '<html>REAL</html>';
      case '/token':
        body = req.headers.value('x-token') == 'abc123'
            ? '<html>REAL</html>'
            : '<html>请先登录</html>';
      case '/api':
        body = req.uri.queryParameters['n'] == '2'
            ? '<html>REAL</html>'
            : '<html>请先登录</html>';
      case '/always-wall':
        body = '<html>请先登录</html>';
      default:
        body = '<html>REAL</html>';
    }
    req.response
      ..statusCode = 200
      ..headers.contentType = ContentType.html
      ..write(body);
    req.response.close();
  });
}

XiaoshuoBookSource _source(String checkJs) => XiaoshuoBookSource(
      bookSourceUrl: '$_origin/',
      bookSourceName: '本地登录检查源',
      loginCheckJs: checkJs,
    );

/// 入口链路：先取首响应，再由入口显式执行检查（WebBook 五个入口同形）。
Future<String> _fetch(AnalyzeUrl au) async =>
    au.applyLoginCheck(await au.getStrResponse());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  setUp(() async {
    HttpOverrides.global = null;
    ShuyuanSourceContext.resetForTest();
    JsEngine.resetPoolForTest();
    _hits.clear();
    _tokens.clear();
    _wallHits = 0;
    await _startServer();
  });

  tearDown(() => _server.close(force: true));

  test('检查脚本 java.getStrResponse() 重取当前地址并替换响应体', () async {
    final src = _source(r'''
if (/请先登录/.test(result.body())) {
  result = java.getStrResponse();
}
result;
''');
    final ctx = await ShuyuanSourceContext.forSource('lc-refetch');
    final body = await ShuyuanSourceContext.run(
        ctx,
        () => _fetch(AnalyzeUrl(
              url: '$_origin/wall',
              baseUrl: src.bookSourceUrl,
              source: src,
            )));
    expect(body, contains('REAL'));
    // 首取 + 一次重取，恰好 2 次请求
    expect(_hits.length, 2);
  });

  test('java.headerMap.put 的请求头参与重取请求', () async {
    final src = _source(r'''
if (!/REAL/.test(result.body())) {
  java.headerMap.put('X-Token', 'abc123');
  result = java.getStrResponse();
}
result;
''');
    final ctx = await ShuyuanSourceContext.forSource('lc-headers');
    final body = await ShuyuanSourceContext.run(
        ctx,
        () => _fetch(AnalyzeUrl(
              url: '$_origin/token',
              baseUrl: src.bookSourceUrl,
              source: src,
            )));
    expect(body, contains('REAL'));
    expect(_hits.length, 2);
    expect(_tokens.first, '');
    expect(_tokens.last, 'abc123');
  });

  test('java.initUrl() 按模板重新求值后再重取', () async {
    final src = _source(r'''
if (/请先登录/.test(result.body())) {
  java.initUrl();
  result = java.getStrResponse();
}
result;
''');
    final ctx = await ShuyuanSourceContext.forSource('lc-initurl');
    // 模板 @js 每次求值自增 nonce：构造时 n=1，initUrl 重解析后 n=2。
    final au = AnalyzeUrl(
      url: '$_origin/api?n=@js:result + '
          '((globalThis.__nonce = (globalThis.__nonce || 0) + 1))',
      baseUrl: src.bookSourceUrl,
      source: src,
    );
    expect(au.url, '$_origin/api?n=1');
    final body =
        await ShuyuanSourceContext.run(ctx, () => _fetch(au));
    expect(body, contains('REAL'));
    expect(au.ruleUrl, '$_origin/api?n=2');
    expect(_hits, ['/api?n=1', '/api?n=2']);
  });

  test('检查脚本返回 500 判定未登录', () async {
    final src = _source(r'''
/请先登录/.test(result.body()) ? 500 : 200
''');
    final ctx = await ShuyuanSourceContext.forSource('lc-code500');
    await expectLater(
      ShuyuanSourceContext.run(
          ctx,
          () => _fetch(AnalyzeUrl(
                url: '$_origin/always-wall',
                baseUrl: src.bookSourceUrl,
                source: src,
              ))),
      throwsA(isA<ShuyuanLoginRequiredException>()),
    );
  });

  test('重取不递归执行 loginCheckJs（请求数有界）', () async {
    final src = _source(r'''
if (/请先登录/.test(result.body())) {
  result = java.getStrResponse();
}
result;
''');
    final ctx = await ShuyuanSourceContext.forSource('lc-no-recurse');
    final body = await ShuyuanSourceContext.run(
        ctx,
        () => _fetch(AnalyzeUrl(
              url: '$_origin/always-wall',
              baseUrl: src.bookSourceUrl,
              source: src,
            )));
    expect(body, contains('请先登录'));
    expect(_hits.length, 2);
  });

  test('检查只在入口显式调用；脚本可见最终地址与真实响应头', () async {
    final src = _source(r'''
var u = result.url();
var marker = result.headers().get('X-Marker');
if (!/\/final$/.test(u) || marker !== 'yes') { result.code = 500; }
result;
''');
    final ctx = await ShuyuanSourceContext.forSource('lc-entry');
    final au = AnalyzeUrl(
      url: '$_origin/go',
      baseUrl: src.bookSourceUrl,
      source: src,
    );
    final body = await ShuyuanSourceContext.run(ctx, () async {
      final raw = await au.getStrResponse();
      expect(raw, contains('REAL'));
      // getStrResponse 不再执行检查：这一取只有重定向产生的两次命中。
      expect(_hits, ['/go', '/final']);
      return au.applyLoginCheck(raw);
    });
    expect(body, contains('REAL'));
    expect(_hits, ['/go', '/final']);
  });

  test('检查脚本的 java.put/get 读写 chapter/ruleData 变量', () async {
    final src = _source(r'''
if (java.get('kv') !== 'fromChapter') throw new Error('chapter seed');
if (java.get('bookName') !== '种子书') throw new Error('bookName special');
java.put('sig', 'newSig');
java.put('kv', 'updated');
result;
''');
    final ctx = await ShuyuanSourceContext.forSource('lc-java-vars');
    final ruleData = XiaoshuoBook(bookUrl: '$_origin/plain', name: '种子书')
      ..variableMap['kv'] = 'fromRuleData';
    final chapter = XiaoshuoBookChapter(
      bookUrl: ruleData.bookUrl,
      url: '$_origin/chapter/1',
      title: '第一章',
    )..variableMap['kv'] = 'fromChapter';
    final body = await ShuyuanSourceContext.run(ctx, () async {
      final au = AnalyzeUrl(
        url: '$_origin/plain',
        baseUrl: src.bookSourceUrl,
        source: src,
        ruleData: ruleData,
        chapter: chapter,
      );
      return au.applyLoginCheck(await au.getStrResponse());
    });
    expect(body, contains('REAL'));
    expect(chapter.getVariable('sig'), 'newSig');
    expect(chapter.getVariable('kv'), 'updated');
    // AnalyzeUrl.put：有 chapter 时写 chapter，不写 ruleData。
    expect(ruleData.getVariable('sig'), '');
  });

  test('java.put 写 bookName/title 后 java.get 仍返回实体字段', () async {
    // 基准 AnalyzeUrl.get：bookName 恒 ruleData.name、title 恒 chapter.title
    // （`?.let { return it.name }`），不受本轮 put 写入的同名变量影响。
    final src = _source(r'''
java.put('bookName', '改书名');
java.put('title', '改章名');
if (java.get('bookName') !== '种子书') throw new Error('bookName special after put');
if (java.get('title') !== '第一章') throw new Error('title special after put');
if (java.get('kv') !== 'fromChapter') throw new Error('plain variable');
result;
''');
    final ctx = await ShuyuanSourceContext.forSource('lc-java-special');
    final ruleData = XiaoshuoBook(bookUrl: '$_origin/plain', name: '种子书')
      ..variableMap['kv'] = 'fromRuleData';
    final chapter = XiaoshuoBookChapter(
      bookUrl: ruleData.bookUrl,
      url: '$_origin/chapter/1',
      title: '第一章',
    )..variableMap['kv'] = 'fromChapter';
    final body = await ShuyuanSourceContext.run(ctx, () async {
      final au = AnalyzeUrl(
        url: '$_origin/plain',
        baseUrl: src.bookSourceUrl,
        source: src,
        ruleData: ruleData,
        chapter: chapter,
      );
      return au.applyLoginCheck(await au.getStrResponse());
    });
    expect(body, contains('REAL'));
    // put 仍按基准写入变量表（chapter 优先）。
    expect(chapter.getVariable('bookName'), '改书名');
    expect(chapter.getVariable('title'), '改章名');
  });

  test('无书/无章节时 java.get 的 bookName/title 落到变量表', () async {
    // 基准：`(ruleData as? Book)?.let { return it.name }` 只在实体存在时
    // 短路；无实体时走变量表，脚本 put 的同名变量可读回。
    final src = _source(r'''
java.put('bookName', '纯变量书名');
java.put('title', '纯变量章名');
if (java.get('bookName') !== '纯变量书名') throw new Error('bookName fallback');
if (java.get('title') !== '纯变量章名') throw new Error('title fallback');
result;
''');
    final ctx = await ShuyuanSourceContext.forSource('lc-java-special-null');
    final body = await ShuyuanSourceContext.run(ctx, () async {
      final au = AnalyzeUrl(
        url: '$_origin/plain',
        baseUrl: src.bookSourceUrl,
        source: src,
      );
      return au.applyLoginCheck(await au.getStrResponse());
    });
    expect(body, contains('REAL'));
  });
}
