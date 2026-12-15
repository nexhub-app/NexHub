/// XPath 规则引擎回归：谓词、位置、属性、text()、并集、顶层函数、
/// `&&`/`||`/`%%` 复合规则、表格片段补壳。对齐 legado AnalyzeByXPath 语义。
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
  test('属性 / text() / 元素文本', () {
    final a = AnalyzeByXPath(_html);
    expect(a.getStringList('//div[@id="list"]//li/a/@href'),
        ['/a1', '/a2', '/a3']);
    expect(a.getString('//li[2]/a/text()'), '标题二');
    expect(a.getString('//li[1]/a'), '标题一');
    expect(a.getStringList('//p[@class="intro"]/text()'), ['简介 斜体 尾部']);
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
    expect(frag.getStringList('//a[not(@href)]'), ['无链接']);
  });

  test('并集 | 与顶层 normalize-space/string', () {
    final a = AnalyzeByXPath(_html);
    expect(
        a.getStringList('//li[1]/a/@href | //p/text()'), ['/a1', '简介 斜体 尾部']);
    expect(a.getString('normalize-space(//p/text())'), '简介 斜体 尾部');
    expect(a.getString('string(//li[3]/a/text())'), '标题三');
  });

  test('绝对路径与属性缺失不误取文本', () {
    final a = AnalyzeByXPath(_html);
    expect(a.getString('//div[@id="list"]/ul/li[1]/a'), '标题一');
    final frag = AnalyzeByXPath(
        '<li><a href="/only">A</a><a>无链接</a></li>');
    expect(frag.getStringList('//li//a/@href'), ['/only']);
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

  test('getString 多段按字符串判空：空文本段 || 回落、&& 不产生空行（审计 §102）', () {
    const d = '<div><a id="none"></a><span id="ws">   </span>'
        '<a id="one">A</a><b>B</b></div>';
    final x = AnalyzeByXPath(d);
    // 元素存在但文本为空：基准 getString 得到空串 → || 继续下一分支。
    expect(x.getString('//a[@id="none"] || //b'), 'B');
    // 空白文本节点裁剪后也是空串，同样回落。
    expect(x.getString('//span[@id="ws"]/text() || //b'), 'B');
    // && 合并跳过空段，不额外插入空行。
    expect(x.getString('//a[@id="none"] && //b'), 'B');
    expect(x.getString('//span[@id="ws"]/text() && //b'), 'B');
    // 非空段照常拼接 / 短路。
    expect(x.getString('//a[@id="one"] && //b'), 'A\nB');
    expect(x.getString('//a[@id="one"] || //b'), 'A');
    // 列表版行为不变：空值占位仍保留（供 %% 对齐与 $N）。
    expect(x.getStringList('//a[@id="none"]'), ['']);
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
