/// §153（第三十一轮）净增项收口回归：选择器位置谓词/文档序、java 桥
/// （图片取址、cache 类型分层、ajax 失败类名、日期冻结、书/章节变量）、
/// 登录默认值自举与登录表单推送、sourceUrls 包装导入、jsLib 桥还原。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_jsoup.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_xpath.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/shuyuan_source_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  // R38-09 用 loopback HttpServer 发真实 HTTP：binding 默认装假 HttpClient
  // （一律回 400，且请求不会到达本地服务器），测试文件须置空恢复。
  setUpAll(() {
    HttpOverrides.global = null;
  });

  setUp(() {
    ShuyuanSourceContext.resetForTest();
  });

  group('R38-01/02 XPath 位置谓词与相对路径谓词', () {
    final multi = AnalyzeByXPath(
        '<ul><li>u1one</li><li>u1two</li><li>u1three</li></ul>'
        '<ul><li>u2one</li><li>u2two</li><li>u2three</li></ul>');

    test('降级末步的位置谓词按父节点分组计数', () {
      expect(multi.getStringList('//ul/li[position()>1]/text()'),
          ['u1two', 'u1three', 'u2two', 'u2three']);
      final sec = AnalyzeByXPath(
          '<section><div data-x="1"><span>I1</span></div>'
          '<div data-x="2"><span>I2</span></div></section>'
          '<section><div data-x="3"><span>I3</span></div></section>');
      expect(sec.getStringList('//section/div[@data-x>0][1]/span/text()'),
          ['I1', 'I3']);
    });

    test('last()-N 与 position() 算术比较', () {
      expect(multi.getStringList('//ul/li[last()-1]/text()'),
          ['u1two', 'u2two']);
      // 基准 JsoupXpath 2.5.5 对 position()=last()-1 返回空（不支持该写法）；
      // NexHub 能算出 [u1two, u2two] 属超集，按约定不对齐、保留此断言。
      expect(multi.getStringList('//ul/li[position()=last()-1]/text()'),
          ['u1two', 'u2two']);
      // 基准 JsoupXpath 2.5.5 实测 `//ul/li[last()>1]/text()` 返回全部 6 个
      // li（每个 ul 的上下文大小 last()=3 > 1）；旧断言 4 无依据。
      expect(multi.getStringList('//ul/li[last()>1]/text()').length, 6);
    });

    test('相对路径谓词 [.//img] / [./a]', () {
      final img = AnalyzeByXPath(
          '<section><div><img src="a"><span>I1</span></div>'
          '<div><span>noimg</span></div></section>'
          '<section><div><img src="b"><span>I2</span></div></section>');
      expect(img.getStringList('//section/div[.//img][1]/span/text()'),
          ['I1', 'I2']);
      final link = AnalyzeByXPath(
          '<div class="x"><a href="/1">A</a></div>'
          '<div class="x"><span>B</span></div>');
      expect(link.getStringList('//div[./a[@href]]/a/@href'), ['/1']);
    });
  });

  group('R38-03/04 JSoup 逗号分组文档序与去重', () {
    test('逗号分组按文档序输出', () {
      final j = AnalyzeByJsoup('<div class="b">textB1</div>'
          '<div class="a">textA1</div><div class="b">textB2</div>');
      expect(
          j.getStringList('.b:contains(text), .a:contains(text)@text'),
          ['textB1', 'textA1', 'textB2']);
    });

    test(':has 多分组命中同一容器不重复', () {
      final h = AnalyzeByJsoup(
          '<div id="both"><p>x</p><a>y</a></div>'
          '<div id="ponly"><p>x</p></div>');
      expect(h.getStringList('div:has(p), div:has(a)@text'), ['x y', 'x']);
    });
  });

  group('R38-12/16/17 java 扩展桥', () {
    JsEngine engine() => JsEngine();

    test('htmlFormat 取最后出现的 src|data-src，data-* 兜底', () {
      final ctx = ShuyuanSourceContext('src_html');
      ShuyuanSourceContext.run(ctx, () {
        final e = engine();
        expect(
            e.eval('java.htmlFormat('
                "'<img src=\"placeholder.gif\" data-src=\"https://x/real.jpg\">')"),
            '<img src="https://x/real.jpg">');
        expect(
            e.eval('java.htmlFormat('
                "'<img data-src=\"https://x/a.jpg\" src=\"https://x/b.jpg\">')"),
            '<img src="https://x/b.jpg">');
        expect(
            e.eval('java.htmlFormat('
                "'<img src=\"a.jpg\" data-src=\"\">')"),
            '<img src="a.jpg">');
        expect(
            e.eval('java.htmlFormat('
                "'<img data-original=\"https://x/o.jpg\">')"),
            '<img src="https://x/o.jpg">');
        expect(e.eval("java.htmlFormat('<img alt=\"x\">')"),
            '<img alt="x">');
      });
    });

    test('cache.put 普通数组存文本，宿主字节数组走二进制', () {
      final ctx = ShuyuanSourceContext('src_cache_type');
      ShuyuanSourceContext.run(ctx, () {
        final e = engine();
        expect(e.eval("cache.put('arr', [1,2,3]); cache.get('arr')"), '1,2,3');
        // JS 层的 null/undefined 经 JsEngine.eval 出口归一为空串（R55-01），
        // 要断言「基准返回 null」须在 JS 里比较（同 java_extensions_test）。
        expect(e.eval("cache.getByteArray('arr') === null ? 'NULL' : 'OTHER'"),
            'NULL');
        expect(
            e.eval("var b = java.strToBytes('abc'); cache.put('kb', b); "
                "String(cache.getByteArray('kb'))"),
            '97,98,99');
        expect(e.eval("cache.get('kb') === null ? 'NULL' : 'OTHER'"), 'NULL');
      });
    });

    test('getInt/getDouble 内存层只认数值类型，字符串读持久层', () {
      final ctx = ShuyuanSourceContext('src_cache_int');
      ShuyuanSourceContext.run(ctx, () {
        final e = engine();
        expect(
            e.eval("cache.putMemory('m', '5'); "
                "cache.getInt('m') === null ? 'NULL' : 'OTHER'"),
            'NULL');
        expect(
            e.eval("cache.put('d', '5'); cache.putMemory('d', '7'); "
                "cache.getInt('d')"),
            '5');
        expect(e.eval("cache.putMemory('n', 5); cache.getInt('n')"), '5');
        expect(e.eval("cache.getDouble('n')"), '5');
      });
    });

    test('java.put 无章节写书变量，同轮 book.getVariable 可见', () {
      final ctx = ShuyuanSourceContext('src_put_book');
      ShuyuanSourceContext.run(ctx, () {
        final e = engine();
        // 无书上下文时基准的 book 绑定为 null（N29-07/R55-06）；要测书变量
        // 需声明本轮有书（引擎按 __syBookPresent 发布 __syBookProxy）。
        const bookBindings = <String, dynamic>{'__syBookPresent': true};
        expect(
            e.eval("java.put('pk','PV'); book.getVariable('pk')",
                bindings: bookBindings),
            'PV');
      });
    });

    test('java.get 章节层读到大变量', () {
      final ctx = ShuyuanSourceContext('src_big_var');
      ShuyuanSourceContext.run(ctx, () {
        final e = engine();
        final out = e.eval("java.get('bigk')", bindings: <String, dynamic>{
          'chapter': <String, dynamic>{
            'title': 'T',
            'variableMap': <String, dynamic>{},
            '__syBigVariables': <String, dynamic>{'bigk': 'BIGVAL'},
          },
        });
        expect(out, 'BIGVAL');
      });
    });

    test('Date.now 与 new Date() 同锚点冻结', () {
      final ctx = ShuyuanSourceContext('src_date');
      ctx.replayAnchorMs = 1700000000000;
      ShuyuanSourceContext.run(ctx, () {
        final e = engine();
        expect(
            e.eval('String(Date.now() === new Date().getTime())'), 'true');
        expect(e.eval('String(Date.now())'), '1700000000000');
        expect(e.eval('String(new Date(2020, 0, 1).getFullYear())'), '2020');
      });
    });
  });

  group('R38-05 登录信息默认值自举', () {
    test('纯 JSON loginUi：跳过 button 行写入默认值', () async {
      final ctx = ShuyuanSourceContext('src_login_boot');
      final bs = XiaoshuoBookSource(
        bookSourceUrl: 'https://login.example.com',
        bookSourceName: '登录测试',
        loginUi: '[{"name":"user","type":"text","default":"guest"},'
            '{"name":"go","type":"button","default":""},'
            '{"name":"mode","type":"select","default":"a"}]',
      );
      ctx.bindSource(bs);
      // bindSource 内同步自举已完成
      expect(ctx.loginInfo['user'], 'guest');
      expect(ctx.loginInfo.containsKey('go'), isFalse);
      expect(ctx.loginInfo['mode'], 'a');
    });

    test('脚本 loginUi：@js 求值后自举并落库', () async {
      final ctx = ShuyuanSourceContext('src_login_boot_js');
      final bs = XiaoshuoBookSource(
        bookSourceUrl: 'https://login.example.com/js',
        bookSourceName: '登录脚本测试',
        loginUrl: '@js:var api="d";',
        // 基准对 loginUi 脚本结果做 `.toString()` 再按 JSON 解析（Rhino 的
        // NativeArray.toString 不是 JSON，裸数组字面量在基准取不到默认值），
        // 脚本必须以 JSON 文本返回（同真实源写法）。
        loginUi: '@js:JSON.stringify([{"name":"user","type":"text",'
            '"default":"jsguest"}])',
      );
      ctx.bindSource(bs);
      await ctx.ensureLoginInfoBootstrapped();
      expect(ctx.loginInfo['user'], 'jsguest');
      expect(ctx.loginDirty, isTrue);
    });

    test('已保存登录信息不触发自举', () async {
      final ctx = ShuyuanSourceContext('src_login_saved');
      ctx.loginInfo['user'] = 'saved';
      final bs = XiaoshuoBookSource(
        bookSourceUrl: 'https://login.example.com/saved',
        bookSourceName: '已保存',
        loginUi: '[{"name":"user","type":"text","default":"guest"}]',
      );
      ctx.bindSource(bs);
      expect(ctx.loginInfo['user'], 'saved');
    });
  });

  group('R38-07 / R40-05 upLoginData 顺序与 null 值', () {
    test('null 载荷为重置事件，对象内 null 值落空串，顺序保留', () {
      final ctx = ShuyuanSourceContext('src_login_op');
      ctx.applyOps(<dynamic>[
        <String, dynamic>{'op': 'loginData', 'a': 'null', 'b': ''},
      ]);
      expect(ctx.pendingLoginPushes.length, 1);
      expect(ctx.pendingLoginPushes.first.isReset, isTrue);
      ctx.applyOps(<dynamic>[
        <String, dynamic>{
          'op': 'loginData',
          'a': '{"token":null,"user":"u"}',
          'b': '',
        },
      ]);
      expect(ctx.pendingLoginPushes.length, 2);
      expect(ctx.pendingLoginPushes[1].delta?['token'], '');
      expect(ctx.pendingLoginPushes[1].delta?['user'], 'u');
      // 先后次序：增量 → 重置 不能合并成 重置 → 增量
      ctx.applyOps(<dynamic>[
        <String, dynamic>{'op': 'loginData', 'a': '{"a":"1"}', 'b': ''},
        <String, dynamic>{'op': 'loginData', 'a': 'null', 'b': ''},
      ]);
      expect(ctx.pendingLoginPushes.length, 4);
      expect(ctx.pendingLoginPushes[2].delta?['a'], '1');
      expect(ctx.pendingLoginPushes[3].isReset, isTrue);
    });
  });

  group('R38-09 sourceUrls 包装导入', () {
    late HttpServer server;
    late String base;
    final seenUa = <String, String>{};

    setUp(() async {
      seenUa.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final path = req.uri.path;
        seenUa[path] = req.headers.value('user-agent') ?? '';
        if (path == '/list.json') {
          req.response.write(jsonEncode(<String, dynamic>{
            'sourceUrls': <String>['$base/s1.json', '$base/s2.json#requestWithoutUA'],
          }));
        } else if (path == '/s1.json') {
          req.response.write(jsonEncode(<dynamic>[
            <String, dynamic>{
              'bookSourceUrl': 'https://a.example.com',
              'bookSourceName': 'A',
            },
          ]));
        } else if (path == '/s2.json') {
          req.response.write(jsonEncode(<dynamic>[
            <String, dynamic>{
              'bookSourceUrl': 'https://b.example.com',
              'bookSourceName': 'B',
            },
          ]));
        }
        await req.response.close();
      });
      base = 'http://${server.address.address}:${server.port}';
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test('逐 URL 抓取、递归展开并合并', () async {
      final svc = ShuyuanSourceService();
      final list = await svc.parseSourcesResolvingUrlLists(
          '{"sourceUrls":["$base/list.json"]}');
      expect(list.map((s) => s.bookSourceUrl).toSet(),
          {'https://a.example.com', 'https://b.example.com'});
      // #requestWithoutUA：UA 置 "null"
      expect(seenUa['/s2.json'], 'null');
      expect(seenUa['/s1.json'], isNot('null'));
    });

    test('普通包装对象仍按单书源解析', () async {
      final svc = ShuyuanSourceService();
      final list = await svc.parseSourcesResolvingUrlLists(
          '[{"bookSourceUrl":"https://c.example.com","bookSourceName":"C"}]');
      expect(list.length, 1);
      expect(list.first.bookSourceName, 'C');
    });
  });

  group('R38-18 jsLib 同名全局不顶掉预置桥', () {
    test('jsLib 声明 cache/cookie/source 后仍可调用预置桥', () {
      final ctx = ShuyuanSourceContext('src_lib_clobber');
      ctx.jsLib = 'var cache = {put: function(){return "lib";}};'
          'var cookie = {x: 1};'
          'var source = {y: 2};';
      ShuyuanSourceContext.run(ctx, () {
        final e = JsEngine();
        expect(e.eval("cache.put('a','b'); cache.get('a')"), 'b');
        expect(e.eval("typeof cookie.getCookie"), 'function');
        expect(e.eval("typeof source.getKey"), 'function');
      });
    });
  });
}
