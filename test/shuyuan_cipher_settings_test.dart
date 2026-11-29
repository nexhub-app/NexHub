/// 收尾批回归（2026-11-29）：
/// - 相关书籍作者兜底开关：默认开启且能 JSON 往返；
/// - 对称加密的 JCE 异常面：非法输入/错误填充/空变换抛错，合法往返不受影响。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/settings/general_settings.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('相关书籍作者兜底开关', () {
    test('默认开启', () {
      expect(const GeneralSettings().relatedBooksAuthorFallback, isTrue);
    });

    test('copyWith 与 JSON 往返', () {
      final off = const GeneralSettings()
          .copyWith(relatedBooksAuthorFallback: false);
      expect(off.relatedBooksAuthorFallback, isFalse);
      final back = GeneralSettings.fromJson(off.toJson());
      expect(back.relatedBooksAuthorFallback, isFalse);
      // 旧存档缺该字段 → 保持默认开启。
      final legacy = GeneralSettings.fromJson(<String, dynamic>{});
      expect(legacy.relatedBooksAuthorFallback, isTrue);
    });
  });

  group('SymmetricCrypto 异常面（JCE 口径）', () {
    JsEngine engine() => JsEngine();
    const key = '0123456789abcdef';

    String probe(JsEngine e, String expr) => e.eval(
        "(function(){try{ $expr ; return 'OK'; }catch(err){ return 'THROW'; }})()");

    test('合法 base64 往返不受影响', () {
      final e = engine();
      final cipher = e.eval("java.createSymmetricCrypto("
          "'AES/ECB/PKCS5Padding', '$key').encryptBase64('中文')");
      expect(
        e.eval("java.createSymmetricCrypto('AES/ECB/PKCS5Padding', '$key')"
            ".decryptStr('$cipher')"),
        '中文',
      );
    });

    test('空密文 / 空变换抛错', () {
      final e = engine();
      expect(
        probe(e, "java.createSymmetricCrypto('AES/ECB/PKCS5Padding', '$key')"
            ".decryptStr('')"),
        'THROW',
      );
      expect(probe(e, "java.createSymmetricCrypto('', '$key')"), 'THROW');
    });

    test('错误密钥（填充失败）抛错而不是返回空串', () {
      final e = engine();
      final cipher = e.eval("java.createSymmetricCrypto("
          "'AES/ECB/PKCS5Padding', '$key').encryptHex('hello')");
      expect(
        probe(e, "java.createSymmetricCrypto('AES/ECB/PKCS5Padding', "
            "'ffffffffffffffff').decryptStr('$cipher')"),
        'THROW',
      );
    });

    test('DES 短密钥仍按原行为返回空串（构造期容错）', () {
      final e = engine();
      expect(
        e.eval("java.createSymmetricCrypto('DES/ECB/PKCS5Padding', 'short')"
            ".encryptBase64('x')"),
        '',
      );
    });
  });
}
