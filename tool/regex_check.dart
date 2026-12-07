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
  eq(r'(?ismxu)y', 'y', cs: false, da: true, ml: true);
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
  eq(r'a(?U)b', 'ab'); // U 只影响非 ASCII 折叠
  eq(r'a(?u)b', 'ab'); // u 无受影响的转义时无差异
  throwsUnsupported(r'a(?u)\w');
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
  eq(r'(?x)[a b]', r'[a b]');
  eq(r'(?x)a\ b', r'a\ b');

  // (?u) UNICODE_CHARACTER_CLASS：无受影响转义时无差异，出现 \w/\d/\s/\b 显式拒绝
  eq(r'(?u)abc', 'abc');
  throwsUnsupported(r'(?u)\w+');
  throwsUnsupported(r'(?u)a\d');

  // 可空单元的占有量词：无法用断言等價，显式失败（旧的断言式会永不命中）
  throwsUnsupported(r'(?:a?)*+');
  throwsUnsupported(r'(?:a|)*+');
  eq(r'(?:ab)*+', r'(?:ab)*(?!(?:ab))');

  // 无法翻译 / 未收录属性：显式失败（不再静默留下 `\p` → 字面 p）
  eq(r'(a)\1', r'(a)\1');
  throwsUnsupported(r'\p{Unknown}');
  throwsUnsupported(r'\p{IsAlphabetic}');
  throwsUnsupported(r'\P{Han}');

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

  print(failed == 0 ? 'ALL PASS ($total)' : 'FAILED $failed/$total');
  if (failed > 0) exitCode = 1;
}
