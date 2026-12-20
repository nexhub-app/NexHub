/// 请求参数编码的字符集注册表（对齐 Java `Charset.forName` 的可用集合）。
///
/// 为什么需要：`searchUrl` 的 `{{key}}` 与 POST 表单必须按源声明的 charset
/// 取字节。旧实现只认 GBK 系，其余标签一律回落 UTF-8——Big5/ISO-8859 站点
/// 收到的就是 UTF-8 乱码，搜索无结果且没有任何提示。
///
/// 语义对齐 legado（`EncoderUtils` → `String.toByteArray(charset)`）：
/// - 已知标签按其编码取字节；
/// - 未知/不支持的标签**显式报错**（Java 抛 `UnsupportedCharsetException`），
///   不再静默当 UTF-8 处理；
/// - 标签按 Java 别名表归一（大小写、`_`/`-`、`cp936`、`utf8` 等）。
library;

import 'dart:convert';

import 'package:enough_convert/big5.dart' show Big5Codec;
import 'package:cp949_codec/cp949_codec.dart' show cp949;
import 'package:enough_convert/koi8.dart';
import 'package:enough_convert/latin.dart';
import 'package:enough_convert/windows.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:jis0208/jis0208.dart' show EucJpCodec, Windows31JCodec;

/// 未知/不支持的字符集（对齐 Java `UnsupportedCharsetException`）。
class ShuyuanUnsupportedCharsetException implements Exception {
  ShuyuanUnsupportedCharsetException(this.label, [this.reason]);

  final String label;
  final String? reason;

  @override
  String toString() =>
      '不支持的字符集：$label${reason == null ? '' : '（$reason）'}';
}

class ShuyuanCharset {
  ShuyuanCharset._();

  /// Java 别名 → 规范名。`Charset.forName` 本身大小写不敏感，且接受大量
  /// 历史别名；这里只收书源实际会写到的部分。
  static const Map<String, String> _aliases = <String, String>{
    'utf8': 'utf-8',
    'unicode-1-1-utf-8': 'utf-8',
    'ascii': 'us-ascii',
    'iso646-us': 'us-ascii',
    'iso-ir-6': 'us-ascii',
    'latin1': 'iso-8859-1',
    'l1': 'iso-8859-1',
    'cp819': 'iso-8859-1',
    'iso8859-1': 'iso-8859-1',
    'latin2': 'iso-8859-2',
    'iso8859-2': 'iso-8859-2',
    'latin3': 'iso-8859-3',
    'iso8859-3': 'iso-8859-3',
    'latin4': 'iso-8859-4',
    'iso8859-4': 'iso-8859-4',
    'latin5': 'iso-8859-9',
    'iso8859-9': 'iso-8859-9',
    'latin6': 'iso-8859-10',
    'iso8859-10': 'iso-8859-10',
    'latin7': 'iso-8859-13',
    'iso8859-13': 'iso-8859-13',
    'latin8': 'iso-8859-14',
    'iso8859-14': 'iso-8859-14',
    'latin9': 'iso-8859-15',
    'iso8859-15': 'iso-8859-15',
    'latin10': 'iso-8859-16',
    'iso8859-16': 'iso-8859-16',
    'gb2312': 'gbk',
    'gb-2312': 'gbk',
    'gb_2312-80': 'gbk',
    'gb18030': 'gb18030',
    'cp936': 'gbk',
    'ms936': 'gbk',
    'windows-936': 'gbk',
    'x-gbk': 'gbk',
    'big5-hkscs': 'big5',
    'cp950': 'big5',
    'windows-950': 'big5',
    'koi8r': 'koi8-r',
    'koi8u': 'koi8-u',
    'utf16': 'utf-16',
    'utf16le': 'utf-16le',
    'utf16be': 'utf-16be',
    'unicode': 'utf-16',
    'unicodefffe': 'utf-16be',
    // 日韩站点：Java `Charset.forName` 的别名族（`Charset.forName` 大小写
    // 不敏感，`Shift_JIS`/`EUC-JP`/`EUC-KR` 及其 windows/ms/cp 变体都合法）。
    'shift-jis': 'shift-jis',
    'shiftjis': 'shift-jis',
    'sjis': 'shift-jis',
    'ms932': 'shift-jis',
    'windows-31j': 'shift-jis',
    'cp932': 'shift-jis',
    'csshiftjis': 'shift-jis',
    'x-sjis': 'shift-jis',
    'euc-jp': 'euc-jp',
    'eucjp': 'euc-jp',
    'x-euc-jp': 'euc-jp',
    'cseucpkdfmtjapanese': 'euc-jp',
    'euc-kr': 'euc-kr',
    'euckr': 'euc-kr',
    'ksc5601': 'euc-kr',
    'ks-c-5601': 'euc-kr',
    'ks-c-5601-1987': 'euc-kr',
    // CP949/MS949 是 EUC-KR 的超集：按 EUC-KR 解，扩展区（谚文音节）
    // 拿不到映射时按替换字符处理，不会把整页解成乱码。
    'cp949': 'euc-kr',
    'ms949': 'euc-kr',
    'windows-949': 'euc-kr',
    'x-windows-949': 'euc-kr',
  };

  /// Shift_JIS 走 Windows-31J（CP932）：网页上的「Shift_JIS」几乎都带
  /// NEC/IBM 扩展字符，严格 JIS X 0208 会把它们判成不可映射（Java 的
  /// `Shift_JIS` 是严格的，`windows-31j`/`MS932` 才是这一支）。
  static final Encoding _shiftJis = Windows31JCodec();

  /// EUC-JP（JIS X 0208 + JIS X 0212）。
  static final Encoding _eucJp = EucJpCodec();

  /// 解析标签：null（未声明）→ UTF-8；显式空串/纯空白 → 非法标签。
  static String _resolve(String? label) {
    if (label == null) return 'utf-8';
    if (label.trim().isEmpty) {
      throw ShuyuanUnsupportedCharsetException(label, '空标签不是合法字符集名');
    }
    return normalize(label)!;
  }

  /// 归一标签（小写、`_`→`-`）；空返回 null。
  static String? normalize(String? label) {
    if (label == null) return null;
    final s = label.trim().toLowerCase().replaceAll('_', '-');
    if (s.isEmpty) return null;
    final alias = _aliases[s] ?? _aliases[s.replaceAll('-', '')];
    if (alias != null) return alias;
    final win = RegExp(r'^(?:windows|cp)(125[0-6])$').firstMatch(s);
    if (win != null) return 'windows-${win.group(1)}';
    final iso = RegExp(r'^iso8859-(\d+)$').firstMatch(s);
    if (iso != null) return 'iso-8859-${iso.group(1)}';
    return s;
  }

  /// 按标签取字节；未知标签抛 [ShuyuanUnsupportedCharsetException]。
  ///
  /// 只有**未传标签**（null）才默认 UTF-8；显式空串是非法标签（Java
  /// `Charset.forName("")` 抛 UnsupportedCharsetException，审计 G29-03）。
  static List<int> encode(String value, String? label) {
    final cs = _resolve(label);
    if (cs == 'utf-8') return utf8.encode(value);
    switch (cs) {
      case 'us-ascii':
        return ascii.encode(value);
      case 'gbk':
        return _gbkBytes(value);
      case 'gb18030':
        return Gb18030Codec.encode(value);
      case 'big5':
        return const Big5Codec().encode(value);
      case 'iso-8859-1':
        return latin1.encode(value);
      case 'iso-8859-2':
        return const Latin2Codec().encode(value);
      case 'iso-8859-3':
        return const Latin3Codec().encode(value);
      case 'iso-8859-4':
        return const Latin4Codec().encode(value);
      case 'iso-8859-9':
        return const Latin5Codec().encode(value);
      case 'iso-8859-10':
        return const Latin6Codec().encode(value);
      case 'iso-8859-13':
        return const Latin7Codec().encode(value);
      case 'iso-8859-14':
        return const Latin8Codec().encode(value);
      case 'iso-8859-15':
        return const Latin9Codec().encode(value);
      case 'iso-8859-16':
        return const Latin10Codec().encode(value);
      case 'windows-1250':
        return const Windows1250Codec().encode(value);
      case 'windows-1251':
        return const Windows1251Codec().encode(value);
      case 'windows-1252':
        return const Windows1252Codec().encode(value);
      case 'windows-1253':
        return const Windows1253Codec().encode(value);
      case 'windows-1254':
        return const Windows1254Codec().encode(value);
      case 'windows-1255':
        return const Windows1255Codec().encode(value);
      case 'windows-1256':
        return const Windows1256Codec().encode(value);
      case 'koi8-r':
        return const Koi8rCodec().encode(value);
      case 'koi8-u':
        return const Koi8uCodec().encode(value);
      // 日韩旧编码：库对不可映射字符会静默丢弃或写 U+FFFD 的 UTF-8 字节，
      // Java `String.getBytes(cs)` 是写 '?'，这里按码点逐个校验（同 GBK 口径）。
      case 'shift-jis':
        return _verifiedBytes(value, _shiftJis);
      case 'euc-jp':
        return _verifiedBytes(value, _eucJp);
      case 'euc-kr':
        return _verifiedBytes(value, cp949);
      // Java `Charset.forName("UTF-16")` = 大端 + BOM（审计 G29-02）。
      case 'utf-16':
        return _utf16Bytes(value, littleEndian: false, withBom: true);
      case 'utf-16le':
        return _utf16Bytes(value, littleEndian: true, withBom: false);
      case 'utf-16be':
        return _utf16Bytes(value, littleEndian: false, withBom: false);
    }
    throw ShuyuanUnsupportedCharsetException(label ?? cs);
  }

  /// 逐码点编码并回退：库编不出的码点按 Java 口径写 `?`。
  ///
  /// 不做整串 encode 的原因：这些库对不可映射字符有的静默丢弃（EUC-JP 返回
  /// 空）、有的写 U+FFFD 的 UTF-8 三字节，两者都会把错误带进服务端签名或
  /// 搜索词；逐字符「编码后再解回比对」能挡住所有静默替换。
  static List<int> _verifiedBytes(String value, Encoding codec) {
    final out = <int>[];
    for (final rune in value.runes) {
      final ch = String.fromCharCode(rune);
      List<int> bytes;
      try {
        bytes = codec.encode(ch);
      } on Object {
        out.add(0x3F);
        continue;
      }
      if (bytes.isEmpty) {
        out.add(0x3F);
        continue;
      }
      try {
        if (codec.decode(bytes) != ch) {
          out.add(0x3F);
          continue;
        }
      } on Object {
        out.add(0x3F);
        continue;
      }
      out.addAll(bytes);
    }
    return out;
  }

  /// GBK 编码（逐字校验 round-trip）。
  ///
  /// fast_gbk 对超出 GBK 的字符**不抛错**而是静默写一个近似的双字节
  /// （实测 U+9FA6/U+3400 都得到 `0xA7F6`）——Java `String.getBytes("GBK")`
  /// 对不可映射字符写 `'?'`。这里按 Java 口径逐字校验，避免把错字发到
  /// 服务端（签名、搜索词、表单字段都走这条路径）。
  static List<int> _gbkBytes(String value) {
    final out = <int>[];
    for (final rune in value.runes) {
      final bytes = _gbkRune(rune);
      if (bytes != null) {
        out.addAll(bytes);
      } else {
        out.add(0x3F);
      }
    }
    return out;
  }

  /// 单个码点的 GBK 字节；不可映射返回 null（`0x3F` 由调用方补）。
  static List<int>? _gbkRune(int rune) {
    if (rune < 0x80) return <int>[rune];
    if (rune > 0xFFFF) return null;
    final ch = String.fromCharCode(rune);
    List<int> bytes;
    try {
      bytes = gbk.encode(ch);
    } on Object {
      return null;
    }
    // fast_gbk 的静默替换：解回来不是同一个字就是没映射。
    if (bytes.isEmpty || bytes.length > 2) return null;
    try {
      if (gbk.decode(bytes) != ch) return null;
    } on Object {
      return null;
    }
    return bytes;
  }

  /// 无任何声明时按字节统计判断编码（UTF-8 / GBK / Big5），对齐
  /// 基准 `EncodingDetect.getEncode` 的常用中文探测（响应解码、文件读取
  /// 无 charset 时共用同一口径；日韩编码仍不在此启发式内）。
  ///
  /// 先试严格 UTF-8（合法 UTF-8 直接采纳）；否则分别用 GBK/Big5 容错解码
  /// 前 64KB，按「常用汉字/标点加分，替换符/私用区/生僻字扣分」打分取高者；
  /// GBK 独有的尾字节（0x80-0xA0，Big5 编码不可能产生）额外加权。
  /// 平局偏 GBK（简中站点远多于繁中）。
  static String detectEncoding(List<int> bytes) {
    try {
      utf8.decode(bytes);
      return 'utf-8';
    } catch (_) {}
    final sample = bytes.length > 65536 ? bytes.sublist(0, 65536) : bytes;
    final gbkText = gbk.decode(sample, allowMalformed: true);
    final big5Text = const Big5Codec(allowInvalid: true).decode(sample);
    final gbkScore =
        _charsetScore(gbkText) + 3 * _gbkOnlyTrailCount(sample);
    final big5Score = _charsetScore(big5Text);
    return gbkScore >= big5Score ? 'gbk' : 'big5';
  }

  /// 常用汉字/标点集合：正确解码命中的大多是这些字，错误解码命中的
  /// 是生僻字、私用区或替换符（逐字符打分，见 [_charsetScore]）。
  static const String _commonHan =
      '的一是在不了有和人这中大为上个国我以要他时来用们生到作地于出就分对成会可主发年动同工也能下过子说产种面而方后多定行学法所民得经十三之进着等部度家电力里如水化高自二理起小物现实加量都两体制机当使点从业本去把性好应开它合还因由其些然前外天政四日那社义事平形相全表间样与关各重新线内数正心反你明看原又么利比或但质气第向道命此变条只没结解问意建月公无系军很情者最立代想已通并提直题党程展五果料象员革位入常文总次品式活设及管特件长求老头基资边流路级少图山统接知较将组见计别她手角期根论运农指几九区强放决西被干做必战先回则任取据处队南给色光门即保治北造百规热领七海口东导器压志世金增争济阶油思术极交受联什认六共权收证改清己美再采转更单风切打白教速花带安场身车例真务具万每目至达走积示议声报斗完类八离华名确才科张信马节话米整空元况今集温传土许步群广石记需段研界拉林律叫且究观越织装影算低持音众书布复容儿须际商非验连断深难近矿千周委素技备半办青省列习响约支般史感劳便团往酸历市克何除消构府称太准精值号率族维划选标写存候毛亲快效斯院查江型眼王按格养易置派层片始却专状育厂京识适属圆包火住调满县局照参红细引听该铁价严龙飞'
      '這個們時來為國說過對發會後學經進著電裡現實體開還關樣線數麼問題黨員長頭資邊級統組見計別幾區強決幹戰給門熱領島壓濟極聯權證轉單風帶場車務萬達積聲報鬥類離確張節話傳許廣記需觀織裝書復兒須際驗連斷難礦週備辦習響勞團歷稱準號劃選標寫親效院查養層專狀廠識適屬圓調縣紅聽鐵價嚴龍飛';

  /// 常用全角标点（正确解码的中文文本几乎每行都会出现）。
  static const String _commonCjkPunct = '，。、；：？！「」『』（）《》〈〉【】…—～·';

  static int _charsetScore(String text) {
    var score = 0;
    for (final c in text.runes) {
      if (c == 0xFFFD) {
        score -= 6;
      } else if (c < 0x80) {
        continue;
      } else if (c >= 0x4E00 && c <= 0x9FFF) {
        score += _commonHan.contains(String.fromCharCode(c)) ? 2 : -1;
      } else if (_commonCjkPunct.contains(String.fromCharCode(c))) {
        score += 1;
      } else if (c >= 0xE000 && c <= 0xF8FF) {
        score -= 4; // 私用区：错码的典型产物
      } else if ((c >= 0x3000 && c <= 0x303F) ||
          (c >= 0xFF00 && c <= 0xFFEF)) {
        score += 1;
      } else {
        score -= 1;
      }
    }
    return score;
  }

  /// GBK 独占尾字节（0x80-0xA0）计数：Big5 尾字节只落在 0x40-0x7E /
  /// 0xA1-0xFE，出现即为 GBK 的强结构证据。
  static int _gbkOnlyTrailCount(List<int> bytes) {
    var count = 0;
    var i = 0;
    while (i < bytes.length) {
      final b = bytes[i];
      if (b < 0x81 || b > 0xFE || i + 1 >= bytes.length) {
        i++;
        continue;
      }
      final t = bytes[i + 1];
      if (t >= 0x80 && t <= 0xA0) count++;
      i += (t >= 0x40 && t <= 0xFE && t != 0x7F) ? 2 : 1;
    }
    return count;
  }

  /// 按标签解码字节；未知标签抛 [ShuyuanUnsupportedCharsetException]
  /// （审计 R40：文件读取此前只认 GBK 系，其余声明静默按 UTF-8 容错解出
  /// 乱码——与请求编码（U13）共用同一注册表后，声明即生效）。
  ///
  /// 解码对非法字节序列容错（Java `new String(bytes, cs)` 以 U+FFFD 替换
  /// 非法输入而非抛错）；GB18030 走 [Gb18030Codec]（四字节区已实现，
  /// 不再是 GBK 子集近似）。
  static String decode(List<int> bytes, String? label) {
    final cs = _resolve(label);
    if (cs == 'utf-8') {
      return utf8.decode(bytes, allowMalformed: true);
    }
    switch (cs) {
      case 'us-ascii':
        // ASCII 解码：>0x7F 按 U+FFFD 替换（Java US_ASCII 解码器口径）。
        return ascii.decode(bytes, allowInvalid: true);
      case 'gbk':
        return gbk.decode(bytes);
      case 'gb18030':
        return Gb18030Codec.decode(bytes);
      case 'big5':
        return const Big5Codec(allowInvalid: true).decode(bytes);
      case 'iso-8859-1':
        return latin1.decode(bytes, allowInvalid: true);
      case 'iso-8859-2':
        return const Latin2Codec(allowInvalid: true).decode(bytes);
      case 'iso-8859-3':
        return const Latin3Codec(allowInvalid: true).decode(bytes);
      case 'iso-8859-4':
        return const Latin4Codec(allowInvalid: true).decode(bytes);
      case 'iso-8859-9':
        return const Latin5Codec(allowInvalid: true).decode(bytes);
      case 'iso-8859-10':
        return const Latin6Codec(allowInvalid: true).decode(bytes);
      case 'iso-8859-13':
        return const Latin7Codec(allowInvalid: true).decode(bytes);
      case 'iso-8859-14':
        return const Latin8Codec(allowInvalid: true).decode(bytes);
      case 'iso-8859-15':
        return const Latin9Codec(allowInvalid: true).decode(bytes);
      case 'iso-8859-16':
        return const Latin10Codec(allowInvalid: true).decode(bytes);
      case 'windows-1250':
        return const Windows1250Codec(allowInvalid: true).decode(bytes);
      case 'windows-1251':
        return const Windows1251Codec(allowInvalid: true).decode(bytes);
      case 'windows-1252':
        return const Windows1252Codec(allowInvalid: true).decode(bytes);
      case 'windows-1253':
        return const Windows1253Codec(allowInvalid: true).decode(bytes);
      case 'windows-1254':
        return const Windows1254Codec(allowInvalid: true).decode(bytes);
      case 'windows-1255':
        return const Windows1255Codec(allowInvalid: true).decode(bytes);
      case 'windows-1256':
        return const Windows1256Codec(allowInvalid: true).decode(bytes);
      case 'koi8-r':
        return const Koi8rCodec(allowInvalid: true).decode(bytes);
      case 'koi8-u':
        return const Koi8uCodec(allowInvalid: true).decode(bytes);
      // 日韩旧编码：截断/非法序列按 Java `new String(bytes, cs)` 替换 U+FFFD
      // 继续解，不能让一个坏字节把整页正文丢掉。
      case 'shift-jis':
        return _legacyDecode(bytes, _shiftJis);
      case 'euc-jp':
        return _legacyDecode(bytes, _eucJp);
      case 'euc-kr':
        return cp949.decode(bytes, allowInvalid: true);
      case 'utf-16':
        // 通用别名：BOM 优先，无 BOM 按大端（Java 口径）。
        return _utf16Decode(bytes, littleEndian: false, detectBom: true);
      case 'utf-16le':
        return _utf16Decode(bytes, littleEndian: true, detectBom: false);
      case 'utf-16be':
        return _utf16Decode(bytes, littleEndian: false, detectBom: false);
    }
    throw ShuyuanUnsupportedCharsetException(label ?? cs);
  }

  /// 容错解码：非法/截断字节序列按 Java `new String(bytes, cs)` 口径替换为
  /// U+FFFD 并继续解出其余文本，不整体失败；未知字符集仍抛
  /// [ShuyuanUnsupportedCharsetException]（脚本可捕获）。
  ///
  /// [decode] 对 GBK 保持严格（编码探测/严格判定路径依赖其失败可见），
  /// 文件读口与脚本 `bytesToStr` 等「解码展示」路径走这里补容错重解。
  static String decodeLenient(List<int> bytes, String? label) {
    try {
      return decode(bytes, label);
    } on ShuyuanUnsupportedCharsetException {
      rethrow;
    } on Object {
      final normalized = normalize(label);
      if (normalized == 'gb18030') {
        // 四字节区 + U+FFFD 替换，本身不抛错。
        return Gb18030Codec.decode(bytes);
      }
      if (normalized == 'gbk') {
        // fast_gbk 的 allowMalformed 会把截断前导字节后的下一个 ASCII 字节
        // 一并吞掉（如 `[0x81, '.']` 只出一个 U+FFFD、`.` 丢失），Java
        // `new String(bytes, "GBK")` 则是前导字节单独替换、后续 ASCII 保留。
        // 这里改用逐段前缀重解，保持 ASCII 不被坏字节吞掉。
        return _legacyDecode(bytes, gbk);
      }
      return utf8.decode(bytes, allowMalformed: true);
    }
  }

  /// 日韩旧编码的容错解码。
  ///
  /// 这些库遇到截断序列会越界抛 `RangeError`/`FormatException`（EUC-JP 一次
  /// 前读 2-3 字节、EUC-KR 记尾字节），Java `new String(bytes, cs)` 则替换成
  /// U+FFFD 继续。先整串解一次（快路径），失败后按「最短可解前缀」贪心重解，
  /// 坏字节替换 U+FFFD——一个坏字节不该让整页正文变成空。
  static String _legacyDecode(List<int> bytes, Encoding codec) {
    try {
      return codec.decode(bytes);
    } on Object {
      // 落到逐段重解
    }
    final out = StringBuffer();
    var i = 0;
    while (i < bytes.length) {
      var matched = false;
      for (var len = 1; len <= 3 && i + len <= bytes.length; len++) {
        String decoded;
        try {
          decoded = codec.decode(bytes.sublist(i, i + len));
        } on Object {
          continue;
        }
        if (decoded.isEmpty || decoded.contains('\uFFFD')) continue;
        out.write(decoded);
        i += len;
        matched = true;
        break;
      }
      if (!matched) {
        out.writeCharCode(0xFFFD);
        i++;
      }
    }
    return out.toString();
  }

  /// UTF-16 解码：按 Java `new String(bytes, cs)` 的替换语义处理不完整输入。
  ///
  /// - [detectBom] 只对通用 `UTF-16` 打开（`UTF-16LE/BE` 不消费 BOM）；
  /// - 末尾奇数字节、孤立代理、缺失的低代理都替换成 U+FFFD（旧实现直接
  ///   丢弃奇尾字节并原样输出孤立代理，审计 G29-02）。
  static String _utf16Decode(
    List<int> bytes, {
    required bool littleEndian,
    required bool detectBom,
  }) {
    var le = littleEndian;
    var start = 0;
    if (detectBom && bytes.length >= 2) {
      if (bytes[0] == 0xFE && bytes[1] == 0xFF) {
        le = false;
        start = 2;
      } else if (bytes[0] == 0xFF && bytes[1] == 0xFE) {
        le = true;
        start = 2;
      }
    }
    int unitAt(int i) => le
        ? ((bytes[i + 1] & 0xff) << 8) | (bytes[i] & 0xff)
        : ((bytes[i] & 0xff) << 8) | (bytes[i + 1] & 0xff);

    final out = StringBuffer();
    var i = start;
    while (i + 1 < bytes.length) {
      final unit = unitAt(i);
      i += 2;
      if (unit >= 0xD800 && unit <= 0xDBFF) {
        if (i + 1 < bytes.length) {
          final next = unitAt(i);
          if (next >= 0xDC00 && next <= 0xDFFF) {
            out.writeCharCode(
                0x10000 + ((unit - 0xD800) << 10) + (next - 0xDC00));
            i += 2;
            continue;
          }
        }
        out.writeCharCode(0xFFFD);
        continue;
      }
      if (unit >= 0xDC00 && unit <= 0xDFFF) {
        out.writeCharCode(0xFFFD);
        continue;
      }
      out.writeCharCode(unit);
    }
    if (i < bytes.length) out.writeCharCode(0xFFFD); // 末尾奇数字节
    return out.toString();
  }

  static List<int> _utf16Bytes(
    String value, {
    required bool littleEndian,
    required bool withBom,
  }) {
    final out = <int>[];
    if (withBom) {
      out.addAll(
          littleEndian ? const <int>[0xFF, 0xFE] : const <int>[0xFE, 0xFF]);
    }
    for (final u in value.codeUnits) {
      if (littleEndian) {
        out
          ..add(u & 0xFF)
          ..add((u >> 8) & 0xFF);
      } else {
        out
          ..add((u >> 8) & 0xFF)
          ..add(u & 0xFF);
      }
    }
    return out;
  }
}

/// GB18030 编解码（含四字节区）。
///
/// 为什么需要（审计 G29-01）：`fast_gbk` 只覆盖 GBK 子集，GB18030 的四字节区
/// 承载 CJK 扩展 A/B…、生僻字与全部补充平面字符。旧实现对超集字符直接抛
/// 「四字节区未实现」，签名、文件名、正文遇到生僻字即失败；对 GBK 不可映射
/// 字符还会静默写近似字节。
///
/// 映射口径（GB18030-2005）：
/// - 两字节区与 GBK 完全一致，直接复用 `fast_gbk`；
/// - 四字节 BMP 区是指针 0..39419 到码点的分段线性映射（206 段，见
///   [_bmpRuns]），段内码点与指针同步递增；
/// - 四字节补充平面从指针 189000 线性映射到 U+10000..U+10FFFF；
/// - 解码对非法序列按 Java `new String(bytes, "GB18030")` 的 U+FFFD 替换。
class Gb18030Codec {
  Gb18030Codec._();

  /// 四字节 BMP 区的指针上界（0..39419 有效）。
  static const int _bmpPtrLimit = 39420;

  /// 补充平面起始指针（对应 U+10000）。
  static const int _supplementaryPtrBase = 189000;

  static const int _supplementaryCpBase = 0x10000;
  static const int _maxCodePoint = 0x10FFFF;

  /// 四字节 BMP 映射：`[指针起, 指针止, 码点起]` 三元组，段内线性。
  static const List<int> _bmpRuns = <int>[
    0, 35, 128, 36, 37, 165, 38, 44, 169, 45, 49, 178, 50, 80, 184, 81, 88, 216,
    89, 94, 226, 95, 95, 235, 96, 99, 238, 100, 102, 244, 103, 103, 248, 104, 104, 251,
    105, 108, 253, 109, 125, 258, 126, 132, 276, 133, 147, 284, 148, 171, 300, 172, 174, 325,
    175, 178, 329, 179, 207, 334, 208, 305, 364, 306, 306, 463, 307, 307, 465, 308, 308, 467,
    309, 309, 469, 310, 310, 471, 311, 311, 473, 312, 312, 475, 313, 340, 477, 341, 427, 506,
    428, 442, 594, 443, 543, 610, 544, 544, 712, 545, 557, 716, 558, 740, 730, 741, 741, 930,
    742, 748, 938, 749, 749, 962, 750, 804, 970, 805, 818, 1026, 819, 819, 1104, 820, 7921, 1106,
    7922, 7923, 8209, 7924, 7924, 8215, 7925, 7926, 8218, 7927, 7933, 8222, 7934, 7942, 8231, 7943, 7943, 8241,
    7944, 7944, 8244, 7945, 7949, 8246, 7950, 8061, 8252, 8062, 8147, 8365, 8148, 8148, 8452, 8149, 8151, 8454,
    8152, 8163, 8458, 8164, 8173, 8471, 8174, 8235, 8482, 8236, 8239, 8556, 8240, 8261, 8570, 8262, 8263, 8596,
    8264, 8373, 8602, 8374, 8379, 8713, 8380, 8380, 8720, 8381, 8383, 8722, 8384, 8387, 8726, 8388, 8389, 8731,
    8390, 8391, 8737, 8392, 8392, 8740, 8393, 8393, 8742, 8394, 8395, 8748, 8396, 8400, 8751, 8401, 8405, 8760,
    8406, 8415, 8766, 8416, 8418, 8777, 8419, 8423, 8781, 8424, 8436, 8787, 8437, 8438, 8802, 8439, 8444, 8808,
    8445, 8481, 8816, 8482, 8484, 8854, 8485, 8495, 8858, 8496, 8520, 8870, 8521, 8602, 8896, 8603, 8935, 8979,
    8936, 8945, 9322, 8946, 9045, 9372, 9046, 9049, 9548, 9050, 9062, 9588, 9063, 9065, 9616, 9066, 9075, 9622,
    9076, 9091, 9634, 9092, 9099, 9652, 9100, 9107, 9662, 9108, 9110, 9672, 9111, 9112, 9676, 9113, 9130, 9680,
    9131, 9161, 9702, 9162, 9163, 9735, 9164, 9217, 9738, 9218, 9218, 9793, 9219, 11328, 9795, 11329, 11330, 11906,
    11331, 11333, 11909, 11334, 11335, 11913, 11336, 11345, 11917, 11346, 11360, 11928, 11361, 11362, 11944, 11363, 11365, 11947,
    11366, 11369, 11951, 11370, 11371, 11956, 11372, 11374, 11960, 11375, 11388, 11964, 11389, 11681, 11979, 11682, 11685, 12284,
    11686, 11686, 12292, 11687, 11691, 12312, 11692, 11693, 12319, 11694, 11713, 12330, 11714, 11715, 12351, 11716, 11722, 12436,
    11723, 11724, 12447, 11725, 11729, 12535, 11730, 11735, 12543, 11736, 11981, 12586, 11982, 11988, 12842, 11989, 12101, 12850,
    12102, 12335, 12964, 12336, 12347, 13200, 12348, 12349, 13215, 12350, 12383, 13218, 12384, 12392, 13253, 12393, 12394, 13263,
    12395, 12396, 13267, 12397, 12509, 13270, 12510, 12552, 13384, 12553, 12850, 13428, 12851, 12961, 13727, 12962, 12972, 13839,
    12973, 13737, 13851, 13738, 13822, 14617, 13823, 13918, 14703, 13919, 13932, 14801, 13933, 14079, 14816, 14080, 14297, 14964,
    14298, 14584, 15183, 14585, 14697, 15471, 14698, 15582, 15585, 15583, 15846, 16471, 15847, 16317, 16736, 16318, 16433, 17208,
    16434, 16437, 17325, 16438, 16480, 17330, 16481, 16728, 17374, 16729, 17101, 17623, 17102, 17121, 17997, 17122, 17314, 18018,
    17315, 17319, 18212, 17320, 17401, 18218, 17402, 17417, 18301, 17418, 17858, 18318, 17859, 17908, 18760, 17909, 17910, 18811,
    17911, 17914, 18814, 17915, 17915, 18820, 17916, 17935, 18823, 17936, 17938, 18844, 17939, 17960, 18848, 17961, 18663, 18872,
    18664, 18702, 19576, 18703, 18813, 19620, 18814, 18961, 19738, 18962, 19042, 19887, 19043, 33468, 40870, 33469, 33469, 59244,
    33470, 33470, 59336, 33471, 33483, 59367, 33484, 33484, 59413, 33485, 33489, 59417, 33490, 33496, 59423, 33497, 33500, 59431,
    33501, 33504, 59437, 33505, 33512, 59443, 33513, 33519, 59452, 33520, 33535, 59460, 33536, 33549, 59478, 33550, 37844, 59493,
    37845, 37920, 63789, 37921, 37947, 63866, 37948, 38028, 63894, 38029, 38037, 63976, 38038, 38063, 63986, 38064, 38064, 64016,
    38065, 38065, 64018, 38066, 38068, 64021, 38069, 38074, 64025, 38075, 38075, 64034, 38076, 38077, 64037, 38078, 39107, 64042,
    39108, 39108, 65074, 39109, 39112, 65093, 39113, 39113, 65107, 39114, 39114, 65112, 39115, 39115, 65127, 39116, 39264, 65132,
    39265, 39393, 65375, 39394, 39419, 65510,
  ];

  /// 按码点排序的反查表（同三元组口径），供编码二分查找。
  static final List<int> _byCodePoint = _buildCodePointIndex();

  static List<int> _buildCodePointIndex() {
    final triples = <List<int>>[];
    for (var i = 0; i + 2 < _bmpRuns.length; i += 3) {
      final start = _bmpRuns[i];
      final end = _bmpRuns[i + 1];
      final cp = _bmpRuns[i + 2];
      triples.add(<int>[cp, cp + (end - start), start]);
    }
    triples.sort((a, b) => a[0].compareTo(b[0]));
    return <int>[for (final t in triples) ...t];
  }

  /// 编码：不可映射码点写 `'?'`（Java `String.getBytes` 的 REPLACE 口径）。
  static List<int> encode(String value) {
    final out = <int>[];
    for (final rune in value.runes) {
      final gbkBytes = ShuyuanCharset._gbkRune(rune);
      if (gbkBytes != null) {
        out.addAll(gbkBytes);
        continue;
      }
      final four = _fourByteOf(rune);
      if (four != null) {
        out.addAll(four);
        continue;
      }
      out.add(0x3F);
    }
    return out;
  }

  /// 解码：两字节区复用 GBK，四字节区按映射表还原；非法序列 → U+FFFD。
  static String decode(List<int> bytes) {
    if (!_hasFourByteSequence(bytes)) {
      return gbk.decode(bytes, allowMalformed: true);
    }
    final out = StringBuffer();
    final pending = <int>[];
    void flush() {
      if (pending.isEmpty) return;
      out.write(gbk.decode(pending, allowMalformed: true));
      pending.clear();
    }

    var i = 0;
    while (i < bytes.length) {
      final b1 = bytes[i];
      if (b1 < 0x80) {
        pending.add(b1);
        i++;
        continue;
      }
      if (b1 == 0x80 || b1 == 0xFF) {
        flush();
        out.writeCharCode(0xFFFD);
        i++;
        continue;
      }
      final b2 = i + 1 < bytes.length ? bytes[i + 1] : -1;
      if (b2 >= 0x30 && b2 <= 0x39) {
        final b3 = i + 2 < bytes.length ? bytes[i + 2] : -1;
        final b4 = i + 3 < bytes.length ? bytes[i + 3] : -1;
        if (b3 >= 0x81 && b3 <= 0xFE && b4 >= 0x30 && b4 <= 0x39) {
          flush();
          final ptr = (b1 - 0x81) * 12600 +
              (b2 - 0x30) * 1260 +
              (b3 - 0x81) * 10 +
              (b4 - 0x30);
          out.writeCharCode(_codePointOfPtr(ptr) ?? 0xFFFD);
          i += 4;
          continue;
        }
        flush();
        out.writeCharCode(0xFFFD);
        i++;
        continue;
      }
      if (b2 >= 0x40 && b2 <= 0xFE && b2 != 0x7F) {
        pending
          ..add(b1)
          ..add(b2);
        i += 2;
        continue;
      }
      flush();
      out.writeCharCode(0xFFFD);
      i++;
    }
    flush();
    return out.toString();
  }

  static bool _hasFourByteSequence(List<int> bytes) {
    for (var i = 0; i + 1 < bytes.length; i++) {
      if (bytes[i] >= 0x81 &&
          bytes[i] <= 0xFE &&
          bytes[i + 1] >= 0x30 &&
          bytes[i + 1] <= 0x39) {
        return true;
      }
    }
    return false;
  }

  static int? _codePointOfPtr(int ptr) {
    if (ptr >= _supplementaryPtrBase) {
      final cp = _supplementaryCpBase + (ptr - _supplementaryPtrBase);
      return cp <= _maxCodePoint ? cp : null;
    }
    if (ptr >= _bmpPtrLimit) return null;
    const t = _bmpRuns;
    var lo = 0;
    var hi = t.length ~/ 3 - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final start = t[mid * 3];
      final end = t[mid * 3 + 1];
      if (ptr < start) {
        hi = mid - 1;
      } else if (ptr > end) {
        lo = mid + 1;
      } else {
        return t[mid * 3 + 2] + (ptr - start);
      }
    }
    return null;
  }

  static List<int>? _fourByteOf(int codePoint) {
    int? ptr;
    if (codePoint >= _supplementaryCpBase && codePoint <= _maxCodePoint) {
      ptr = codePoint - _supplementaryCpBase + _supplementaryPtrBase;
    } else {
      ptr = _ptrOfCodePoint(codePoint);
    }
    if (ptr == null) return null;
    return _bytesOfPtr(ptr);
  }

  static int? _ptrOfCodePoint(int cp) {
    final t = _byCodePoint;
    var lo = 0;
    var hi = t.length ~/ 3 - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final start = t[mid * 3];
      final end = t[mid * 3 + 1];
      if (cp < start) {
        hi = mid - 1;
      } else if (cp > end) {
        lo = mid + 1;
      } else {
        return t[mid * 3 + 2] + (cp - start);
      }
    }
    return null;
  }

  static List<int> _bytesOfPtr(int ptr) {
    final b4 = ptr % 10 + 0x30;
    var rest = ptr ~/ 10;
    final b3 = rest % 126 + 0x81;
    rest ~/= 126;
    final b2 = rest % 10 + 0x30;
    final b1 = rest ~/ 10 + 0x81;
    return <int>[b1, b2, b3, b4];
  }
}
