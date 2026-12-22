/// 第四十八轮（R58-01…03）：
/// - R58-01 规则 WebJS 页面 `source` 的源变量整段写入后重建按键镜像，回写宿主
///   同 `normalizeSourceVariables` 口径；
/// - R58-02 `refreshLoginFromStore` 在存储为空/本源条目缺失时清掉旧登录态；
/// - R58-03 `withPageParam` 的 JS 语法门控忽略大小写（`@JS:`/`<JS>`）。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/analyze/source_variable_map.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/web_book/web_book.dart';

XiaoshuoBookSource _source({Map<String, dynamic>? explore}) {
  return XiaoshuoBookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': 'https://src.r58.test',
    'bookSourceName': 'r58-test',
    'bookSourceType': 0,
    if (explore != null) 'ruleExplore': explore,
  });
}

/// 装好页面预置并执行 [js]，返回 `window.__syRuleWrites` 的 JSON 串。
String _runPage(ShuyuanSourceContext ctx, String js) {
  final engine = JsEngine();
  try {
    engine.eval('var window = {};');
    engine.eval(ctx.buildRuleWebJsPrelude());
    engine.eval(
        'java = window.java; source = window.source; cache = window.cache;');
    final out = engine.evalChecked(js);
    final error = out.error ?? '';
    if (error.isNotEmpty) return 'ERR:$error';
    return out.value;
  } finally {
    engine.dispose();
  }
}

Map<String, dynamic> _writes(ShuyuanSourceContext ctx, String js) {
  final raw = _runPage(ctx, js);
  expect(raw.startsWith('ERR:'), isFalse, reason: raw);
  return jsonDecode(raw) as Map<String, dynamic>;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  group('R58-01 页面 source 源变量镜像', () {
    test('整段写 → 按键读 → 回写宿主 → @get 全链路读到新值', () {
      final ctx = ShuyuanSourceContext('r58-01')
        ..sourceVars.addAll(
            normalizeSourceVariables(<String, String>{'__variable': '{"a":"1"}', 'a': '1'}));
      final writes = _writes(ctx, "(function () {"
          " source.setVariable('{\"a\":\"2\"}');"
          " var readA = source.getVariable('a');"
          " var whole = source.getVariable();"
          " return JSON.stringify({ readA: readA, whole: whole,"
          "   writes: window.__syRuleWrites });"
          " })()");
      // 页面内：按键读跟随新整段，无参读整段。
      expect(writes['readA'], '2');
      expect(writes['whole'], '{"a":"2"}');
      final w = writes['writes'] as Map<String, dynamic>;
      expect((w['vars'] as Map)['__variable'], '{"a":"2"}');
      expect((w['vars'] as Map)['a'], '2');
      // 宿主回写：旧镜像被重建，不残留。
      ctx.applyRuleWebJsWrites(w);
      expect(ctx.sourceVars['__variable'], '{"a":"2"}');
      expect(ctx.sourceVars['a'], '2');
      expect(readSourceVariable(ctx.sourceVars, 'a'), '2');
    });

    test('单参 putVariable 同 setVariable；消失的键被删除，内部键保留', () {
      final ctx = ShuyuanSourceContext('r58-01b')
        ..sourceVars.addAll(normalizeSourceVariables(<String, String>{
          '__variable': '{"a":"1","b":"2"}',
          'a': '1',
          'b': '2',
        }))
        ..sourceVars['__v:cache'] = 'keep';
      final writes = _writes(ctx, "(function () {"
          " source.putVariable('{\"b\":\"3\",\"c\":\"4\"}');"
          " return JSON.stringify({"
          "   a: source.getVariable('a'), b: source.getVariable('b'),"
          "   c: source.getVariable('c'), v: source.get('cache'),"
          "   writes: window.__syRuleWrites });"
          " })()");
      expect(writes['a'], '');
      expect(writes['b'], '3');
      expect(writes['c'], '4');
      expect(writes['v'], 'keep');
      ctx.applyRuleWebJsWrites(writes['writes'] as Map<String, dynamic>);
      expect(ctx.sourceVars.containsKey('a'), isFalse);
      expect(ctx.sourceVars['b'], '3');
      expect(ctx.sourceVars['c'], '4');
      expect(ctx.sourceVars['__v:cache'], 'keep');
    });

    test('非 JSON 整段保持「只整段」口径：不重建/不删除镜像', () {
      final ctx = ShuyuanSourceContext('r58-01c')
        ..sourceVars.addAll(normalizeSourceVariables(
            <String, String>{'__variable': '{"a":"1"}', 'a': '1'}));
      final writes = _writes(ctx, "(function () {"
          " source.setVariable('plain-cookie');"
          " return JSON.stringify({"
          "   whole: source.getVariable(), a: source.getVariable('a'),"
          "   writes: window.__syRuleWrites });"
          " })()");
      expect(writes['whole'], 'plain-cookie');
      // 非 JSON 整段：按键镜像仍按旧口径可读。
      expect(writes['a'], '1');
      ctx.applyRuleWebJsWrites(writes['writes'] as Map<String, dynamic>);
      expect(ctx.sourceVars['__variable'], 'plain-cookie');
      expect(ctx.sourceVars['a'], '1');
    });

    test('两参 putVariable 合并整段后按键读一致', () {
      final ctx = ShuyuanSourceContext('r58-01d')
        ..sourceVars.addAll(normalizeSourceVariables(
            <String, String>{'__variable': '{"a":"1"}', 'a': '1'}));
      final writes = _writes(ctx, "(function () {"
          " source.putVariable('b', '9');"
          " return JSON.stringify({"
          "   a: source.getVariable('a'), b: source.getVariable('b'),"
          "   whole: source.getVariable(), writes: window.__syRuleWrites });"
          " })()");
      expect(writes['a'], '1');
      expect(writes['b'], '9');
      expect(jsonDecode(writes['whole'] as String), {'a': '1', 'b': '9'});
      ctx.applyRuleWebJsWrites(writes['writes'] as Map<String, dynamic>);
      expect(ctx.sourceVars['a'], '1');
      expect(ctx.sourceVars['b'], '9');
    });

    test('宿主回写：整段 JSON 为准重建镜像，普通键先写后被整段覆盖', () {
      final ctx = ShuyuanSourceContext('r58-01e')
        ..sourceVars.addAll(normalizeSourceVariables(<String, String>{
          '__variable': '{"a":"1","old":"x"}',
          'a': '1',
          'old': 'x',
        }))
        ..sourceVars['__v:keep'] = 'k';
      ctx.applyRuleWebJsWrites(<String, dynamic>{
        'vars': <String, dynamic>{
          'a': 'stale',
          'old': 'stale',
          '__variable': '{"a":"2","b":"3"}',
        },
      });
      expect(ctx.sourceVars['a'], '2');
      expect(ctx.sourceVars['b'], '3');
      expect(ctx.sourceVars.containsKey('old'), isFalse);
      expect(ctx.sourceVars['__v:keep'], 'k');
      expect(ctx.sourceVars['__variable'], '{"a":"2","b":"3"}');
    });
  });

  group('R58-02 refreshLoginFromStore 删除可见性', () {
    const sourceId = 'r58-login';
    const entry = <String, dynamic>{
      'info': <String, String>{'u': 'alice'},
      'header': '{"Authorization":"Bearer OLD"}',
      'headerMap': <String, String>{'Authorization': 'Bearer OLD'},
    };

    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    ShuyuanSourceContext readerWithOldLogin() {
      return ShuyuanSourceContext(sourceId)
        ..loginInfo['u'] = 'alice'
        ..loginHeader['Authorization'] = 'Bearer OLD'
        ..loginHeaderRaw = '{"Authorization":"Bearer OLD"}';
    }

    test('存储整表为空（raw == null）时清掉旧登录信息与登录头', () async {
      final reader = readerWithOldLogin();
      await reader.refreshLoginFromStore();
      expect(reader.loginInfo, isEmpty);
      expect(reader.loginHeader, isEmpty);
      expect(reader.loginHeaderRaw, '');
    });

    test('本源条目缺失（entry == null）时清掉旧登录信息与登录头', () async {
      // 另一个源仍在登录，本源已被登录窗删除。
      SharedPreferences.setMockInitialValues(<String, Object>{
        'shuyuan_source_login_v1': jsonEncode(<String, dynamic>{
          'other-source': entry,
        }),
      });
      final reader = readerWithOldLogin();
      await reader.refreshLoginFromStore();
      expect(reader.loginInfo, isEmpty);
      expect(reader.loginHeader, isEmpty);
      expect(reader.loginHeaderRaw, '');

      // 对照：本源条目存在时刷新为盘上值。
      SharedPreferences.setMockInitialValues(<String, Object>{
        'shuyuan_source_login_v1': jsonEncode(<String, dynamic>{
          sourceId: entry,
          'other-source': entry,
        }),
      });
      reader.loginInfo['u'] = 'bob';
      reader.loginHeader['Authorization'] = 'Bearer STALE';
      await reader.refreshLoginFromStore();
      expect(reader.loginInfo['u'], 'alice');
      expect(reader.loginHeader['Authorization'], 'Bearer OLD');
      expect(reader.loginHeaderRaw, '{"Authorization":"Bearer OLD"}');
    });

    test('本实例有未落盘写入（loginDirty）时跳过，不被旧盘值覆盖', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'shuyuan_source_login_v1': jsonEncode(<String, dynamic>{
          sourceId: entry,
        }),
      });
      final reader = ShuyuanSourceContext(sourceId)
        ..loginInfo['u'] = 'new'
        ..loginHeaderRaw = ''
        ..loginDirty = true;
      await reader.refreshLoginFromStore();
      expect(reader.loginInfo['u'], 'new');
    });
  });

  group('R58-03 withPageParam JS 语法门控忽略大小写', () {
    test('@JS: 与 <JS> 均视为带 JS，地址原样返回', () {
      final src = _source(explore: <String, dynamic>{
        'bookList': 'body',
        'pageParam': 'p',
      });
      const jsUrl = 'https://a.test/list?t=1@JS:return baseUrl+"?page="+page';
      expect(WebBook.withPageParam(src, jsUrl, 2), jsUrl);
      const upperJsUrl = 'https://a.test/list?t=1@JS:return page';
      expect(WebBook.withPageParam(src, upperJsUrl, 3), upperJsUrl);
      const tagUrl = 'https://a.test/list<JS>return page</JS>';
      expect(WebBook.withPageParam(src, tagUrl, 2), tagUrl);
      const mixedTagUrl = 'https://a.test/list<Js>return page</Js>';
      expect(WebBook.withPageParam(src, mixedTagUrl, 2), mixedTagUrl);
      // 小写 @js: 原本就放行，保持。
      const lowerJsUrl = 'https://a.test/list@js:return page';
      expect(WebBook.withPageParam(src, lowerJsUrl, 2), lowerJsUrl);
    });

    test('普通地址仍追加 pageParam；第一页与空地址不改写', () {
      final src = _source(explore: <String, dynamic>{
        'bookList': 'body',
        'pageParam': 'p',
      });
      expect(WebBook.withPageParam(src, 'https://a.test/list?t=1', 2),
          'https://a.test/list?t=1&p=2');
      expect(WebBook.withPageParam(src, 'https://a.test/list', 1),
          'https://a.test/list');
      expect(WebBook.withPageParam(src, '  ', 2), '  ');
      expect(
          WebBook.withPageParam(
              src, 'https://a.test/list?t=1, {"method":"POST"}', 2),
          'https://a.test/list?t=1, {"method":"POST"}');
    });
  });
}
