/// 3.3 书源层余量收口批回归（对照 legado md3，2026-11-29）：
/// - U41：`java.strToBytes/bytesToStr/base64Decode` 的 charset 重载按真实
///   字符集编解码（宿主回填，未知字符集显式失败）；
/// - P2-14：`java.getCookie(tag[, key])` 入口存在且 tag 支持裸域名。
library;

import 'dart:convert';

import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/charset_codec_host.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';

/// Java `byte[]` 口径（有符号字节）。
List<int> _signed(List<int> bytes) =>
    bytes.map((b) => b > 127 ? b - 256 : b).toList();

void main() {
  group('U41 字符集重载', () {
    test('strToBytes 按 GBK 取字节，bytesToStr 回环', () {
      final e = JsEngine();
      final expected = jsonEncode(_signed(gbk.encode('中文签名')));
      expect(e.eval("JSON.stringify(java.strToBytes('中文签名','GBK'))"), expected);
      // 别名（gb2312 → gbk）同口径
      expect(
          e.eval("JSON.stringify(java.strToBytes('中文签名','gb2312'))"), expected);
      expect(e.eval("java.bytesToStr(java.strToBytes('中文签名','GBK'),'GBK')"),
          '中文签名');
      // String.getBytes 与 strToBytes 同一通道
      expect(
          e.eval("JSON.stringify(new java.lang.String('中文签名').getBytes('GBK'))"),
          expected);
    });

    test('无 charset / UTF-8 仍走脚本内编码，不进宿主', () {
      final e = JsEngine();
      expect(e.eval("JSON.stringify(java.strToBytes('中'))"),
          jsonEncode(_signed(utf8.encode('中'))));
      expect(e.eval("java.bytesToStr(java.strToBytes('中'), 'utf-8')"), '中');
    });

    test('base64Decode 的 charset 重载', () {
      final e = JsEngine();
      final b64 = base64Encode(gbk.encode('中文签名'));
      expect(e.eval("java.base64Decode('$b64','GBK')"), '中文签名');
      // 数字第二参是 Base64 flags，解码仍按 UTF-8
      expect(e.eval("java.base64Decode('QUJD', 2)"), 'ABC');
      expect(e.eval("java.base64Decode('QUJD')"), 'ABC');
    });

    test('未知字符集显式失败，不静默按 UTF-8', () {
      final e = JsEngine();
      final out = e.eval("try { java.strToBytes('あ','shift_jis'); 'no-throw' } "
          "catch (err) { String(err.message || err) }");
      expect(out.contains('UnsupportedEncoding'), isTrue);
    });

    test('宿主：GBK 字节、不可映射字符替换、未知标签返回 e', () {
      final enc = CharsetCodecHost.execute(<String, dynamic>{
        'd': 'e',
        'c': 'gbk',
        't': '中文签名',
      });
      expect(base64Decode(enc['v']!), gbk.encode('中文签名'));

      final emoji = CharsetCodecHost.execute(<String, dynamic>{
        'd': 'e',
        'c': 'gbk',
        't': 'A😀B',
      });
      expect(base64Decode(emoji['v']!), <int>[0x41, 0x3F, 0x42]);

      final bad = CharsetCodecHost.execute(<String, dynamic>{
        'd': 'e',
        'c': 'shift_jis',
        't': 'あ',
      });
      expect(bad['e'] ?? '', contains('UnsupportedEncodingException'));
    });
  });

  group('P2-14 getCookie 入口', () {
    test('java.getCookie(tag, key) 存在且支持裸域名 tag', () {
      final e = JsEngine();
      expect(e.eval("typeof java.getCookie"), 'function');
      // 无 cookie 罐时返回空串（不抛 TypeError）
      expect(e.eval("java.getCookie('example.com')"), '');
      expect(e.eval("java.getCookie('https://www.example.com/x')"), '');
      expect(e.eval("java.getCookie('example.com','token')"), '');
    });
  });
}
