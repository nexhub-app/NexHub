import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_jsoup.dart';

/// R66 回归：对照 jsoup 1.16.2 实测（_tmp/r66/HasProbe.java、HasProbe3.java、
/// DataProbe.java）验证 `:has(> a > b)` 相对链、`data()` 注释节点、
/// `getElements` 的 CSS 规则 `@` 截断。
void main() {
  const html = '''
  <div id="d1" data-pid="d"><ul><li><a href="mailto:x@y">A1</a></li></ul></div>
  <div id="d2" data-pid="d"><div><i>I2</i></div></div>
  <div id="d3"><!--secret--><span>x</span><script>var a=1</script><p>t</p></div>
  <div id="d4"><div><div><i>I4</i></div></div></div>
  <div id="s1" class="a"><span>s1</span></div>
  <div id="s2"><i>s2i</i></div>
  <div id="s3"><i>s3i</i></div>
  <div id="s4"><b>x</b></div>
  <a href="a@b">m@l</a>
  <div id="em" data-x="a@b">e@m</div>
  ''';

  List<dynamic> ids(AnalyzeByJsoup a, String selector) =>
      a.getElements('@css:$selector').map((e) => e.id as String).toList();

  group('R66-01 :has 相对链（jsoup 基准）', () {
    late AnalyzeByJsoup a;
    setUp(() => a = AnalyzeByJsoup(html));

    test('div:has(> div > i) 命中宿主 d2 与 d4>div（不是错位的内层 div）', () {
      final els = a.getElements('@css:div:has(> div > i)');
      expect(els.map((e) => e.id).toList(), ['d2', '']);
      expect(els.last.outerHtml, '<div><div><i>I4</i></div></div>');
    });

    test('div:has(> div i) 命中 d2、d4 与 d4>div（基准 3 个）', () {
      expect(ids(a, 'div:has(> div i)'), ['d2', 'd4', '']);
    });

    test('带 id 限定的宿主不再漏配', () {
      expect(ids(a, 'div#d2:has(> div > i)'), ['d2']);
      expect(ids(a, 'div#d4:has(> div > i)'), isEmpty);
      expect(ids(a, 'div#d4:has(> div > div > i)'), ['d4']);
      expect(ids(a, 'div#d1:has(> ul > li)'), ['d1']);
    });

    test('div:has(> ul > li) 命中 d1', () {
      expect(ids(a, 'div:has(> ul > li)'), ['d1']);
    });

    test('单段 :has(> sel) 不回退', () {
      expect(ids(a, 'div:has(> ul)'), ['d1']);
      // d2/d4 的内层 div、s2、s3 都有直接子 <i>
      expect(ids(a, 'div:has(> i)'), ['', '', 's2', 's3']);
    });

    test('文本取值路径同样修复', () {
      expect(a.getString('@css:div#d2:has(> div > i)@text'), 'I2');
      expect(a.getString('@css:div#d2:has(> div > i)'), 'I2');
    });

    test(':has(+ sel) / :has(~ sel) 单段既有超集不回退（jsoup 为空）', () {
      expect(ids(a, 'div:has(+ div)'),
          ['d1', 'd2', 'd3', 'd4', 's1', 's2', 's3']);
      // s4 之后还有 div#em（`~` 看后续所有兄弟）；`+` 只看紧邻的 <a> 故不含 s4。
      expect(ids(a, 'div:has(~ div)'),
          ['d1', 'd2', 'd3', 'd4', 's1', 's2', 's3', 's4']);
      expect(ids(a, 'div:has(+ div)').length, greaterThan(0));
    });

    test('多段兄弟相对链随统一展开路径生效（超集：jsoup 为空）', () {
      expect(ids(a, 'div#s1:has(+ div > i)'), ['s1']);
      expect(ids(a, 'div#s2:has(~ div > i)'), ['s2']);
      expect(ids(a, 'div#s3:has(~ div > i)'), isEmpty);
      expect(ids(a, 'div#s1:has(+ div > b)'), isEmpty);
      expect(a.getString('@css:div#s1:has(+ div > i)@text'), 's1');
    });

    test(':has(> a, > b) 顶层逗号分组保留', () {
      expect(ids(a, 'div#s3:has(> i, > b)'), ['s3']);
      expect(ids(a, 'div#s4:has(> b, > i)'), ['s4']);
      expect(ids(a, 'div#s1:has(> b, > i)'), isEmpty);
    });

    test(':not(:has(> a > b)) 条件路径同源生效', () {
      final els = a.getElements('@css:div#d2:not(:has(> div > i))');
      expect(els, isEmpty);
      final els2 = a.getElements('@css:div#d4:not(:has(> div > i))');
      expect(els2.map((e) => e.id).toList(), ['d4']);
    });
  });

  group('R66-02 data() / :containsData 收注释节点', () {
    late AnalyzeByJsoup a;
    setUp(() => a = AnalyzeByJsoup(html));

    test('root 的 data() 含 script 数据与注释（jsoup: secretvar a=1）', () {
      // `@css:` 剥前缀后 elementsRule 为空，走 element.data()；
      // 常规文本节点（span 的 x、p 的 t）不应进入 data()。
      final list = a.getStringList('@css:');
      expect(list.length, 1);
      expect(list.first, contains('secret'));
      expect(list.first, contains('var a=1'));
      expect(list.first, isNot(contains('x')));
      expect(list.first, isNot(contains('I2')));
    });

    test(':containsData(secret) 命中仅含注释的 div', () {
      expect(a.getString('@css:div#d3:containsData(secret)@text'), 'x t');
    });

    test(':containsData(var) 仍命中 script 数据', () {
      expect(a.getString('@css:div#d3:containsData(var)@text'), 'x t');
    });

    test(':containsData(缺失) 不命中', () {
      expect(a.getElements('@css:div#d3:containsData(nope)'), isEmpty);
    });

    test('script 元素自身作为根时 data() 取自身数据', () {
      final scriptEl = a.getElements('@css:script').first;
      final s = AnalyzeByJsoup(scriptEl);
      expect(s.getStringList('@css:').first, 'var a=1');
    });
  });

  group('R66-03 getElements 的 CSS 规则不按 @ 截断', () {
    late AnalyzeByJsoup a;
    setUp(() => a = AnalyzeByJsoup(html));

    test('属性值含 @ 的选择器正常命中', () {
      // mailto:x@y 与 a@b 两个链接都含 @（基准同）
      expect(a.getElements('@css:a[href*="@"]').length, 2);
      expect(a.getElements('@css:div[data-x="a@b"]').map((e) => e.id), ['em']);
    });

    test(':contains(@) 选择器正常命中', () {
      final els = a.getElements('@css:div:contains(@)');
      expect(els.map((e) => e.id), ['em']);
    });

    test('getStringList 的取值方法分隔不受影响', () {
      expect(a.getString('@css:a[href*="@"]@text'), 'A1\nm@l');
      expect(a.getString('@css:div#em@text'), 'e@m');
    });

    test('非 CSS 链式 getElements 不受影响', () {
      expect(a.getElements('id.em').map((e) => e.id), ['em']);
      expect(a.getElements('id.d2@tag.i').map((e) => e.text), ['I2']);
    });
  });
}
