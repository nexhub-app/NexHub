/// JSONPath 取值口径断言（审计 §91）：直接用真实 `AnalyzeByJson` 跑，
/// 不依赖 Flutter，`dart tool/parity/jsonpath_check.dart` 即可复跑。
///
/// 期望值取 jayway JsonPath 在书源常用子集上的语义：显式 null 可被
/// `== null` 命中、反向切片从尾到头、过滤器里的操作符不被字符串字面量截胡。
library;

// 校验脚本按设计直接 print 结果。
// ignore_for_file: avoid_print

import 'dart:convert';

import 'package:nexhub/features/shuyuan/analyze/analyze_json.dart';

int _total = 0;
int _fail = 0;

void _eq(String name, Object? got, Object? want) {
  _total++;
  final a = jsonEncode(got);
  final b = jsonEncode(want);
  if (a != b) {
    _fail++;
    print('FAIL $name\n  got =$a\n  want=$b');
  }
}

void main() {
  String list(String json, String rule) =>
      AnalyzeByJson(json).getStringList(rule).join(',');
  String one(String json, String rule) => AnalyzeByJson(json).getString(rule);

  const items = '{"items":[{"a":null},{"a":1},{"b":2}]}';
  _eq('filter == null 命中显式 null', list(items, r'$.items[?(@.a==null)].a'),
      'null');
  _eq('filter != null 跳过显式 null', list(items, r'$.items[?(@.a!=null)].a'),
      '1');
  _eq(
      '缺键按 null 参与比较（jayway）',
      AnalyzeByJson(items).getStringList(r'$.items[?(@.a==null)]').length,
      2);

  const nums = '{"n":[1,2,3,4,5]}';
  _eq('反向切片全量', list(nums, r'$.n[::-1]'), '5,4,3,2,1');
  _eq('反向切片区间', list(nums, r'$.n[3:0:-1]'), '4,3,2');
  _eq('正向切片不变', list(nums, r'$.n[1:3]'), '2,3');
  _eq('正向尾负索引', list(nums, r'$.n[0:-1]'), '1,2,3,4');

  const tags = '{"items":[{"tag":"a==b"},{"tag":"x"},{"tag":"c!=d"}]}';
  _eq('字面量含 == 不被截胡',
      list(tags, r"$.items[?(@.tag!='a==b')].tag"), 'x,c!=d');
  _eq('字面量含 != 的等值',
      list(tags, r"$.items[?(@.tag=='c!=d')].tag"), 'c!=d');

  // 既有语义回归（不得被本轮改动带偏）。
  _eq('定路径标量', one('{"a":{"b":7}}', r'$.a.b'), '7');
  _eq('通配后取字段', list('{"rows":[{"n":1},{"n":2}]}', r'$.rows[*].n'), '1,2');
  _eq('深度扫描', list('{"a":{"x":1},"b":[{"x":2}]}', r'$..x'), '1,2');
  _eq('并集保序', list('{"a":1,"b":2}', r"$['b','a']"), '2,1');
  _eq('负索引', one(nums, r'$.n[-1]'), '5');
  _eq('函数 length', one(nums, r'$.n.length()'), '5');
  _eq('数字键作用数组', one('{"a":[9,8]}', r'$.a.0'), '9');

  // 过滤器组合与函数聚合。
  const rows = '{"items":[{"n":1,"tag":"x"},{"n":3,"tag":"x"},{"n":3,"tag":"y"}]}';
  _eq('数值比较', list(rows, r'$.items[?(@.n>2)].n'), '3,3');
  _eq('&& 组合', list(rows, r"$.items[?(@.n>=2 && @.tag=='x')].n"), '3');
  _eq('|| 组合', list(rows, r'$.items[?(@.n==1 || @.n==3)].n'), '1,3,3');
  _eq('步长切片', list(nums, r'$.n[0:5:2]'), '1,3,5');
  _eq('函数 sum', one(nums, r'$.n.sum()'), '15');
  _eq('函数 max', one(nums, r'$.n.max()'), '5');

  // 标量/显式 null/内嵌占位的既有口径。
  _eq('getList 对标量落空', AnalyzeByJson('{"a":1}').getList(r'$.a').length, 0);
  _eq('显式 null 文本化', one('{"a":null}', r'$.a'), 'null');
  _eq('内嵌 {} 占位替换', one('{"a":{"b":7}}', r'{$.a.b}'), '7');
  _eq('|| 短路取首个非空', one('{"a":1,"b":2}', r'$.a||$.b'), '1');
  _eq('&& 多段换行合并', one('{"a":1,"b":2}', r'$.a&&$.b'), '1\n2');

  print('cases=$_total fail=$_fail');
}
