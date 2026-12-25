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
import 'package:archive/archive.dart';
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
      final textMap = jsonDecode(text) as Map;
      expect(textMap['ok'], isTrue);
      expect(textMap['v'], '标题');
      final list = await ctx.evalPageHostCall('getStringList', <Object?>[
        'class.name@text',
        '<p class="name">甲</p><p class="name">乙</p>',
        false,
      ]);
      final listMap = jsonDecode(list) as Map;
      expect(listMap['ok'], isTrue);
      expect(listMap['v'], <Object?>['甲', '乙']);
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
      expect(ShuyuanSourceContext.looksLikeAjaxFailure('${gone['v']}'), isTrue);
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
          'null|null');
    });

    test('cache 内存层与持久层分离：putMemory 不落盘，onlyDisk 跳过内存层（§149）', () {
      // put 同时写两层：置入仅内存的值后 get 取内存值、onlyDisk 取持久值；
      // 删内存层后 get 回落持久值、getFromMemory 为空。
      expect(
          _runPage(ctx,
              hostCall: false,
              host: _echoHost,
              js: "(function () {"
                  " cache.putMemory('only', 'mem');"
                  " cache.put('both', 'disk');"
                  " var r1 = cache.get('only') + '|' + String(cache.get('only', true)) + '|' + String(cache.getFromMemory('only'));"
                  " cache.putMemory('both', 'newmem');"
                  " var r2 = cache.get('both') + '|' + String(cache.get('both', true));"
                  " cache.deleteMemory('both');"
                  " var r3 = cache.get('both') + '|' + String(cache.getFromMemory('both'));"
                  " return r1 + '#' + r2 + '#' + r3; })()"),
          'mem|null|mem#newmem|disk#disk|null');
      // 种子里的持久层条目 c：get 命中会回填内存层 → getFromMemory 也能读到。
      expect(
          _runPage(ctx,
              hostCall: false,
              host: _echoHost,
              js: "(function () { var a = cache.get('c');"
                  " return a + '|' + String(cache.get('c', true)) + '|' + String(cache.getFromMemory('c')); })()"),
          '1|1|1');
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
              " cache.putMemory('mem', '7');"
              " cache.putMemory('gone', '1');"
              " cache.deleteMemory('gone');"
              " source.putLoginInfo('{\"p\":\"7\"}');"
              " return JSON.stringify(window.__syRuleWrites);"
              " })()");
      ctx.applyRuleWebJsWrites(jsonDecode(raw) as Map<String, dynamic>);
      expect(ctx.sourceVars['a'], '1');
      expect(ctx.sourceVars['__v:t'], '2');
      expect(ctx.cache['n'], '9');
      expect(ctx.cacheMemory['n'], '9');
      expect(ctx.cacheDeadlines.containsKey('n'), isTrue);
      expect(ctx.cache.containsKey('old'), isFalse);
      expect(ctx.cacheMemory.containsKey('old'), isFalse);
      expect(ctx.cacheMemory['mem'], '7');
      expect(ctx.cache.containsKey('mem'), isFalse);
      expect(ctx.cacheMemory.containsKey('gone'), isFalse);
      expect(ctx.loginInfo['p'], '7');
      expect(ctx.loginInfo.containsKey('u'), isFalse);
      expect(ctx.loginDirty, isTrue);
    });
  });

  group('宿主回取：JsExtensions 字符串/编码/时间/设备/文件族（§142）', () {
    late ShuyuanSourceContext ctx;
    late HttpServer server;
    late String origin;
    late List<int> zipBytes;

    setUp(() async {
      HttpOverrides.global = null;
      ShuyuanSourceContext.resetForTest();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      origin = 'http://${server.address.address}:${server.port}';
      zipBytes = _pageZipBytes();
      server.listen((request) {
        if (request.uri.path == '/book.zip') {
          request.response
            ..headers.contentType = ContentType('application', 'zip')
            ..add(zipBytes);
        } else {
          request.response.statusCode = 404;
        }
        request.response.close();
      });
      ctx = await ShuyuanSourceContext.forSource('page-host-js-ext');
      ctx.bindSource(XiaoshuoBookSource(
        bookSourceUrl: 'https://page.test/',
        bookSourceName: '预置源',
        enabledCookieJar: false,
      ));
    });

    tearDown(() async {
      await server.close(force: true);
    });

    Future<Map> pageCall(String method, List<Object?> args) async {
      final raw = await ctx.evalPageHostCall(method, args);
      return jsonDecode(raw) as Map;
    }

    String ruleCall(String expr) {
      final e = JsEngine();
      try {
        return ShuyuanSourceContext.run(ctx, () => e.eval(expr));
      } finally {
        e.dispose();
      }
    }

    test('纯计算族与规则上下文 java 同口径', () async {
      final cases = <String, List<Object?>>{
        'htmlFormat': <Object?>['<p>a<br>b</p>'],
        't2s': <Object?>['繁體中文'],
        's2t': <Object?>['繁体中文'],
        'toNumChapter': <Object?>['第一百二十三章 标题'],
        'timeFormat': <Object?>[0],
        'timeFormatUTC': <Object?>[0, 'yyyy-MM-dd HH:mm:ss', 28800000],
        'encodeURI': <Object?>['a b~!*&c=中文'],
        'base64Encode': <Object?>['中文abc'],
        'base64Encode:flags': <Object?>['ÿÿ', 8],
        'base64Decode': <Object?>['5Lit5paH'],
        'base64Decode:charset': <Object?>['5Lit5paH', 'UTF-8'],
        'hexEncodeToString': <Object?>['中文'],
        'hexDecodeToString': <Object?>['e4b8ade69687'],
        'getCookie': <Object?>['page.test'],
        'getWebViewUA': <Object?>[],
        'getThemeMode': <Object?>[],
        'getReadBookConfig': <Object?>[],
        'getThemeConfig': <Object?>[],
      };
      for (final entry in cases.entries) {
        final method = entry.key.split(':').first;
        final args = entry.value;
        final argsJs = args.map(jsonEncode).join(', ');
        final expected = ruleCall('java.$method($argsJs)');
        final env = await pageCall(method, args);
        expect(env['ok'], isTrue, reason: '$method: $env');
        expect(jsonEncode(env['v']), jsonEncode(expected), reason: method);
      }
      // 两个重载各自带出了与单参版不同的结果（确认 flags / charset 真的生效）。
      final flags =
          (await pageCall('base64Encode', <Object?>['ÿÿ', 8]))['v'] as String;
      // android.util.Base64 在未带 NO_WRAP(2) 时结尾带换行（基准 flags=8 同口径）。
      expect(flags, 'w7_Dvw==\n');
      expect((await pageCall('timeFormatUTC',
          <Object?>[0, 'yyyy-MM-dd HH:mm:ss', 28800000]))['v'],
          '1970-01-01 08:00:00');
      expect((await pageCall('hexEncodeToString', <Object?>['中文']))['v'],
          'e4b8ade69687');
      expect((await pageCall('hexDecodeToString', <Object?>['e4b8ade69687']))['v'],
          '中文');
    });

    test('randomUUID / androidId 返回可用值', () async {
      final uuid = (await pageCall('randomUUID', <Object?>[]))['v'] as String;
      expect(
          uuid,
          matches(RegExp(
              r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
      final aid = (await pageCall('androidId', <Object?>[]))['v'] as String;
      expect(aid, isNotEmpty);
    });

    test('文件族跨回取链：downloadFile → unzipFile → readTxtFile', () async {
      final dl = await pageCall('downloadFile', <Object?>['$origin/book.zip']);
      expect(dl['ok'], isTrue, reason: '$dl');
      final path = dl['v'] as String;
      expect(path, startsWith('shuyuan_cache/'));
      final un = await pageCall('unzipFile', <Object?>[path]);
      expect(un['ok'], isTrue, reason: '$un');
      final dir = un['v'] as String;
      expect(dir, startsWith('ArchiveTemp/'));
      final a = await pageCall('readTxtFile', <Object?>['$dir/a.txt']);
      expect(a['ok'], isTrue, reason: '$a');
      expect(a['v'], '第一章 合成');
      // 不在开放名单的副作用/界面方法仍拒绝。
      final banned = await pageCall('openUrl', <Object?>['https://page.test/']);
      expect(banned['ok'], isFalse);
    });

    test('页面预置把字符串/时间/文件族路由到宿主，布尔与列表保持原类型', () {
      const payload = '{"m":"htmlFormat","a":["<p>a<br>b</p>"]}';
      expect(
          _runPage(ctx,
              hostCall: true,
              host: _echoHost,
              js: "java.htmlFormat('<p>a<br>b</p>') + '|' + window.__uploaded()"),
          '回传:${payload.length}|$payload');
      expect(
          _runPage(ctx,
              hostCall: true,
              host: "function (p) { return JSON.stringify({ ok: true, v: false }); }",
              js: "java.deleteFile('x') === false ? 'bool-false' : 'other'"),
          'bool-false');
      expect(
          _runPage(ctx,
              hostCall: true,
              host: "function (p) { return JSON.stringify({ ok: true, v: ['甲', '乙'] }); }",
              js: "java.getStringList('a', '', false).join('+')"),
          '甲+乙');
      final out = _runPage(
        ctx,
        hostCall: true,
        host: "function (p) { var r = JSON.parse(p);"
            " return JSON.stringify(r.m === 'readTxtFile' && r.a[0] === 'missing.txt'"
            " ? { ok: false, e: '文件不存在' } : { ok: false, e: 'unexpected' }); }",
        js: "(function () { try { java.readTxtFile('missing.txt'); return 'NO-THROW'; }"
            " catch (e) { return 'THROW:' + e.message; } })()",
      );
      expect(out, 'THROW:文件不存在');
    });
  });

  group('页面 source.login()：登录脚本经宿主重放（§143）', () {
    late ShuyuanSourceContext ctx;
    late HttpServer server;
    late String origin;
    final loginBodies = <String>[];
    var sourceSeq = 0;

    setUp(() async {
      HttpOverrides.global = null;
      ShuyuanSourceContext.resetForTest();
      SharedPreferences.setMockInitialValues(<String, Object>{});
      loginBodies.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      origin = 'http://${server.address.address}:${server.port}';
      server.listen((request) async {
        if (request.uri.path == '/login') {
          final body = await utf8.decoder.bind(request).join();
          loginBodies.add(body);
          request.response
            ..headers.contentType = ContentType.text
            ..write('tok-123');
        } else {
          request.response.statusCode = 404;
        }
        await request.response.close();
      });
      // 每个用例用独立 sourceId：静态登录缓存按 sourceId 保存，跨用例复用
      // 同一个 id 会把上一用例写入的登录态带进来。
      ctx = await ShuyuanSourceContext.forSource(
          'page-source-login-${sourceSeq++}');
      ctx.bindSource(XiaoshuoBookSource(
        bookSourceUrl: '$origin/',
        bookSourceName: '登录回取源',
        loginUrl: "@js:function login(){"
            " var r = java.post('$origin/login', 'u=1').body();"
            " source.putVariable('token', r);"
            " cache.put('login-cache', 'lc');"
            " java.putLoginInfo(JSON.stringify({'token': r}));"
            " java.putLoginHeader(JSON.stringify({'X-Token': r}));"
            "}",
        enabledCookieJar: false,
      ));
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test('页面预置：login() 走宿主回取，调用前的写入随负载上行、回传状态同页立即可见', () {
      const host = "function (p) { window.__loginRequest = p;"
          " return JSON.stringify({ ok: true, v: {"
          " vars: { token: 'tk', pre: 'p1' },"
          " login: { u: 'new' },"
          " loginHeader: '{\"X-Login\":\"1\"}' } }); }";
      final out = _runPage(
        ctx,
        hostCall: true,
        host: host,
        js: "source.putVariable('pre', '1');"
            " source.putLoginInfo({ old: '1' });"
            " source.login();"
            " var req = JSON.parse(window.__loginRequest);"
            " var overlay = JSON.parse(req.a[0]);"
            " JSON.stringify({ m: req.m, pre: overlay.vars.pre,"
            "  old: overlay.login.old,"
            "  login: source.getLoginInfo(),"
            "  token: source.getVariable('token'),"
            "  kept: source.getVariable('pre'),"
            "  header: source.getLoginHeader(),"
            "  wlogin: window.__syRuleWrites.login });",
      );
      final r = jsonDecode(out) as Map;
      expect(r['m'], '__sourceLogin');
      expect(r['pre'], '1');
      expect(r['old'], '1');
      expect(jsonDecode(r['login'] as String), {'u': 'new'});
      expect(r['token'], 'tk');
      expect(r['kept'], 'p1');
      expect(r['header'], '{"X-Login":"1"}');
      expect(r['wlogin'], {'u': 'new'});
    });

    test('页面预置：宿主失败时 login() 把错误抛回页面脚本', () {
      const host = "function (p) { return JSON.stringify({"
          " ok: false, e: 'Function login not implements!!!' }); }";
      final out = _runPage(
        ctx,
        hostCall: true,
        host: host,
        js: "(function () { try { source.login(); return 'NO-THROW'; }"
            " catch (e) { return 'THROW:' + e.message; } })()",
      );
      expect(out, 'THROW:Function login not implements!!!');
    });

    test('页面预置：宿主回取未启用时 login() 静默返回 undefined（不抛错）', () {
      final out = _runPage(
        ctx,
        hostCall: false,
        host: _echoHost,
        js: "typeof source.login() === 'undefined' ? 'is-undef' : 'other'",
      );
      expect(out, 'is-undef');
    });

    test('宿主：执行 login() 并回传最新源变量 / 登录信息 / 登录头，外层实例同步刷新', () async {
      final raw = await ctx.evalPageHostCall(
        '__sourceLogin',
        <Object?>[
          jsonEncode(<String, Object?>{
            // 页面 putVariable 两参写法会同步整段 JSON（__variable），
            // 归一以整段为权威，覆盖层必须带上它。
            'vars': <String, String>{
              'pre': 'p1',
              '__variable': '{"pre":"p1"}',
            },
            'login': null,
            'loginDel': <String>[],
          })
        ],
      );
      final env = jsonDecode(raw) as Map;
      expect(env['ok'], isTrue, reason: '$env');
      expect(loginBodies, ['u=1']);
      final v = env['v'] as Map;
      expect((v['vars'] as Map)['token'], 'tok-123');
      expect((v['vars'] as Map)['pre'], 'p1');
      expect((v['login'] as Map)['token'], 'tok-123');
      expect(v['loginHeader'], '{"X-Token":"tok-123"}');
      // 外层实例（解析器缓存的 ctx）也从存储刷新到内层登录脚本的写入。
      expect(ctx.loginInfo['token'], 'tok-123');
      expect(ctx.sourceVars['token'], 'tok-123');
      expect(ctx.sourceVars['pre'], 'p1');
      expect(ctx.cache['login-cache'], 'lc');
      expect(ctx.loginHeaderRaw, '{"X-Token":"tok-123"}');
    });

    test('宿主：loginUrl 为空直接成功返回当前状态；脚本无 login() 函数按基准原文报错', () async {
      ctx.bindSource(XiaoshuoBookSource(
        bookSourceUrl: '$origin/',
        bookSourceName: '无登录源',
        enabledCookieJar: false,
      ));
      final blank = jsonDecode(
          await ctx.evalPageHostCall('__sourceLogin', const <Object?>[])) as Map;
      expect(blank['ok'], isTrue, reason: '$blank');
      expect((blank['v'] as Map)['login'], isEmpty);

      ctx.bindSource(XiaoshuoBookSource(
        bookSourceUrl: '$origin/',
        bookSourceName: '无函数源',
        loginUrl: '@js:var notAFunction = 1;',
        enabledCookieJar: false,
      ));
      final missing = jsonDecode(await ctx.evalPageHostCall(
          '__sourceLogin', const <Object?>[])) as Map;
      expect(missing['ok'], isFalse);
      expect('${missing['e']}', contains('Function login not implements!!!'));
    });
  });
}

List<int> _pageZipBytes() {
  final archive = Archive();
  final a = utf8.encode('第一章 合成');
  archive.addFile(ArchiveFile('a.txt', a.length, a));
  return ZipEncoder().encode(archive)!;
}
