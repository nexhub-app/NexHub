/// 第四十九轮（R59-01…05、R59U-01/02、R59J-01/02/03）回归：
/// - R59U-01 登录头 `Content-Type` 参与 POST 表单编码判定；
/// - R59U-02 已声明单字节 charset 的不可映射字符按 Java 口径替换为 `?`；
/// - R59J-01 页面 `java.getString` 宿主回取带上本页写缓冲，回传状态并入本页；
/// - R59J-02 页面 `source.login()` 负载/回传含 `cacheMem`/`loginHeader`，变量删除生效；
/// - R59J-03 规则桥缓存签名含源变量/登录态/缓存，`getHeaderMap` 键含 UA 与登录头参数。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_url.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/analyze/source_variable_map.dart';
import 'package:nexhub/features/shuyuan/analyze/webview_fetcher.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';

XiaoshuoBookSource _source({String header = ''}) {
  return XiaoshuoBookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': 'https://src.r59.test',
    'bookSourceName': 'r59-test',
    'bookSourceType': 0,
    if (header.isNotEmpty) 'header': header,
  });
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

String _runPage(ShuyuanSourceContext ctx, String host, String js) {
  final engine = JsEngine();
  try {
    engine.eval(_fakeHostJs(host));
    engine.eval(ctx.buildRuleWebJsPrelude(hostCall: true));
    engine.eval(
        'java = window.java; source = window.source; cache = window.cache;');
    final out = engine.evalChecked(js);
    final error = out.error ?? '';
    return error.isEmpty ? out.value : 'ERR:$error';
  } finally {
    engine.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  group('R59U-01 登录头 Content-Type 参与 POST 编码判定', () {
    test('登录头声明 JSON → 表单串不编码；无声明仍按表单编码', () {
      final ctx = ShuyuanSourceContext('r59u-01')
        ..loginHeader['Content-Type'] = 'application/json';
      final src = _source();
      final au = ShuyuanSourceContext.run(
        ctx,
        () => AnalyzeUrl(
          url: 'https://a.test/api,{"method":"POST","body":"wd=中文"}',
          baseUrl: 'https://a.test',
          source: src,
        ),
      );
      expect(au.body, 'wd=中文');
      expect(au.encodedForm, isNull);

      final au2 = ShuyuanSourceContext.run(
        ShuyuanSourceContext('r59u-01b'),
        () => AnalyzeUrl(
          url: 'https://a.test/api,{"method":"POST","body":"wd=中文"}',
          baseUrl: 'https://a.test',
          source: src,
        ),
      );
      expect(au2.encodedForm, 'wd=%E4%B8%AD%E6%96%87');
    });
  });

  group('R59U-02 不可映射字符按 Java 口径替换为 ?', () {
    test('iso-8859-1 查询词含中文 → %3F 而不是 UTF-8 字节', () {
      final au = AnalyzeUrl(
        url: 'https://a.test/s?wd=中文,{"charset":"iso-8859-1"}',
        baseUrl: 'https://a.test',
      );
      expect(au.encodedQuery, 'wd=%3F%3F');
    });
  });

  group('R59J-01 页面 java.getString 宿主回取携带写缓冲并回传状态', () {
    test('调用前的 putVariable/cache.put 随负载上行，回传状态同页立即可见', () {
      final ctx = ShuyuanSourceContext('r59j-01')
        ..sourceVars.addAll(normalizeSourceVariables(<String, String>{
          '__variable': '{"token":"T1"}',
          'token': 'T1',
        }));
      const host = "function (p) {"
          " var req = JSON.parse(p);"
          " var ov = JSON.parse(req.a[3]);"
          " window.__seen = JSON.stringify({ rule: req.m,"
          "   token: ov.vars.token, c2: ov.cache && ov.cache.c2,"
          "   c1del: ov.cacheDel || [] });"
          " return JSON.stringify({ ok: true, v: 'host:' + ov.vars.token + '|' + (ov.cache && ov.cache.c2),"
          "   st: { vars: { token: 'T2', fresh: 'F' }, cache: { c2: 'v2' }, cacheDel: ['c1'] } });"
          " }";
      final out = _runPage(
        ctx,
        host,
        "(function () {"
        " source.putVariable('token', 'T2');"
        " cache.put('c2', 'v2');"
        " cache.delete('c1');"
        " var got = java.getString('@js:return source.getVariable(\"token\");');"
        " return JSON.stringify({ got: got, token: source.getVariable('token'),"
        "   c2: cache.get('c2'), c1: cache.get('c1'), fresh: source.getVariable('fresh'),"
        "   seen: window.__seen, writes: window.__syRuleWrites });"
        " })()",
      );
      expect(out.startsWith('ERR:'), isFalse, reason: out);
      final r = jsonDecode(out) as Map<String, dynamic>;
      final seen = jsonDecode(r['seen'] as String) as Map<String, dynamic>;
      expect(seen['token'], 'T2');
      expect(seen['c2'], 'v2');
      expect(seen['c1del'], ['c1']);
      expect(r['got'], 'host:T2|v2');
      // 宿主回传的 vars/cache/cacheDel 已并入本页写缓冲。
      expect(r['token'], 'T2');
      expect(r['fresh'], 'F');
      expect(r['c2'], 'v2');
      expect(r['c1'], isNull);
    });

    test('java.getStringList 同走覆盖层（args 末位为负载）', () {
      final ctx = ShuyuanSourceContext('r59j-01b');
      const host = "function (p) { var req = JSON.parse(p);"
          " var ov = JSON.parse(req.a[req.a.length - 1]);"
          " window.__seen = JSON.stringify({ m: req.m, token: ov.vars.token });"
          " return JSON.stringify({ ok: true, v: ['a','b'],"
          "   st: { vars: { token: 'X' } } }); }";
      final out = _runPage(
        ctx,
        host,
        "(function () { source.putVariable('token', 'T');"
        " var list = java.getStringList('@js:return [1];');"
        " return JSON.stringify({ list: list, token: source.getVariable('token'),"
        "   seen: window.__seen }); })()",
      );
      expect(out.startsWith('ERR:'), isFalse, reason: out);
      final r = jsonDecode(out) as Map<String, dynamic>;
      final seen = jsonDecode(r['seen'] as String) as Map<String, dynamic>;
      expect(seen['token'], 'T');
      expect(r['token'], 'X');
    });
  });

  group('R59J-02 页面 source.login() 覆盖层含 cacheMem/loginHeader 与删除', () {
    test('登录负载带 putMemory/loginHeader；回传删除生效、页面立即可见', () {
      final ctx = ShuyuanSourceContext('r59j-02')
        ..sourceVars.addAll(normalizeSourceVariables(<String, String>{
          '__variable': '{"old":"1","keep":"k"}',
          'old': '1',
          'keep': 'k',
        }))
        ..cacheMemory['m0'] = 'm0v';
      const host = "function (p) {"
          " var req = JSON.parse(p);"
          " var ov = JSON.parse(req.a[0]);"
          " window.__seen = JSON.stringify({ mem: ov.cacheMem, memDel: ov.cacheMemDel,"
          "   lh: ov.loginHeader, login: ov.login });"
          " return JSON.stringify({ ok: true, v: {"
          "   vars: { '__variable': '{\"keep\":\"k\",\"fresh\":\"F\"}', keep: 'k', fresh: 'F' },"
          "   login: { u: 'new' },"
          "   loginHeader: '{\"X-Login\":\"2\"}',"
          "   cacheMem: { m0: 'login-set', m1: 'M1' },"
          "   cacheMemDel: ['mDel'] } });"
          " }";
      final out = _runPage(
        ctx,
        host,
        "(function () {"
        " cache.putMemory('mDel', 'x');"
        " source.putLoginHeader('{\"X-Login\":\"1\"}');"
        " source.putLoginInfo({ old: '1' });"
        " source.login();"
        " return JSON.stringify({ seen: window.__seen,"
        "   keep: source.getVariable('keep'), old: source.getVariable('old'),"
        "   fresh: source.getVariable('fresh'),"
        "   m0: cache.getFromMemory('m0'), m1: cache.getFromMemory('m1'),"
        "   mDel: cache.getFromMemory('mDel'),"
        "   lh: source.getLoginHeader(),"
        "   login: source.getLoginInfo() });"
        " })()",
      );
      expect(out.startsWith('ERR:'), isFalse, reason: out);
      final r = jsonDecode(out) as Map<String, dynamic>;
      final seen = jsonDecode(r['seen'] as String) as Map<String, dynamic>;
      expect((seen['mem'] as Map)['mDel'], 'x');
      expect(seen['memDel'], isEmpty);
      expect(seen['lh'], '{"X-Login":"1"}');
      expect((seen['login'] as Map)['old'], '1');
      // 回传：vars 全量（old 删除）、loginHeader/cacheMem/cacheMemDel 生效。
      expect(r['keep'], 'k');
      expect(r['old'], '');
      expect(r['fresh'], 'F');
      expect(r['m0'], 'login-set');
      expect(r['m1'], 'M1');
      expect(r['mDel'], isNull);
      expect(r['lh'], '{"X-Login":"2"}');
      expect(jsonDecode(r['login'] as String), {'u': 'new'});
    });
  });

  group('R59J-03 规则桥缓存签名与 getHeaderMap 缓存键', () {
    test('source.putVariable 后同轮 java.getString 读到新值（不命中旧缓存）', () {
      final ctx = ShuyuanSourceContext('r59j-03a')
        ..sourceVars.addAll(normalizeSourceVariables(<String, String>{
          '__variable': '{"token":"T1"}',
          'token': 'T1',
        }))
        ..bindSource(_source());
      ShuyuanSourceContext.run(ctx, () {
        final r = AnalyzeRule()..setContent('<p>x</p>');
        final out = r.getString("@js:source.putVariable('token','T2'); "
            "java.getString('@js:source.getVariable(\"token\")')");
        expect(out, 'T2');
      });
    });

    test('cache.put 后同轮 java.getString 读到新值', () {
      final ctx = ShuyuanSourceContext('r59j-03b')..bindSource(_source());
      ShuyuanSourceContext.run(ctx, () {
        final r = AnalyzeRule()..setContent('<p>x</p>');
        final out = r.getString("@js:cache.put('ck','v2'); "
            "java.getString('@js:cache.get(\"ck\")')");
        expect(out, 'v2');
      });
    });

    test('getHeaderMap 缓存键含 UA 与 hasLoginHeader 参数', () {
      final ctx = ShuyuanSourceContext('r59j-03c')
        ..bindSource(_source(header: '{"X-Base":"b"}'))
        ..loginHeader['X-Login'] = 'L';
      ShuyuanSourceContext.run(ctx, () {
        final r = AnalyzeRule()..setContent('<p>x</p>');
        final out = r.getString(
            "@js:var a = source.getHeaderMap('UA-1', false);"
            " var b = source.getHeaderMap('UA-2', false);"
            " var c = source.getHeaderMap('UA-1', true);"
            " JSON.stringify({ a: a['User-Agent'], b: b['User-Agent'],"
            "  c: c['X-Login'], aHasLogin: a['X-Login'] === undefined });");
        final m = jsonDecode(out) as Map<String, dynamic>;
        expect(m['a'], 'UA-1');
        expect(m['b'], 'UA-2');
        expect(m['c'], 'L');
        expect(m['aHasLogin'], isTrue);
      });
    });
  });
}
