/// Java→Dart 正则兼容层测试。独立向量套件见 tool/regex_check.dart
/// （`dart tool/regex_check.dart` 无需 Flutter 即可运行）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/regex_compat.dart';

void main() {
  group('Java→Dart 正则兼容', () {
    test('开头内联标志提取为构造参数', () {
      final r = RegexCompat.translate(r'(?i)笔奇部');
      expect(r.pattern, '笔奇部');
      expect(r.caseSensitive, isFalse);
    });

    test(r'\Q..\E 转义为字面量', () {
      expect(RegexCompat.translate(r'\Qa+b(c)\E').pattern, r'a\+b\(c\)');
    });

    test('占有量词忠实翻译（断言形态，不新增捕获组）', () {
      expect(RegexCompat.translate(r'[0-9]++').pattern, r'[0-9]+(?![0-9])');
      expect(RegexCompat.translate(r'a*+').pattern, r'a*(?!a)');
      // 捕获组保留原号，断言副本剥捕获。
      expect(RegexCompat.translate(r'(a)?+').pattern, r'(?:(a)|(?!(?:a)))');
      expect(RegexCompat.translate(r'\d*+').pattern, r'\d*(?!\d)');
      expect(RegexCompat.translate(r'a{2,}+').pattern, r'a{2}(?:a)*(?!a)');
      expect(RegexCompat.translate(r'a{2}+').pattern, 'a{2}');
      // 有上界的占有量词无法忠实表达：原样保留（编译期报错走兜底）。
      expect(RegexCompat.translate(r'a{2,5}+').pattern, r'a{2,5}+');
    });

    test('原子组忠实翻译', () {
      // `(?>U*)` ≡ 占有量词。
      expect(RegexCompat.translate(r'(?>a*)').pattern, r'a*(?!a)');
      expect(RegexCompat.translate(r'(?>\d+)b').pattern, r'\d+(?!\d)b');
      expect(RegexCompat.translate(r'(?>a?)b').pattern, r'(?:a|(?!a))b');
      // 内部无量词与分支：等价非捕获组。
      expect(RegexCompat.translate(r'(?>abc)').pattern, '(?:abc)');
      expect(RegexCompat.translate(r'(?>a(b)c)').pattern, '(?:a(b)c)');
      // 顶层分支 / 组后跟量化符：无法忠实表达，原样保留。
      expect(RegexCompat.translate(r'(?>a|b)').pattern, '(?>a|b)');
      expect(RegexCompat.translate(r'(?>a*)+').pattern, '(?>a*)+');
    });

    test('占有语义：不回溯（对拍 Java 行为）', () {
      // Java `a*+a` 在 "aaa" 上失败（占有段不让位）；贪婪降级版会误匹配。
      final possessive =
          RegExp(RegexCompat.translate(r'a*+a').pattern);
      expect(possessive.hasMatch('aaa'), isFalse);
      // 占有与贪婪的可观察差异：`a*+ab` 在 "aaab" 上必须失败——
      // 贪婪 `a*` 会回溯让位后命中（整串），占有不让位。
      expect(RegExp(RegexCompat.translate(r'a*+ab').pattern).hasMatch('aaab'),
          isFalse);
      expect(RegExp(r'a*ab').hasMatch('aaab'), isTrue); // 贪婪对照组
      // 无歧义场景结果与贪婪一致：'b' 前的 a 跑无需让位。
      expect(RegExp(RegexCompat.translate(r'a*+b').pattern).hasMatch('aaab'),
          isTrue);
      // `\d++x`：数字吃满后必须紧跟 x。
      final digits = RegExp(RegexCompat.translate(r'\d++x').pattern);
      expect(digits.hasMatch('123x'), isTrue);
      expect(digits.hasMatch('1234'), isFalse);
      // 捕获组号不变：`((ab)x)*+` 的 $2 仍是 ab（$1 = (ab)x）。
      final m = RegExp(RegexCompat.translate(r'((ab)x)*+y').pattern)
          .firstMatch('abxy');
      expect(m?.group(1), 'abx');
      expect(m?.group(2), 'ab');
      // 原子组 `(?>\d+)x` 对拍。
      final atomic = RegExp(RegexCompat.translate(r'(?>\d+)x').pattern);
      expect(atomic.hasMatch('123x'), isTrue);
      expect(atomic.hasMatch('1234'), isFalse);
    });

    test(r'\p{In…} 块名映射为码点区间', () {
      expect(
          RegexCompat.translate(r'[\p{InCJKUnifiedIdeographs}]').pattern,
          r'[\u4e00-\u9fff]');
    });

    test('翻译后可编译并匹配', () {
      final r = RegexCompat.translate(r'(?i)笔奇部');
      expect(
        RegExp(r.pattern, caseSensitive: r.caseSensitive)
            .hasMatch('笔奇部ABC'),
        isTrue,
      );
    });

    test('中途 / 作用域标志按作用域展开，反向引用保持原样', () {
      // 中途 `(?i)`：只把后续 ASCII 字母展开成大小写类，不再整条编译失败。
      expect(RegexCompat.translate('abc(?i)def').pattern, 'abc[dD][eE][fF]');
      expect(RegexCompat.translate(r'a(?i:bc)d').pattern, r'a(?:[bB][cC])d');
      expect(RegexCompat.translate(r'x(?s).y').pattern, r'x[\s\S]y');
      // 开头 (?i) + 中途 (?-i)：整体转为 ASCII 展开，作用域外恢复精确匹配。
      final mixed = RegexCompat.translate(r'(?i)abc(?-i)DEF');
      expect(mixed.pattern, r'[aA][bB][cC]DEF');
      expect(mixed.caseSensitive, isTrue);
      // 中途 m：锚点按行终止符展开（`\r\n` 当一个整体）；无锚点时只剩删标志。
      expect(RegexCompat.translate(r'a(?m)b').pattern, 'ab');
      expect(
        RegexCompat.translate(r'(?md)^a$').pattern,
        r'(?:^|(?<=\n))a(?=\n|$)',
      );
      final mm = RegexCompat.translate(r'a(?m)^b');
      expect(mm.pattern, contains(r'(?<=\r(?!\n))'));
      expect(mm.multiLine, isFalse);
      // 仅开头 (?m)：仍交给全局标志，不展开。
      final leadingM = RegexCompat.translate(r'(?m)^a$');
      expect(leadingM.pattern, r'^a$');
      expect(leadingM.multiLine, isTrue);
      // d（UNIX_LINES）：`.` 只排除 \n。
      expect(RegexCompat.translate(r'(?d).').pattern, r'[^\n]');
      expect(RegexCompat.translate(r'a(?d).b').pattern, r'a[^\n]b');
      // U / u：`u` 是 UNICODE_CASE（只影响 i 的折叠），`U` 是
      // UNICODE_CHARACTER_CLASS（含隐含的 CASE）。两者都要求码点语义。
      expect(RegexCompat.translate(r'a(?U)b').pattern, 'ab');
      expect(RegexCompat.translate(r'a(?u)b').pattern, 'ab');
      expect(RegexCompat.translate(r'(?u)\w+').pattern, r'\w+');
      expect(RegexCompat.translate(r'(?u)\w+').unicode, isTrue);
      expect(RegexCompat.translate(r'(a)\1').pattern, r'(a)\1');
    });

    test(r'\p{…} 先展开、占有量词后翻译（量词作用在整类上）', () {
      expect(
        RegexCompat.translate(r'\p{InHiragana}*+}').pattern,
        r'[\u3040-\u309f]*(?![\u3040-\u309f])}',
      );
      final re = RegExp(RegexCompat.translate(r'\p{InHiragana}*+}').pattern);
      expect(re.hasMatch('\u3042\u3044}'), isTrue);
    });

    test(r'字符类首 `]` 是字面成员（Dart 需写成 `\]`）', () {
      expect(
        RegexCompat.translate(r'[]\p{InCJKUnifiedIdeographs}]+').pattern,
        r'[\]\u4e00-\u9fff]+',
      );
      final re = RegExp(
          RegexCompat.translate(r'[]\p{InCJKUnifiedIdeographs}]+').pattern);
      expect(re.hasMatch('汉]'), isTrue);
      expect(re.hasMatch('a'), isFalse);
    });

    test(r'未收录的 \p 属性显式失败（不落成字面 p）', () {
      expect(
        () => RegexCompat.translate(r'\p{Unknown}'),
        throwsA(isA<RegexCompatUnsupportedException>()),
      );
    });

    test(r'\P{…} 补集：类外取反整类、类内做补集成员、补充平面按码点', () {
      final r = RegexCompat.translate(r'\P{IsHan}');
      expect(r.unicode, isTrue);
      final re = RegExp(r.pattern, unicode: r.unicode);
      expect(re.hasMatch('a'), isTrue);
      expect(re.hasMatch('汉'), isFalse);
      // 一个 emoji 一次命中、跨度 2 个码元（码点语义，不是代理对逐半匹配）。
      final m = re.firstMatch('\u{1F600}');
      expect(m?.start, 0);
      expect(m?.end, 2);
      // 扩展 B 属于 Han，补集不命中。
      expect(re.hasMatch('\u{20000}'), isFalse);
      RegExp at(String pat) => RegExp(RegexCompat.translate(pat).pattern,
          unicode: RegexCompat.translate(pat).unicode);
      expect(at(r'[\P{IsHan}]').hasMatch('a'), isTrue);
      expect(at(r'[^\P{IsHan}]').hasMatch('汉'), isTrue);
      expect(at(r'[\P{IsHan}a]').hasMatch('a'), isTrue);
      expect(at(r'[\P{IsHan}a]').hasMatch('汉'), isFalse);
    });

    test(r'Han 覆盖扩展区与补充平面，量词作用在整类上', () {
      final r = RegexCompat.translate(r'\p{IsHan}+');
      final re = RegExp(r.pattern);
      expect(re.firstMatch('中文')?.group(0), '中文');
      expect(re.hasMatch('\u3400'), isTrue); // 扩展 A
      expect(re.hasMatch('\u{20000}'), isTrue); // 扩展 B
      expect(re.hasMatch('a'), isFalse);
      // `\p{In…}` 只查块：InHiragana 是整块（含未分配码点）。
      expect(
        RegexCompat.translate(r'\p{InHiragana}').pattern,
        r'[\u3040-\u309f]',
      );
    });

    test('(?x) 忽略空白与 # 注释，字符类内同样生效（R50-09），转义空格保留', () {
      expect(RegexCompat.translate('(?x) a b # 注释\n c').pattern, 'abc');
      // Java COMMENTS 在字符类内也忽略未转义空白（§164 R50-09）。
      expect(RegexCompat.translate(r'(?x)[a b]').pattern, r'[ab]');
      expect(RegexCompat.translate(r'(?x)a\ b').pattern, r'a\ b');
    });

    test('(?x) 作用域与中途切换：作用域内忽略空白/注释，退出后恢复', () {
      // 作用域 `(?x:…)`：组内忽略空白与注释，组外空白仍按字面量。
      final scoped = RegexCompat.translate('a(?x: b # 注释\n d ) e');
      expect(RegExp(scoped.pattern).hasMatch('abd e'), isTrue);
      expect(RegExp(scoped.pattern).hasMatch('abde'), isFalse);
      // 中途开启 `(?x)` 与中途关闭 `(?-x)`。
      expect(RegexCompat.translate(r'a(?x) b c(?-x) d e').pattern, 'abc d e');
      expect(RegexCompat.translate(r'(?x) a b (?-x) c d').pattern, 'ab c d');
      // x 下转义空格、`\Q…\E` 引用段里的空白与 `#` 保留原义；字符类内未
      // 转义空白与 `#` 按 Java COMMENTS 生效，注释吞掉 `]` 时显式失败。
      final quoted = RegexCompat.translate(r'(?x) \Qa b#c\E');
      expect(RegExp(quoted.pattern).hasMatch('a b#c'), isTrue);
      expect(RegexCompat.translate(r'(?x)[a b]').pattern, r'[ab]');
      expect(() => RegexCompat.translate(r'(?x)[a# b]'),
          throwsA(isA<RegexCompatUnsupportedException>()));
      expect(RegExp(RegexCompat.translate(r'(?x)a\ b').pattern).hasMatch('a b'),
          isTrue);
      // 嵌套作用域：内层 `(?-x:…)` 恢复空白字面量。
      final nested = RegexCompat.translate(r'(?x) a (?-x: b ) c');
      expect(RegExp(nested.pattern).hasMatch('a b c'), isTrue);
    });

    test(r'(?u)/(?U) 是码点语义标志，无受影响转义时文本不变', () {
      expect(RegexCompat.translate(r'(?u)abc').pattern, 'abc');
      expect(RegexCompat.translate(r'(?u)abc').unicode, isTrue);
      expect(RegexCompat.translate(r'(?U)abc').pattern, 'abc');
      expect(RegexCompat.translate(r'(?U)abc').unicode, isTrue);
    });

    test('可空单元的占有量词显式失败，非空单元仍可翻译', () {
      expect(() => RegexCompat.translate(r'(?:a?)*+'),
          throwsA(isA<RegexCompatUnsupportedException>()));
      expect(
          RegexCompat.translate(r'(?:ab)*+').pattern, r'(?:ab)*(?!(?:ab))');
    });
  });

  group('Unicode 语义（u / U 标志）', () {
    RegExp at(String pattern) {
      final r = RegexCompat.translate(pattern);
      return RegExp(r.pattern,
          caseSensitive: r.caseSensitive,
          dotAll: r.dotAll,
          multiLine: r.multiLine,
          unicode: r.unicode);
    }

    test(r'(?U) 的预定义类按 Unicode 口径（含补充平面）', () {
      expect(at(r'(?U)\w').hasMatch('ä'), isTrue);
      expect(at(r'(?U)\w').hasMatch('汉'), isTrue);
      expect(at(r'(?U)\w').hasMatch('_'), isTrue);
      expect(at(r'(?U)\w').hasMatch('\u0663'), isTrue); // 阿拉伯数字是 Nd
      expect(at(r'(?U)\w').hasMatch('\u{1F600}'), isFalse); // emoji 不是词字符
      expect(at(r'(?U)\w').hasMatch('·'), isFalse);
      expect(at(r'(?U)\d').hasMatch('\u0663'), isTrue);
      expect(at(r'(?U)\s').hasMatch('\u00A0'), isTrue);
      expect(at(r'(?U)\W').hasMatch('·'), isTrue);
      expect(at(r'(?U)\W').hasMatch('ä'), isFalse);
      // 字符类内同样生效。
      expect(at(r'(?U)[\w]').hasMatch('ä'), isTrue);
      expect(at(r'(?U)[\d]').hasMatch('\u0663'), isTrue);
      expect(at(r'(?U)[^\w]').hasMatch('·'), isTrue);
      expect(at(r'(?U)[^\w]').hasMatch('a'), isFalse);
      expect(at(r'(?U)[\W]').hasMatch('!'), isTrue);
      // 补集按码点：一个 emoji 一次命中、跨度 2 个码元。
      final m = at(r'(?U)[\W]').firstMatch('\u{1F600}');
      expect(m?.start, 0);
      expect(m?.end, 2);
      // 没有 U 时仍是 ASCII 口径（Java 默认）。
      expect(at(r'\w').hasMatch('ä'), isFalse);
      expect(at(r'(?u)\w').hasMatch('ä'), isFalse);
    });

    test(r'(?U) 的 \b / \B 按 Unicode 词字符', () {
      expect(at(r'(?U)\bä').hasMatch(' ä'), isTrue);
      expect(at(r'(?U)\bä').hasMatch('aä'), isFalse);
      expect(at(r'(?U)\Bä').hasMatch('aä'), isTrue);
      // 组合记号算词字符：a + U+0301 只有一个词。
      expect(at(r'(?U)\bx').hasMatch('x'), isTrue);
      expect(at(r'(?U)\ba').hasMatch('a\u0301b'), isTrue);
      // ASCII 口径下 ä 不是词字符，'aä' 里的 ä 前是边界。
      expect(at(r'\bä').hasMatch('aä'), isTrue);
    });

    test(r'u / U 作用域内的 i 折叠非 ASCII 字母', () {
      expect(at(r'(?iU)ä').hasMatch('Ä'), isTrue);
      expect(at(r'(?iu)ä').hasMatch('Ä'), isTrue);
      expect(at(r'(?iU:ä)').hasMatch('Ä'), isTrue);
      expect(at(r'(?iU)[ä]').hasMatch('Ä'), isTrue);
      // 希腊 sigma 的三个成员收敛到同一个折叠类。
      expect(at(r'(?iU)σ').hasMatch('ς'), isTrue);
      expect(at(r'(?iU)σ').hasMatch('Σ'), isTrue);
      // 没有 u/U 时 i 只折叠 ASCII（Java 口径）。
      expect(at(r'(?i)ä').hasMatch('Ä'), isTrue); // 开头全局 i 走 Dart 折叠
      expect(at(r'(a)(?i)ä').hasMatch('aÄ'), isFalse);
    });

    test(r'u / U 只影响自己的作用域', () {
      expect(at(r'a(?U)\w').hasMatch('aä'), isTrue);
      expect(at(r'a(?U)\w').hasMatch('aa'), isTrue);
      // 作用域外的 \w 仍是 ASCII。
      expect(at(r'(?U:\w)\w').hasMatch('äa'), isTrue);
      expect(at(r'(?U:\w)\w').hasMatch('ää'), isFalse);
    });

    test(r'字符类内混用 \W：改写成并集 / 前瞻约束（Java 支持，Dart 无类内语法位置）', () {
      // [a\W] = [a] ∪ (词集合的补)
      expect(at(r'(?U)[a\W]').hasMatch('a'), isTrue);
      expect(at(r'(?U)[a\W]').hasMatch('!'), isTrue);
      expect(at(r'(?U)[a\W]').hasMatch('ä'), isFalse); // ä 是词字符
      // [\w\W] / [^\W] 仍是「任意字符」与「词字符」
      expect(at(r'(?U)[\w\W]').hasMatch('·'), isTrue);
      expect(at(r'(?U)[\w\W]').hasMatch(' '), isTrue);
      expect(at(r'(?U)[\w\W]').hasMatch('\u{1F600}'), isTrue);
      // [^a\W] = 词字符 ∩ 非 a
      expect(at(r'(?U)[^a\W]').hasMatch('ä'), isTrue);
      expect(at(r'(?U)[^a\W]').hasMatch('a'), isFalse);
      expect(at(r'(?U)[^a\W]').hasMatch('·'), isFalse);
    });

    test(r'u / U 作用域内的 i 折叠非 ASCII 区间（补折叠成员）', () {
      // Java 的类内区间逐个成员折叠，折叠结果不必落在区间内。
      expect(at(r'(?iU)[ä-ö]').hasMatch('Ä'), isTrue);
      expect(at(r'(?iU)[ä-ö]').hasMatch('Ö'), isTrue);
      expect(at(r'(?iU)[ä-ö]').hasMatch('ü'), isFalse);
      // 区间外的大写形态不引入（ü→Ü 不在折叠结果里）。
      expect(at(r'(?iU)[ä-ö]').hasMatch('Ü'), isFalse);
    });

    test(r'通用类别与二元属性交给 Dart 原生属性类', () {
      final l = RegexCompat.translate(r'\p{L}');
      expect(l.pattern, r'\p{L}');
      // 属性类必须按码点语义跑：补充平面一个码点算一个成员。
      expect(l.unicode, isTrue);
      expect(at(r'\p{L}').hasMatch('汉'), isTrue);
      expect(at(r'\p{L}').hasMatch('1'), isFalse);
      expect(at(r'\p{Lu}').hasMatch('A'), isTrue);
      expect(at(r'\p{Lu}').hasMatch('a'), isFalse);
      expect(at(r'\p{Lu}').firstMatch('\u{10400}')?.end, 2);
      // `Is` 前缀按 Java 口径去掉，名字换成 Dart 侧接受的形态。
      expect(RegexCompat.translate(r'\p{IsAlphabetic}').pattern,
          r'\p{Alphabetic}');
      expect(at(r'\p{IsAlphabetic}').hasMatch('ä'), isTrue);
      expect(RegexCompat.translate(r'\p{IsDigit}').pattern, r'\p{Nd}');
      expect(at(r'\p{IsDigit}').hasMatch('\u0663'), isTrue);
      expect(RegexCompat.translate(r'\p{IsTitlecase}').pattern, r'\p{Lt}');
      expect(RegexCompat.translate(r'\P{IsLetter}').pattern, r'\P{L}');
      // 类内、量词作用域同样成立。
      expect(at(r'[\p{Lu}]').hasMatch('A'), isTrue);
      expect(at(r'\p{L}+').firstMatch('中文abc1')?.group(0), '中文abc');
      // Dart 侧没有的二元属性继续显式失败。
      expect(() => RegexCompat.translate(r'\p{IsGraphemeLink}'),
          throwsA(isA<RegexCompatUnsupportedException>()));
    });

    test(r'Java POSIX 字符类是 US-ASCII 口径', () {
      expect(RegexCompat.translate(r'\p{Alpha}').pattern,
          r'[\u0041-\u005a\u0061-\u007a]');
      // 与同名 Unicode 二元属性区分：`\p{Alpha}` 不认变音字母。
      expect(at(r'\p{Alpha}').hasMatch('ä'), isFalse);
      expect(at(r'\p{Alpha}').hasMatch('z'), isTrue);
      expect(at(r'\p{Lower}').hasMatch('z'), isTrue);
      expect(at(r'\p{Lower}').hasMatch('Z'), isFalse);
      expect(at(r'\p{XDigit}').hasMatch('F'), isTrue);
      expect(at(r'\p{Space}').hasMatch('\u00a0'), isFalse); // 不是 Unicode 空白
      expect(at(r'[\p{Alpha}\p{Digit}]').hasMatch('7'), isTrue);
      expect(at(r'\P{Lower}').hasMatch('Z'), isTrue);
    });
  });
}
