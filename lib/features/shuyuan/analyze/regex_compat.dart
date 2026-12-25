/// Java → Dart 正则兼容层。
///
/// Legado 书源的规则/替换写的是 Java 正则，Dart RegExp 的差异点：
/// - `(?i)` 等内联标志（Dart 只能在构造参数里传，且不支持中途切换）：
///   开头一组转成构造参数；中途 / 作用域内的 `i`/`s`/`m`/`d` 按作用域展开成
///   模式文本（`[aA]` / `[\s\S]` / 行终止符断言）。`u` 是 Java 的
///   `UNICODE_CASE`（只影响大小写折叠，`i` 作用域内按 Unicode 简单折叠展开），
///   `U` 是 `UNICODE_CHARACTER_CLASS`（`\w`/`\d`/`\s`/`\b` 与 POSIX 走
///   Unicode 口径，且隐含 `UNICODE_CASE`）：`U` 需要码点语义，翻译结果会带上
///   [RegexCompatResult.unicode]，调用方必须以 `RegExp(..., unicode: true)` 构造；
/// - `\Q...\E` 字面量段；
/// - 占有量词 `X++ / X*+ / X?+ / X{m,n}+`；
/// - 原子分组 `(?>…)`；
/// - `\p{In…}` / `\p{Is…}` / `\P{…}` 属性（Dart 没有 `\p`；按块/脚本区间翻译，
///   未知属性显式失败——非 Unicode 模式下 `\p` 会退化成字面 `p`）；
/// - 反向引用 `\1`：Dart 不支持，**无法翻译**——保持原样，求值时抛错并由
///   调用方的 catch 走空结果（与旧行为一致，不因翻译引入新错误）。
///
/// 策略：能忠实翻译的翻译（语义与 Java 完全一致）；翻不了的保持原样，由
/// RegExp 编译期报错、调用方 catch 兜底；属性类这种「留着也不会报错」的
/// 形态一律抛 [RegexCompatUnsupportedException]，**不静默降级语义**
/// （审计 R23 / G29-05）。
///
/// 忠实翻译的构造（全部**不新增捕获组**，`$N`/命名组号不变）：
/// - `X*+` → `(?:X)*(?!X)`：贪心吃完后断言「X 在此不匹配」，使量化段
///   无法回溯让位——回溯到更短轮次时断言必失败（X 在边界处可匹配），
///   整体匹配随之失败，与占有语义一致。
/// - `X++` → `(?:X)+(?!X)`，同上。
/// - `X?+` → `(?:X|(?!X))`：X 可匹配时提交一次且不可让位（回溯到空分支
///   会被 `(?!X)` 拦住——分支一已证明 X 在起点可匹配）；X 不可匹配时取
///   零宽分支，与占有量词的零轮语义一致。
/// - `X{n,}+` → `X{n}(?:X)*(?!X)`（仅当 X 无捕获组；有捕获组时保持原样）。
/// - `(?>U*)` / `(?>U+)` / `(?>U?)` / `(?>U{n,})` → 对应占有形式。
/// - `(?>X)` 且 X 内无任何量词与顶层分支 → `(?:X)`（单一解析路径，原子性
///   不产生可观察差异）。
library;

/// 无法忠实翻译、且 Dart 侧不会自然报错的正则构造（显式失败，不静默近似）。
class RegexCompatUnsupportedException implements Exception {
  RegexCompatUnsupportedException(this.token);

  /// 原始写法（如 `\p{IsAlphabetic}`）。
  final String token;

  @override
  String toString() => '不支持的正则构造：$token（Java 专有，Dart 无等价实现）';
}

/// 内部信号：当前翻译需要码点语义（Dart `RegExp(unicode: true)`）。
///
/// [RegexCompat.translate] 捕获它后用 `unicode: true` 重译一次；不是对外
/// 的错误类型。触发点：`(?U)` 的 Unicode 预定义类、`\P{…}` 的补集、字符类
/// 内含补充平面的 `\p{…}`。
class _UnicodeRequired implements Exception {
  const _UnicodeRequired();
}

/// 翻译结果：pattern 已就地改写，标志位转成 RegExp 构造参数。
class RegexCompatResult {
  const RegexCompatResult(
    this.pattern, {
    this.caseSensitive = true,
    this.dotAll = false,
    this.multiLine = false,
    this.unicode = false,
  });

  final String pattern;
  final bool caseSensitive;
  final bool dotAll;
  final bool multiLine;

  /// 是否必须以 `unicode: true` 构造 Dart `RegExp`。
  ///
  /// 只有翻译里出现码点语义才为 true：`(?U)` 的 Unicode 字符类（`\w`/`\d`/`\s`/
  /// `\b` → `\p{…}` 与 `\u{…}` 补充平面区间）、`\P{…}` 的补集、以及字符类内
  /// 含补充平面的 `\p{…}`。非 Unicode 模式下 `\u{…}` 不合法、`\p{…}` 退化成
  /// 字面 `p`，所以这两者必须同时切到码点语义。
  final bool unicode;

  @override
  String toString() => 'RegexCompatResult($pattern, caseSensitive: $caseSensitive, '
      'dotAll: $dotAll, multiLine: $multiLine, unicode: $unicode)';
}

class RegexCompat {
  RegexCompat._();

  /// 仅识别**开头**的内联标志组（交给 RegExp 构造参数）。中途 / 作用域的
  /// 标志由 [_expandInlineFlags] 按作用域展开成模式文本。
  static final RegExp _leadingFlags = RegExp(r'^\(\?([ismxuUd]+)\)');

  /// Java `(?U)`（UNICODE_CHARACTER_CLASS）下 `\w` 的成员集。
  ///
  /// Java 的展开是
  /// `[\p{Alpha}\p{gc=Mn}\p{gc=Me}\p{gc=Mc}\p{Digit}\p{gc=Pc}\p{IsAlphabetic}\p{join_c}]`，
  /// 等价于「Alphabetic + 全部 Mark + Nd + Pc + ZWNJ/ZWJ」。只能以**类成员**
  /// 形式嵌入（`[\p{…}]`），且必须开 `unicode` 才有属性类支持。
  static const String _unicodeWordBody = r'\p{Alphabetic}\p{M}\p{Nd}\p{Pc}'
      r'\u200C\u200D';

  /// `\w` / `\W` 的整体形态（带方括号）。
  static const String _unicodeWordSet = '[$_unicodeWordBody]';
  static const String _unicodeNotWordSet = '[^$_unicodeWordBody]';

  /// Unicode 词边界：两侧「恰好一侧是词字符」。
  ///
  /// Dart 的 `\b` 只看 ASCII 词字符，`(?U)` 下必须换成环视写法（零宽，
  /// 可量化位置与 `\b` 一致）。
  static const String _unicodeWordBoundary =
      '(?:(?<=$_unicodeWordSet)(?!$_unicodeWordSet)'
      '|(?<!$_unicodeWordSet)(?=$_unicodeWordSet))';

  /// Unicode 非词边界：两侧同为词字符或同为非词字符。
  static const String _unicodeNotWordBoundary =
      '(?:(?<=$_unicodeWordSet)(?=$_unicodeWordSet)'
      '|(?<!$_unicodeWordSet)(?!$_unicodeWordSet))';

  /// Dart 的 `toLowerCase`/`toUpperCase` 是全长映射，少数简单折叠对拿不到
  /// 反向成员（典型：希腊 sigma 的 `σ`/`ς`/`Σ`、长 s `ſ` 与 `s`、开尔文 `K`
  /// 与 `k`）。这里补上缺的单向对，让 [_caseFoldSet] 的闭包能收敛到整个
  /// 等价集。
  static const Map<int, int> _extraCasePeers = <int, int>{
    0x03C3: 0x03C2, // σ → ς
    0x03A3: 0x03C2, // Σ → ς
    0x0073: 0x017F, // s → ſ
    0x0053: 0x017F, // S → ſ
    0x017F: 0x0073, // ſ → s
    0x006B: 0x212A, // k → 开尔文 K
    0x004B: 0x212A, // K → 开尔文 K
    0x212A: 0x006B, // 开尔文 K → k
    0x00B5: 0x039C, // µ → Μ
    0x039C: 0x00B5, // Μ → µ
    0x03BC: 0x00B5, // μ → µ
    0x00DF: 0x1E9E, // ß → ẞ（ẞ→ß 是全长映射用得上，反向要补）
    0x1E9E: 0x00DF, // ẞ → ß
    0x01C4: 0x01C5, // Ǆ → ǅ（Ǆ/ǅ/ǆ 是「大写/标题/小写」三连）
    0x01C5: 0x01C6, // ǅ → ǆ
    0x01C6: 0x01C4, // ǆ → Ǆ
  };

  /// `\Q…\E` 之外需要转义的正则特殊字符。
  static final RegExp _specials = RegExp(r'[\\^$*+?.()|\[\]{}]');

  /// 量化符 `{n}` / `{n,}` / `{n,m}`（贪婪形态）。
  static final RegExp _braceQuantifier = RegExp(r'^\{(\d+)(,(\d*)?)?\}');

  /// Unicode 块（Java `\p{In…}` 写法）→ 码点闭区间对。
  ///
  /// 键统一小写并去掉 `-`/`_`（查询侧同样归一）。原先只收 6 个块、把
  /// `Han` 缩窄成 `\u4e00-\u9fff`、未知属性原样留下——`\p` 在 Dart 的非
  /// Unicode 模式下是「字面 p」，于是规则静默匹配 `p{...}` 文本（审计
  /// G29-05）。现在未知属性显式抛错，常用块/脚本按完整区间翻译。
  static const Map<String, List<int>> _blocks = <String, List<int>>{
    'basiclatin': <int>[0x0000, 0x007F],
    'latin1supplement': <int>[0x0080, 0x00FF],
    'latinextendeda': <int>[0x0100, 0x017F],
    'latinextendedb': <int>[0x0180, 0x024F],
    'ipaextensions': <int>[0x0250, 0x02AF],
    'spacingmodifierletters': <int>[0x02B0, 0x02FF],
    'combiningdiacriticalmarks': <int>[0x0300, 0x036F],
    'greek': <int>[0x0370, 0x03FF],
    'greekandcoptic': <int>[0x0370, 0x03FF],
    'cyrillic': <int>[0x0400, 0x04FF],
    'cyrillicsupplement': <int>[0x0500, 0x052F],
    'armenian': <int>[0x0530, 0x058F],
    'hebrew': <int>[0x0590, 0x05FF],
    'arabic': <int>[0x0600, 0x06FF],
    'syriac': <int>[0x0700, 0x074F],
    'arabicsupplement': <int>[0x0750, 0x077F],
    'thaana': <int>[0x0780, 0x07BF],
    'nko': <int>[0x07C0, 0x07FF],
    'devanagari': <int>[0x0900, 0x097F],
    'bengali': <int>[0x0980, 0x09FF],
    'gurmukhi': <int>[0x0A00, 0x0A7F],
    'gujarati': <int>[0x0A80, 0x0AFF],
    'oriya': <int>[0x0B00, 0x0B7F],
    'tamil': <int>[0x0B80, 0x0BFF],
    'telugu': <int>[0x0C00, 0x0C7F],
    'kannada': <int>[0x0C80, 0x0CFF],
    'malayalam': <int>[0x0D00, 0x0D7F],
    'thai': <int>[0x0E00, 0x0E7F],
    'lao': <int>[0x0E80, 0x0EFF],
    'tibetan': <int>[0x0F00, 0x0FFF],
    'myanmar': <int>[0x1000, 0x109F],
    'georgian': <int>[0x10A0, 0x10FF],
    'hanguljamo': <int>[0x1100, 0x11FF],
    'ethiopic': <int>[0x1200, 0x137F],
    'cherokee': <int>[0x13A0, 0x13FF],
    'unifiedcanadianaboriginalsyllabics': <int>[0x1400, 0x167F],
    'ogham': <int>[0x1680, 0x169F],
    'runic': <int>[0x16A0, 0x16FF],
    'tagalog': <int>[0x1700, 0x171F],
    'khmer': <int>[0x1780, 0x17FF],
    'mongolian': <int>[0x1800, 0x18AF],
    'limbu': <int>[0x1900, 0x194F],
    'taile': <int>[0x1950, 0x197F],
    'newtailue': <int>[0x1980, 0x19DF],
    'generalpunctuation': <int>[0x2000, 0x206F],
    'superscriptsandsubscripts': <int>[0x2070, 0x209F],
    'currencysymbols': <int>[0x20A0, 0x20CF],
    'combiningdiacriticalmarksforsymbols': <int>[0x20D0, 0x20FF],
    'letterlikesymbols': <int>[0x2100, 0x214F],
    'numberforms': <int>[0x2150, 0x218F],
    'arrows': <int>[0x2190, 0x21FF],
    'mathematicaloperators': <int>[0x2200, 0x22FF],
    'miscellaneoustechnical': <int>[0x2300, 0x23FF],
    'controlpictures': <int>[0x2400, 0x243F],
    'opticalcharacterrecognition': <int>[0x2440, 0x245F],
    'enclosedalphanumerics': <int>[0x2460, 0x24FF],
    'boxdrawing': <int>[0x2500, 0x257F],
    'blockelements': <int>[0x2580, 0x259F],
    'geometricshapes': <int>[0x25A0, 0x25FF],
    'miscellaneoussymbols': <int>[0x2600, 0x26FF],
    'dingbats': <int>[0x2700, 0x27BF],
    'miscellaneousmathematicalsymbolsa': <int>[0x27C0, 0x27EF],
    'supplementalarrowsa': <int>[0x27F0, 0x27FF],
    'braillepatterns': <int>[0x2800, 0x28FF],
    'supplementalarrowsb': <int>[0x2900, 0x297F],
    'miscellaneousmathematicalsymbolsb': <int>[0x2980, 0x29FF],
    'supplementalmathematicaloperators': <int>[0x2A00, 0x2AFF],
    'miscellaneoussymbolsandarrows': <int>[0x2B00, 0x2BFF],
    'cjkradicalssupplement': <int>[0x2E80, 0x2EFF],
    'kangxiradicals': <int>[0x2F00, 0x2FDF],
    'ideographicdescriptioncharacters': <int>[0x2FF0, 0x2FFF],
    'cjksymbolsandpunctuation': <int>[0x3000, 0x303F],
    'hiragana': <int>[0x3040, 0x309F],
    'katakana': <int>[0x30A0, 0x30FF],
    'bopomofo': <int>[0x3100, 0x312F],
    'hangulcompatibilityjamo': <int>[0x3130, 0x318F],
    'kanbun': <int>[0x3190, 0x319F],
    'bopomofoextended': <int>[0x31A0, 0x31BF],
    'cjkstrokes': <int>[0x31C0, 0x31EF],
    'katakanaphoneticextensions': <int>[0x31F0, 0x31FF],
    'enclosedcjklettersandmonths': <int>[0x3200, 0x32FF],
    'cjkcompatibility': <int>[0x3300, 0x33FF],
    'cjkunifiedideographsextensiona': <int>[0x3400, 0x4DBF],
    'cjkunifiedideographs': <int>[0x4E00, 0x9FFF],
    'yisyllables': <int>[0xA000, 0xA48F],
    'yiradicals': <int>[0xA490, 0xA4CF],
    'lisu': <int>[0xA4D0, 0xA4FF],
    'vai': <int>[0xA500, 0xA63F],
    'cyrillicextendedb': <int>[0xA640, 0xA69F],
    'bamum': <int>[0xA6A0, 0xA6FF],
    'modifiertonelletters': <int>[0xA700, 0xA71F],
    'latinextendedd': <int>[0xA720, 0xA7FF],
    'sylotinagri': <int>[0xA800, 0xA82F],
    'commonindicnumberforms': <int>[0xA830, 0xA83F],
    'phagspa': <int>[0xA840, 0xA87F],
    'saurashtra': <int>[0xA880, 0xA8DF],
    'devanagariextended': <int>[0xA8E0, 0xA8FF],
    'kayahli': <int>[0xA900, 0xA92F],
    'rejang': <int>[0xA930, 0xA95F],
    'hangulsyllables': <int>[0xAC00, 0xD7AF],
    'highsurrogates': <int>[0xD800, 0xDB7F],
    'highprivateusesurrogates': <int>[0xDB80, 0xDBFF],
    'lowsurrogates': <int>[0xDC00, 0xDFFF],
    'privateusearea': <int>[0xE000, 0xF8FF],
    'cjkcompatibilityideographs': <int>[0xF900, 0xFAFF],
    'alphabeticpresentationforms': <int>[0xFB00, 0xFB4F],
    'arabicpresentationformsa': <int>[0xFB50, 0xFDFF],
    'variationselectors': <int>[0xFE00, 0xFE0F],
    'verticalforms': <int>[0xFE10, 0xFE1F],
    'combininghalfmarks': <int>[0xFE20, 0xFE2F],
    'cjkcompatibilityforms': <int>[0xFE30, 0xFE4F],
    'smallformvariants': <int>[0xFE50, 0xFE6F],
    'arabicpresentationformsb': <int>[0xFE70, 0xFEFF],
    'halfwidthandfullwidthforms': <int>[0xFF00, 0xFFEF],
    'specials': <int>[0xFFF0, 0xFFFF],
    'cjkunifiedideographsextensionb': <int>[0x20000, 0x2A6DF],
    'cjkunifiedideographsextensionc': <int>[0x2A700, 0x2B73F],
    'cjkunifiedideographsextensiond': <int>[0x2B740, 0x2B81F],
    'cjkunifiedideographsextensione': <int>[0x2B820, 0x2CEAF],
    'cjkunifiedideographsextensionf': <int>[0x2CEB0, 0x2EBEF],
    'cjkcompatibilityideographssupplement': <int>[0x2F800, 0x2FA1F],
    'cjkunifiedideographsextensiong': <int>[0x30000, 0x3134F],
    'cjkunifiedideographsextensionh': <int>[0x31350, 0x323AF],
    'tags': <int>[0xE0000, 0xE007F],
    'variationselectorssupplement': <int>[0xE0100, 0xE01EF],
  };

  /// Unicode 脚本（Java `\p{Is…}` 写法）→ 码点闭区间对。
  ///
  /// 只收能给出准确区间的脚本；其余脚本名一律显式不支持（宁可报错，
  /// 也不按块近似——近似会静默改变匹配集合）。
  static const Map<String, List<int>> _scripts = <String, List<int>>{
    // Han：基本区 + 扩展 A/B/C/D/E/F/G/H + 兼容区 + 部首 + 〇〆等。
    'han': <int>[
      0x2E80, 0x2EFF, 0x2F00, 0x2FDF, 0x3005, 0x3005, 0x3007, 0x3007,
      0x3021, 0x3029, 0x3038, 0x303B, 0x3400, 0x4DBF, 0x4E00, 0x9FFF,
      0xF900, 0xFAFF, 0x20000, 0x2A6DF, 0x2A700, 0x2B73F, 0x2B740, 0x2B81F,
      0x2B820, 0x2CEAF, 0x2CEB0, 0x2EBEF, 0x2F800, 0x2FA1F,
      0x30000, 0x3134F, 0x31350, 0x323AF,
    ],
    'hiragana': <int>[
      0x3041, 0x3096, 0x309D, 0x309F, 0x1B001, 0x1B11F, 0x1B150, 0x1B152,
    ],
    'katakana': <int>[
      0x30A1, 0x30FA, 0x30FD, 0x30FF, 0x31F0, 0x31FF, 0x32D0, 0x32FE,
      0x3300, 0x3357, 0xFF66, 0xFF6F, 0xFF71, 0xFF9D, 0x1B000, 0x1B000,
      0x1B164, 0x1B167,
    ],
    'hangul': <int>[
      0x1100, 0x11FF, 0x302E, 0x302F, 0x3131, 0x318E, 0x3200, 0x321E,
      0x3260, 0x327E, 0xA960, 0xA97C, 0xAC00, 0xD7A3, 0xD7B0, 0xD7C6,
      0xD7CB, 0xD7FB, 0xFFA0, 0xFFBE, 0xFFC2, 0xFFC7, 0xFFCA, 0xFFCF,
      0xFFD2, 0xFFD7, 0xFFDA, 0xFFDC,
    ],
    'bopomofo': <int>[0x3105, 0x312D, 0x31A0, 0x31BA],
    'latin': <int>[
      0x0041, 0x005A, 0x0061, 0x007A, 0x00AA, 0x00AA, 0x00BA, 0x00BA,
      0x00C0, 0x00D6, 0x00D8, 0x00F6, 0x00F8, 0x02B8, 0x02E0, 0x02E4,
      0x1D00, 0x1D25, 0x1D2C, 0x1D5C, 0x1D62, 0x1D65, 0x1D6B, 0x1D77,
      0x1D79, 0x1DBE, 0x1E00, 0x1EFF, 0x2071, 0x2071, 0x207F, 0x207F,
      0x2090, 0x209C, 0x212A, 0x212B, 0x2132, 0x2132, 0x214E, 0x214E,
      0x2160, 0x2188, 0x2C60, 0x2C7F, 0xA722, 0xA787, 0xA78B, 0xA78E,
      0xA790, 0xA7AD, 0xA7B0, 0xA7B1, 0xA7F7, 0xA7FF, 0xFB00, 0xFB06,
      0xFF21, 0xFF3A, 0xFF41, 0xFF5A,
    ],
    'greek': <int>[
      0x0370, 0x0373, 0x0375, 0x0377, 0x037A, 0x037D, 0x037F, 0x037F,
      0x0384, 0x0384, 0x0386, 0x0386, 0x0388, 0x038A, 0x038C, 0x038C,
      0x038E, 0x03A1, 0x03A3, 0x03E1, 0x03F0, 0x03FF, 0x1D26, 0x1D2A,
      0x1D5D, 0x1D61, 0x1D66, 0x1D6A, 0x1DBF, 0x1DBF, 0x1F00, 0x1F15,
      0x1F18, 0x1F1D, 0x1F20, 0x1F45, 0x1F48, 0x1F4D, 0x1F50, 0x1F57,
      0x1F59, 0x1F59, 0x1F5B, 0x1F5B, 0x1F5D, 0x1F5D, 0x1F5F, 0x1F7D,
      0x1F80, 0x1FB4, 0x1FB6, 0x1FC4, 0x1FC6, 0x1FD3, 0x1FD6, 0x1FDB,
      0x1FDD, 0x1FEF, 0x1FF2, 0x1FF4, 0x1FF6, 0x1FFE,
    ],
    'cyrillic': <int>[
      0x0400, 0x052F, 0x1C80, 0x1C88, 0x2DE0, 0x2DFF, 0xA640, 0xA69F,
    ],
  };

  /// 翻译 `\p{…}`（`\P{…}` 显式不支持：否定形态在 Dart 里无法用区间类
  /// 等价表达，静默近似会改变匹配集合）。
  ///
  /// [unicode] 为 true 时走码点语义：补充平面区间写成 `\u{…}`，可以直接与
  /// BMP 区间同处一个字符类（Java 的 `[\p{IsHan}]` 就是这个语义）；为 false
  /// 时补充平面只能用代理对分段，字符类里放不下（抛 [_UnicodeRequired]，
  /// 由 [translate] 重译）。
  static String _translateProperties(String p, {required bool unicode}) {
    if (!p.contains(r'\p') && !p.contains(r'\P')) return p;
    final buf = StringBuffer();
    var inClass = false;
    // 刚打开字符类：Java 里首个 `]`（含 `[^]…]` 的 `^` 之后那个）是字面
    // 成员，不结束字符类。
    var classHead = false;
    var i = 0;
    while (i < p.length) {
      final c = p[i];
      if (c == r'\') {
        if (inClass) classHead = false;
        if (i + 2 < p.length && (p[i + 1] == 'p' || p[i + 1] == 'P') &&
            p[i + 2] == '{') {
          final close = p.indexOf('}', i + 3);
          if (close < 0) {
            buf.write(p.substring(i));
            break;
          }
          final raw = p.substring(i, close + 1);
          final name = p.substring(i + 3, close);
          final negated = p[i + 1] == 'P';
          // 三种来源，优先级从高到低：
          //  1) 块/脚本区间表（Java `In…`/`Is…` 与 NexHub 裸名超集）；
          //  2) Java POSIX 字符类（`\p{Lower}` 等，US-ASCII 口径）；
          //  3) Dart 原生属性类（通用类别 `\p{L}`/`\p{Lu}`、二元属性
          //     `\p{IsAlphabetic}`），`\p{…}` 原样下发。
          final table = _propertyRanges(name) ??
              _posixRanges[_normalizeProperty(name)];
          final native = table == null ? _dartProperty(name) : null;
          if (table == null && native == null) {
            throw RegexCompatUnsupportedException(raw);
          }
          if (native != null) {
            // Dart 的属性类只在码点语义下与 Java 等义（补充平面算 1 个匹配，
            // 码元语义下同一属性在字符类里放不下）。
            if (!unicode) throw const _UnicodeRequired();
            buf.write(negated ? '\\P{$native}' : '\\p{$native}');
            i = close + 1;
            continue;
          }
          if (negated) {
            // `\P{X}` = X 的补集。Java 在码点层面取补（一个补充平面字符算
            // 一个匹配）；字符类里只能写成补集成员，类外写成否定类。
            if (inClass) {
              buf.write(_classBody(_complementRanges(table!), unicode: unicode));
            } else {
              if (!unicode) throw const _UnicodeRequired();
              buf.write('[^${_classBody(table!, unicode: true)}]');
            }
          } else if (inClass) {
            buf.write(_classBody(table!, unicode: unicode));
          } else {
            buf.write(_propertyPattern(table!, unicode: unicode));
          }
          i = close + 1;
          continue;
        }
        final end = i + 2 <= p.length ? i + 2 : p.length;
        buf.write(p.substring(i, end));
        i = end;
        continue;
      }
      if (c == '[') {
        // 类内的 `[` 是字面成员，不再开新类（`[a[]` 合法）。
        if (!inClass) {
          inClass = true;
          classHead = true;
        }
      } else if (c == ']') {
        if (classHead) {
          // Java 字符类首 `]` 是字面量成员（`[]\p{IsHan}]`）；Dart/JS 的
          // `[]` 是空类，必须显式写成 `\]` 才等价。
          buf.write(r'\]');
          classHead = false;
          i++;
          continue;
        }
        inClass = false;
      } else if (classHead) {
        // `[^…]` 的 `^` 之后仍允许一个首 `]` 字面成员。
        if (c != '^') classHead = false;
      }
      buf.write(c);
      i++;
    }
    return buf.toString();
  }

  /// 属性名 → 区间表。
  ///
  /// Java 口径：`\p{In…}` 只查**块**，`\p{Is…}` 只查**脚本**（同名块与脚本
  /// 区间不同，如 `InHiragana` 是 3040–309F 整块，`IsHiragana` 排除未分配
  /// 码点）；无前缀写法是 NexHub 兼容面，脚本优先。
  static List<int>? _propertyRanges(String name) {
    final key = name.toLowerCase().replaceAll('-', '').replaceAll('_', '');
    if (key.startsWith('in')) return _blocks[key.substring(2)];
    if (key.startsWith('is')) return _scripts[key.substring(2)];
    return _scripts[key] ?? _blocks[key];
  }

  /// 属性名归一：小写，去掉分隔符（Java 允许空格 / 连字符 / 下划线互换）。
  static String _normalizeProperty(String name) => name
      .toLowerCase()
      .replaceAll('-', '')
      .replaceAll('_', '')
      .replaceAll(' ', '');

  /// Dart 原生支持的属性类名 → 可以原样下发的属性名（Dart 侧大小写敏感）。
  ///
  /// Java Pattern 对同一批属性有两种写法：`\p{L}`/`\p{Lu}`（通用类别缩写）
  /// 与 `\p{IsAlphabetic}`（二元属性）；Dart 的属性名里通用类别用 `L`/`Lu`
  /// 这种短名、二元属性用下划线长名，两者都**不接受** `Is` 前缀，并且拒绝
  /// `Titlecase`/`Digit` 这类别名。这里只做名字映射，把区间表无法覆盖的属性
  ///（`\p{L}`、`\p{Cn}` 都没法写成有限区间表）交给 Dart 自己的属性类。
  static String? _dartProperty(String name) {
    final key = _normalizeProperty(name);
    // `\p{In…}` 按 Java 口径只查块；块表里没有就是未收录属性。
    if (key.startsWith('in')) return null;
    final bare = key.startsWith('is') ? key.substring(2) : key;
    for (final category in _generalCategories) {
      if (category.toLowerCase() == bare) return category;
    }
    return _binaryProperties[bare];
  }

  /// 通用类别（Java Pattern 文档的单字母大类与两字母子类）。
  static const List<String> _generalCategories = <String>[
    'L', 'Lu', 'Ll', 'Lt', 'Lm', 'Lo', //
    'M', 'Mn', 'Mc', 'Me',
    'N', 'Nd', 'Nl', 'No',
    'P', 'Pc', 'Pd', 'Ps', 'Pe', 'Pi', 'Pf', 'Po',
    'S', 'Sm', 'Sc', 'Sk', 'So',
    'Z', 'Zs', 'Zl', 'Zp',
    'C', 'Cc', 'Cf', 'Cs', 'Co', 'Cn',
  ];

  /// 二元属性：Java 名（去 `Is` 前缀后的归一形态）→ Dart 属性名。
  ///
  /// 只收 Java Pattern 文档列出、且 Dart 实测接受的项：`Titlecase`/`Digit`
  /// 在 Dart 侧不存在（分别用 `Lt`/`Nd` 表达），`Grapheme_Link`/`Hyphen`
  /// Dart 也不认（保持显式不支持，见文档残余）。
  static const Map<String, String> _binaryProperties = <String, String>{
    'alphabetic': 'Alphabetic',
    'ideographic': 'Ideographic',
    'letter': 'L',
    'lowercase': 'Lowercase',
    'uppercase': 'Uppercase',
    'titlecase': 'Lt',
    'punctuation': 'P',
    'control': 'Cc',
    'whitespace': 'White_Space',
    'digit': 'Nd',
    'hexdigit': 'Hex_Digit',
    'joincontrol': 'Join_Control',
    'noncharactercodepoint': 'Noncharacter_Code_Point',
    'assigned': 'Assigned',
    'defaultignorablecodepoint': 'Default_Ignorable_Code_Point',
    'deprecated': 'Deprecated',
    'diacritic': 'Diacritic',
    'extender': 'Extender',
    'graphemebase': 'Grapheme_Base',
    'graphemeextend': 'Grapheme_Extend',
    'math': 'Math',
    'quotationmark': 'Quotation_Mark',
    'radical': 'Radical',
    'softdotted': 'Soft_Dotted',
    'terminalpunctuation': 'Terminal_Punctuation',
    'unifiedideograph': 'Unified_Ideograph',
    'variationselector': 'Variation_Selector',
    'bidicontrol': 'Bidi_Control',
    'bidimirrored': 'Bidi_Mirrored',
    'dash': 'Dash',
    'sentenceterminal': 'Sentence_Terminal',
    'patternsyntax': 'Pattern_Syntax',
    'patternwhitespace': 'Pattern_White_Space',
  };

  /// Java POSIX 字符类（`\p{Lower}`/`\p{Alpha}` 等）→ 区间表。
  ///
  /// Java 对这批名字用的是 `java.util.regex` 里写死的 **US-ASCII** 集合，
  /// 不是同名 Unicode 属性（`\p{Alpha}` 只认 `A-Za-z`，不认 `\p{Alphabetic}`）。
  static const Map<String, List<int>> _posixRanges = <String, List<int>>{
    'lower': <int>[0x61, 0x7A],
    'upper': <int>[0x41, 0x5A],
    'ascii': <int>[0x00, 0x7F],
    'alpha': <int>[0x41, 0x5A, 0x61, 0x7A],
    'digit': <int>[0x30, 0x39],
    'alnum': <int>[0x30, 0x39, 0x41, 0x5A, 0x61, 0x7A],
    'punct': <int>[0x21, 0x2F, 0x3A, 0x40, 0x5B, 0x60, 0x7B, 0x7E],
    'graph': <int>[0x21, 0x7E],
    'print': <int>[0x20, 0x7E],
    'blank': <int>[0x09, 0x09, 0x20, 0x20],
    'cntrl': <int>[0x00, 0x1F, 0x7F, 0x7F],
    'xdigit': <int>[0x30, 0x39, 0x41, 0x46, 0x61, 0x66],
    'space': <int>[0x09, 0x0D, 0x20, 0x20],
  };

  /// 区间表 → 类外的可量化片段。
  ///
  /// 码点语义下整表进一个字符类（补充平面写 `\u{…}`）；码元语义下补充平面
  /// 只能拆成「前导代理 + 尾随代理」的相邻两段。
  static String _propertyPattern(List<int> ranges, {required bool unicode}) {
    if (unicode) return '[${_classBody(ranges, unicode: true)}]';
    final astral = _astralParts(ranges);
    final bmp = _bmpClassBody(ranges);
    if (astral.isEmpty) return '[$bmp]';
    final parts = <String>[
      if (bmp.isNotEmpty) '[$bmp]',
      ...astral,
    ];
    return parts.length == 1 ? parts.first : '(?:${parts.join('|')})';
  }

  /// 区间表 → 字符类**成员**文本（不含方括号）。
  static String _classBody(List<int> ranges, {required bool unicode}) {
    final b = StringBuffer();
    for (var i = 0; i + 1 < ranges.length; i += 2) {
      final lo = ranges[i];
      final hi = ranges[i + 1];
      if (!unicode && hi > 0xFFFF) {
        // 码元语义下字符类里放不下补充平面（代理对各算一个成员，语义不同）。
        throw const _UnicodeRequired();
      }
      b.write(_codePoint(lo, unicode: unicode));
      if (hi > lo) {
        b.write('-');
        b.write(_codePoint(hi, unicode: unicode));
      }
    }
    return b.toString();
  }

  /// 码点 → 转义文本：BMP 用 `\uXXXX`，补充平面在码点语义下用 `\u{…}`。
  static String _codePoint(int cp, {required bool unicode}) {
    if (unicode && cp > 0xFFFF) return '\\u{${cp.toRadixString(16)}}';
    return _escapeCodePoint(cp);
  }

  /// 区间表在 `[0, 0x10FFFF]` 上的补集（`\P{…}` 用）。
  ///
  /// 先归一（排序 + 合并相邻/重叠）再取空隙：Java 的 `\P{X}` 是码点层面的
  /// 补类，含未分配码点与孤立代理区。
  static List<int> _complementRanges(List<int> ranges) {
    final sorted = <List<int>>[];
    for (var i = 0; i + 1 < ranges.length; i += 2) {
      sorted.add(<int>[ranges[i], ranges[i + 1]]);
    }
    sorted.sort((a, b) => a[0].compareTo(b[0]));
    final merged = <List<int>>[];
    for (final r in sorted) {
      if (merged.isNotEmpty && r[0] <= merged.last[1] + 1) {
        if (r[1] > merged.last[1]) merged.last[1] = r[1];
      } else {
        merged.add(<int>[r[0], r[1]]);
      }
    }
    final out = <int>[];
    var next = 0;
    for (final r in merged) {
      if (r[0] > next) {
        out..add(next)..add(r[0] - 1);
      }
      if (r[1] + 1 > next) next = r[1] + 1;
    }
    if (next <= 0x10FFFF) {
      out..add(next)..add(0x10FFFF);
    }
    return out;
  }

  static String _bmpClassBody(List<int> ranges) {
    final b = StringBuffer();
    for (var i = 0; i + 1 < ranges.length; i += 2) {
      final lo = ranges[i];
      if (lo > 0xFFFF) continue;
      final hi = ranges[i + 1] > 0xFFFF ? 0xFFFF : ranges[i + 1];
      b.write(_escapeCodePoint(lo));
      if (hi > lo) {
        b.write('-');
        b.write(_escapeCodePoint(hi));
      }
    }
    return b.toString();
  }

  /// 补充平面区间 → 代理对分段（同 trail 范围的连续 lead 合并成一段）。
  static List<String> _astralParts(List<int> ranges) {
    final parts = <String>[];
    for (var i = 0; i + 1 < ranges.length; i += 2) {
      final lo = ranges[i] < 0x10000 ? 0x10000 : ranges[i];
      final hi = ranges[i + 1];
      if (hi < 0x10000 || lo > hi) continue;
      final firstLead = 0xD800 + ((lo - 0x10000) >> 10);
      final lastLead = 0xD800 + ((hi - 0x10000) >> 10);
      var groupLead = firstLead;
      var groupTrailLo = 0xDC00 + ((lo - 0x10000) & 0x3FF);
      var groupTrailHi =
          firstLead == lastLead ? 0xDC00 + ((hi - 0x10000) & 0x3FF) : 0xDFFF;
      for (var lead = firstLead + 1; lead <= lastLead; lead++) {
        const trailLo = 0xDC00;
        final trailHi =
            lead == lastLead ? 0xDC00 + ((hi - 0x10000) & 0x3FF) : 0xDFFF;
        if (trailLo == groupTrailLo && trailHi == groupTrailHi) continue;
        parts.add('[${_escapeCodePoint(groupLead)}-${_escapeCodePoint(lead - 1)}]'
            '[${_escapeCodePoint(groupTrailLo)}-${_escapeCodePoint(groupTrailHi)}]');
        groupLead = lead;
        groupTrailLo = trailLo;
        groupTrailHi = trailHi;
      }
      parts.add('[${_escapeCodePoint(groupLead)}-${_escapeCodePoint(lastLead)}]'
          '[${_escapeCodePoint(groupTrailLo)}-${_escapeCodePoint(groupTrailHi)}]');
    }
    return parts;
  }

  static String _escapeCodePoint(int cp) {
    final hex = cp.toRadixString(16).padLeft(4, '0');
    return '\\u$hex';
  }

  /// 翻译 [source]。永不返回 null；翻不了的构造抛
  /// [RegexCompatUnsupportedException] 或在 RegExp 编译期报错（调用方
  /// 既有 catch 兜底），**不再静默降级语义**。
  ///
  /// 先按码元语义翻译一遍：一旦用到码点语义（见 [_UnicodeRequired]），
  /// 整体重译一次并置 [RegexCompatResult.unicode]。重译而不是「就地升级」，
  /// 是因为码点语义会改变属性类/预定义类的输出形态（`\u{…}` 与代理对分段）。
  /// [multiLine] 为调用方已确定的全局 MULTILINE 语义（如整章替换里
  /// 「裸正则按行删除」的默认值）：与模式开头的 `(?m)` 等效，让非 MULTILINE
  /// 的 `$` 改写（[_translateEndAnchor]）不把逐行锚点改成整串末尾。
  static RegexCompatResult translate(String source, {bool multiLine = false}) {
    // `u` / `U` 是码点级语义：Dart 的非 unicode 模式按 UTF-16 码元匹配
    //（`.` 会拆开代理对、大小写折叠表也缺长 s / 开尔文这类简单折叠对），
    // 只要模式里出现过这两个标志就直接按码点语义翻译。
    if (_usesUnicodeFlags(source)) {
      return _translate(source, unicode: true, initialMultiLine: multiLine);
    }
    try {
      return _translate(source, unicode: false, initialMultiLine: multiLine);
    } on _UnicodeRequired {
      return _translate(source, unicode: true, initialMultiLine: multiLine);
    }
  }

  /// 模式里是否有 `u` / `U` 内联标志（跳过 `\Q…\E` 与字符类）。
  static bool _usesUnicodeFlags(String p) {
    var i = 0;
    while (i < p.length) {
      final c = p[i];
      if (c == r'\') {
        if (i + 1 < p.length && p[i + 1] == 'Q') {
          final end = p.indexOf(r'\E', i + 2);
          if (end < 0) return false;
          i = end + 2;
        } else {
          i += 2;
        }
        continue;
      }
      if (c == '[') {
        i = _skipCharClass(p, i);
        continue;
      }
      if (c == '(' && i + 1 < p.length && p[i + 1] == '?') {
        for (var j = i + 2; j < p.length; j++) {
          final f = p[j];
          if (f == 'u' || f == 'U') return true;
          if (!'ismxud-'.contains(f)) break;
        }
      }
      i++;
    }
    return false;
  }

  static RegexCompatResult _translate(String source,
      {required bool unicode, bool initialMultiLine = false}) {
    var pattern = source;
    var caseSensitive = true;
    var dotAll = false;
    var multiLine = initialMultiLine;

    var leadingFlags = '';
    final fm = _leadingFlags.firstMatch(pattern);
    if (fm != null) {
      final flags = fm.group(1)!;
      if (flags.contains('i')) caseSensitive = false;
      if (flags.contains('s')) dotAll = true;
      if (flags.contains('m')) multiLine = true;
      pattern = pattern.substring(fm.end);
      leadingFlags = flags;
    }

    // 顺序固定：先 `\Q…\E`（引用段里的 `\p` 是字面量），再 `\p{…}`
    //（属性整体是一个可量化单元），再中途标志（按作用域展开），
    // 最后占有量词（此时属性/引用段都已是完整单元）。
    //
    // 顺序依据：Java `\p{IsHan}*+}` 里 `*+` 作用于整个属性类；若占有量词
    // 先跑，`*+` 会落到属性文本末尾的 `}` 上。
    pattern = _translateQuote(pattern);
    // Java 专有转义（`\A \z \Z \R \h \v \x{…}`，§164 R50-08）：先于其它改写，
    // 避免 `_expandInlineFlags` / `_escapeEnd` 把它们当普通两字符转义原样下放。
    pattern = _translateJavaEscapes(pattern, unicode: unicode);
    // 字符类首 `]` 统一归一为 `\]`（§164 R50-10）：必须对所有路径生效，而不是
    // 只在 `\p` 属性改写或内联大小写展开两条分支里。
    pattern = _normalizeClassHeads(pattern);
    pattern = _translateProperties(pattern, unicode: unicode);
    // 中途标志，或开头的 `(?d)`（UNIX_LINES 会影响 `.` 与多行锚点），或
    // 开头的 `(?x)`（COMMENTS 需要按作用域保留状态：中途 `(?-x)`/`(?x:…)`
    // 必须能恢复/重新开启空白忽略），或开头的 `(?U)` 且模式里确有受影响的
    // 转义，都必须按作用域展开；只有 `(?i)`/`(?s)`/`(?m)`/`(?u)` 且无中途
    // 切换时走全局标志。
    final unicodeClass = leadingFlags.contains('U');
    final unicodeCase = leadingFlags.contains('u') || unicodeClass;
    var expandedFlags = false;
    if (_hasInlineFlagGroups(pattern) ||
        leadingFlags.contains('d') ||
        leadingFlags.contains('x') ||
        (unicodeClass && _hasUnicodeClassEscape(pattern))) {
      expandedFlags = true;
      pattern = _expandInlineFlags(
        pattern,
        i: !caseSensitive,
        s: dotAll,
        m: multiLine,
        x: leadingFlags.contains('x'),
        u: unicodeClass,
        uc: unicodeCase,
        unixLines: leadingFlags.contains('d'),
        unicode: unicode,
      );
      // 标志已在模式文本里按作用域展开，不能再交给全局标志（否则作用域外
      // 也会被折叠/点匹配换行/多行锚点）。
      caseSensitive = true;
      dotAll = false;
      multiLine = false;
    }
    pattern = _translatePossessiveAndAtomic(pattern);
    if (!expandedFlags && !multiLine) {
      // 非 MULTILINE 的 `$`：Java 在输入末尾或最后一个行终止符之前匹配
      // （§164 R50-07）；走内联标志展开时已由 _expandInlineFlags 按作用域改写。
      pattern = _translateEndAnchor(pattern);
    }

    return RegexCompatResult(
      pattern,
      caseSensitive: caseSensitive,
      dotAll: dotAll,
      multiLine: multiLine,
      unicode: unicode,
    );
  }

  /// 中途 / 作用域内联标志组（Java `(?i)`、`(?-i)`、`(?i:…)`）。
  ///
  /// 只匹配真正的标志组：`(?:` / `(?=` / `(?!` / `(?<` 都不含标志字母，不命中。
  static final RegExp _flagSpec =
      RegExp(r'\(\?((?:-?[ismxuUd]+)+)([):])');

  /// 模式里是否出现「非开头」的内联标志组（开头一组已由 [_leadingFlags] 剥掉）。
  static bool _hasInlineFlagGroups(String p) {
    var i = 0;
    while (i < p.length) {
      final c = p[i];
      if (c == r'\') {
        i = _escapeEnd(p, i);
        continue;
      }
      if (c == '[') {
        i = _skipCharClass(p, i);
        continue;
      }
      if (c == '(' && _flagSpec.matchAsPrefix(p, i) != null) return true;
      i++;
    }
    return false;
  }

  /// 转义序列的结束位置（`\uXXXX` / `\u{…}` / `\p{…}` / `\xHH` / `\cX` /
  /// `\Q…\E` 按整段跳过，其余按两字符）。不整段跳过会把 `\u4e00` 里的 `e`
  /// 误当成字母展开，也会把 `\u{2A6DF}` 里的 `D`/`F` 误折叠。
  static int _escapeEnd(String p, int i) {
    if (i + 1 >= p.length) return p.length;
    final n = p[i + 1];
    if (n == 'u') {
      if (i + 2 < p.length && p[i + 2] == '{') {
        final close = p.indexOf('}', i + 3);
        if (close >= 0) return close + 1;
      }
      if (i + 6 <= p.length) return i + 6;
    }
    if ((n == 'p' || n == 'P') && i + 2 < p.length && p[i + 2] == '{') {
      final close = p.indexOf('}', i + 3);
      if (close >= 0) return close + 1;
    }
    if (n == 'x' && i + 4 <= p.length) return i + 4;
    if (n == 'c' && i + 3 <= p.length) return i + 3;
    if (n == 'Q') {
      final end = p.indexOf(r'\E', i + 2);
      return end < 0 ? p.length : end + 2;
    }
    return i + 2 <= p.length ? i + 2 : p.length;
  }

  static bool _isAsciiLetter(String c) {
    final code = c.codeUnitAt(0);
    return (code >= 0x41 && code <= 0x5A) || (code >= 0x61 && code <= 0x7A);
  }

  /// 把中途 / 作用域内联标志翻译成模式文本。
  ///
  /// Dart 的 `RegExp` 标志是全局的，Java 允许在任意位置开关。这里按作用域
  /// 展开：
  /// - `i`：ASCII 字母写成 `[aA]`（与 Java `CASE_INSENSITIVE` 只折叠 ASCII
  ///   一致）；`u`（UNICODE_CASE，或隐含它的 `U`）作用域内，非 ASCII 字母再
  ///   按 Unicode 简单折叠展开成等价类（`ä` → `[\u00E4\u00C4]`）；
  /// - `s`：`.` → `[\s\S]`；
  /// - `d`（UNIX_LINES）：`.` → `[^\n]`，多行锚点只认 `\n`；
  /// - `m`：`^` / `$` 展开成行终止符断言（`\r\n` 按 Java 当一个整体：`^` 不
  ///   在 `\r` 与 `\n` 之间匹配，`$` 也只在 `\r\n` 前的一个位置匹配）；
  /// - `x`（COMMENTS）：按当前作用域忽略未转义的 ASCII 空白与 `#…` 行注释；
  ///   字符类内、`\\` 转义的空白、`\Q…\E` 引用段（已由 [_translateQuote]
  ///   转成 `\xHH` 保护）保留原义；
  /// - `u` / `U`：本身不改写文本，但 `U` 作用域内 `\w`/`\d`/`\s`/`\b` 换成
  ///   Unicode 口径（`\p{…}` 与环视词边界）；该口径需要码点语义，调用方
  ///   必须以 `unicode: true` 构造。
  ///
  /// [unicode] 是本次翻译的语义模式：false 时一旦需要码点语义就抛
  /// [_UnicodeRequired]，由 [translate] 整体重译。
  static String _expandInlineFlags(
    String p, {
    bool i = false,
    bool s = false,
    bool m = false,
    bool x = false,
    bool u = false,
    bool uc = false,
    bool unixLines = false,
    bool unicode = false,
  }) {
    final out = StringBuffer();
    var curI = i;
    var curS = s;
    var curM = m;
    var curX = x;
    var curU = u;
    var curUC = uc;
    var curD = unixLines;
    var k = 0;
    while (k < p.length) {
      final c = p[k];
      if (curX) {
        // COMMENTS：未转义空白与 `#…` 行注释不参与匹配（字符类在下面单独
        // 整段复制，不受影响；`\ ` 等转义在反斜杠分支原样保留）。
        if (c == ' ' ||
            c == '\t' ||
            c == '\n' ||
            c == '\r' ||
            c == '\f' ||
            c == '\v') {
          k++;
          continue;
        }
        if (c == '#') {
          k++;
          while (k < p.length) {
            final d = p[k];
            if (d == '\n' ||
                d == '\r' ||
                d == '\u0085' ||
                d == '\u2028' ||
                d == '\u2029') {
              break;
            }
            k++;
          }
          continue;
        }
      }
      if (c == r'\') {
        final end = _escapeEnd(p, k);
        if (curU && k + 1 < p.length) {
          final repl = _unicodeClassEscape(p[k + 1], unicode: unicode);
          if (repl != null) {
            out.write(repl);
            k = end;
            continue;
          }
        }
        // `i` 作用域内转义写成的字母同样要折叠大小写：`(?i:\x41)` 在 Java
        // 里等价于 `[Aa]`（§164 R50-10 同根因变体）。
        if (curI) {
          final folded = _caseFoldEscape(p, k, end, uc: curUC);
          if (folded != null) {
            out.write(folded);
            k = end;
            continue;
          }
        }
        out.write(p.substring(k, end));
        k = end;
        continue;
      }
      if (c == '[') {
        String cls;
        int end;
        if (curX) {
          // COMMENTS 在字符类内同样忽略未转义 ASCII 空白、`#` 起行注释；
          // 注释可吞掉 `]`（Java 编译期报「未闭合字符类」，§164 R50-09）。
          final stripped = _stripCommentsClass(p, k);
          if (stripped == null) {
            throw RegexCompatUnsupportedException('COMMENTS 字符类内注释吞掉 `]`');
          }
          cls = _normalizeClassHeads(stripped.$1);
          end = stripped.$2;
        } else {
          end = _skipCharClass(p, k);
          cls = p.substring(k, end);
        }
        // `(?U)` 作用域内的 `[\w\d\s…]` 换成 Unicode 成员；`\W` 只能独占成类。
        final needsUnicode = curU && _classHasUnicodeEscape(cls);
        if (needsUnicode && !unicode) throw const _UnicodeRequired();
        cls = _expandCaseClass(cls, curI, uc: curI && curUC);
        if (needsUnicode) cls = _translateUnicodeClass(cls);
        out.write(cls);
        k = end;
        continue;
      }
      if (c == '(') {
        final m = _flagSpec.matchAsPrefix(p, k);
        if (m != null) {
          final spec = m.group(1)!;
          final on = <String>{};
          final off = <String>{};
          var negated = false;
          for (var idx = 0; idx < spec.length; idx++) {
            final ch = spec[idx];
            if (ch == '-') {
              negated = true;
              continue;
            }
            (negated ? off : on).add(ch);
          }
          for (final ch in <String>{...on, ...off}) {
            if (!'ismxuUd'.contains(ch)) {
              throw RegexCompatUnsupportedException('内联标志 (${m.group(0)}');
            }
          }
          bool nextOf(String flag, bool current) =>
              off.contains(flag) ? false : (on.contains(flag) ? true : current);
          final nextI = nextOf('i', curI);
          final nextS = nextOf('s', curS);
          final nextM = nextOf('m', curM);
          final nextX = nextOf('x', curX);
          final nextU = nextOf('U', curU);
          // Java：`U`（UNICODE_CHARACTER_CLASS）隐含 `u`（UNICODE_CASE）。
          final nextUC = nextU || nextOf('u', curUC);
          final nextD = nextOf('d', curD);
          if (m.group(2) == ':') {
            // 作用域组 `(?i:…)`：组内展开，组外壳换成非捕获组。
            final close = _matchGroupClose(p, k);
            if (close < 0) {
              throw RegexCompatUnsupportedException('未闭合的作用域标志组');
            }
            out.write('(?:');
            out.write(_expandInlineFlags(
              p.substring(m.end, close),
              i: nextI,
              s: nextS,
              m: nextM,
              x: nextX,
              u: nextU,
              uc: nextUC,
              unixLines: nextD,
              unicode: unicode,
            ));
            out.write(')');
            k = close + 1;
            continue;
          }
          // 开关组 `(?i)` / `(?-i)`：只影响当前作用域的后续文本。
          curI = nextI;
          curS = nextS;
          curM = nextM;
          curX = nextX;
          curU = nextU;
          curUC = nextUC;
          curD = nextD;
          k = m.end;
          continue;
        }
        if (p.startsWith('(?>', k)) {
          // 原子组整组交给占有量词翻译；组内标志不做展开（罕见），显式不支持。
          final close = _matchGroupClose(p, k);
          if (close < 0) throw RegexCompatUnsupportedException('原子组未闭合');
          final inner = p.substring(k + 3, close);
          if (_hasInlineFlagGroups(inner)) {
            throw RegexCompatUnsupportedException('原子组内的内联标志');
          }
          out.write(p.substring(k, close + 1));
          k = close + 1;
          continue;
        }
        // 普通分组 / 断言 / 命名组：复制前缀，组内按当前标志递归。
        var prefixEnd = k + 1;
        if (p.startsWith('(?:', k) ||
            p.startsWith('(?=', k) ||
            p.startsWith('(?!', k)) {
          prefixEnd = k + 3;
        } else if (p.startsWith('(?<=', k) || p.startsWith('(?<!', k)) {
          prefixEnd = k + 4;
        } else if (p.startsWith('(?<', k)) {
          final gt = p.indexOf('>', k + 3);
          if (gt < 0) throw RegexCompatUnsupportedException('命名分组未闭合');
          prefixEnd = gt + 1;
        }
        final close = _matchGroupClose(p, k);
        if (close < 0) {
          out.write(p.substring(k));
          break;
        }
        out.write(p.substring(k, prefixEnd));
        out.write(_expandInlineFlags(
          p.substring(prefixEnd, close),
          i: curI,
          s: curS,
          m: curM,
          x: curX,
          u: curU,
          uc: curUC,
          unixLines: curD,
          unicode: unicode,
        ));
        out.write(')');
        k = close + 1;
        continue;
      }
      if (c == '^' && curM) {
        // Java MULTILINE：`^` 在输入开头、`\n` 之后、非 `\n` 的 `\r` 之后、
        // 以及其他行终止符之后匹配；`\r\n` 之间不算行首。
        out.write(curD
            ? r'(?:^|(?<=\n))'
            : r'(?:^|(?<=\n)|(?<=\r(?!\n))|(?<=[\u0085\u2028\u2029]))');
        k++;
        continue;
      }
      if (c == r'$') {
        if (curM) {
          // `$` 在 `\r\n` 之前只匹配一次（不在 `\r` 与 `\n` 之间）。
          out.write(curD
              ? r'(?=\n|$)'
              : r'(?=\r\n|\r(?!\n)|(?<!\r)\n|[\u0085\u2028\u2029]|$)');
        } else {
          // 非 MULTILINE：输入末尾或最后一个行终止符之前（Java 语义，§164 R50-07）。
          out.write(r'(?=(?:\r\n|[\r\n\u0085\u2028\u2029])?(?![\s\S]))');
        }
        k++;
        continue;
      }
      if (c == '.' && curS) {
        out.write(r'[\s\S]');
        k++;
        continue;
      }
      if (c == '.' && curD) {
        // UNIX_LINES：只有 `\n` 算行终止符，`\r` 等可被 `.` 匹配。
        out.write(r'[^\n]');
        k++;
        continue;
      }
      if (curI && curUC) {
        // `u` / `U` 作用域：ASCII 与非 ASCII 字母都按 Unicode 简单折叠展开
        //（ASCII 也能折叠到长 s `ſ`、开尔文 `K`，与 Java 一致）。
        final code = c.codeUnitAt(0);
        if ((code < 0xD800 || code > 0xDFFF) &&
            (_isAsciiLetter(c) || code >= 0x80)) {
          final fold = _caseFoldSet(code);
          if (fold != null) {
            out.write('[${fold.map(_escapeCodePoint).join()}]');
            k++;
            continue;
          }
        }
      } else if (curI && _isAsciiLetter(c)) {
        out.write('[${c.toLowerCase()}${c.toUpperCase()}]');
        k++;
        continue;
      }
      out.write(c);
      k++;
    }
    return out.toString();
  }

  /// 字符类在 `i` 作用域内的展开：ASCII 字母补上另一种大小写；
  /// [uc]（`u`/`U` 作用域）时非 ASCII 字母按 Unicode 简单折叠补全等价类。
  static String _expandCaseClass(String cls, bool on, {bool uc = false}) {
    if (!on || cls.length < 2) return cls;
    // POSIX 字符类（`[[:alpha:]]`）里有嵌套的 `[`，逐个字符展开会改坏类名；
    // 这类写法不进大小写展开（比 Java 窄，但不会产出错误模式）。
    if (cls.contains('[[:')) return cls;
    final body = cls.substring(1, cls.length - 1);
    final out = StringBuffer('[');
    var k = 0;
    if (k < body.length && body[k] == '^') {
      out.write('^');
      k++;
    }
    // 首 `]` 在 Java 是字面成员；Dart 的 `[]` 是空类，写成 `\]`。
    if (k < body.length && body[k] == ']') {
      out.write(r'\]');
      k++;
    }
    while (k < body.length) {
      final c = body[k];
      if (c == r'\') {
        final end = _escapeEnd(body, k);
        final folded =
            on ? _caseFoldEscape(body, k, end, uc: uc, inClass: true) : null;
        out.write(folded ?? body.substring(k, end));
        k = end;
        continue;
      }
      // `a-z` / `A-Z`：两端都是 ASCII 字母时展开成两段。
      if (k + 2 < body.length &&
          body[k + 1] == '-' &&
          body[k + 2] != ']' &&
          _isAsciiLetter(c) &&
          _isAsciiLetter(body[k + 2])) {
        final lo = c;
        final hi = body[k + 2];
        out.write('${lo.toLowerCase()}-${hi.toLowerCase()}');
        out.write('${lo.toUpperCase()}-${hi.toUpperCase()}');
        k += 3;
        continue;
      }
      if (_isAsciiLetter(c)) {
        if (uc) {
          final fold = _caseFoldSet(c.codeUnitAt(0));
          out.write(fold == null
              ? '${c.toLowerCase()}${c.toUpperCase()}'
              : fold.map(_escapeCodePoint).join());
        } else {
          out.write('${c.toLowerCase()}${c.toUpperCase()}');
        }
        k++;
        continue;
      }
      // 非 ASCII 的 `x-y` 区间：`u`/`U` 作用域下把区间内码点的简单折叠
      // 等价类补成额外成员（Java 的类内区间就是逐个成员折叠，折叠结果不必
      // 落在区间内：`[ä-ö]` 认 `Ä`/`Ö`）。
      if (k + 2 < body.length &&
          body[k + 1] == '-' &&
          body[k + 2] != ']') {
        out.write(body.substring(k, k + 3));
        if (uc) {
          final extras =
              _foldRangeMembers(c.codeUnitAt(0), body[k + 2].codeUnitAt(0));
          if (extras != null) {
            for (final cp in extras) {
              out.write(_escapeCodePoint(cp));
            }
          }
        }
        k += 3;
        continue;
      }
      if (uc) {
        final code = c.codeUnitAt(0);
        if (code >= 0x80 && (code < 0xD800 || code > 0xDFFF)) {
          final fold = _caseFoldSet(code);
          if (fold != null) {
            out.write(fold.map(_escapeCodePoint).join());
            k++;
            continue;
          }
        }
      }
      out.write(c);
      k++;
    }
    out.write(']');
    return out.toString();
  }

  /// 是否出现受 `(?U)`（UNICODE_CHARACTER_CLASS）影响的字符类转义。
  static bool _hasUnicodeClassEscape(String p) {
    var i = 0;
    while (i + 1 < p.length) {
      if (p[i] != r'\') {
        i++;
        continue;
      }
      final n = p[i + 1];
      if (n == 'Q') {
        final end = p.indexOf(r'\E', i + 2);
        if (end < 0) return false;
        i = end + 2;
        continue;
      }
      if (n == 'w' ||
          n == 'W' ||
          n == 'd' ||
          n == 'D' ||
          n == 's' ||
          n == 'S' ||
          n == 'b' ||
          n == 'B') {
        return true;
      }
      i += 2;
    }
    return false;
  }

  /// `(?U)` 作用域内、**类外**的预定义类转义 → Unicode 等价写法。
  ///
  /// 返回 null 表示不是受 `U` 影响的转义。需要码点语义时先抛
  /// [_UnicodeRequired]，由 [translate] 以 `unicode: true` 重译。
  static String? _unicodeClassEscape(String escape, {required bool unicode}) {
    final affected = 'wWdDsSbB'.contains(escape) && escape.length == 1;
    if (!affected) return null;
    if (!unicode) throw const _UnicodeRequired();
    switch (escape) {
      case 'w':
        return _unicodeWordSet;
      case 'W':
        return _unicodeNotWordSet;
      case 'd':
        return r'\p{Nd}';
      case 'D':
        return r'\P{Nd}';
      case 's':
        return r'\p{White_Space}';
      case 'S':
        return r'\P{White_Space}';
      case 'b':
        return _unicodeWordBoundary;
      default:
        return _unicodeNotWordBoundary;
    }
  }

  /// 字符类里是否含受 `(?U)` 影响的转义。
  ///
  /// `\b`/`\B` 在 Java 的字符类里是语法错误（`[\b]` 编译不过），Dart 的
  /// `[\b]` 是退格，两者都不改；只认 `\w \W \d \D \s \S`。
  static bool _classHasUnicodeEscape(String cls) =>
      RegExp(r'\\[wWdDsS]').hasMatch(cls);

  /// 类内的 `\w \d \s \D \S` → 属性类成员；`\W` 是**补集**成员，Dart 的字符
  /// 类里没有语法位置放补集，所以改成类外表达：
  ///
  /// * `[\W]` → `[^词集合]`，`[^\W]` → `[词集合]`（独占成类，直接替换）；
  /// * `[a\W]` → `(?:[a]|[^词集合])`（并集）；
  /// * `[^a\W]` → `(?:(?=词集合)[^a])`（词集合 ∩ a 的补集）。
  ///
  /// 第三种写法用前瞻约束「是词字符」再取 `[^a]`，与 Java 的
  /// `[^a\W] = 词集合 \ a` 语义一致（Java 的类内 `\W` 也是码点层面取补）。
  static String _translateUnicodeClass(String cls) {
    var body = cls.substring(1, cls.length - 1);
    var negated = false;
    if (body.startsWith('^')) {
      negated = true;
      body = body.substring(1);
    }
    if (body == r'\W') return negated ? _unicodeWordSet : _unicodeNotWordSet;
    if (_hasWordComplement(body)) {
      final rest = _stripWordComplements(body);
      if (rest.isEmpty) {
        return negated ? _unicodeWordSet : _unicodeNotWordSet;
      }
      final inner = _translateUnicodeClass(negated ? '[^$rest]' : '[$rest]');
      return negated
          ? '(?:(?=$_unicodeWordSet)$inner)'
          : '(?:$inner|$_unicodeNotWordSet)';
    }
    final out = StringBuffer('[');
    if (negated) out.write('^');
    var k = 0;
    // 首 `]` 在 Java 是字面成员；没经过大小写展开时还留着裸 `]`。
    if (k < body.length && body[k] == ']') {
      out.write(r'\]');
      k++;
    }
    while (k < body.length) {
      final c = body[k];
      if (c != r'\') {
        out.write(c);
        k++;
        continue;
      }
      final end = _escapeEnd(body, k);
      switch (k + 1 < body.length ? body[k + 1] : '') {
        case 'w':
          out.write(_unicodeWordBody);
          break;
        case 'd':
          out.write(r'\p{Nd}');
          break;
        case 'D':
          out.write(r'\P{Nd}');
          break;
        case 's':
          out.write(r'\p{White_Space}');
          break;
        case 'S':
          out.write(r'\P{White_Space}');
          break;
        default:
          out.write(body.substring(k, end));
      }
      k = end;
    }
    out.write(']');
    return out.toString();
  }

  /// 类体里是否有 `\W`（补集成员）。
  static bool _hasWordComplement(String body) {
    var k = 0;
    while (k < body.length) {
      if (body[k] != r'\') {
        k++;
        continue;
      }
      if (k + 1 < body.length && body[k + 1] == 'W') return true;
      k = _escapeEnd(body, k);
    }
    return false;
  }

  /// 去掉类体里的 `\W` 成员，剩下的成员文本（可以直接再包成 `[…]`）。
  static String _stripWordComplements(String body) {
    final out = StringBuffer();
    var k = 0;
    while (k < body.length) {
      if (body[k] != r'\') {
        out.write(body[k]);
        k++;
        continue;
      }
      final end = _escapeEnd(body, k);
      if (k + 1 < body.length && body[k + 1] == 'W') {
        k = end;
        continue;
      }
      out.write(body.substring(k, end));
      k = end;
    }
    var text = out.toString();
    // 剩余成员若以 `]` 开头（Java 的字面首 `]`），再包成类时必须转义。
    if (text.startsWith(']')) text = '\\$text';
    return text;
  }

  /// Unicode 简单大小写折叠等价集（`u`/`U` 作用域内的 `i` 用）。
  ///
  /// 用 `toUpperCase`/`toLowerCase` 往返求闭包，必要时补上
  /// [_extraCasePeers]：`σ→Σ→σ`、`ς→Σ→σ`、`ſ→S→s`、开尔文 `K→k` 都能收敛。
  /// 返回 null 表示没有可观察的大小写差异（含全长折叠，Java 的简单折叠
  /// 同样不折叠这类字符）。
  static List<int>? _caseFoldSet(int code) {
    final set = <int>{code};
    var frontier = <int>[code];
    for (var round = 0; round < 4 && frontier.isNotEmpty; round++) {
      final next = <int>[];
      for (final point in frontier) {
        final ch = String.fromCharCode(point);
        for (final mapped in <String>[ch.toUpperCase(), ch.toLowerCase()]) {
          if (mapped.length != 1) continue;
          final c = mapped.codeUnitAt(0);
          if (set.add(c)) next.add(c);
        }
        final peer = _extraCasePeers[point];
        if (peer != null && set.add(peer)) next.add(peer);
      }
      frontier = next;
    }
    if (set.length < 2) return null;
    return set.toList()..sort();
  }

  /// 字符类内 `[x-y]` 区间在 `u`/`U` 下要补出的折叠成员。
  ///
  /// Java 的类内区间是「逐个成员折叠」，折叠结果不必落在区间内：`[ä-ö]`
  /// 除其中的小写字母外还认 `Ä`/`Ö`。Dart 只能手写成员，所以把区间内每个
  /// 码点的简单折叠等价集里的**区间外**成员收集出来（区间外成员本身也会被
  /// 折叠，故只补一层足够）。区间过宽直接放弃（返回 null，保持原样），
  /// 避免为一个 `[a-\uFFFF]` 式写法生成巨型字符类。
  static List<int>? _foldRangeMembers(int lo, int hi) {
    if (hi < lo) return null;
    if (hi - lo > _foldRangeMaxLength) return null;
    final extra = <int>{};
    for (var cp = lo; cp <= hi; cp++) {
      if (cp >= 0xD800 && cp <= 0xDFFF) continue; // 孤立代理没有折叠
      final fold = _caseFoldSet(cp);
      if (fold == null) continue;
      for (final member in fold) {
        // 只补 BMP 成员：区间在码元层面表达，补充平面折叠对写不进来。
        if (member >= lo && member <= hi) continue;
        if (member > 0xFFFF) continue;
        extra.add(member);
      }
    }
    if (extra.isEmpty) return null;
    return extra.toList()..sort();
  }

  /// [_foldRangeMembers] 的区间宽度上限（超过就不折叠，保持原样）。
  static const int _foldRangeMaxLength = 1024;

  /// 单元是否可能匹配空串（保守：无法证明非空时按可空处理）。
  ///
  /// 占有量词的断言等价式依赖「吃满后单元在边界处不再匹配」；单元本身可空
  /// 时该断言恒失败，模式会变成永不命中（审计 G29-06）。
  static bool _isNullable(String unit) => _nullable(unit);

  static bool _nullable(String s) {
    var i = 0;
    var branchNullable = true;
    while (i < s.length) {
      final c = s[i];
      if (c == '|') {
        if (branchNullable) return true;
        branchNullable = true;
        i++;
        continue;
      }
      if (c == '^' || c == r'$') {
        i++;
        continue;
      }
      var atomNullable = false;
      var next = i + 1;
      if (c == r'\') {
        if (i + 1 < s.length) {
          final n = s[i + 1];
          atomNullable = n == 'b' ||
              n == 'B' ||
              n == 'A' ||
              n == 'z' ||
              n == 'Z' ||
              n == 'G';
          next = i + 2;
        }
      } else if (c == '[') {
        next = _skipCharClass(s, i);
      } else if (c == '(') {
        final close = _matchGroupClose(s, i);
        if (close < 0) return true;
        final head = s.substring(i + 1, close);
        if (head.startsWith('?=') ||
            head.startsWith('?!') ||
            head.startsWith('?<=') ||
            head.startsWith('?<!')) {
          atomNullable = true;
        } else if (head.startsWith('?:')) {
          atomNullable = _nullable(head.substring(2));
        } else if (head.startsWith('?<')) {
          final gt = head.indexOf('>');
          atomNullable = gt >= 0 ? _nullable(head.substring(gt + 1)) : true;
        } else if (head.startsWith('?')) {
          return true;
        } else {
          atomNullable = _nullable(head);
        }
        next = close + 1;
      }
      // 量化符：`*`/`?` 或下界为 0 的 `{}` 都可空；`+`/`{n>=1}` 取决于单元。
      var j = next;
      var quantNullable = atomNullable;
      var sawQuant = false;
      if (j < s.length) {
        final q = s[j];
        if (q == '*' || q == '?') {
          quantNullable = true;
          j++;
          sawQuant = true;
        } else if (q == '+') {
          quantNullable = atomNullable;
          j++;
          sawQuant = true;
        } else if (q == '{') {
          final m = _braceQuantifier.firstMatch(s.substring(j));
          if (m != null) {
            final lower = int.tryParse(m.group(1) ?? '') ?? 1;
            quantNullable = atomNullable || lower == 0;
            j += m.end;
            sawQuant = true;
          }
        }
        if (sawQuant && j < s.length && (s[j] == '?' || s[j] == '+')) j++;
      }
      if (!quantNullable) branchNullable = false;
      i = j;
    }
    return branchNullable;
  }

  /// `\Q…\E` → 转义后的字面量（`\E` 缺省时直到串尾都是字面量）。
  /// 字符类内的引用段还需转义 `-`：Java 里 `[\Qa-z\E]` 是三个字面成员
  /// `a`、`-`、`z`，不转义会被 Dart 当成区间 `a-z`（§164 R50-10 同根因）。
  static String _translateQuote(String p) {
    if (!p.contains(r'\Q')) return p;
    final buf = StringBuffer();
    var i = 0;
    var inClass = false;
    var classHead = false;
    while (i < p.length) {
      final c = p[i];
      if (c == r'\') {
        if (i + 1 < p.length && p[i + 1] == 'Q') {
          final end = p.indexOf(r'\E', i + 2);
          final literal =
              end < 0 ? p.substring(i + 2) : p.substring(i + 2, end);
          // 引用段是字面量：除语法字符外，空白与 `#` 也必须保护——`(?x)` 的
          // COMMENTS 展开会忽略未转义空白、把 `#` 当行注释起点。统一写成
          // `\xHH`（Dart/Java 同义），避免对空白做 `\ ` 身份转义在 unicode
          // 模式下不合法。
          var esc = _escapeSpecial(literal).replaceAllMapped(
              RegExp(r'[ \t\n\r\f\v#]'),
              (m) =>
                  '\\x${m.group(0)!.codeUnitAt(0).toRadixString(16).padLeft(2, '0')}');
          if (inClass) esc = esc.replaceAll('-', r'\-');
          buf.write(esc);
          if (inClass && literal.isNotEmpty) classHead = false;
          i = end < 0 ? p.length : end + 2;
          continue;
        }
        final end = _escapeEnd(p, i);
        buf.write(p.substring(i, end));
        if (inClass) classHead = false;
        i = end;
        continue;
      }
      if (c == '[' && !inClass) {
        inClass = true;
        classHead = true;
      } else if (c == ']' && inClass) {
        if (classHead) {
          classHead = false;
        } else {
          inClass = false;
        }
      } else if (inClass && classHead && c != '^') {
        classHead = false;
      }
      buf.write(c);
      i++;
    }
    return buf.toString();
  }

  // ---------------------------------------------------------------------------
  // Java 专有转义 / 锚点 / 字符类首 `]` 归一（§164 R50-07…R50-10）
  // ---------------------------------------------------------------------------

  static const String _horizontalWsClass =
      r'[\x20\t\xA0\u1680\u180e\u2000-\u200a\u202f\u205f\u3000]';
  static const String _horizontalWsBody =
      r'\x20\t\xA0\u1680\u180e\u2000-\u200a\u202f\u205f\u3000';
  static const String _verticalWsClass = r'[\n\x0B\f\r\u0085\u2028\u2029]';
  static const String _verticalWsBody = r'\n\x0B\f\r\u0085\u2028\u2029';
  static const String _anyLineBreak =
      r'(?:\r\n|[\n\x0B\f\r\u0085\u2028\u2029])';

  /// Java `\Z` / 非 MULTILINE `$`：输入末尾或最后一个行终止符之前
  /// （`\r\n` 当作一个整体，只在 `\r` 之前匹配一次）。
  static const String _javaEndAssertion =
      r'(?=(?:\r\n|[\r\n\u0085\u2028\u2029])?(?![\s\S]))';

  /// Java 专有转义表：`\A \z \Z \R \h \v \x{…}`；`\G` 无 Dart 等价，显式失败。
  /// 在 `\Q…\E` 展开之后运行，因此引用段里的这些字符已是字面 `\xHH`。
  static String _translateJavaEscapes(String p, {required bool unicode}) {
    if (!p.contains(r'\')) return p;
    final out = StringBuffer();
    var i = 0;
    var inClass = false;
    var classHead = false;
    while (i < p.length) {
      final c = p[i];
      if (c == r'\') {
        final end = _escapeEnd(p, i);
        final n = i + 1 < p.length ? p[i + 1] : '';
        if (inClass) classHead = false;
        switch (n) {
          case 'A':
            if (inClass) throw RegexCompatUnsupportedException(r'[\A]');
            out.write(r'(?<![\s\S])');
            i = end;
            continue;
          case 'z':
            if (inClass) throw RegexCompatUnsupportedException(r'[\z]');
            out.write(r'(?![\s\S])');
            i = end;
            continue;
          case 'Z':
            if (inClass) throw RegexCompatUnsupportedException(r'[\Z]');
            out.write(_javaEndAssertion);
            i = end;
            continue;
          case 'G':
            throw RegexCompatUnsupportedException(r'\G');
          case 'R':
            if (inClass) throw RegexCompatUnsupportedException(r'[\R]');
            out.write(_anyLineBreak);
            i = end;
            continue;
          case 'h':
            out.write(inClass ? _horizontalWsBody : _horizontalWsClass);
            i = end;
            continue;
          case 'H':
            if (inClass) throw RegexCompatUnsupportedException(r'[\H]');
            out.write(
                r'[^\x20\t\xA0\u1680\u180e\u2000-\u200a\u202f\u205f\u3000]');
            i = end;
            continue;
          case 'v':
            out.write(inClass ? _verticalWsBody : _verticalWsClass);
            i = end;
            continue;
          case 'V':
            if (inClass) throw RegexCompatUnsupportedException(r'[\V]');
            out.write(r'[^\n\x0B\f\r\u0085\u2028\u2029]');
            i = end;
            continue;
          case 'x':
            if (i + 2 < p.length && p[i + 2] == '{') {
              final close = p.indexOf('}', i + 3);
              if (close < 0) throw RegexCompatUnsupportedException(r'\x{');
              final hex = p.substring(i + 3, close);
              final cp = int.tryParse(hex, radix: 16);
              if (cp == null || cp < 0 || cp > 0x10FFFF) {
                throw RegexCompatUnsupportedException('\\x{$hex}');
              }
              if (!unicode) throw const _UnicodeRequired();
              out.write('\\u{${cp.toRadixString(16)}}');
              i = close + 1;
              continue;
            }
            out.write(p.substring(i, end));
            i = end;
            continue;
          default:
            out.write(p.substring(i, end));
            i = end;
            continue;
        }
      }
      if (!inClass) {
        if (c == '[') {
          inClass = true;
          classHead = true;
        }
      } else if (c == ']') {
        if (classHead) {
          classHead = false;
        } else {
          inClass = false;
        }
      } else if (classHead && c != '^') {
        classHead = false;
      }
      out.write(c);
      i++;
    }
    return out.toString();
  }

  /// 把所有路径上的 Java 字符类首 `]`（`[` 或 `[^` 之后）归一为 `\]`：
  /// Dart/JS 的 `[]` 是空类，不归一化时 `[]a]` 的成员集合与 Java 相反。
  static String _normalizeClassHeads(String p) {
    if (!p.contains(']')) return p;
    final out = StringBuffer();
    var i = 0;
    while (i < p.length) {
      final c = p[i];
      if (c == r'\') {
        final end = _escapeEnd(p, i);
        out.write(p.substring(i, end));
        i = end;
        continue;
      }
      if (c != '[') {
        out.write(c);
        i++;
        continue;
      }
      out.write('[');
      i++;
      if (i < p.length && p[i] == '^') {
        out.write('^');
        i++;
      }
      if (i < p.length && p[i] == ']') {
        out.write(r'\]');
        i++;
      }
      while (i < p.length) {
        final d = p[i];
        if (d == r'\') {
          final end = _escapeEnd(p, i);
          out.write(p.substring(i, end));
          i = end;
          continue;
        }
        out.write(d);
        i++;
        if (d == ']') break;
      }
    }
    return out.toString();
  }

  /// `(?x)` COMMENTS 模式下扫描一个字符类：类内未转义 ASCII 空白与 `#…`
  /// 行注释被忽略（Java 口径）；注释可吞掉 `]`，此时返回 null（Java 编译失败）。
  static (String, int)? _stripCommentsClass(String p, int start) {
    final out = StringBuffer('[');
    var i = start + 1;
    var atHead = true;
    while (i < p.length) {
      final c = p[i];
      if (c == r'\') {
        final end = _escapeEnd(p, i);
        out.write(p.substring(i, end));
        i = end;
        atHead = false;
        continue;
      }
      if (atHead && c == '^' && out.length == 1) {
        out.write(c);
        i++;
        continue;
      }
      if (c == ' ' ||
          c == '\t' ||
          c == '\n' ||
          c == '\r' ||
          c == '\f' ||
          c == '\v') {
        i++;
        continue;
      }
      if (c == '#') {
        i++;
        while (i < p.length) {
          final d = p[i];
          if (d == '\n' ||
              d == '\r' ||
              d == '\u0085' ||
              d == '\u2028' ||
              d == '\u2029') {
            break;
          }
          i++;
        }
        continue;
      }
      if (c == ']') {
        if (atHead) {
          out.write(r'\]');
          i++;
          atHead = false;
          continue;
        }
        out.write(']');
        return (out.toString(), i + 1);
      }
      out.write(c);
      atHead = false;
      i++;
    }
    return null;
  }

  /// 非 MULTILINE（未走内联标志展开）时把类外未转义的 `$` 改写为 Java 语义。
  static String _translateEndAnchor(String p) {
    if (!p.contains(r'$')) return p;
    final out = StringBuffer();
    var i = 0;
    while (i < p.length) {
      final c = p[i];
      if (c == r'\') {
        final end = _escapeEnd(p, i);
        out.write(p.substring(i, end));
        i = end;
        continue;
      }
      if (c == '[') {
        final end = _skipCharClass(p, i);
        out.write(p.substring(i, end));
        i = end;
        continue;
      }
      if (c == r'$') {
        out.write(_javaEndAssertion);
        i++;
        continue;
      }
      out.write(c);
      i++;
    }
    return out.toString();
  }

  /// 解码转义序列代表的单个码点（`\xHH` / `\uHHHH` / `\u{…}`）；否则 null。
  static int? _escapedCodePoint(String p, int i, int end) {
    if (i + 1 >= p.length) return null;
    final n = p[i + 1];
    if (n == 'x' && end == i + 4) {
      return int.tryParse(p.substring(i + 2, end), radix: 16);
    }
    if (n == 'u') {
      if (i + 2 < p.length && p[i + 2] == '{') {
        final close = p.indexOf('}', i + 3);
        if (close >= 0 && end == close + 1) {
          return int.tryParse(p.substring(i + 3, close), radix: 16);
        }
        return null;
      }
      if (end == i + 6) return int.tryParse(p.substring(i + 2, end), radix: 16);
    }
    return null;
  }

  /// `i` 作用域内把转义写成的 ASCII 字母（或 `u` 作用域的非 ASCII 字母）
  /// 按大小写展开：`(?i:\x41)` → `[Aa]`；[inClass] 时返回类体成员（无括号）。
  static String? _caseFoldEscape(String p, int i, int end,
      {required bool uc, bool inClass = false}) {
    final cp = _escapedCodePoint(p, i, end);
    if (cp == null) return null;
    String join(Iterable<int> cps) =>
        cps.map(_escapeCodePoint).join();
    if (cp < 0x80) {
      final ch = String.fromCharCode(cp);
      if (!_isAsciiLetter(ch)) return null;
      if (uc) {
        final fold = _caseFoldSet(cp);
        if (fold != null) {
          final members = join(fold);
          return inClass ? members : '[$members]';
        }
      }
      final members = '${ch.toLowerCase()}${ch.toUpperCase()}';
      return inClass ? members : '[$members]';
    }
    if (!uc) return null;
    final fold = _caseFoldSet(cp);
    if (fold == null) return null;
    final members = join(fold);
    return inClass ? members : '[$members]';
  }

  static String _escapeSpecial(String s) =>
      s.replaceAllMapped(_specials, (m) => '\\${m.group(0)!}');

  // ---------------------------------------------------------------------------
  // 占有量词与原子组的忠实翻译
  // ---------------------------------------------------------------------------

  /// 单趟扫描：处理 `(?>…)` 原子组与 `*+ / ++ / ?+ / {n,}+` 占有量词。
  ///
  /// 采用「待定单元」机制：最近一个可量化单元（字面字符 / 转义序列 /
  /// 字符类 / 分组）先不写入输出，紧随其后的量化符决定是原样输出（贪婪/
  /// 惰性）、还是重写为占有等价形式。
  static String _translatePossessiveAndAtomic(String p) {
    if (!p.contains('+') && !p.contains('(?>')) return p;
    final out = StringBuffer();
    // 待定单元：[源串起点, 已翻译文本]。null 表示当前无可量化单元。
    var pendingStart = -1;
    var pendingText = '';

    void flush() {
      if (pendingStart >= 0) {
        out.write(pendingText);
        pendingStart = -1;
        pendingText = '';
      }
    }

    var i = 0;
    while (i < p.length) {
      final c = p[i];
      if (c == r'\') {
        flush();
        // 翻译后的 `\p{…}` / `\u{…}` / `\Q…\E` 可能比 2 个字符长，待定单元
        // 必须整段取（否则 `\p{Nd}*+` 会把 `\p` 当单元，产出非法模式）。
        final end = _escapeEnd(p, i);
        pendingStart = i;
        pendingText = p.substring(i, end);
        i = end;
        continue;
      }
      if (c == '[') {
        flush();
        final end = _skipCharClass(p, i);
        pendingStart = i;
        pendingText = p.substring(i, end);
        i = end;
        continue;
      }
      if (c == '(') {
        if (p.startsWith('(?>', i)) {
          flush();
          i = _translateAtomicGroup(p, i, out);
          // 原子组输出后无可量化单元（其后若跟量化符，组已按原样保留，
          // 交给编译期报错路径）。
          continue;
        }
        // 普通分组：先递归翻译组内（组内可能含占有量词/嵌套原子组），
        // 整组作为待定单元。
        flush();
        final close = _matchGroupClose(p, i);
        if (close < 0) {
          // 括号不平衡：原样保留剩余内容（编译期报错路径）。
          out.write(p.substring(i));
          return out.toString();
        }
        final inner = p.substring(i + 1, close);
        pendingStart = i;
        pendingText = '(${_translatePossessiveAndAtomic(inner)})';
        i = close + 1;
        continue;
      }
      if (c == '*' || c == '+' || c == '?') {
        final next = i + 1 < p.length ? p[i + 1] : '';
        if (next == '+') {
          // 占有量词。
          if (pendingStart < 0) {
            // 无可量化单元（异常写法）：原样保留，走编译期报错。
            out.write(c);
            out.write('+');
            i += 2;
            continue;
          }
          out.write(_emitPossessive(pendingText, c));
          pendingStart = -1;
          pendingText = '';
          i += 2;
          continue;
        }
        // 贪婪/惰性：单元 + 量化符原样输出。
        flush();
        out.write(c);
        if (next == '?') {
          out.write('?');
          i += 2;
          continue;
        }
        i++;
        continue;
      }
      if (c == '{') {
        final m = _braceQuantifier.firstMatch(p.substring(i));
        if (m == null) {
          // 非量化符的字面 `{`。
          flush();
          pendingStart = i;
          pendingText = c;
          i++;
          continue;
        }
        final qEnd = i + m.end;
        final next = qEnd < p.length ? p[qEnd] : '';
        final isPossessive = next == '+';
        final lowerBound = m.group(1)!;
        // group(3) 为空串表示 `{n,}`（无上界）；非空表示 `{n,m}`。
        final upper = m.group(3);
        final hasUpper = upper != null && upper.isNotEmpty;
        if (isPossessive) {
          if (!hasUpper &&
              pendingStart >= 0 &&
              !_containsCaptures(pendingText)) {
            if (m.group(2) == null) {
              // `{n}+`：精确次数本就无可让位轮次，占有与贪婪等价。
              out.write(pendingText);
              out.write('{$lowerBound}');
            } else {
              // `{n,}+` → `X{n}X*(?!X)`。
              out.write(pendingText);
              out.write('{$lowerBound}');
              out.write('(?:');
              out.write(pendingText);
              out.write(')*(?!');
              out.write(_stripCaptures(pendingText));
              out.write(')');
            }
          } else {
            // `{n,m}+` 或单元含捕获组：无法忠实翻译，原样保留
            //（堆叠量化符走编译期报错，不静默降级）。
            flush();
            out.write(p.substring(i, qEnd + 1));
          }
          pendingStart = -1;
          pendingText = '';
          i = qEnd + 1;
          continue;
        }
        flush();
        out.write(p.substring(i, qEnd));
        i = qEnd;
        continue;
      }
      // 普通字符：一个可量化单元。
      flush();
      pendingStart = i;
      pendingText = c;
      i++;
    }
    flush();
    return out.toString();
  }

  /// 翻译 `(?>…)` 原子组（[p] 的 [start] 指向 `(`），结果写入 [out]，
  /// 返回扫描继续位置（闭合 `)` 之后）。
  static int _translateAtomicGroup(String p, int start, StringBuffer out) {
    final close = _matchGroupClose(p, start);
    if (close < 0) {
      out.write(p.substring(start));
      return p.length;
    }
    final inner = p.substring(start + 3, close);
    final after = close + 1 < p.length ? p[close + 1] : '';
    final followedByQuant =
        (after == '*' || after == '+' || after == '?') ||
            (after == '{' &&
                _braceQuantifier.firstMatch(p.substring(close + 1)) != null);

    if (followedByQuant) {
      // 量化符作用在原子组整体：Java 语义是「每轮迭代内部原子」，
      // Dart 无法等价表达，原样保留（编译期报错）。
      out.write(p.substring(start, close + 1));
      return close + 1;
    }

    // `(?>U*)` / `(?>U+)` / `(?>U?)` / `(?>U{n,})` → 占有形式。
    final quant = _trailingQuantifier(inner);
    if (quant != null) {
      final unit = inner.substring(0, quant.$1);
      out.write(_emitPossessive(unit, quant.$2, brace: quant.$3));
      return close + 1;
    }

    // 内部无任何量词与分支：单一解析路径，原子性与非捕获组等价。
    if (!_containsQuantifierOrAlternation(inner)) {
      out.write('(?:');
      out.write(inner);
      out.write(')');
      return close + 1;
    }

    // 其余（顶层分支、嵌套量词等）：无法忠实翻译，原样保留。
    out.write(p.substring(start, close + 1));
    return close + 1;
  }

  /// 生成占有量词的 Dart 等价文本（[unit] 为待定单元的已翻译文本）。
  ///
  /// [brace] 非 null 表示 `{n,}` 下界形态（此时 [kind] 忽略）。
  static String _emitPossessive(String unit, String kind, {String? brace}) {
    // `*+`/`++`/`{n,}+` 的等价式靠「吃满后单元在边界不再匹配」；单元可空时
    // 该断言恒失败，生成的是永不命中的模式。`?+` 不受影响（首分支即提交）。
    if (kind != '?' && _isNullable(unit)) {
      throw RegexCompatUnsupportedException('可空单元的占有量词：$unit$kind');
    }
    final stripped = _stripCaptures(unit);
    if (brace != null) {
      // `X{n,}+` → `X{n}(?:X)*(?!X)`
      return '$unit$brace(?:$unit)*(?!$stripped)';
    }
    switch (kind) {
      case '*':
        // `X*+` → `X*(?!X)`
        return '$unit*(?!$stripped)';
      case '+':
        // `X++` → `X+(?!X)`
        return '$unit+(?!$stripped)';
      default:
        // `X?+` → `(?:X|(?!X))`
        return '(?:$unit|(?!$stripped))';
    }
  }

  /// 内串末尾是否是「顶层单个量化符」；是则返回
  /// `(量化符前单元长度, 量化符种类, {n,} 文本或 null)`。
  static (int, String, String?)? _trailingQuantifier(String s) {
    if (s.isEmpty) return null;
    final last = s[s.length - 1];
    if (last == '*' || last == '+' || last == '?') {
      // 转义的 `\*` 等：量化符前一位是 `\` 则是字面量。
      if (s.length >= 2 && s[s.length - 2] == r'\') return null;
      // 前一位也是量化符（stacked `a**`、惰性 `a*?`/`a??`）：复杂形态，不翻。
      final prev = s[s.length - 2];
      if (s.length >= 2 &&
          (prev == '*' || prev == '+' || prev == '?')) {
        return null;
      }
      return (s.length - 1, last, null);
    }
    if (last == '}') {
      // 尾部 `{n,}`（禁止 `{n,m}`：有上界的占有量词无法用断言形态表达）。
      var depth = 0;
      for (var j = s.length - 1; j >= 0; j--) {
        final ch = s[j];
        if (ch == '}') {
          depth++;
          continue;
        }
        if (ch == '{') {
          depth--;
          if (depth == 0) {
            final m =
                _braceQuantifier.firstMatch(s.substring(j));
            if (m == null || m.end != s.length - j) return null;
            if (m.group(2) != null) return null; // 有上界
            return (j, '', s.substring(j));
          }
        }
        if (ch == ']') {
          // 扫到字符类闭合，说明 `{` 在类外……这里简单起见放弃。
          return null;
        }
      }
      return null;
    }
    return null;
  }

  /// 是否含有未转义、不在字符类内的量词或分支字符（`* + ? { |`）。
  static bool _containsQuantifierOrAlternation(String s) {
    var i = 0;
    while (i < s.length) {
      final c = s[i];
      if (c == r'\') {
        i += 2;
        continue;
      }
      if (c == '[') {
        i = _skipCharClass(s, i);
        continue;
      }
      if (c == '*' || c == '+' || c == '?' || c == '{' || c == '|') {
        return true;
      }
      i++;
    }
    return false;
  }

  /// 是否含有捕获组（普通 `(` 与命名组 `(?<name>`；`(?:`/`(?=`/`(?!` 不算）。
  static bool _containsCaptures(String s) {
    var i = 0;
    while (i < s.length) {
      final c = s[i];
      if (c == r'\') {
        i += 2;
        continue;
      }
      if (c == '[') {
        i = _skipCharClass(s, i);
        continue;
      }
      if (c == '(') {
        if (i + 1 < s.length && s[i + 1] == '?') {
          if (i + 3 < s.length &&
              s[i + 2] == '<' &&
              s[i + 3] != '=' &&
              s[i + 3] != '!') {
            return true; // 命名捕获
          }
          i += 2;
          continue;
        }
        return true; // 普通捕获组
      }
      i++;
    }
    return false;
  }

  /// 捕获组 → 非捕获（用于断言副本：断言内的分组永不参与捕获，剥离后
  /// 组号不漂移）。命名捕获同样剥为 `(?:`。
  static String _stripCaptures(String s) {
    if (!s.contains('(')) return s;
    final out = StringBuffer();
    var i = 0;
    while (i < s.length) {
      final c = s[i];
      if (c == r'\') {
        final end = i + 2 <= s.length ? i + 2 : s.length;
        out.write(s.substring(i, end));
        i = end;
        continue;
      }
      if (c == '[') {
        final end = _skipCharClass(s, i);
        out.write(s.substring(i, end));
        i = end;
        continue;
      }
      if (c == '(') {
        if (i + 1 < s.length && s[i + 1] == '?') {
          if (i + 3 < s.length &&
              s[i + 2] == '<' &&
              s[i + 3] != '=' &&
              s[i + 3] != '!') {
            final gt = s.indexOf('>', i + 3);
            if (gt > 0) {
              out.write('(?:');
              i = gt + 1;
              continue;
            }
          }
          out.write(s.substring(i, i + 2));
          i += 2;
          continue;
        }
        out.write('(?:');
        i++;
        continue;
      }
      out.write(c);
      i++;
    }
    return out.toString();
  }

  /// 跳过字符类：[start] 指向 `[`，返回 `]` 之后的位置（未闭合则串尾）。
  static int _skipCharClass(String p, int start) {
    var i = start + 1;
    if (i < p.length && p[i] == '^') i++;
    if (i < p.length && p[i] == ']') i++; // 首个 `]` 是字面量成员
    while (i < p.length) {
      if (p[i] == r'\') {
        i += 2;
        continue;
      }
      if (p[i] == ']') return i + 1;
      i++;
    }
    return p.length;
  }

  /// 找与 [start]（指向 `(`）配对的 `)`，返回其位置；未闭合返回 -1。
  static int _matchGroupClose(String p, int start) {
    var depth = 0;
    var i = start;
    while (i < p.length) {
      final c = p[i];
      if (c == r'\') {
        i += 2;
        continue;
      }
      if (c == '[') {
        i = _skipCharClass(p, i);
        continue;
      }
      if (c == '(') {
        depth++;
        i++;
        continue;
      }
      if (c == ')') {
        depth--;
        if (depth == 0) return i;
        i++;
        continue;
      }
      i++;
    }
    return -1;
  }
}
