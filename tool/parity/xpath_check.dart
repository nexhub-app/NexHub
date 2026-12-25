/// XPath 取值断言（审计 §102.3.1）：直接用真实 `AnalyzeByXPath` 跑，不依赖
/// Flutter，`dart tool/parity/xpath_check.dart` 即可复跑。
///
/// 期望值取 legado `AnalyzeByXPath.getString` 的字符串口径：多段 `&&`/`||`
/// 按「递归 getString 的字符串非空」判定回落/跳过，列表版 `getStringList`
/// 仍保留空值占位。
library;

// 校验脚本按设计直接 print 结果。
// ignore_for_file: avoid_print

import 'package:nexhub/features/shuyuan/analyze/analyze_xpath.dart';

int _total = 0;
int _fail = 0;

void _eq(String name, Object? got, Object? want) {
  _total++;
  if (got != want) {
    _fail++;
    print('FAIL $name\n  got =$got\n  want=$want');
  }
}

void main() {
  const doc = '<div><a id="none"></a><span id="ws">   </span>'
      '<a id="one">A</a><b>B</b><i>C</i></div>';
  final x = AnalyzeByXPath(doc);

  // 多段 ||：空文本段（空元素 / 纯空白文本节点）不算命中，继续回落。
  _eq('空元素 || 回落下一分支', x.getString('//a[@id="none"] || //b'), 'B');
  _eq('空白文本 || 回落下一分支',
      x.getString('//span[@id="ws"]/text() || //b'), 'B');
  _eq('非空段 || 短路', x.getString('//a[@id="one"] || //b'), 'A');
  _eq('首段缺节点 || 回落', x.getString('//nope || //i'), 'C');

  // 多段 &&：空文本段跳过，不插入空行。
  _eq('空元素 && 不产生空行', x.getString('//a[@id="none"] && //b'), 'B');
  _eq('空白文本 && 不产生空行',
      x.getString('//span[@id="ws"]/text() && //b'), 'B');
  _eq('非空段 && 换行拼接', x.getString('//a[@id="one"] && //b'), 'A\nB');
  _eq('三段 && 跳过中间空段',
      x.getString('//a[@id="one"] && //a[@id="none"] && //i'), 'A\nC');

  // 列表版口径不变：空值占位保留（供 %% 对齐与 $N）。
  _eq('getStringList 保留空串占位',
      x.getStringList('//a[@id="none"]').length, 1);
  _eq('getStringList 多值不吞空',
      x.getStringList('//span[@id="ws"]/text()').length, 1);
  _eq('getStringList && 仍保留空项',
      x.getStringList('//a[@id="none"] && //b').join(','), ',B');

  // 单段回归。
  const html = '<ul><li class="item"><a href="/a1">标题一</a></li>'
      '<li class="item"><a href="/a2">标题二</a></li></ul>';
  final y = AnalyzeByXPath(html);
  _eq('单段元素文本', y.getString('//li[2]/a/text()'), '标题二');
  _eq('单段属性列表', y.getStringList('//li/a/@href').join(','), '/a1,/a2');
  _eq('并集 | 不被当成 ||',
      y.getStringList('//li[1]/a/@href | //li[2]/a/@href').join(','), '/a1,/a2');
  _eq('%% 交错（列表）',
      y.getStringList('//li[1]/a/@href %% //li[2]/a/@href').join(','),
      '/a1,/a2');

  print('cases=$_total fail=$_fail');
}
