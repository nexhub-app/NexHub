/// AnalyzeUrl 与 legado `AnalyzeUrl`/`NetworkUtils` 的对等回归：
/// GET query / POST form 编码、charset=escape、已编码判定、data:/javascript:
/// 绝对化、baseUrl 端口保留、URL 选项 `type`（hex 响应体）、`bodyJs`、
/// `webViewDelayTime` 解析，以及 discover 列表规则空白回落 ruleSearch。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_url.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/web_book/book_list.dart';

Future<HttpServer> _startServer({
  Map<String, String> textRoutes = const {},
  Map<String, List<int>> byteRoutes = const {},
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) {
    final bytes = byteRoutes[req.uri.path];
    if (bytes != null) {
      req.response
        ..statusCode = 200
        ..headers.contentType = ContentType.binary
        ..add(bytes);
      req.response.close();
      return;
    }
    final body = textRoutes[req.uri.path];
    req.response
      ..statusCode = body == null ? 404 : 200
      ..headers.contentType = ContentType.html
      ..write(body ?? '');
    req.response.close();
  });
  return server;
}

String _origin(HttpServer server) =>
    'http://${server.address.address}:${server.port}';

/// loopback 捕获服务器：记录收到的每个请求（方法/体/小写头名 → 合并值）。
Future<({HttpServer server, List<_CapturedRequest> requests})>
    _startCaptureServer() async {
  final requests = <_CapturedRequest>[];
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    final body = await utf8.decoder.bind(req).join();
    final headers = <String, String>{};
    req.headers.forEach((name, values) {
      headers[name.toLowerCase()] = values.join(',');
    });
    requests.add(_CapturedRequest(req.method, body, headers));
    req.response
      ..statusCode = 200
      ..headers.contentType = ContentType.html
      ..write('OK');
    await req.response.close();
  });
  return (server: server, requests: requests);
}

class _CapturedRequest {
  final String method;
  final String body;
  final Map<String, String> headers;
  _CapturedRequest(this.method, this.body, this.headers);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('GET query 编码（legado encodeQueryParams / encodedQuery）', () {
    test('UTF-8：非安全字符逐个编码，安全字符与分页占位符保留', () {
      final au = AnalyzeUrl(
        url: 'http://h.test/s?q={{key}}&safe=a!b&p={{page}}',
        key: '中文 空格',
        page: 2,
        baseUrl: 'http://h.test/',
      );
      expect(
        au.requestUrl,
        'http://h.test/s?q=%E4%B8%AD%E6%96%87%20%E7%A9%BA%E6%A0%BC'
        '&safe=a!b&p=2',
      );
    });

    test('charset=gbk：按 GBK 字节编码', () {
      final au = AnalyzeUrl(
        url: 'http://h.test/s?q={{key}},{"charset":"gbk"}',
        key: '中文',
        baseUrl: 'http://h.test/',
      );
      expect(au.requestUrl, 'http://h.test/s?q=%D6%D0%CE%C4');
    });

    test('整串已编码（合法 %XX）时原样保留', () {
      final au = AnalyzeUrl(
        url: 'http://h.test/s?q=%E4%B8%AD&a=1',
        baseUrl: 'http://h.test/',
      );
      expect(au.url, 'http://h.test/s?q=%E4%B8%AD&a=1');
    });

    test('charset=escape：JS escape 编码（%uXXXX 小写）', () {
      final au = AnalyzeUrl(
        url: 'http://h.test/s?q={{key}},{"charset":"escape"}',
        key: '中文',
        baseUrl: 'http://h.test/',
      );
      expect(au.requestUrl, 'http://h.test/s?q=%u4e2d%u6587');
    });

    test('代理对按 UTF-16 逐码元替换为 ?（审计 §106.3.2）', () {
      // Kotlin `for (c in str)` 按 Char 遍历，emoji 的代理对各被 Java 编码器
      // 替换成 `?`（%3F），与按完整码点编码不同。
      final au = AnalyzeUrl(
        url: 'http://h.test/s?q={{key}}',
        key: '😀',
        baseUrl: 'http://h.test/',
      );
      expect(au.requestUrl, 'http://h.test/s?q=%3F%3F');
      // GBK 等字符集下孤立代理同样各替换成 ?。
      final gb = AnalyzeUrl(
        url: 'http://h.test/s?q={{key}},{"charset":"gbk"}',
        key: '😀',
        baseUrl: 'http://h.test/',
      );
      expect(gb.requestUrl, 'http://h.test/s?q=%3F%3F');
    });
  });

  group('POST form 编码（legado encodeParams）', () {
    test('无 charset：空格转 +，中文按 UTF-8，补 form Content-Type', () async {
      final cap = await _startCaptureServer();
      try {
        final origin = _origin(cap.server);
        final au = AnalyzeUrl(
          url: '$origin/api,{"method":"POST","body":"q={{key}}&a b=c d"}',
          key: '中文',
          baseUrl: origin,
        );
        expect(au.requestUrl, '$origin/api');
        expect(au.requestBody, 'q=%E4%B8%AD%E6%96%87&a+b=c+d');
        // §133.3.3：自动补出的类型只在请求组装时携带，不回写持久 headerMap。
        expect(au.headerMap['Content-Type'], isNull);
        expect(await au.getStrResponse(), 'OK');
        final req = cap.requests.single;
        expect(req.method, 'POST');
        expect(req.body, 'q=%E4%B8%AD%E6%96%87&a+b=c+d');
        expect(req.headers['content-type'], 'application/x-www-form-urlencoded');
      } finally {
        await cap.server.close(force: true);
      }
    });

    test('已编码值不重复编码', () {
      final au = AnalyzeUrl(
        url: 'http://h.test/api,{"method":"POST","body":"q=%E4%B8%AD&a=1"}',
        baseUrl: 'http://h.test/',
      );
      expect(au.requestBody, 'q=%E4%B8%AD&a=1');
    });

    test('声明 Content-Type 时不做 form 编码（legado analyzeFields 条件）', () {
      final au = AnalyzeUrl(
        url:
            'http://h.test/api,{"method":"POST","body":"q=中文","headers":{"Content-Type":"text/plain"}}',
        baseUrl: 'http://h.test/',
      );
      expect(au.body, 'q=中文');
      expect(au.headerMap['Content-Type'], 'text/plain');
    });

    test('JSON 请求体原样发送并补 application/json', () async {
      final cap = await _startCaptureServer();
      try {
        final origin = _origin(cap.server);
        final au = AnalyzeUrl(
          url: '$origin/api,{"method":"POST","body":"{\\"q\\":\\"中文\\"}"}',
          baseUrl: origin,
        );
        expect(au.body, '{"q":"中文"}');
        expect(au.headerMap['Content-Type'], isNull);
        expect(await au.getStrResponse(), 'OK');
        final req = cap.requests.single;
        expect(req.body, '{"q":"中文"}');
        expect(req.headers['content-type'], 'application/json; charset=UTF-8');
      } finally {
        await cap.server.close(force: true);
      }
    });

    test('Jsoup 表单内部选项：指定字符集编码 + 带 charset 的表单头（审计 §109）', () async {
      final cap = await _startCaptureServer();
      try {
        final origin = _origin(cap.server);
        final au = AnalyzeUrl(
          url: '$origin/api,{"method":"POST","body":"q=中文",'
              '"_syFormCharset":"gbk",'
              '"_syFormContentType":"application/x-www-form-urlencoded; charset=gbk"}',
          baseUrl: origin,
        );
        expect(au.requestBody, 'q=%D6%D0%CE%C4');
        expect(au.headerMap['Content-Type'], isNull);
        // 空 POST 同样使用垫片传入的带 charset 表单头。
        final empty = AnalyzeUrl(
          url: '$origin/api,{"method":"POST",'
              '"_syFormContentType":"application/x-www-form-urlencoded; charset=UTF-8"}',
          baseUrl: origin,
        );
        expect(empty.requestBody, '');
        expect(empty.headerMap['Content-Type'], isNull);
        expect(await au.getStrResponse(), 'OK');
        expect(await empty.getStrResponse(), 'OK');
        final req = cap.requests[0];
        expect(req.body, 'q=%D6%D0%CE%C4');
        expect(req.headers['content-type'],
            'application/x-www-form-urlencoded; charset=gbk');
        final emptyReq = cap.requests[1];
        expect(emptyReq.body, '');
        expect(emptyReq.headers['content-type'],
            'application/x-www-form-urlencoded; charset=UTF-8');
      } finally {
        await cap.server.close(force: true);
      }
    });

    test('Jsoup 带体方法（PUT/DELETE）补表单头并按字符集编码（§109.6）', () async {
      final cap = await _startCaptureServer();
      try {
        final origin = _origin(cap.server);
        final put = AnalyzeUrl(
          url: '$origin/api,{"method":"PUT","_syArbitraryMethod":true,'
              '"body":"q=%E4%B8%AD%E6%96%87",'
              '"_syFormContentType":"application/x-www-form-urlencoded; charset=UTF-8"}',
          baseUrl: origin,
        );
        expect(put.requestBody, 'q=%E4%B8%AD%E6%96%87');
        expect(put.headerMap['Content-Type'], isNull);
        final putGbk = AnalyzeUrl(
          url: '$origin/api,{"method":"PUT","_syArbitraryMethod":true,'
              '"body":"q=中文",'
              '"_syFormCharset":"gbk",'
              '"_syFormContentType":"application/x-www-form-urlencoded; charset=gbk"}',
          baseUrl: origin,
        );
        expect(putGbk.requestBody, 'q=%D6%D0%CE%C4');
        final empty = AnalyzeUrl(
          url: '$origin/api,{"method":"DELETE","_syArbitraryMethod":true,'
              '"_syFormContentType":"application/x-www-form-urlencoded; charset=UTF-8"}',
          baseUrl: origin,
        );
        expect(await put.getStrResponse(), 'OK');
        expect(await putGbk.getStrResponse(), 'OK');
        expect(await empty.getStrResponse(), 'OK');
        final req = cap.requests[0];
        expect(req.method, 'PUT');
        expect(req.body, 'q=%E4%B8%AD%E6%96%87');
        expect(req.headers['content-type'],
            'application/x-www-form-urlencoded; charset=UTF-8');
        final reqGbk = cap.requests[1];
        expect(reqGbk.method, 'PUT');
        expect(reqGbk.body, 'q=%D6%D0%CE%C4');
        expect(reqGbk.headers['content-type'],
            'application/x-www-form-urlencoded; charset=gbk');
        final reqEmpty = cap.requests[2];
        expect(reqEmpty.method, 'DELETE');
        expect(reqEmpty.body, '');
        expect(reqEmpty.headers['content-type'],
            'application/x-www-form-urlencoded; charset=UTF-8');
        // 显式 Content-Type 不被覆盖，但 jsoup 带字符集的表单仍按该字符集编码。
        final explicit = AnalyzeUrl(
          url: '$origin/api,{"method":"PUT","_syArbitraryMethod":true,'
              '"body":"q=中文",'
              '"_syFormCharset":"gbk",'
              '"_syFormContentType":"application/x-www-form-urlencoded; charset=gbk",'
              '"headers":{"Content-Type":"application/json"}}',
          baseUrl: origin,
        );
        expect(await explicit.getStrResponse(), 'OK');
        final reqEx = cap.requests[3];
        expect(reqEx.headers['content-type'], 'application/json');
        expect(reqEx.body, 'q=%D6%D0%CE%C4');
      } finally {
        await cap.server.close(force: true);
      }
    });

    test('POST 空/缺失 body 仍补表单 Content-Type 与零长度体（审计 §106.3.4）', () async {
      final cap = await _startCaptureServer();
      try {
        final origin = _origin(cap.server);
        final au = AnalyzeUrl(
          url: '$origin/api,{"method":"POST"}',
          baseUrl: origin,
        );
        expect(au.method, 'POST');
        expect(au.requestBody, '');
        // §133.3.3：自动补出的表单头不在持久 headerMap，只在请求时携带。
        expect(au.headerMap['Content-Type'], isNull);
        expect(await au.getStrResponse(), 'OK');
        final req = cap.requests.single;
        expect(req.body, '');
        expect(req.headers['content-type'], 'application/x-www-form-urlencoded');
        // 显式声明 Content-Type 不被覆盖。
        final typed = AnalyzeUrl(
          url: '$origin/api,{"method":"POST",'
              '"headers":{"Content-Type":"text/plain"}}',
          baseUrl: origin,
        );
        expect(typed.headerMap['Content-Type'], 'text/plain');
        expect(typed.requestBody, '');
        // `_syRawBody`（java.post 原文）仍不补 Content-Type。
        final raw = AnalyzeUrl(
          url: '$origin/api,{"method":"POST","_syRawBody":true}',
          baseUrl: origin,
        );
        expect(raw.headerMap['Content-Type'], isNull);
      } finally {
        await cap.server.close(force: true);
      }
    });
  });

  group('绝对化与 baseUrl（NetworkUtils.getAbsoluteURL/getBaseUrl）', () {
    test('data: 原样保留', () {
      final au = AnalyzeUrl(
        url: 'data:text/plain,hi',
        baseUrl: 'http://h.test/',
      );
      expect(au.url, 'data:text/plain,hi');
    });

    test('javascript: 返回空串', () {
      final au = AnalyzeUrl(
        url: 'javascript:void(0)',
        baseUrl: 'http://h.test/',
      );
      expect(au.url, '');
    });

    test('baseUrl 保留端口', () {
      final au = AnalyzeUrl(
        url: 'http://127.0.0.1:9/a/b?x=1',
        baseUrl: 'http://src.test/',
      );
      expect(au.baseUrl, 'http://127.0.0.1:9');
    });

    test('?query / #frag 相对地址替换旧 query/fragment（审计 §106.3.1）', () {
      final q = AnalyzeUrl(
        url: '?page=2',
        baseUrl: 'http://h.test/a?id=1#old',
      );
      expect(q.url, 'http://h.test/a?page=2');
      final qf = AnalyzeUrl(
        url: '?page=2#new',
        baseUrl: 'http://h.test/a?id=1#old',
      );
      expect(qf.url, 'http://h.test/a?page=2#new');
      final h = AnalyzeUrl(
        url: '#frag',
        baseUrl: 'http://h.test/a?id=1#old',
      );
      expect(h.url, 'http://h.test/a?id=1#frag');
    });
  });

  group('URL 选项 js 次序（legado analyzeUrl：绝对化 → baseUrl → js）', () {
    test('js 在绝对化后的 URL 上求值，结果不再二次绝对化', () {
      final au = AnalyzeUrl(
        url: "../next,{\"js\":\"result.startsWith('http') ? "
            "result + '/abs' : result + '/rel'\"}",
        baseUrl: 'http://h.test/a/b/',
      );
      expect(au.url, 'http://h.test/a/next/abs');
    });

    test('js 求值前 baseUrl 刷新为绝对化后的源根', () {
      final au = AnalyzeUrl(
        url: 'http://h.test/x,{"js":"result + \'?b=\' + baseUrl"}',
        baseUrl: 'http://other.test/',
      );
      expect(au.url, 'http://h.test/x?b=http://h.test');
    });

    test('js 返回 undefined/null 时保留旧 URL（审计 §106.3.3）', () {
      final undef = AnalyzeUrl(
        url: 'http://h.test/x,{"js":"(function(){ return void 0; })()"}',
        baseUrl: 'http://h.test/',
      );
      expect(undef.url, 'http://h.test/x');
      final nul = AnalyzeUrl(
        url: 'http://h.test/y,{"js":"null"}',
        baseUrl: 'http://h.test/',
      );
      expect(nul.url, 'http://h.test/y');
    });

    test('相对 URL 的原始 query 不被绝对化提前编码：GBK 仍按源声明', () {
      final au = AnalyzeUrl(
        url: 's?q={{key}},{"charset":"gbk"}',
        key: '中文',
        baseUrl: 'http://h.test/',
      );
      expect(au.requestUrl, 'http://h.test/s?q=%D6%D0%CE%C4');
    });
  });

  group('URL 选项消费（legado getStrResponseAwait）', () {
    test('type：响应体为原始字节 hex，且不做文本后处理', () async {
      final server = await _startServer(byteRoutes: {
        '/bin': <int>[0x00, 0x01, 0xab, 0xff],
      });
      try {
        final au = AnalyzeUrl(
          url: '${_origin(server)}/bin,{"type":"audio"}',
          baseUrl: _origin(server),
        );
        expect(au.requestType, 'audio');
        expect(await au.getStrResponse(), '0001abff');
      } finally {
        await server.close(force: true);
      }
    });

    test('data: URI + type：base64 载荷按字节 hex 返回（视频章节 data: 链路）',
        () async {
      // 合成载荷：`<数字>&<数字>`，与视频源章节地址的参数形态一致。
      const raw = '1234567890&9876543210';
      final payload = base64Encode(utf8.encode(raw));
      final expectedHex = utf8
          .encode(raw)
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      final au = AnalyzeUrl(
        url: 'data:video;base64,$payload,{"type":"c"}',
        baseUrl: 'https://h.test/',
      );
      expect(au.requestType, 'c');
      expect(await au.getStrResponse(), expectedHex);
    });

    test('data: URI（无 type）：base64 载荷解码为文本', () async {
      final payload = base64Encode(utf8.encode('hello 媒体'));
      final au = AnalyzeUrl(url: 'data:text/plain;base64,$payload');
      expect(await au.getStrResponse(), 'hello 媒体');
    });

    test('data: URI：缺失填充的 base64 容错解码', () async {
      // 'ab' → base64 'YWI='，去填充后 'YWI'（Android Base64.DEFAULT 可解）。
      final au = AnalyzeUrl(url: 'data:text/plain;base64,YWI,{"type":"raw"}');
      expect(await au.getStrResponse(), '6162');
    });

    test('bodyJs：响应体作为 result 再过一遍 JS', () async {
      final server = await _startServer(textRoutes: {
        '/js': 'PREFIX:{"a":1}',
      });
      try {
        final au = AnalyzeUrl(
          url: '${_origin(server)}/js,'
              '{"bodyJs":"result.replace(\'PREFIX:\',\'\')"}',
          baseUrl: _origin(server),
        );
        expect(await au.getStrResponse(), '{"a":1}');
      } finally {
        await server.close(force: true);
      }
    });

    test('R71-01：畸形/复合 Content-Type 不得按 XML 补声明并跳过 bodyJs', () async {
      Future<HttpServer> startWithContentType(String contentType) async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((req) {
          req.response
            ..statusCode = 200
            ..headers.set('Content-Type', contentType)
            ..write('PREFIX:{"a":1}');
          req.response.close();
        });
        return server;
      }

      // 基准 AnalyzeUrl.kt:518 用 Kotlin String.matches（整串匹配）：
      // `x-application/xml`、`application/octet-stream; text/xml` 都不是 XML，
      // 不补 `<?xml version="1.0"?>`，bodyJs 照常执行。
      for (final ct in <String>[
        'x-application/xml',
        'application/octet-stream; text/xml',
      ]) {
        final server = await startWithContentType(ct);
        try {
          final au = AnalyzeUrl(
            url: '${_origin(server)}/data,'
                '{"bodyJs":"result.replace(\'PREFIX:\',\'\')"}',
            baseUrl: _origin(server),
          );
          expect(await au.getStrResponse(), '{"a":1}', reason: 'Content-Type=$ct');
        } finally {
          await server.close(force: true);
        }
      }

      // 正常 XML 头仍走补声明分支（与基准一致）：不执行 bodyJs。
      final xmlServer = await startWithContentType('text/xml; charset=utf-8');
      try {
        final au = AnalyzeUrl(
          url: '${_origin(xmlServer)}/data,'
              '{"bodyJs":"result.replace(\'PREFIX:\',\'\')"}',
          baseUrl: _origin(xmlServer),
        );
        expect(
          await au.getStrResponse(),
          '<?xml version="1.0"?>PREFIX:{"a":1}',
        );
      } finally {
        await xmlServer.close(force: true);
      }
    });

    test('`_syRawBody`（java.post）：原文发送、不补 Content-Type', () async {
      String? method;
      String? body;
      String? contentType;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        method = req.method;
        body = await utf8.decoder.bind(req).join();
        contentType = req.headers.contentType?.mimeType;
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.html
          ..write('OK');
        req.response.close();
      });
      try {
        final origin = _origin(server);
        const raw = '{"k":"中"}';
        final au = AnalyzeUrl(
          url: '$origin/p,'
              '{"method":"POST","body":${jsonEncode(raw)},"_syRawBody":true}',
          baseUrl: origin,
        );
        expect(await au.getStrResponse(), 'OK');
        expect(method, 'POST');
        expect(body, raw);
        expect(contentType, isNull);
        expect(au.headerMap['Content-Type'], isNull);
        // 对照：无 `_syRawBody` 的声明式 POST 仍按 legado analyzeFields 补头。
        // §133.3.3：类型在请求组装时携带，不写回持久 headerMap。
        final normal = AnalyzeUrl(
          url: '$origin/p,{"method":"POST","body":${jsonEncode(raw)}}',
          baseUrl: origin,
        );
        expect(normal.headerMap['Content-Type'], isNull);
        expect(await normal.getStrResponse(), 'OK');
        expect(contentType, 'application/json');
      } finally {
        await server.close(force: true);
      }
    });

    test('skipPageCache：同 URL 重复请求不被阶段缓存去重', () async {
      var hits = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) {
        hits++;
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.html
          ..write('B$hits');
        req.response.close();
      });
      final origin = _origin(server);
      final ctx = ShuyuanSourceContext('skip-page-cache');
      try {
        await ShuyuanSourceContext.run(ctx, () async {
          final a = AnalyzeUrl(
              url: '$origin/x', baseUrl: origin, skipPageCache: true);
          expect(await a.getStrResponse(), 'B1');
          final b = AnalyzeUrl(
              url: '$origin/x', baseUrl: origin, skipPageCache: true);
          expect(await b.getStrResponse(), 'B2');
          final c = AnalyzeUrl(url: '$origin/x', baseUrl: origin);
          expect(await c.getStrResponse(), 'B3');
          final d = AnalyzeUrl(url: '$origin/x', baseUrl: origin);
          expect(await d.getStrResponse(), 'B3', reason: '阶段缓存命中');
          expect(hits, 3);
        });
      } finally {
        await server.close(force: true);
      }
    });

    test('webViewDelayTime 解析为非负数', () {
      final au = AnalyzeUrl(
        url: 'http://h.test/x,{"webViewDelayTime":1200}',
        baseUrl: 'http://h.test/',
      );
      expect(au.webViewDelayTime, 1200);
      final negative = AnalyzeUrl(
        url: 'http://h.test/x,{"webViewDelayTime":-5}',
        baseUrl: 'http://h.test/',
      );
      expect(negative.webViewDelayTime, 0);
    });
  });

  group('请求头替换语义（legado headerMapF/setHeaders）', () {
    test('替换模式只发显式头：源声明头不叠加，Cookie/自定义头保留', () async {
      final captured = <String, String>{};
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) {
        req.headers.forEach((k, v) => captured[k.toLowerCase()] = v.join(','));
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.html
          ..write('OK');
        req.response.close();
      });
      try {
        final source = XiaoshuoBookSource.fromJson(<String, dynamic>{
          'bookSourceUrl': _origin(server),
          'bookSourceName': 'replacement-headers',
          'header': 'X-Source: src\nX-Shared: source',
        });
        final au = AnalyzeUrl(
          url: '${_origin(server)}/h',
          baseUrl: _origin(server),
          source: source,
          headerMapF: <String, String>{
            'X-Custom': 'c',
            'X-Shared': 'explicit',
            'Cookie': 'sid=1',
          },
        );
        expect(await au.getStrResponse(), 'OK');
        expect(captured['x-source'], isNull);
        expect(captured['x-custom'], 'c');
        expect(captured['x-shared'], 'explicit');
        expect(captured['cookie'], 'sid=1');
        // 声明型请求头同样不再叠加源 header（播放器直链解析共用）。
        expect(au.resolveRequestHeaders()['X-Source'], isNull);
      } finally {
        await server.close(force: true);
      }
    });
  });

  test('发现列表规则为空白串时回落 ruleSearch（legado isNullOrBlank）', () {
    final source = XiaoshuoBookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': 'https://list.test',
      'bookSourceName': 'blank-explore-test',
      'bookSourceType': 0,
      'ruleExplore': <String, dynamic>{'bookList': '  \n '},
      'ruleSearch': <String, dynamic>{
        'bookList': '#list li.item',
        'name': 'a.name@text',
        'bookUrl': 'a.name@href',
      },
    });
    const html = '''
<ul id="list">
  <li class="item"><a class="name" href="/book/A.html">Alpha</a></li>
  <li class="item"><a class="name" href="/book/B.html">Beta</a></li>
</ul>''';
    final ctx = ShuyuanSourceContext('blank-explore-test')..bindSource(source);
    final books = ShuyuanSourceContext.run(
      ctx,
      () => BookList.analyzeBookList(
        bookSource: source,
        baseUrl: 'https://list.test/explore/1.html',
        body: html,
        isSearch: false,
      ),
    );
    expect(books.map((b) => b.name).toList(), <String>['Alpha', 'Beta']);
  });
}
