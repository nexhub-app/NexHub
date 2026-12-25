/// §155–§157（第三十二~三十四轮）收口回归：
/// - R39-01 HTTP 重试/401 异常路径 Cookie 落库时机、归属与重试请求头刷新；
/// - R40-01/02/03/04 XPath 属性重排、相对路径按父候选集计序、通配步复合
///   谓词 position()、`|` 并集分支独立性；
/// - R40-05 登录表单回传 reset/增量按调用顺序；
/// - R41-01/02 规则桥缓存签名忽略瞬态 op 键、java.put 同轮 `@get` 可读；
/// - R41-03 `{{}}` 的 result=null、R41-05 XML POST Content-Type；
/// - R41-06 URL 求值期 java.url/headerMap/initUrl。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/scraper/verification_detector.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_url.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_xpath.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/model/xiaoshuo_book.dart';
import 'package:shared_preferences/shared_preferences.dart';

XiaoshuoBookSource _source(String origin, {bool jar = true}) =>
    XiaoshuoBookSource(
      bookSourceUrl: '$origin/',
      bookSourceName: '本地测试源',
      enabledCookieJar: jar,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  setUp(ShuyuanSourceContext.resetForTest);

  group('R39-01 重试/异常 Cookie 落库与归属', () {
    test('500 + Set-Cookie 后重试携带该 Cookie', () async {
      var hits = 0;
      final seen = <String>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        hits++;
        final cookie = req.headers.value('cookie') ?? '';
        seen.add(cookie);
        if (cookie.contains('handshake=ok')) {
          req.response
            ..statusCode = 200
            ..write('ok');
        } else {
          req.response
            ..statusCode = 500
            ..headers.add('set-cookie', 'handshake=ok; Path=/')
            ..write('fail');
        }
        await req.response.close();
      });
      try {
        final origin = 'http://${server.address.address}:${server.port}';
        final src = _source(origin);
        final ctx = ShuyuanSourceContext('r39-retry')..bindSource(src);
        final body = await ShuyuanSourceContext.run(ctx, () {
          final au = AnalyzeUrl(
            url: '$origin/retry,{"retry":1}',
            baseUrl: origin,
            source: src,
          );
          return au.getStrResponse();
        });
        expect(body, 'ok');
        expect(hits, 2);
        expect(seen.last, contains('handshake=ok'));
      } finally {
        await server.close(force: true);
      }
    });

    test('401/403 异常终态：中间跳与末响应 Cookie 按真实跳地址落库', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        if (req.uri.path == '/start') {
          req.response
            ..statusCode = 302
            ..headers.set('location', '/deep/mid')
            ..headers.add('set-cookie', 'hop=1');
        } else {
          req.response
            ..statusCode = 401
            ..headers.add('set-cookie', 'authfail=1')
            ..write('unauthor');
        }
        await req.response.close();
      });
      try {
        final origin = 'http://${server.address.address}:${server.port}';
        final host = server.address.address;
        final src = _source(origin);
        final ctx = ShuyuanSourceContext('r39-401')..bindSource(src);
        await expectLater(
          ShuyuanSourceContext.run(ctx, () {
            final au = AnalyzeUrl(
              url: '$origin/start',
              baseUrl: origin,
              source: src,
            );
            return au.getStrResponse();
          }),
          throwsA(isA<VerificationRequiredException>()),
        );
        // 中间跳 Cookie 落库（旧实现只在成功离开循环时存）
        expect(ctx.cookiesForHost(host, path: '/')['hop'], '1');
        // 末响应 Set-Cookie 也落库（无显式 Path 时按既有「全站生效」口径）
        expect(ctx.cookiesForHost(host, path: '/deep/x')['authfail'], '1');
      } finally {
        await server.close(force: true);
      }
    });
  });

  group('R40-01/02/03/04 XPath 属性重排与并集/候选集', () {
    test('finalPreds 后再经 ancestorFilters 裁剪属性仍与节点对齐', () {
      final x = AnalyzeByXPath('<ul><li class="x" data-h="a1">A1</li>'
          '<li class="x" data-h="b1">B1</li></ul>'
          '<ul><li class="x" data-h="a2">A2</li>'
          '<li class="y" data-h="b2">B2</li></ul>');
      expect(
          x.getStringList(
              '//ul[position()>1]/li[ends-with(@class,"x")]/@data-h'),
          ['a2']);
      expect(x.getString('//ul[position()>1]/li[ends-with(@class,"x")]/@data-h'),
          'a2');
    });

    test('getElements 的 XPath | 并集逐分支应用谓词并保文档序去重', () {
      final u = AnalyzeByXPath('<ul><li n="1">L1</li><li n="2">L2</li>'
          '<li n="3">L3</li></ul><p>P1</p><p>P2</p>');
      expect(u.getElements('//li[@n>1] | //p').length, 4);
      expect(u.getElements('//p | //li[@n>1]').length, 4);
      final x = AnalyzeByXPath('<ul><li class="x">A</li>'
          '<li class="x">B</li></ul><p>P1</p>');
      expect(x.getElements('//li[ends-with(@class,"x")] | //p').length, 3);
      expect(x.getElements('//p | //li[ends-with(@class,"x")]').length, 3);
      expect(u.getStringList('//li[@n>1] | //p/text()'),
          ['<li n="2">L2</li>', '<li n="3">L3</li>', 'P1', 'P2']);
    });

    test('相对路径谓词里的位置谓词按每个父节点候选子集计序', () {
      final r = AnalyzeByXPath(
          '<div class="d1"><a><img src="1"/></a><b><img src="2"/></b></div>'
          '<div class="d2"><x><img src="3"/><img src="4"/></x></div>');
      expect(r.getStringList('//div[.//img[position()>1]]/@class'), ['d2']);
      expect(r.getStringList('//div[.//img[2]]/@class'), ['d2']);
      expect(r.getStringList('//div[.//img[last()-1]]/@class'), ['d2']);
      expect(r.getStringList('//div[.//img[last()]]/@class'), ['d1', 'd2']);
    });

    test('通配步复合谓词 position() 按候选集序号', () {
      final s = AnalyzeByXPath('<section><p class="x">P</p>'
          '<span class="x">S1</span><span>T</span></section>');
      expect(
          s.getStringList(
              '//section/*[contains(@class,"x") and position()=2]/text()'),
          ['S1']);
      expect(s.getStringList('//section/*[position()=2]/text()'), ['S1']);
    });
  });

  group('R41-01/02 规则桥收敛与 java.put 同轮读取', () {
    test('副作用 op 不再让 ruleCall 缓存签名抖动，规则桥一轮收敛', () {
      final r = AnalyzeRule()..setContent('<div id="a">hi</div>');
      // 含 cache.put（syOp）的规则不应因签名变化每轮 miss 耗尽 5 轮。
      final out = r.getString("@js:cache.put('r41','v'); "
          "java.setContent('<div id=\"a\">hi</div>'); "
          "java.getString('id.a@text')");
      expect(out, 'hi');
    });

    test('java.put 后同轮 java.getString(@get) 读到新值', () {
      final book = XiaoshuoBook(bookUrl: 'https://x.test/b', name: '书');
      final ctx = ShuyuanSourceContext('r41-put');
      ShuyuanSourceContext.run(ctx, () {
        final r = AnalyzeRule(book: book)..setContent('<p>x</p>');
        // 规则串在 JS 运行时拼出：字面量 `@get:{k}` 与基准 makeUpRule 一样
        // 在求值前被展开（基准同一行为）；这里验证运行期交给 java.getString
        // 的规则串能读到同轮 java.put 的新值（规则桥前置同步）。
        expect(
            r.getString("@js:java.put('r41k','r41v'); "
                "java.getString('@get:' + '{r41k}')"),
            'r41v');
        // 宿主书对象同步可见
        expect(book.getVariable('r41k'), 'r41v');
      });
    });
  });

  group('R41-03/04/05/06 URL 求值与响应解码', () {
    test('{{}} 内 result 为 null；XML POST 无声明时补 JSON CT', () async {
      var seenType = '';
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        seenType = req.headers.value('content-type') ?? '';
        req.response.write('OK');
        await req.response.close();
      });
      try {
        final origin = 'http://${server.address.address}:${server.port}';
        final au = AnalyzeUrl(
          url: "$origin/p?x={{result === null}}&y={{result || 'd'}},"
              '{"method":"POST","body":"<r>中</r>"}',
          baseUrl: '$origin/',
        );
        expect(au.url, contains('x=true'));
        expect(au.url, contains('y=d'));
        expect(await au.getStrResponse(), 'OK');
        expect(seenType, 'application/json; charset=UTF-8');
      } finally {
        await server.close(force: true);
      }
    });

    test('选项 js 可读写 java.url / java.headerMap 并触发 initUrl 重跑', () async {
      final seenHeaders = <String, String?>{};
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        seenHeaders[req.uri.path] = req.headers.value('x-token');
        req.response.write('OK');
        await req.response.close();
      });
      try {
        final origin = 'http://${server.address.address}:${server.port}';
        final src = _source(origin);
        final ctx = ShuyuanSourceContext('r41-url-js')..bindSource(src);
        final body = await ShuyuanSourceContext.run(ctx, () {
          final au = AnalyzeUrl(
            url: '$origin/init?t=1,'
                // 基准选项 js 是 Rhino 顶层脚本，不支持顶层 return（报
                // invalid return，与本次修复前一致）；官方示例写法是
                // `java.headerMap.put(...)` 与 `java.url = java.url+...`，
                // 最后一条语句的完成值就是新 url。
                '{"headers":{"A":"1"},"js":'
                '"java.headerMap.put(\'X-Token\',\'tk\');'
                " java.url = java.url.replace('/init', '/init2');\"}",
            baseUrl: origin,
            source: src,
          );
          return au.getStrResponse();
        });
        expect(body, 'OK');
        expect(seenHeaders['/init2'], 'tk');
      } finally {
        await server.close(force: true);
      }
    });

    test('选项 js 中 java.initUrl() 按原始模板重跑展开（有界防递归）', () async {
      var hits = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        hits++;
        req.response.write('OK');
        await req.response.close();
      });
      try {
        final origin = 'http://${server.address.address}:${server.port}';
        final src = _source(origin);
        final ctx = ShuyuanSourceContext('r41-initurl')..bindSource(src);
        final body = await ShuyuanSourceContext.run(ctx, () {
          final au = AnalyzeUrl(
            url: '$origin/init3,'
                '{"js":"if(!globalThis.__r41Init){globalThis.__r41Init=1;'
                'java.initUrl();} java.url;"}',
            baseUrl: origin,
            source: src,
          );
          return au.getStrResponse();
        });
        expect(body, 'OK');
        expect(hits, 1);
      } finally {
        await server.close(force: true);
      }
    });

    test('响应 charset=gb18030 时四字节字正确解码', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        req.response.headers.set('content-type', 'text/html; charset=gb18030');
        req.response.add(<int>[0x95, 0x32, 0x82, 0x36]);
        await req.response.close();
      });
      try {
        final origin = 'http://${server.address.address}:${server.port}';
        final au = AnalyzeUrl(url: '$origin/gb', baseUrl: '$origin/');
        final body = await au.getStrResponse();
        expect(body.runes.toList(), [0x20000]);
      } finally {
        await server.close(force: true);
      }
    });
  });

  group('R40-05 登录回传顺序', () {
    test('增量 → 重置 保留先后顺序', () {
      final ctx = ShuyuanSourceContext('r40-login-order');
      ctx.applyOps(<dynamic>[
        <String, dynamic>{'op': 'loginData', 'a': jsonEncode({'a': '1'}), 'b': ''},
        <String, dynamic>{'op': 'loginData', 'a': 'null', 'b': ''},
      ]);
      expect(ctx.pendingLoginPushes.length, 2);
      expect(ctx.pendingLoginPushes[0].delta?['a'], '1');
      expect(ctx.pendingLoginPushes[1].isReset, isTrue);
    });
  });
}
