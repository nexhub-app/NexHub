/// 字符集注册表：日韩旧编码（Shift_JIS / Windows-31J、EUC-JP、EUC-KR/CP949）。
///
/// 基准 Java `Charset.forName` 自带这些字符集，NexHub 此前只有 GBK/Big5，
/// 声明 shift_jis/euc-jp 的源整页乱码。断言覆盖：可映射字符的字节、
/// 不可映射字符按 Java 口径写 `?`、截断序列按 U+FFFD 容错、别名归一。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/charset_registry.dart';

void main() {
  group('Shift_JIS / Windows-31J', () {
    test('平假名双字节与半角片名单字节', () {
      expect(ShuyuanCharset.encode('あ', 'Shift_JIS'), <int>[0x82, 0xA0]);
      expect(ShuyuanCharset.decode(<int>[0x82, 0xA0], 'shift_jis'), 'あ');
      expect(ShuyuanCharset.encode('ｱ', 'sjis'), <int>[0xB1]);
    });

    test('JIS X 0208 汉字可映射', () {
      final bytes = ShuyuanCharset.encode('中', 'ms932');
      expect(ShuyuanCharset.decode(bytes, 'ms932'), '中');
    });

    test('不可映射字符写 ?（Java getBytes 口径）', () {
      expect(ShuyuanCharset.encode('ع', 'ms932'), <int>[0x3F]);
    });

    test('截断双字节替换 U+FFFD，不抛', () {
      expect(ShuyuanCharset.decode(<int>[0x82], 'shift-jis'), '\uFFFD');
    });
  });

  group('EUC-JP', () {
    test('平假名与别名', () {
      expect(ShuyuanCharset.encode('あ', 'EUC-JP'), <int>[0xA4, 0xA2]);
      expect(ShuyuanCharset.decode(<int>[0xA4, 0xA2], 'eucjp'), 'あ');
    });

    test('截断序列替换 U+FFFD', () {
      expect(ShuyuanCharset.decode(<int>[0xA4], 'euc-jp'), '\uFFFD');
    });
  });

  group('EUC-KR / CP949', () {
    test('谚文音节与别名（x-windows-949）', () {
      expect(ShuyuanCharset.encode('가', 'EUC-KR'), <int>[0xB0, 0xA1]);
      expect(ShuyuanCharset.decode(<int>[0xB0, 0xA1], 'x-windows-949'), '가');
    });

    test('KS X 1001 里的假名同样可映射', () {
      expect(ShuyuanCharset.encode('あ', 'euc-kr'), <int>[0xAA, 0xA2]);
    });

    test('不可映射字符写 ?', () {
      expect(ShuyuanCharset.encode('ع', 'euc-kr'), <int>[0x3F]);
    });
  });

  group('标签归一与既有字符集回归', () {
    test('Java 别名归一', () {
      expect(ShuyuanCharset.normalize('Shift_JIS'), 'shift-jis');
      expect(ShuyuanCharset.normalize('EUC_JP'), 'euc-jp');
      expect(ShuyuanCharset.normalize('cp932'), 'shift-jis');
      expect(ShuyuanCharset.normalize('MS949'), 'euc-kr');
    });

    test('GBK / Big5 往返不受影响', () {
      expect(ShuyuanCharset.decode(ShuyuanCharset.encode('中文', 'gbk'), 'gbk'),
          '中文');
      expect(ShuyuanCharset.decode(ShuyuanCharset.encode('中文', 'big5'), 'big5'),
          '中文');
    });
  });
}
