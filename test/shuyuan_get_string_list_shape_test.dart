/// `AnalyzeRule.getStringList` 的列表形态（审计 §104.3.2）：
/// JSON / XPath / Default 分支直接取解析器的 getStringList——空命中是空
/// 列表（不再是 `[""]`），单项内换行不会被外层再拆成多项。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/analyze_rule.dart';

void main() {
  test('JSON 模式：空命中返回空列表，正常命中照常', () {
    final ar = AnalyzeRule()..setContent('{"a":{"b":1},"list":[1,2]}');
    expect(ar.getStringList(r'$.missing'), isEmpty);
    expect(ar.getStringList(r'$.list[*]'), ['1', '2']);
  });

  test('XPath 模式：空命中返回空列表', () {
    final ar = AnalyzeRule()..setContent('<div><p>x</p><p>y</p></div>');
    expect(ar.getStringList(r'@XPath://nope'), isEmpty);
    expect(ar.getStringList(r'@XPath://p/text()'), ['x', 'y']);
  });

  test('Default 模式：空命中返回空列表（不再得到 [""]）', () {
    final ar = AnalyzeRule()..setContent('<div><p class="t">x</p></div>');
    expect(ar.getStringList('.missing@text'), isEmpty);
    expect(ar.getStringList('.t@text'), ['x']);
  });

  test('Default 模式：单项内容含换行不再被拆成多项', () {
    final ar = AnalyzeRule()..setContent('<pre id="p">a\nb</pre>');
    expect(ar.getStringList('#p@html'), ['<pre id="p">a\nb</pre>']);
  });

  test('JS 返回字符串仍按换行拆项（基准口径不变）', () {
    final ar = AnalyzeRule()..setContent('<div>x</div>');
    expect(ar.getStringList("@js:'a\\nb'"), ['a', 'b']);
  });

  test('getStringList(isUrl:true) 先绝对化再过滤空项（审计 §107.3.1）', () {
    final ar = AnalyzeRule()
      ..setContent('<a href="a">x</a><a href="javascript:void(0)">y</a>'
          '<a href="a">z</a>')
      ..setBaseUrl('http://h.test/dir/')
      ..setRedirectUrl('http://h.test/dir/');
    // javascript: 绝对化后为空串应丢弃；重复项绝对化后保序去重。
    expect(ar.getStringList('a@href', isUrl: true),
        ['http://h.test/dir/a']);
  });
}
