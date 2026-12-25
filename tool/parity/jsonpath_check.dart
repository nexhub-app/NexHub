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

  // ── §98 过滤器补齐：路径对路径 / in-nin / 正则 / 括号分组 / 转义引号 ──
  const pair = '{"items":[{"a":1,"b":1},{"a":1,"b":2},{"a":"x","b":"x"}]}';
  _eq('@.a==@.b 路径对路径', list(pair, r'$.items[?(@.a==@.b)].a'), '1,x');
  _eq('@.a!=@.b', list(pair, r'$.items[?(@.a!=@.b)].b'), '2');
  _eq(
      '@.a>@.b 数值',
      list('{"items":[{"a":2,"b":1},{"a":1,"b":2}]}',
          r'$.items[?(@.a>@.b)].a'),
      '2');

  const kinds = '{"items":[{"t":"x"},{"t":"y"},{"t":"z"}]}';
  _eq('in 列表', list(kinds, r"$.items[?(@.t in ['x','z'])].t"), 'x,z');
  _eq('nin 列表', list(kinds, r"$.items[?(@.t nin ['x','z'])].t"), 'y');
  _eq(
      'in 数值列表',
      list('{"items":[{"n":1},{"n":2},{"n":3}]}',
          r'$.items[?(@.n in [1,3])].n'),
      '1,3');
  _eq('nin 把缺失当 null 排除', list(items, r'$.items[?(@.a nin [1])].b'), '2');
  _eq('字段名含 in 不被误切',
      list('{"items":[{"in":"x"},{"in":"y"}]}', r"$.items[?(@.in=='x')].in"),
      'x');

  const texts = '{"items":[{"name":"Abc-1"},{"name":"def"},{"name":"ab"}]}';
  _eq('=~ 整串匹配（默认区分大小写）',
      list(texts, r'$.items[?(@.name =~ /Abc-./)].name'), 'Abc-1');
  _eq('=~ i 忽略大小写',
      list(texts, r'$.items[?(@.name =~ /abc-./i)].name'), 'Abc-1');
  _eq('=~ 不自动子串命中', list(texts, r'$.items[?(@.name =~ /b/)].name'), '');
  _eq('=~ 点号通配',
      list(texts, r'$.items[?(@.name =~ /.*b.*/)].name'), 'Abc-1,ab');
  _eq('!~ 取反', list(texts, r'$.items[?(@.name !~ /.*b.*/)].name'), 'def');
  _eq(
      '正则内 > 不被当操作符',
      list('{"items":[{"v":"a>b"},{"v":"ab"}]}', r'$.items[?(@.v =~ /a>b/)].v'),
      'a>b');
  _eq(
      '含 ] 的正则不截断过滤器',
      list('{"items":[{"v":"a]b"},{"v":"ab"}]}', r'$.items[?(@.v =~ /a\]b/)].v'),
      'a]b');
  _eq(
      '正则内的 && 不切分',
      list('{"items":[{"v":"a&&b"},{"v":"ab"}]}',
          r'$.items[?(@.v =~ /a&&b/)].v'),
      'a&&b');

  const grp =
      '{"items":[{"n":1,"t":"x"},{"n":2,"t":"y"},{"n":3,"t":"x"},{"n":4,"t":"z"}]}';
  _eq('括号分组 && 包 ||',
      list(grp, r"$.items[?((@.n==1 || @.n==3) && @.t=='x')].n"), '1,3');
  _eq('分组作为 || 的一项',
      list(grp, r'$.items[?((@.n==2) || (@.n==3))].n'), '2,3');
  _eq('?(...) 后接 && 组',
      list(grp, r"$.items[?(@.n>=2) && (@.t=='y')].n"), '2');
  _eq('!(...) 组内组合',
      list(grp, r"$.items[?(!(@.n==2 || @.t=='x'))].n"), '4');

  _eq(
      '字面量转义引号',
      list('{"items":[{"t":"Bob\'s"},{"t":"x"}]}',
          r"$.items[?(@.t=='Bob\'s')].t"),
      "Bob's");
  _eq('键名转义', one('{"a\'b":7}', r"$['a\'b']"), '7');
  _eq('键名转义（并集）', list('{"a\'b":7,"c":8}', r"$['a\'b','c']"), '7,8');

  // ── §106.3.6 对象/数组按 JsonSmart 紧凑 JSON 文本化 ──
  const objDoc = '{"a":1,"meta":{"k":"v","n":2},'
      '"arr":[1,"x",{"z":true},null]}';
  _eq('根对象文本化', one(objDoc, r'$'), '{"a":1,"meta":{"k":"v","n":2},'
      '"arr":[1,"x",{"z":true},null]}');
  _eq('嵌套对象文本化', one(objDoc, r'$.meta'), '{"k":"v","n":2}');
  _eq('getString 列表元素逐个 JSON 化并换行拼接',
      one(objDoc, r'$.arr[*]'), '1\nx\n{"z":true}\nnull');
  _eq('getStringList 列表逐项（对象元素为紧凑 JSON）',
      list(objDoc, r'$.arr[*]'), '1,x,{"z":true},null');
  _eq('getStringList 对象元素为紧凑 JSON',
      AnalyzeByJson(objDoc).getStringList(r'$.arr'), ['1', 'x', '{"z":true}', 'null']);
  _eq('getStringList 单对象为紧凑 JSON',
      AnalyzeByJson(objDoc).getStringList(r'$.meta'), ['{"k":"v","n":2}']);
  _eq('getObject 仍返回原始对象', AnalyzeByJson(objDoc).getObject(r'$.meta')?['k'], 'v');

  // ── §100 内嵌占位回调为完整 getString / 存在性只看「是否缺失」──
  _eq('内嵌占位嵌套：基准按替换后的文本返回',
      one('{"k":"list","meta":{"list":{"a":"x"}}}', r'{$.meta.{$.k}.a}'),
      r'$.meta.list.a');
  _eq('存在性：空串 / 显式 null / 0 都算存在，缺键不算',
      jsonEncode(AnalyzeByJson(
          '{"l":[{"v":""},{"v":null},{"v":0},{"x":1}]}').getList(r'$.l[?(@.v)].v')),
      '["",null,0]');
  // 单花括号顶层的 ||/&& 在基准先被 RuleAnalyzer.splitRule 切开（`{` 不是
  // 平衡组），两边都取不到；回落写法是规则层的双花括号 `{{$.a||$.b}}`。
  _eq('单花括号顶层 || 被外层切分（与基准一致）',
      one('{"a":1,"b":2}', r'{$.a.missing||$.b}'), '');

  print('cases=$_total fail=$_fail');
}
