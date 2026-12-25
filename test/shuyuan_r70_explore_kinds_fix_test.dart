/// §191 R70-01..R70-05 修复回归测试（发现页 exploreKinds 解析对齐 legado）。
///
/// - R70-01 文本无 `::` 段 → title=整段、url=null（非可浏览标题项）。
/// - R70-02 infoMap.put/set/putAll/下标写 null/undefined → TypeError（可被
///   脚本 try/catch 捕获），不再静默写成空串。
/// - R70-04 JSON 数组含非对象元素（null/数字/字符串）→ FormatException，
///   对齐 legado GSON 整条 ERROR，不再静默跳过。
/// - R70-05 发现页 eval 未声明赋值泄漏的全局属性在调用结束后被清理。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:nexhub/features/shuyuan/model/book_source.dart';
import 'package:nexhub/features/shuyuan/web_book/web_book_types.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  setUp(() {
    JsEngine.resetPoolForTest();
    ShuyuanSourceContext.resetForTest();
  });

  group('R70-01 文本分支无 :: 段落成标题项', () {
    test('无 :: 段 title=整段、url=null、不可浏览', () {
      final kinds = parseExploreKinds('热门&&玄幻::/xh');
      expect(kinds.length, 2);
      expect(kinds[0].title, '热门');
      expect(kinds[0].url, isNull);
      expect(kinds[0].isBrowsable, false);
      expect(kinds[1].title, '玄幻');
      expect(kinds[1].url, '/xh');
      expect(kinds[1].isBrowsable, true);
    });

    test('纯 URL 段不再是可点击条目', () {
      final kinds = parseExploreKinds('https://a.com/all');
      expect(kinds.single.title, 'https://a.com/all');
      expect(kinds.single.url, isNull);
      expect(kinds.single.isBrowsable, false);
    });

    test('空名 ::/x 保留既有 title=url 行为', () {
      final kinds = parseExploreKinds('::/x');
      expect(kinds.single.title, '/x');
      expect(kinds.single.url, '/x');
    });
  });

  group('R70-04 JSON 非对象元素整条失败', () {
    test('数字元素抛 FormatException', () {
      expect(() => parseExploreKinds('[{"title":"a","url":"/a"}, 3]'),
          throwsA(isA<FormatException>()));
    });

    test('null 元素抛 FormatException', () {
      expect(() => parseExploreKinds('[{"title":"a","url":"/a"}, null]'),
          throwsA(isA<FormatException>()));
    });

    test('字符串元素抛 FormatException', () {
      expect(() => parseExploreKinds('["x"]'),
          throwsA(isA<FormatException>()));
    });

    test('合法对象数组照常解析', () {
      final kinds = parseExploreKinds(
          '[{"title":"a","url":"/a"},{"title":"b","url":"/b"}]');
      expect(kinds.map((k) => k.title).toList(), ['a', 'b']);
    });
  });

  group('R70-02 infoMap null/undefined 写入被拒', () {
    test('put(k, null) 抛错：脚本错误上报且宿主表不变', () {
      String? err;
      final infoMap = <String, String>{'k': 'v'};
      final kinds = parseExploreKinds(
        "@js:infoMap.put('k', null); JSON.stringify([{title:'a',url:'/a'}])",
        infoMap: infoMap,
        onScriptError: (e) => err = e,
      );
      expect(kinds, isEmpty);
      expect(err, isNotNull);
      expect(infoMap, {'k': 'v'});
    });

    test('put(k, undefined) 可被脚本 try/catch 捕获', () {
      const js = '''
var s = 'ok';
try { infoMap.put('k', undefined); } catch (e) { s = 'caught'; }
JSON.stringify([{title: s, url: '/s'}]);
''';
      final kinds = parseExploreKinds('@js:$js', infoMap: {'k': 'v'});
      expect(kinds.single.title, 'caught');
    });

    test('set 对象值 / putAll 含 null 均抛错', () {
      const js = '''
var s = '';
try { infoMap.set({a: null}); } catch (e) { s += 'S'; }
try { infoMap.putAll({b: undefined}); } catch (e) { s += 'P'; }
JSON.stringify([{title: s, url: '/s'}]);
''';
      final infoMap = <String, String>{'keep': '1'};
      final kinds = parseExploreKinds('@js:$js', infoMap: infoMap);
      expect(kinds.single.title, 'SP');
      // 校验先于清空/写入：set/putAll 失败不产生半截改动。
      expect(infoMap, {'keep': '1'});
    });

    test('下标写 null/undefined 抛 TypeError', () {
      const js = '''
var s = '';
try { infoMap['x'] = null; } catch (e) { s += 'N'; }
try { infoMap['y'] = undefined; } catch (e) { s += 'U'; }
JSON.stringify([{title: s, url: '/s'}]);
''';
      final kinds = parseExploreKinds('@js:$js', infoMap: const {});
      expect(kinds.single.title, 'NU');
    });

    test('合法写入经 Proxy 仍正常回写宿主表', () {
      const js = '''
infoMap.set({c: '3'});
infoMap.put('a', '1');
infoMap['b'] = 2;
infoMap.putAll({d: '4'});
var cv = String(infoMap.containsValue(null)) + '|' + String(infoMap.containsValue('3'));
JSON.stringify([{title: cv, url: '/u'}]);
''';
      final infoMap = <String, String>{'old': 'x'};
      final kinds = parseExploreKinds('@js:$js', infoMap: infoMap);
      expect(kinds.single.title, 'false|true');
      // set(Map) 是整表替换（先清空再写入），之前的 old 被移除。
      expect(infoMap, {'c': '3', 'a': '1', 'b': '2', 'd': '4'});
    });
  });

  group('R70-05 未声明赋值不泄漏到同源后续规则', () {
    test('泄漏的普通全局属性被清理，内部/既有全局保留', () {
      final ctx = ShuyuanSourceContext('r70-leak')
        ..bindSource(XiaoshuoBookSource(
          bookSourceUrl: 'https://example.test',
          bookSourceName: 'R70 全局泄漏测试源',
        ));
      ShuyuanSourceContext.run(ctx, () {
        final engine = JsEngine.forSource('r70-leak');
        // 调用前已存在的普通全局与 `$` 内部槽位必须保留。
        engine.eval("var preExisting = 1; \$slotKeep = 2;");
        // 脚本里漏 var 的赋值（与 `final` 作用域无关的裸赋值）会落到
        // globalThis；legado 每次 evalJS 新建作用域，调用结束即丢弃。
        final first = parseExploreKinds(
            "@js:cnt = 7; leakFn = function () { return 1; };"
            "JSON.stringify([{title:'ok', url:'/ok'}])");
        expect(first.single.title, 'ok');
        final second = parseExploreKinds(
            "@js:JSON.stringify([{title: (typeof cnt) + '|' + (typeof leakFn)"
            " + '|' + (typeof preExisting) + '|' + (typeof \$slotKeep), url:'/b'}])");
        expect(second.single.title, 'undefined|undefined|number|number');
      });
    });
  });
}
