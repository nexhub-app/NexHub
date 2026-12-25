/// XPath 规则引擎回归：谓词、位置、属性、text()、并集、顶层函数、
/// `&&`/`||`/`%%` 复合规则、表格片段补壳。对齐 legado AnalyzeByXPath 语义
/// （JsoupXpath 2.5.5 真实 jar 行为：元素节点按 outerHtml 字符串化、
/// `/text()` 每个直接文本节点一项并折叠空白、谓词按 XPath 1.0 顺序求值）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_xpath.dart';

const _html = '''
<html><body>
<div id="list" class="box"><ul>
<li class="item"><a href="/a1">标题一</a></li>
<li class="item"><a href="/a2">标题二</a></li>
<li class="item x"><a href="/a3">标题三</a></li>
</ul></div>
<p class="intro">  简介
<i>斜体</i>  尾部 </p>
</body></html>''';

void main() {
  test('属性 / text() / 元素转字符串（outerHtml）', () {
    final a = AnalyzeByXPath(_html);
    expect(a.getStringList('//div[@id="list"]//li/a/@href'),
        ['/a1', '/a2', '/a3']);
    expect(a.getString('//li[2]/a/text()'), '标题二');
    // Legado：元素节点（非 @attr / text()）按 outerHtml 字符串化，保留标签。
    expect(a.getString('//li[1]/a'), '<a href="/a1">标题一</a>');
    final div = a.getString('//div[@id="list"]');
    expect(div, startsWith('<div id="list" class="box">'));
    expect(div, contains('<a href="/a3">标题三</a>'));
    // /text() 只取每个元素的直接文本节点（不拼子元素文本），逐项折叠空白。
    expect(a.getStringList('//p[@class="intro"]/text()'), ['简介', '尾部']);
    expect(a.getString('//p[@class="intro"]/text()'), '简介\n尾部');
  });

  test('text() 与空白：折叠 ASCII 空白、保留空文本节点占位（真 jar 实测）', () {
    final x = AnalyzeByXPath('<p id="p1">  a   b\n c  <i>it</i>  d  </p>'
        '<pre id="pre">x   y\n z</pre><div id="d">a<b>b</b>c</div>'
        '<span id="ws">   </span><span id="ws2"> <b></b> </span>'
        '<h1>\n Title \n</h1>');
    expect(x.getStringList('//p[@id="p1"]/text()'), ['a b c', 'd']);
    expect(x.getStringList('//pre[@id="pre"]/text()'), ['x y z']);
    expect(x.getStringList('//div[@id="d"]/text()'), ['a', 'c']);
    expect(x.getStringList('//span[@id="ws"]/text()'), ['']);
    expect(x.getStringList('//span[@id="ws2"]/text()'), ['', '']);
    expect(x.getStringList('//h1/text()'), ['Title']);
    // 全角空格不属于 Java \s / XML 空白，不折叠。
    final fw = AnalyzeByXPath('<p id="fw">a\u3000b</p>');
    expect(fw.getStringList('//p[@id="fw"]/text()'), ['a\u3000b']);
    // //text() 递归收集所有元素的直接文本节点。
    expect(x.getStringList('//div[@id="d"]//text()'), ['a', 'b', 'c']);
  });

  test('谓词：contains / starts-with / position / last', () {
    final a = AnalyzeByXPath(_html);
    expect(a.getStringList('//li[contains(@class,"x")]/a/@href'), ['/a3']);
    expect(a.getStringList('//li[starts-with(@class,"item")]/a/@href'),
        ['/a1', '/a2', '/a3']);
    expect(a.getString('//li[position()=2]/a/text()'), '标题二');
    expect(a.getStringList('//li[last()]/a/@href'), ['/a3']);
  });

  test('引擎不支持谓词降级：裸属性 / not(裸属性) / 子元素 / and 混合', () {
    final a = AnalyzeByXPath(_html);
    expect(a.getStringList('//li/a[@href]/@href'), ['/a1', '/a2', '/a3']);
    expect(a.getStringList('//li[a]/a/@href'), ['/a1', '/a2', '/a3']);
    expect(
        a.getStringList('//li[contains(@class,"item") and @class]/a/@href'),
        ['/a1', '/a2', '/a3']);
    final frag = AnalyzeByXPath('<li><a href="/only">A</a><a>无链接</a></li>');
    expect(frag.getStringList('//a[not(@href)]/text()'), ['无链接']);
    expect(frag.getStringList('//a[not(@href)]'), ['<a>无链接</a>']);
  });

  test('同一步谓词按 XPath 1.0 顺序求值（过滤在前、位置在后）', () {
    final a = AnalyzeByXPath('<ul><li>A</li><li class="x">B</li>'
        '<li class="x">C</li><li data-y="1">D</li></ul>');
    // 先筛出带 class 的 li，再在过滤后的候选集里取第 1 个。
    expect(a.getStringList('//li[@class][1]/text()'), ['B']);
    // 顺序反过来：先取文档第 1 个 li（A），再看它有没有 class → 空。
    expect(a.getStringList('//li[1][@class]/text()'), <String>[]);
    expect(a.getStringList('//li[not(@class)][1]/text()'), ['A']);
    // 位置谓词独占不可信：position() 比较由后置过滤在同一候选集上求值。
    expect(a.getStringList('//li[position()>2]/text()'), ['C', 'D']);
    expect(a.getStringList('//li[position()<=2][@class]/text()'), ['B']);
    expect(a.getStringList('//li[@class][last()]/text()'), ['C']);
  });

  test('属性数值比较 @attr>n 走后置过滤（XPath number 语义）', () {
    final x = AnalyzeByXPath('<div><span data-n="5" id="a">A</span>'
        '<span data-n="12" id="b">B</span>'
        '<span data-n="abc" id="c">C</span>'
        '<span id="d">D</span></div>');
    expect(x.getStringList('//span[@data-n>10]/@id'), ['b']);
    expect(x.getStringList('//span[@data-n>=5]/@id'), ['a', 'b']);
    expect(x.getStringList('//span[@data-n<=5]/@id'), ['a']);
    expect(x.getStringList('//span[@data-n=5]/@id'), ['a']);
    // XPath：非数值/缺失属性 → NaN；NaN 与数比较（=、<、> 等）为 false，!= 为 true。
    expect(x.getStringList('//span[@data-n!=5]/@id'), ['b', 'c', 'd']);
    // 字符串字面量比较维持引擎支持路径，只命中字面量一致的节点。
    final s = AnalyzeByXPath('<div><span data-k="10" id="a"></span>'
        '<span data-k="10.0" id="b"></span></div>');
    expect(s.getStringList('//span[@data-k="10"]/@id'), ['a']);
  });

  test('中间步骤谓词走祖先过滤（不静默放宽路径）', () {
    final x = AnalyzeByXPath('<div data-k="1"><section><p id="p1">P1</p>'
        '</section></div><div><section><p id="p2">P2</p></section></div>'
        '<div data-k="1"><p id="p3">P3</p></div>');
    // `//div[@data-k]` 是中间步骤：只保留祖先链上有带 data-k 的 div 的 p。
    expect(x.getStringList('//div[@data-k]//p/@id'), ['p1', 'p3']);
    expect(x.getStringList('//div[@data-k]//p/text()'), ['P1', 'P3']);
    // 中间步骤带位置谓词：XPath 的 `//div[1]` 是「各父节点下的第 1 个 div」，
    // 这里 body 下第 1 个 div 是 data-k=1 的那个 → 只保留 p1（真 jar 实测）。
    expect(x.getStringList('//div[@data-k][1]//p/@id'), ['p1']);
  });

  test('并集 | 与顶层 normalize-space/string', () {
    final a = AnalyzeByXPath(_html);
    expect(a.getStringList('//li[1]/a/@href | //p/text()'),
        ['/a1', '简介', '尾部']);
    expect(a.getString('normalize-space(//p/text())'), '简介\n尾部');
    expect(a.getString('string(//li[3]/a/text())'), '标题三');
    expect(a.getString('normalize-space(//p[@class="intro"])'),
        contains('<i>斜体</i>'));
  });

  test('绝对路径与属性缺失不误取文本', () {
    final a = AnalyzeByXPath(_html);
    expect(a.getString('//div[@id="list"]/ul/li[1]/a/text()'), '标题一');
    expect(a.getString('//div[@id="list"]/ul/li[1]/a'),
        '<a href="/a1">标题一</a>');
    final frag = AnalyzeByXPath(
        '<li><a href="/only">A</a><a>无链接</a></li>');
    expect(frag.getStringList('//li//a/@href'), ['/only']);
  });

  test('谓词里的字符串字面量不被语法糖归一改写', () {
    final x = AnalyzeByXPath('<div class="x" title="see [position()=1]">Y</div>'
        '<div class="x" title="see [1]">N</div>');
    expect(x.getStringList('//div[contains(@title, "see [position()=1]")]/text()'),
        ['Y']);
    expect(x.getStringList('//div[contains(@title, "see [1]")]/text()'), ['N']);
    // 顶层语法糖仍照常展开（引号外）。
    final u = AnalyzeByXPath('<ul><li>A</li><li>B</li></ul>');
    expect(u.getStringList('//li[position() = 2]/text()'), ['B']);
  });

  test('表格片段补壳（td/tr）', () {
    final td = AnalyzeByXPath(
        '<td><a href="/c1">章节一</a></td><td><a href="/c2">章节二</a></td>');
    expect(td.getStringList('//td/a/@href'), ['/c1', '/c2']);

    final tr = AnalyzeByXPath(
        '<tr><td><a href="/r1">R1</a></td></tr><tr><td><a href="/r2">R2</a></td></tr>');
    expect(tr.getStringList('//tr[2]//a/@href'), ['/r2']);
  });

  test('复合规则：&& 拼接、|| 短路、%% 交错', () {
    final a = AnalyzeByXPath(_html);
    expect(a.getStringList('//li[1]/a/@href && //li[2]/a/@href'),
        ['/a1', '/a2']);
    expect(a.getStringList('//li[@class="none"]/a/@href || //li[3]/a/@href'),
        ['/a3']);
    expect(a.getStringList('//li[1]/a/@href && //li[2]/a/@href %% '
        '//li[3]/a/@href'), ['/a1', '/a2', '/a3']);
    expect(a.getString('//li[1]/a/text() && //li[2]/a/text()'), '标题一\n标题二');
  });

  test('getString 多段按字符串判空：空文本段 || 回落、&& 不产生空行', () {
    const d = '<div><a id="none"></a><span id="ws">   </span>'
        '<a id="one">A</a><b>B</b></div>';
    final x = AnalyzeByXPath(d);
    // text() 取值折叠空白后为空串 → || 继续下一分支。
    expect(x.getString('//a[@id="none"]/text() || //b/text()'), 'B');
    expect(x.getString('//span[@id="ws"]/text() || //b/text()'), 'B');
    // && 合并跳过空段，不额外插入空行。
    expect(x.getString('//a[@id="none"]/text() && //b/text()'), 'B');
    expect(x.getString('//span[@id="ws"]/text() && //b/text()'), 'B');
    // 非空段照常拼接 / 短路。
    expect(x.getString('//a[@id="one"]/text() && //b/text()'), 'A\nB');
    expect(x.getString('//a[@id="one"]/text() || //b/text()'), 'A');
    // 没有文本子节点的空元素，`/text()` 不产出节点（真 jar 实测 size=0）。
    expect(x.getStringList('//a[@id="none"]/text()'), isEmpty);
    // 列表版行为不变：空白文本节点折叠成空串仍保留占位（供 %% 对齐与 $N）。
    expect(x.getStringList('//span[@id="ws"]/text()'), ['']);
    // 元素节点按 Legado 是 outerHtml 字符串化：空元素也是非空串，|| 不回落。
    expect(x.getString('//a[@id="none"] || //b'), '<a id="none"></a>');
    expect(x.getStringList('//a[@id="none"]'), ['<a id="none"></a>']);
  });

  test('元素列表输入（链式规则）', () {
    final a = AnalyzeByXPath(_html);
    final nodes = a.getElements('//li');
    expect(nodes.length, 3);
    final chained = AnalyzeByXPath(nodes);
    expect(chained.getStringList('//a/@href'), ['/a1', '/a2', '/a3']);
  });

  test('ends-with 走后置过滤；完全无法求值的谓词按失败返回空', () {
    final a = AnalyzeByXPath(_html);
    // 引擎（xpath_selector）只实现 contains / starts-with，ends-with 必须由
    // 后置过滤拿到正确结果，而不是被丢弃后退化成全量命中。
    expect(a.getStringList('//li[ends-with(@class,"x")]/a/@href'), ['/a3']);
    // 两者都不支持的谓词：空结果（可察觉），不是三个 li 全量进宫。
    expect(a.getStringList('//li[matches(@class,"x")]/a/@href'), isEmpty);
  });
}
