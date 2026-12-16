/// UN28：`@webjs` 规则模式页面里的宿主回取。
///
/// 背景：规则脚本跑在页面上下文里，此前 `java.ajax/getString` 这类要回到
/// 宿主取数的方法不可用（脚本只能拿到 undefined）。现在页面脚本同步调用，
/// JS 停在 `prompt()` 上等宿主把请求做完。三段各有测试：
/// - 宿主协议（[ShuyuanWebviewFetcher.pageHostPrompt]）：上行分块、下行分块；
/// - 宿主求值（`ShuyuanSourceContext.evalPageHostCall`）：真的发请求 / 解析
///   规则，结果封成 JSON，失败如实带回；
/// - 页面预置：对着同一套协议往返、解封装、失败抛错。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/analyze/webview_fetcher.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';

/// 页面侧协议的 Dart 复刻：按页面预置脚本的顺序发 prompt，拼回结果。
class _FakePage {
  String uploaded = '';

  String? prompt(String message) {
    if (message == ShuyuanWebviewFetcher.hostProbe) return 'nexhub-ok';
    if (message.startsWith(ShuyuanWebviewFetcher.hostBegin)) {
      uploaded = '';
      return '';
    }
    if (message.startsWith(ShuyuanWebviewFetcher.hostPut)) {
      final rest = message.substring(ShuyuanWebviewFetcher.hostPut.length);
      uploaded += rest.substring(rest.indexOf(':') + 1);
      return '';
    }
    return null;
  }
}

/// 在 QuickJS 里给页面预置脚本装一个假的 `window.prompt`：用 JS 实现宿主侧
/// 协议，[host] 是「收到完整请求负载后给出结果封装串」的 JS 函数源码。
String _fakeHostJs(String host) => '''
var window = {};
(function () {
  var uploaded = '', result = '';
  var CHUNK = ${ShuyuanWebviewFetcher.hostChunk};
  var host = $host;
  window.prompt = function (m) {
    if (m === '${ShuyuanWebviewFetcher.hostProbe}') return 'nexhub-ok';
    if (m.indexOf('${ShuyuanWebviewFetcher.hostBegin}') === 0) { uploaded = ''; return ''; }
    if (m.indexOf('${ShuyuanWebviewFetcher.hostPut}') === 0) {
      var rest = m.substring('${ShuyuanWebviewFetcher.hostPut}'.length);
      uploaded += rest.substring(rest.indexOf(':') + 1);
      return '';
    }
    if (m.indexOf('${ShuyuanWebviewFetcher.hostLen}') === 0) {
      result = host(uploaded);
      return String(result.length);
    }
    if (m.indexOf('${ShuyuanWebviewFetcher.hostPart}') === 0) {
      var i = parseInt(m.substring('${ShuyuanWebviewFetcher.hostPart}'.length), 10);
      var s = i * CHUNK;
      if (isNaN(i) || s < 0 || s >= result.length) return '';
      var e = s + CHUNK;
      if (e > result.length) e = result.length;
      return result.substring(s, e);
    }
    return null;
  };
  window.__uploaded = function () { return uploaded; };
})();
''';

/// 装好假宿主 + 页面预置，执行 [js] 并返回结果串（出错以 `ERR:` 开头）。
///
/// 真实页面里 `window === globalThis`，预置写的 `window.java` 就是全局
/// `java`；QuickJS 运行时自带一个引擎侧的 `java`，这里按页面语义把全局
/// 名字指向预置装好的对象。
String _runPage(ShuyuanSourceContext ctx,
    {required bool hostCall, required String host, required String js}) {
  final engine = JsEngine();
  try {
    engine.eval(_fakeHostJs(host));
    engine.eval(ctx.buildRuleWebJsPrelude(hostCall: hostCall));
    engine.eval(
        'java = window.java; source = window.source; cache = window.cache;');
    final out = engine.evalChecked(js);
    final error = out.error ?? '';
    return error.isEmpty ? out.value : 'ERR:$error';
  } finally {
    engine.dispose();
  }
}

const String _echoHost = "function (p) { return JSON.stringify({ ok: true, v: '回传:' + p.length }); }";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  group('宿主 prompt 协议', () {
    test('上行分块拼回完整负载，下行分块还原大结果', () async {
      final envelope = jsonEncode(<String, Object?>{'ok': true, 'v': 'x' * 5000});
      String? received;
      Future<String> call(String method, List<Object?> args) async {
        received = jsonEncode(<String, Object?>{'m': method, 'a': args});
        return envelope;
      }

      final state = ShuyuanPageHostState();
      final page = _FakePage();
      Future<JsPromptResponse> round(String message) =>
          ShuyuanWebviewFetcher.pageHostPrompt(call, state, message);

      final probe = await round(ShuyuanWebviewFetcher.hostProbe);
      expect(probe.value, 'nexhub-ok');
      expect(probe.action, JsPromptResponseAction.CONFIRM);
      expect(probe.handledByClient, isTrue);

      // 页面把请求负载分块上传，宿主拼回后交给回取函数。
      final payload = jsonEncode(<String, Object?>{
        'm': 'getString',
        'a': <Object?>['h1@text', '<h1>${'长' * 4000}</h1>', false],
      });
      expect(
          (await round('${ShuyuanWebviewFetcher.hostBegin}${payload.length}'))
              .value,
          '');
      for (var i = 0;
          i * ShuyuanWebviewFetcher.hostChunk < payload.length;
          i++) {
        final start = i * ShuyuanWebviewFetcher.hostChunk;
        var end = start + ShuyuanWebviewFetcher.hostChunk;
        if (end > payload.length) end = payload.length;
        final part =
            '${ShuyuanWebviewFetcher.hostPut}$i:${payload.substring(start, end)}';
        expect((await round(part)).value, '');
        expect(page.prompt(part), '');
      }
      expect(page.uploaded, payload);
      expect((await round(ShuyuanWebviewFetcher.hostLen)).value, '${envelope.length}');
      final parts = <String>[];
      for (var i = 0;
          i * ShuyuanWebviewFetcher.hostChunk < envelope.length;
          i++) {
        parts.add((await round('${ShuyuanWebviewFetcher.hostPart}$i')).value ?? '');
      }
      expect(parts.join(), envelope);
      expect(received, payload);
      // 越界段返回空串，不抛错。
      expect((await round('${ShuyuanWebviewFetcher.hostPart}99')).value, '');
    });

    test('回取函数抛错时带回失败封装，而不是让页面永远等待', () async {
      final state = ShuyuanPageHostState();
      final len = await ShuyuanWebviewFetcher.pageHostPrompt(
          (_, __) async => throw StateError('宿主内部错误'),
          state,
          ShuyuanWebviewFetcher.hostLen);
      expect(int.parse(len.value ?? '-1'), greaterThan(0));
      final first = await ShuyuanWebviewFetcher.pageHostPrompt(
          (_, __) async => '', state, '${ShuyuanWebviewFetcher.hostPart}0');
      expect(first.value, contains('"ok":false'));
    });
  });

  group('宿主求值 evalPageHostCall', () {
    late HttpServer server;
    late String origin;
    late ShuyuanSourceContext ctx;

    setUp(() async {
      HttpOverrides.global = null;
      ShuyuanSourceContext.resetForTest();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      origin = 'http://${server.address.address}:${server.port}';
      server.listen((request) {
        request.response
          ..headers.contentType = ContentType.json
          ..write('{"path":"${request.uri.path}"}');
        request.response.close();
      });
      ctx = await ShuyuanSourceContext.forSource('page-host-call');
      ctx.bindSource(XiaoshuoBookSource(
        bookSourceUrl: '$origin/',
        bookSourceName: '本地回取源',
        enabledCookieJar: false,
      ));
    });

    tearDown(() async {
      server.close(force: true);
    });

    test('java.ajax：先登记重放，再由宿主取回正文', () async {
      final out = await ctx.evalPageHostCall('ajax', <Object?>['$origin/api']);
      expect(jsonDecode(out), <String, Object?>{'ok': true, 'v': '{"path":"/api"}'});
    });

    test('java.get：基准的 JSON 串头参数转成对象后照常生效', () async {
      final out = await ctx.evalPageHostCall('get', <Object?>[
        '$origin/get',
        jsonEncode(<String, String>{'X-Trace': 'yes'}),
      ]);
      expect(jsonDecode(out), <String, Object?>{'ok': true, 'v': '{"path":"/get"}'});
    });

    test('java.getString：规则在源作用域求值，列表类型保持', () async {
      final text = await ctx.evalPageHostCall(
          'getString', <Object?>['h1@text', '<h1>标题</h1>', false]);
      expect(jsonDecode(text), <String, Object?>{'ok': true, 'v': '标题'});
      final list = await ctx.evalPageHostCall('getStringList', <Object?>[
        'class.name@text',
        '<p class="name">甲</p><p class="name">乙</p>',
        false,
      ]);
      expect(jsonDecode(list), <String, Object?>{
        'ok': true,
        'v': <Object?>['甲', '乙'],
      });
    });

    test('java.head：回头的 JSON 串（基准 WebJsExtensions 口径）', () async {
      final out = jsonDecode(await ctx.evalPageHostCall('head',
          <Object?>['$origin/head', '{}'])) as Map;
      expect(out['ok'], isTrue);
      expect(jsonDecode('${out['v']}'), isA<Map>());
    });

    test('不在开放名单的方法带回失败封装；请求失败的正文是异常栈文本', () async {
      final banned = await ctx.evalPageHostCall('getElement', <Object?>['a']);
      expect((jsonDecode(banned) as Map)['ok'], isFalse);
      // legado `ajax` 的 catch 口径：失败时 body 是异常栈文本，不抛错。
      await server.close(force: true);
      final gone =
          jsonDecode(await ctx.evalPageHostCall('ajax', <Object?>['$origin/gone']))
              as Map;
      expect(gone['ok'], isTrue);
      expect('${gone['v']}', startsWith(ShuyuanSourceContext.ajaxFailurePrefix));
    });
  });

  group('页面预置 buildRuleWebJsPrelude', () {
    late ShuyuanSourceContext ctx;

    setUp(() async {
      ShuyuanSourceContext.resetForTest();
      ctx = await ShuyuanSourceContext.forSource('page-host-prelude');
      ctx.bindSource(XiaoshuoBookSource(
        bookSourceUrl: 'https://page.test/',
        bookSourceName: '预置源',
        enabledCookieJar: false,
      ));
    });

    test('未开宿主回取：java.ajax 保持未定义，也不发探测', () {
      final engine = JsEngine();
      try {
        // `typeof x === 'undefined'` 用字面量回传：直接回 'undefined' 会被
        // 求值出口当成空值。
        const probe = "java.ajax === undefined ? 'undef' : 'def'";
        engine.eval(
            'var window = { prompts: [], prompt: function (m) { this.prompts.push(m); return null; } };');
        engine.eval(ctx.buildRuleWebJsPrelude());
        engine.eval('java = window.java;');
        expect(engine.eval(probe), 'undef');
        expect(engine.eval('typeof java.base64Encode'), 'function');
        expect(engine.eval('window.prompts.length'), '0');
        // 探测没通过时同样不装宿主回取面（平台原生层没接管 prompt）。
        engine.eval(ctx.buildRuleWebJsPrelude(hostCall: true));
        engine.eval('java = window.java;');
        expect(engine.eval(probe), 'undef');
        expect(engine.eval('window.prompts.length'), '1');
      } finally {
        engine.dispose();
      }
    });

    test('同步取回结果，请求负载整段上传', () {
      const payload = '{"m":"ajax","a":["https://page.test/x"]}';
      final out = _runPage(ctx,
          hostCall: true,
          host: _echoHost,
          js: "java.ajax('https://page.test/x') + '|' + window.__uploaded()");
      expect(out, '回传:${payload.length}|$payload');
    });

    test('大参数（整页 HTML）分块上传不丢字节，大结果分块取回', () {
      final html = '<p>${'长' * 7000}</p>';
      final out = _runPage(ctx,
          hostCall: true,
          host: "function (p) { var r = JSON.parse(p);"
              " return JSON.stringify({ ok: true, v: r.a[1].length + ':' + r.a[1].charAt(6990) }); }",
          js: "java.getString('p@text', '$html', false)");
      expect(out, '${html.length}:长');
    });

    test('列表结果保持数组类型', () {
      final out = _runPage(ctx,
          hostCall: true,
          host: "function (p) { return JSON.stringify({ ok: true, v: ['甲', '乙'] }); }",
          js: "java.getStringList('a', null, false).join('+')");
      expect(out, '甲+乙');
    });

    test('失败封装按异常抛回脚本', () {
      final out = _runPage(
        ctx,
        hostCall: true,
        host: "function (p) { return JSON.stringify({ ok: false, e: '目标端口拒绝连接' }); }",
        js: "(function () { try { java.ajax('https://page.test/x'); return 'NO-THROW'; }"
            " catch (e) { return 'THROW:' + e.message; } })()",
      );
      expect(out, 'THROW:目标端口拒绝连接');
    });
  });

  group('页面预置 source/cache/java 语义（对齐 BaseSource/WebCacheManager）', () {
    late ShuyuanSourceContext ctx;

    setUp(() async {
      ShuyuanSourceContext.resetForTest();
      ctx = await ShuyuanSourceContext.forSource('page-alias');
      ctx.bindSource(XiaoshuoBookSource(
        bookSourceUrl: 'https://page.test/',
        bookSourceName: '预置源',
        enabledCookieJar: false,
      ));
      ctx.sourceVars['k'] = 'v';
      ctx.sourceVars['__variable'] = '{"a":1}';
      ctx.loginInfo['u'] = '9';
      ctx.loginHeaderRaw = '{"X":"1"}';
      ctx.cache['c'] = '1';
    });

    test('source.getVariable 无参整段、get/put 走 __v 命名空间', () {
      expect(
          _runPage(ctx,
              hostCall: false,
              host: _echoHost,
              js: "source.getVariable() + '|' + source.getVariable('k')"),
          '{"a":1}|v');
      expect(
          _runPage(ctx,
              hostCall: false,
              host: _echoHost,
              js: "source.put('t', '2') + '|' + source.get('t') + '|' + source.get('miss')"),
          '2|2|');
    });

    test('source.getLoginInfo 无参整段 JSON；getLoginHeader 原样返回', () {
      expect(
          _runPage(ctx,
              hostCall: false,
              host: _echoHost,
              js: "source.getLoginInfo() + '|' + source.getLoginInfo('u')"),
          '{"u":"9"}|9');
      expect(
          _runPage(ctx,
              hostCall: false, host: _echoHost, js: 'source.getLoginHeader()'),
          '{"X":"1"}');
    });

    test('cache.get 缺省 null；删除后同页再取仍为 null', () {
      expect(
          _runPage(ctx,
              hostCall: false,
              host: _echoHost,
              js: "cache.get('none') === null ? 'null' : 'not'"),
          'null');
      expect(
          _runPage(ctx,
              hostCall: false,
              host: _echoHost,
              js: "(function () { cache.delete('c'); return String(cache.get('c'))"
                  " + '|' + cache.getFromMemory('c'); })()"),
          'null|null');
      expect(
          _runPage(ctx,
              hostCall: false,
              host: _echoHost,
              js: "(function () { cache.putMemory('m', '3');"
                  " cache.deleteMemory('m');"
                  " return String(cache.getFromMemory('m')) + '|' + cache.get('m'); })()"),
          'null|3');
    });

    test('java.encodeURI 按 Java URLEncoder 口径；bytesToStr 非法字节替换 U+FFFD', () {
      expect(
          _runPage(ctx,
              hostCall: false,
              host: _echoHost,
              js: "java.encodeURI('a b~!*')"),
          'a+b%7E%21*');
      expect(
          _runPage(ctx,
              hostCall: false,
              host: _echoHost,
              js: 'java.bytesToStr([195, 40]).charCodeAt(0)'),
          '65533');
      expect(
          _runPage(ctx,
              hostCall: false,
              host: _echoHost,
              js: "java.base64Decode('8J-YgA==')"),
          '😀');
    });

    test('页面写入回传：变量/__v 键/缓存 TTL/删除/登录信息', () {
      final raw = _runPage(
          ctx,
          hostCall: false,
          host: _echoHost,
          js: "(function () {"
              " source.putVariable('a', '1');"
              " source.put('t', '2');"
              " cache.put('n', '9', 60);"
              " cache.put('old', '1');"
              " cache.delete('old');"
              " source.putLoginInfo('{\"p\":\"7\"}');"
              " return JSON.stringify(window.__syRuleWrites);"
              " })()");
      ctx.applyRuleWebJsWrites(jsonDecode(raw) as Map<String, dynamic>);
      expect(ctx.sourceVars['a'], '1');
      expect(ctx.sourceVars['__v:t'], '2');
      expect(ctx.cache['n'], '9');
      expect(ctx.cacheDeadlines.containsKey('n'), isTrue);
      expect(ctx.cache.containsKey('old'), isFalse);
      expect(ctx.loginInfo['p'], '7');
      expect(ctx.loginInfo.containsKey('u'), isFalse);
      expect(ctx.loginDirty, isTrue);
    });
  });
}
