// Java→Dart 正则兼容层的独立校验脚本（无需 Flutter，直接 dart 运行）：
//   E:/flutter/bin/cache/dart-sdk/bin/dart.exe tool/regex_check.dart
// 纯 dart:core/dart:io，不依赖包解析。
import 'dart:io' show exitCode;

import '../lib/features/shuyuan/analyze/regex_compat.dart';

void main() {
  var failed = 0;
  var total = 0;

  void eq(
    String input,
    String expectPattern, {
    bool cs = true,
    bool da = false,
    bool ml = false,
  }) {
    total++;
    final r = RegexCompat.translate(input);
    final pass = r.pattern == expectPattern &&
        r.caseSensitive == cs &&
        r.dotAll == da &&
        r.multiLine == ml;
    if (!pass) failed++;
    print('${pass ? "OK  " : "FAIL"} $input');
    if (!pass) {
      print('      got  pattern=${r.pattern} cs=${r.caseSensitive} '
          'da=${r.dotAll} ml=${r.multiLine}');
      print('      want pattern=$expectPattern cs=$cs da=$da ml=$ml');
    }
  }

  void throwsUnsupported(String input) {
    total++;
    var threw = false;
    try {
      RegexCompat.translate(input);
    } on RegexCompatUnsupportedException {
      threw = true;
    }
    if (!threw) failed++;
    print('${threw ? "OK  " : "FAIL"} 显式不支持 $input');
  }

  // 内联标志（仅开头）
  eq(r'(?i)笔奇部', '笔奇部', cs: false);
  eq(r'(?s)a.*b', 'a.*b', da: true);
  eq(r'(?im)x', 'x', cs: false, ml: true);
  // `x` 触发按作用域展开（§158）：`i` 也随之内联展开，`s`/`m` 作用域内展开
  eq(r'(?ismxu)y', r'[\u0059\u0079]');
  // 中途 / 作用域标志：i 展开成 ASCII 大小写类，s 展开成 [\s\S]
  eq(r'abc(?i)def', 'abc[dD][eE][fF]');
  eq(r'a(?i:bc)d', 'a(?:[bB][cC])d');
  eq(r'x(?s).y', r'x[\s\S]y');
  eq(r'(?i)abc(?-i)DEF', '[aA][bB][cC]DEF');
  // 仅开头 (?i) 时维持全局 Unicode 折叠（有意超集，不展开）
  eq(r'(?i)[a-z]+', '[a-z]+', cs: false);
  eq(r'(?s)a.b(?-s)c.d', r'a[\s\S]bc.d');
  // m / d / u / U：m 展开行终止符断言，d 让 `.` 只排除 \n，u/U 只影响 Unicode 语义
  eq(r'a(?m)b', 'ab'); // 片段内没有锚点，m 无文本影响
  eq(r'(?m)^a$', r'^a$', ml: true); // 仅开头标志：走全局多行
  eq(r'(?md)^a$', r'(?:^|(?<=\n))a(?=\n|$)'); // UNIX_LINES 只认 \n
  eq(r'(?d).', r'[^\n]'); // 开头 (?d) 也需要展开
  eq(r'a(?U)b', 'ab'); // U 是 UNICODE_CHARACTER_CLASS，没有转义时文本不变
  eq(r'a(?u)b', 'ab'); // u 是 UNICODE_CASE，只影响 i 的折叠
  eq(r'a(?u)\w', r'a\w'); // u 单用不改 \w 口径
  eq(r'(?<name>x)', r'(?<name>x)'); // 命名分组不是标志，不误吞

  // \Q...\E
  eq(r'\Qa+b(c)\E', r'a\+b\(c\)');
  eq(r'\Q1.5\E-\Q2\E', r'1\.5-2'); // - 在类外不是特殊字符，不转义
  eq(r'x\Q[\E', r'x\[');

  // 占有量词 → 断言等价式（不回溯）
  eq(r'[0-9]++', r'[0-9]+(?![0-9])');
  eq(r'\}++', r'\}+(?!\})');
  eq(r'a*+', 'a*(?!a)');
  eq(r'(a)?+', '(?:(a)|(?!(?:a)))');
  eq(r'a{2,3}++', 'a{2,3}++'); // 有上界无法忠实表达：原样保留
  eq(r'a+b', 'a+b'); // 普通 + 不受影响

  // 原子分组
  eq(r'(?>ab)c', '(?:ab)c');

  // \p{In…} / \p{Is…}：单个块 → 单字符类，量词作用在整类上
  eq(r'[\p{InCJKUnifiedIdeographs}]', r'[\u4e00-\u9fff]');
  eq(r'\p{InHiragana}+', r'[\u3040-\u309f]+');
  eq(r'\p{InCJKUnifiedIdeographs}+', r'[\u4e00-\u9fff]+');
  // 字符类首 `]` 是字面成员，属性仍在类内展开（Dart 需写成 `\]`）
  eq(r'[]\p{InCJKUnifiedIdeographs}]+', r'[\]\u4e00-\u9fff]+');
  // 属性先展开、占有量词后翻译：`*+` 必须作用在整类而不是末尾 `}`
  eq(r'\p{InHiragana}*+}', r'[\u3040-\u309f]*(?![\u3040-\u309f])}');

  // (?x) COMMENTS：忽略空白与 # 注释，字符类与转义空格保留
  eq('(?x) a b # 注释\n c', 'abc');
  // Java COMMENTS 在字符类内同样忽略未转义空白（§164 R50-09）
  eq(r'(?x)[a b]', r'[ab]');
  eq(r'(?x)a\ b', r'a\ b');

  // §164 R50-07：非 MULTILINE `$` 在输入末尾或最后一个行终止符之前
  eq(r'abc$', r'abc(?=(?:\r\n|[\r\n\u0085\u2028\u2029])?(?![\s\S]))');
  eq(r'(?m)abc$', r'abc$', ml: true);
  eq(r'(?-m:abc$)',
      r'(?:abc(?=(?:\r\n|[\r\n\u0085\u2028\u2029])?(?![\s\S])))');
  // §164 R50-08：Java 专有转义
  eq(r'\Aab', r'(?<![\s\S])ab');
  eq(r'abc\z', r'abc(?![\s\S])');
  eq(r'abc\Z', r'abc(?=(?:\r\n|[\r\n\u0085\u2028\u2029])?(?![\s\S]))');
  eq(r'a\Rb', r'a(?:\r\n|[\n\x0B\f\r\u0085\u2028\u2029])b');
  eq(r'\x{41}', r'\u{41}');
  eq(r'[\x{41}-\x{43}]', r'[\u{41}-\u{43}]');
  throwsUnsupported(r'\G');
  throwsUnsupported(r'[\R]');
  // §164 R50-09：COMMENTS 类内空白 / 注释
  eq('(?x)[a#c\n b]', r'[ab]');
  throwsUnsupported('(?x)[ ]');
  // §164 R50-10：字符类首 `]`、类内 `\Q` 的 `-`、转义写成的字母折叠
  eq(r'[]a]', r'[\]a]');
  eq(r'[^]a]', r'[^\]a]');
  eq(r'[\Qa-z\E]', r'[a\-z]');
  eq(r'(?i:\x41)', r'(?:[aA])');
  eq(r'(?i:[\x41])', r'(?:[aA])');

  // u / U 是码点语义标志：无受影响转义时文本不变，但按码点模式编译
  eq(r'(?u)abc', 'abc');
  eq(r'(?U)abc', 'abc');

  // 可空单元的占有量词：无法用断言等價，显式失败（旧的断言式会永不命中）
  throwsUnsupported(r'(?:a?)*+');
  throwsUnsupported(r'(?:a|)*+');
  eq(r'(?:ab)*+', r'(?:ab)*(?!(?:ab))');

  // 无法翻译 / 未收录属性：显式失败（不再静默留下 `\p` → 字面 p）
  eq(r'(a)\1', r'(a)\1');
  throwsUnsupported(r'\p{Unknown}');
  throwsUnsupported(r'\p{IsGraphemeLink}'); // Dart 没有 Grapheme_Link
  throwsUnsupported(r'(?U)\p{IsBogusProperty}');

  // 通用类别 / 二元属性：交给 Dart 原生属性类原样下发（`Is` 前缀去掉、名字
  // 换成 Dart 口径；`Titlecase`/`Digit` 在 Dart 侧没有，映射成 Lt/Nd）
  eq(r'\p{L}', r'\p{L}');
  eq(r'[\p{Lu}]', r'[\p{Lu}]');
  eq(r'\p{IsAlphabetic}+', r'\p{Alphabetic}+');
  eq(r'\P{IsLetter}', r'\P{L}');
  eq(r'\p{IsWhite_Space}', r'\p{White_Space}');
  eq(r'\p{IsTitlecase}', r'\p{Lt}');
  eq(r'\p{IsDigit}', r'\p{Nd}');
  throwsUnsupported(r'\p{IsAny}'); // 未收录（Java 也没有 Any）：保持失败

  // Java POSIX 字符类：US-ASCII 口径（Java 的 `\p{Alpha}` 只认 A-Za-z，
  // 不是同名 Unicode 属性；裸名优先按 POSIX 解释）
  eq(r'\p{Alpha}', r'[\u0041-\u005a\u0061-\u007a]');
  eq(r'\p{Lower}', r'[\u0061-\u007a]');
  eq(r'\p{XDigit}', r'[\u0030-\u0039\u0041-\u0046\u0061-\u0066]');
  eq(r'[\p{Alpha}\p{Digit}]',
      r'[\u0041-\u005a\u0061-\u007a\u0030-\u0039]');
  eq(r'\p{Space}', r'[\u0009-\u000d\u0020]');
  eq(r'\p{Blank}', r'[\u0009\u0020]');
  eq(r'\P{Lower}', r'[^\u0061-\u007a]');

  // 功能验证：翻译后真的能编译并匹配（every：样例全部应命中）
  final cases = <String, List<String>>{
    r'(?i)笔奇部': ['笔奇部', '笔奇部ABC'],
    r'[\p{InCJKUnifiedIdeographs}]+': ['中文abc', '你好'],
    r'\Q1.5\E': ['1.5'],
    r'[0-9]++': ['123', 'abc456'],
  };
  for (final e in cases.entries) {
    total++;
    final r = RegexCompat.translate(e.key);
    final re = RegExp(
      r.pattern,
      caseSensitive: r.caseSensitive,
      dotAll: r.dotAll,
      multiLine: r.multiLine,
    );
    final pass = e.value.every((s) => re.hasMatch(s));
    if (!pass) failed++;
    print('${pass ? "OK  " : "FAIL"} 编译+匹配 ${e.key}');
  }

  // Han 覆盖：基本区、扩展 A、扩展 B（补充平面）、兼容区都命中，拉丁不命中。
  total++;
  final han = RegexCompat.translate(r'\p{IsHan}');
  final hanRe = RegExp(han.pattern);
  final hanSamples = <String>[
    '中', '\u9fff', '\u3400', '\u{20000}', '\u{2A700}', '\uF900',
  ];
  final hanPass = hanSamples.every(hanRe.hasMatch) && !hanRe.hasMatch('a');
  if (!hanPass) failed++;
  print('${hanPass ? "OK  " : "FAIL"} Han 覆盖（含扩展区/补充平面）');

  // 量词必须作用在整个属性类上：`\p{Han}+` 吃满两个汉字而不是只匹配末字。
  total++;
  final m = RegExp(RegexCompat.translate(r'\p{IsHan}+').pattern)
      .firstMatch('中文');
  final quantPass = m?.group(0) == '中文';
  if (!quantPass) failed++;
  print('${quantPass ? "OK  " : "FAIL"} 属性类量词作用域');

  // u / U 的码点语义：Unicode 词类、\P 补集、非 ASCII 大小写折叠
  RegExp uni(String pat) {
    final r = RegexCompat.translate(pat);
    return RegExp(r.pattern,
        caseSensitive: r.caseSensitive, unicode: r.unicode);
  }

  void check(String label, bool cond) {
    total++;
    if (!cond) failed++;
    print('${cond ? "OK  " : "FAIL"} $label');
  }

  check(r'(?U)\w 认变音字母', uni(r'(?U)\w').hasMatch('ä'));
  check(r'(?U)\w 不认 emoji', !uni(r'(?U)\w').hasMatch('\u{1F600}'));
  check(r'(?U)\d 认非 ASCII 数字', uni(r'(?U)\d').hasMatch('\u0663'));
  check(r'(?U)\s 认不换行空格', uni(r'(?U)\s').hasMatch('\u00A0'));
  check(r'(?U)\W 是词集合补类', uni(r'(?U)\W').hasMatch('·'));
  check(r'(?U)\b 按 Unicode 词字符', !uni(r'(?U)\bä').hasMatch('aä'));
  check(r'(?U)[\w] 类内同样生效', uni(r'(?U)[\w]').hasMatch('ä'));
  check(r'\P{IsHan} 是补集',
      uni(r'\P{IsHan}').hasMatch('a') && !uni(r'\P{IsHan}').hasMatch('汉'));
  check(r'\P 补充平面按码点', uni(r'\P{IsHan}').firstMatch('\u{1F600}')?.end == 2);
  check(r'(?iU) 折叠非 ASCII 字母', uni(r'(?iU)ä').hasMatch('Ä'));
  check(r'(?iU) 折叠 sigma', uni(r'(?iU)σ').hasMatch('ς'));
  check(r'(?u) 不改 \w 口径', !uni(r'(?u)\w').hasMatch('ä'));

  // 通用类别：Dart 原生属性类，码点语义；`\p{L}` 不认数字，`\p{Lu}` 只认大写
  final l = uni(r'\p{L}');
  check(r'\p{L} 认汉字/拉丁，不认数字',
      l.hasMatch('汉') && l.hasMatch('a') && !l.hasMatch('1'));
  check(r'\p{Lu} 只认大写', uni(r'\p{Lu}').hasMatch('A') &&
      !uni(r'\p{Lu}').hasMatch('a'));
  check(r'\p{IsAlphabetic} 同一集合', uni(r'\p{IsAlphabetic}').hasMatch('ä'));
  check(r'\p{IsDigit} = \p{Nd}', uni(r'\p{IsDigit}').hasMatch('\u0663'));
  // 补充平面：Dart 的属性类在码点模式下 1 个码点算 1 个成员
  check(r'\p{Lu} 吃补充平面大写字母',
      uni(r'\p{Lu}').firstMatch('\u{10400}')?.end == 2);

  // POSIX 口径是 US-ASCII：`\p{Alpha}` 不认变音字母，与 `\p{IsAlphabetic}` 不同
  check(r'\p{Alpha} 不认 ä', !uni(r'\p{Alpha}').hasMatch('ä'));
  check(r'\p{IsAlphabetic} 认 ä', uni(r'\p{IsAlphabetic}').hasMatch('ä'));

  // 类内 `\W` 与其它成员混用：并集 / 前瞻约束两种改写
  final mix = uni(r'(?U)[a\W]');
  check(r'(?U)[a\W] 认 a 和标点，不认 ä',
      mix.hasMatch('a') && mix.hasMatch('·') && !mix.hasMatch('ä'));
  final mixNeg = uni(r'(?U)[^a\W]');
  check(r'(?U)[^a\W] = 词字符且非 a',
      mixNeg.hasMatch('ä') && !mixNeg.hasMatch('a') && !mixNeg.hasMatch('·'));
  final abc = uni(r'(?U)[\w\W]');
  check(r'(?U)[\w\W] 匹配任意字符', abc.hasMatch('a') && abc.hasMatch('·'));

  // 非 ASCII 区间的大小写折叠：`[ä-ö]` 在 (?iU) 下要认 Ä/Ö
  final range = uni(r'(?iU)[\u00E4-\u00F6]');
  check(r'(?iU)[ä-ö] 认 Ä', range.hasMatch('Ä'));
  check(r'(?iU)[ä-ö] 认 Ö', range.hasMatch('Ö'));
  check(r'(?iU)[ä-ö] 不认 ü', !range.hasMatch('ü'));

  // 占有量词单元：`\p{Nd}*+` 曾把 `\p` 当单元产出非法模式
  final poss = uni(r'(?U)\d*+');
  check(r'(?U)\d*+ 可编译且贪婪吃满',
      poss.firstMatch('123abc')?.group(0) == '123');

  print(failed == 0 ? 'ALL PASS ($total)' : 'FAILED $failed/$total');
  if (failed > 0) exitCode = 1;
}
