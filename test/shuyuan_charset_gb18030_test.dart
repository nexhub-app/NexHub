/// 字符集注册表：GB18030 四字节区与 GBK 取字节口径（审计 G29-01）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/charset_registry.dart';

void main() {
  group('GB18030 四字节区', () {
    void expectBytes(String text, List<int> bytes) {
      expect(ShuyuanCharset.encode(text, 'gb18030'), bytes);
    }

    test('BMP 四字节区（扩展 A / 生僻字）', () {
      expectBytes('\u9fa6', [0x82, 0x35, 0x8f, 0x33]);
      expectBytes('\u3400', [0x81, 0x39, 0xee, 0x39]);
    });

    test('补充平面按指针 189000 起线性映射', () {
      expectBytes('\u{10000}', [0x90, 0x30, 0x81, 0x30]);
      expectBytes('\u{20000}', [0x95, 0x32, 0x82, 0x36]);
      expectBytes('\u{10FFFF}', [0xe3, 0x32, 0x9a, 0x35]);
    });

    test('两字节区仍与 GBK 一致', () {
      expectBytes('\u4e00', [0xd2, 0xbb]);
      expectBytes('a', [0x61]);
    });

    test('解码四字节与二字节混排', () {
      const sample = '\u4e00\u9fa6\u9fa7\u3400\u{20000}abc\u{10FFFF}';
      final bytes = ShuyuanCharset.encode(sample, 'gb18030');
      expect(ShuyuanCharset.decode(bytes, 'gb18030'), sample);
      expect(ShuyuanCharset.decode([0x95, 0x32, 0x82, 0x36], 'gb18030'),
          '\u{20000}');
    });

    test('非法指针按 U+FFFD 替换（Java 解码口径）', () {
      // 指针 40000 落在 BMP 表与补充平面之间的空洞。
      expect(
        ShuyuanCharset.decode([0x84, 0x31, 0xdf, 0x30], 'gb18030'),
        '\uFFFD',
      );
    });
  });

  group('GBK 取字节', () {
    test('超出 GBK 的字符写 ?（Java String.getBytes 的 REPLACE 口径）', () {
      // fast_gbk 会静默给近似双字节（0xA7F6），这里必须显式替换。
      expect(ShuyuanCharset.encode('\u9fa6', 'gbk'), [0x3F]);
    });

    test('GBK 可映射字符原样取字节', () {
      expect(ShuyuanCharset.encode('中文', 'gbk'), [0xd6, 0xd0, 0xce, 0xc4]);
    });
  });
}
