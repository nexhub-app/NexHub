/// JSONPath 全集（切片/过滤/函数）+ jsLib 预执行测试（P1-4）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_json.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';
import 'package:nexhub/features/shuyuan/analyze/source_context.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  group('JSONPath 切片', () {
    const doc = '{"list":[1,2,3,4,5]}';
    test('正向切片 [0:2]', () {
      expect(AnalyzeByJson(doc).getList(r'$.list[0:2]'), [1, 2]);
    });
    test('负数下标 [-2:]', () {
      expect(AnalyzeByJson(doc).getList(r'$.list[-2:]'), [4, 5]);
    });
    test('带步长 [::2]', () {
      expect(AnalyzeByJson(doc).getList(r'$.list[::2]'), [1, 3, 5]);
    });
    test('区间中段 [1:4]', () {
      expect(AnalyzeByJson(doc).getList(r'$.list[1:4]'), [2, 3, 4]);
    });
    test('反向切片 [::-1] 与 [3:0:-1]（审计 §91）', () {
      expect(AnalyzeByJson(doc).getList(r'$.list[::-1]'), [5, 4, 3, 2, 1]);
      expect(AnalyzeByJson(doc).getList(r'$.list[3:0:-1]'), [4, 3, 2]);
    });
  });

  group('JSONPath 过滤', () {
    const doc = '{"books":['
        '{"title":"A","price":10,"cover":""},'
        '{"title":"B","price":25,"cover":"c.jpg"},'
        '{"title":"C","price":30}]}';
    test('数值比较 [?(@.price>20)]', () {
      expect(AnalyzeByJson(doc).getList(r'$.books[?(@.price>20)].title'),
          ['B', 'C']);
    });
    test('相等 [?(@.title==\'A\')]', () {
      expect(AnalyzeByJson(doc).getList(r"$.books[?(@.title=='A')].price"),
          [10]);
    });
    test('字段存在 [?(@.cover)]（审计 §100：空串也算存在）', () {
      expect(
          AnalyzeByJson(doc).getList(r'$.books[?(@.cover)].title'), ['A', 'B']);
    });
    test('存在性含空串与显式 null，缺键不算（审计 §100，jayway 实测）', () {
      const d = '{"list":[{"v":""},{"v":null},{"v":0},{"x":1}]}';
      expect(AnalyzeByJson(d).getList(r'$.list[?(@.v)].v'), ['', null, 0]);
    });
    test('组合通配后过滤后取字段', () {
      expect(
          AnalyzeByJson(doc)
              .getList(r'$.books[?(@.price>=25)].title'),
          ['B', 'C']);
    });
    test('过滤器 && / || / 取反', () {
      const d = '{"list":['
          '{"t":"A","p":1,"hot":true},'
          '{"t":"B","p":9},'
          '{"t":"C","p":5}]}';
      expect(AnalyzeByJson(d).getList(r'$.list[?(@.p>2 && @.p<9)].t'), ['C']);
      expect(
          AnalyzeByJson(d).getList(r'$.list[?(@.p<2 || @.p>8)].t'), ['A', 'B']);
      expect(AnalyzeByJson(d).getList(r'$.list[?(!(@.hot))].t'), ['B', 'C']);
    });
    test('== null / != null 命中显式空值（审计 §91）', () {
      const d = '{"list":[{"v":null},{"v":1}]}';
      expect(AnalyzeByJson(d).getList(r'$.list[?(@.v==null)]'), [
        {'v': null}
      ]);
      expect(AnalyzeByJson(d).getList(r'$.list[?(@.v!=null)].v'), [1]);
    });
    test('字面量里的操作符不被当成操作符（审计 §91）', () {
      const d = '{"list":[{"tag":"a==b"},{"tag":"x"},{"tag":"c!=d"}]}';
      expect(AnalyzeByJson(d).getList(r"$.list[?(@.tag!='a==b')].tag"),
          ['x', 'c!=d']);
      expect(AnalyzeByJson(d).getList(r"$.list[?(@.tag=='c!=d')].tag"),
          ['c!=d']);
    });
    test('路径对路径比较（审计 §98）', () {
      const d = '{"list":[{"a":1,"b":1},{"a":1,"b":2},{"a":"x","b":"x"}]}';
      expect(AnalyzeByJson(d).getList(r'$.list[?(@.a==@.b)].a'), [1, 'x']);
      expect(AnalyzeByJson(d).getList(r'$.list[?(@.a!=@.b)].b'), [2]);
    });
    test('in / nin 集合成员与字段名含 in（审计 §98）', () {
      const d = '{"list":[{"t":"x"},{"t":"y"},{"t":"z"}]}';
      expect(AnalyzeByJson(d).getList(r"$.list[?(@.t in ['x','z'])].t"),
          ['x', 'z']);
      expect(AnalyzeByJson(d).getList(r"$.list[?(@.t nin ['x','z'])].t"),
          ['y']);
      expect(
          AnalyzeByJson('{"list":[{"in":"x"},{"in":"y"}]}')
              .getList(r"$.list[?(@.in=='x')].in"),
          ['x']);
    });
    test('=~ / !~ 正则整串匹配（审计 §98）', () {
      const d = '{"list":[{"name":"Abc-1"},{"name":"def"},{"name":"ab"}]}';
      expect(
          AnalyzeByJson(d).getList(r'$.list[?(@.name =~ /Abc-./)].name'),
          ['Abc-1']);
      expect(
          AnalyzeByJson(d).getList(r'$.list[?(@.name =~ /abc-./i)].name'),
          ['Abc-1']);
      expect(AnalyzeByJson(d).getList(r'$.list[?(@.name =~ /b/)].name'),
          isEmpty);
      expect(
          AnalyzeByJson(d).getList(r'$.list[?(@.name !~ /.*b.*/)].name'),
          ['def']);
      // 正则里的 `>` 与 `&&` 不参与操作符/组合切分。
      const e = '{"list":[{"v":"a>b"},{"v":"a&&b"},{"v":"ab"}]}';
      expect(
          AnalyzeByJson(e).getList(r'$.list[?(@.v =~ /a>b/)].v'), ['a>b']);
      expect(AnalyzeByJson(e).getList(r'$.list[?(@.v =~ /a&&b/)].v'),
          ['a&&b']);
    });
    test('括号分组与转义引号（审计 §98）', () {
      const d = '{"list":['
          '{"n":1,"t":"x"},{"n":2,"t":"y"},'
          '{"n":3,"t":"x"},{"n":4,"t":"z"}]}';
      expect(
          AnalyzeByJson(d)
              .getList(r'$.list[?((@.n==1 || @.n==3) && @.t=="x")].n'),
          [1, 3]);
      expect(AnalyzeByJson(d).getList(r'$.list[?(@.n>=2) && (@.t=="y")].n'),
          [2]);
      expect(AnalyzeByJson(d).getList(r'$.list[?(!(@.n==2 || @.t=="x"))].n'),
          [4]);
      expect(
          AnalyzeByJson('{"list":[{"t":"Bob\'s"},{"t":"x"}]}')
              .getList(r"$.list[?(@.t=='Bob\'s')].t"),
          ["Bob's"]);
      expect(AnalyzeByJson('{"a\'b":7}').getString(r"$['a\'b']"), '7');
    });
  });

  group('JSONPath 复合规则与负索引', () {
    const doc = '{"a":{"title":"A"},"b":{"title":"B"}}';
    test('&& 换行拼接、|| 短路', () {
      final a = AnalyzeByJson(doc);
      expect(a.getString(r'$.a.title && $.b.title'), 'A\nB');
      expect(a.getString(r'$.missing || $.b.title'), 'B');
      expect(a.getStringList(r'$.a.title && $.b.title'), ['A', 'B']);
    });
    test('%% 交错合并', () {
      const d = '{"x":["1","2"],"y":["a","b"]}';
      expect(AnalyzeByJson(d).getStringList(r'$.x[*] %% $.y[*]'),
          ['1', 'a', '2', 'b']);
    });
    test('负索引 [-1] 从尾部取值', () {
      expect(AnalyzeByJson('{"l":["a","b","c"]}').getString(r'$.l[-1]'), 'c');
    });
  });

  group('JSONPath 函数与 length', () {
    test('length()', () {
      final a = AnalyzeByJson('{"list":[1,2,3]}');
      final p1 = r'$.list';
      final p2 = r'$.list.length()';
      final p3 = r'$.list.length';
      // ignore: avoid_print
      print('[探针] list=${a.getString(p1).replaceAll("\n", "|")} '
          'len=${a.getString(p2).replaceAll("\n", "|")} '
          'lenNoParen=${a.getString(p3).replaceAll("\n", "|")}');
      expect(a.getString(r'$.list.length()'), '3');
    });
    test('.length 数组友好化', () {
      expect(AnalyzeByJson('{"list":[1,2,3]}').getString(r'$.list.length'),
          '3');
    });
    test('max/min/sum', () {
      expect(AnalyzeByJson('{"n":[4,9,1]}').getString(r'$.n.max()'), '9');
      expect(AnalyzeByJson('{"n":[4,9,1]}').getString(r'$.n.min()'), '1');
      expect(AnalyzeByJson('{"n":[4,9,1]}').getString(r'$.n.sum()'), '14');
    });
  });

  group('jsLib 预执行', () {
    test('jsLib 定义的函数对后续脚本可见', () {
      final ctx = ShuyuanSourceContext('src_1')
        ..jsLib = 'function hello(n){ return "H" + n; }';
      ShuyuanSourceContext.run(ctx, () {
        final e = JsEngine();
        expect(e.eval("hello('i')"), 'Hi');
      });
    });

    test('jsLib 定义的变量参与签名计算', () {
      final ctx = ShuyuanSourceContext('src_1')
        ..jsLib = 'var APPKEY = "abc123";';
      ShuyuanSourceContext.run(ctx, () {
        final e = JsEngine();
        expect(e.eval('"k=" + APPKEY'), 'k=abc123');
      });
    });

    test('jsLib 报错不阻断后续脚本', () {
      final ctx = ShuyuanSourceContext('src_1')..jsLib = 'this.is.bad();';
      ShuyuanSourceContext.run(ctx, () {
        final e = JsEngine();
        expect(e.eval('"ok"'), 'ok');
      });
    });

    test('同引擎同内容只执行一次', () {
      var count = 0;
      final ctx = ShuyuanSourceContext('src_1')
        ..jsLib = 'globalThis.__jsLibRuns = (globalThis.__jsLibRuns || 0) + 1;';
      ShuyuanSourceContext.run(ctx, () {
        final e = JsEngine();
        e.eval('"a"');
        e.eval('"b"');
        count = int.tryParse(e.eval('globalThis.__jsLibRuns || 0')) ?? 0;
      });
      expect(count, 1);
    });
  });
}
