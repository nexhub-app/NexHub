/// XPath 规则引擎自检（`dart run tool/xpath_check.dart`）。
///
/// 覆盖谓词、位置、属性、`text()`、并集、顶层函数包装、复合规则与表格补壳；
/// 重点是「引擎不支持谓词」的两条边界（审计 §76.3.1）：
/// - `ends-with(...)` 由后置过滤给出正确结果，不再静默全量命中；
/// - 完全无法求值的谓词按失败返回空，而不是把节点全量放行。
library;

import 'package:nexhub/features/shuyuan/analyze/analyze_xpath.dart';

const String _html = '''
<html><body>
<div id="list" class="box"><ul>
<li class="item"><a href="/a1">标题一</a></li>
<li class="item"><a href="/a2">标题二</a></li>
<li class="item x"><a href="/a3">标题三</a></li>
</ul></div>
<p class="intro">  简介
<i>斜体</i>  尾部 </p>
</body></html>''';

int _fail = 0;
int _total = 0;

void eq(String name, Object? got, Object? want) {
  _total++;
  final g = got is List ? got.join('|') : '$got';
  final w = want is List ? want.join('|') : '$want';
  if (g != w) {
    _fail++;
    print('FAIL $name\n  got =$g\n  want=$w');
  }
}

int main() {
  final a = AnalyzeByXPath(_html);

  eq('属性批量', a.getStringList('//div[@id="list"]//li/a/@href'),
      ['/a1', '/a2', '/a3']);
  eq('位置索引', a.getString('//li[2]/a/text()'), '标题二');
  eq('contains', a.getStringList('//li[contains(@class,"x")]/a/@href'),
      ['/a3']);
  eq('starts-with',
      a.getStringList('//li[starts-with(@class,"item")]/a/@href'),
      ['/a1', '/a2', '/a3']);
  eq('position()=n', a.getString('//li[position()=2]/a/text()'), '标题二');
  eq('last()', a.getStringList('//li[last()]/a/@href'), ['/a3']);
  eq('裸属性降级', a.getStringList('//li/a[@href]/@href'),
      ['/a1', '/a2', '/a3']);
  eq('子元素谓词', a.getStringList('//li[a]/a/@href'),
      ['/a1', '/a2', '/a3']);
  eq('and 混合',
      a.getStringList('//li[contains(@class,"item") and @class]/a/@href'),
      ['/a1', '/a2', '/a3']);
  eq('并集', a.getStringList('//li[1]/a/@href | //p/text()'),
      ['/a1', '简介 斜体 尾部']);
  eq('normalize-space', a.getString('normalize-space(//p/text())'),
      '简介 斜体 尾部');
  eq('复合 &&', a.getString('//li[1]/a/text() && //li[2]/a/text()'),
      '标题一\n标题二');

  // §76.3.1：ends-with 走后置过滤。
  eq('ends-with 后置过滤',
      a.getStringList('//li[ends-with(@class,"x")]/a/@href'), ['/a3']);
  // §76.3.1：完全无法求值的谓词 → 空（不是全量）。
  eq('不可求值谓词返回空',
      a.getStringList('//li[matches(@class,"x")]/a/@href'), <String>[]);

  // 表格片段补壳。
  final td = AnalyzeByXPath(
      '<td><a href="/c1">章节一</a></td><td><a href="/c2">章节二</a></td>');
  eq('td 补壳', td.getStringList('//td/a/@href'), ['/c1', '/c2']);

  print(_fail == 0 ? 'ALL PASS ($_total)' : 'FAILURES: $_fail / $_total');
  return _fail == 0 ? 0 : 1;
}
